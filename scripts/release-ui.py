#!/usr/bin/env python3
# Copyright 2026 Dennis Logghe
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Release helper for the Artalized client. The client carries its own SemVer, independent of
# the platform's: `version: X.Y.Z+B` in pubspec.yaml (Flutter's own semver+build-number
# convention, not PEP 440), where `+B` is the Android versionCode and never goes backwards for
# installed users. Compatibility with the platform is the pinned public API version in
# platform-pin.json, not matching version numbers (see doc/client-release.md).
#
# The Google OAuth client secret the client signs in with (REQ-CI-010) is read from the
# GOOGLE_CLIENT_SECRET environment variable and handed to `flutter build` through a
# --dart-define-from-file JSON file kept in a scratch directory outside dist/, so the value never
# appears on a printed command line, in a build failure message or in a packaged artifact.
#
# This script never publishes anything itself. `--build` runs `flutter build <platform>
# --release` for whichever platforms the current host can actually build and packages each
# into dist/<version>/. Desktop/mobile builds are inherently host/toolchain-specific --
# Windows and macOS need their own OS, iOS needs Xcode -- so a single host only ever builds a
# subset; scripts/release.sh runs this script's --build step on the owner's Linux machine
# (linux, web, android) and uploads the packages to artalized.com.
#
# Usage:
#   scripts/release-ui.py                                  # print nothing new: keep pubspec.yaml's version
#   scripts/release-ui.py --version X.Y.Z+B                # bump pubspec.yaml
#   scripts/release-ui.py --check-tag vX.Y.Z               # refuse a tag that disagrees with pubspec.yaml
#   scripts/release-ui.py --build --platforms linux,web,android [--require-release-credentials]

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import Mapping, NamedTuple

_REPO_ROOT = Path(__file__).resolve().parent.parent
_UI_DIR = _REPO_ROOT
_PUBSPEC_PATH = _UI_DIR / "pubspec.yaml"

# Flutter's own version convention: `X.Y.Z(+build)`, the same shape `flutter create`
# scaffolds and `package_info_plus` reads back at runtime (REQ-UI-073 AC-004) -- distinct
# from scripts/release.py's PEP 440 acceptance, which this script does not share.
_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+(\+\d+)?$")
_PUBSPEC_VERSION_LINE_RE = re.compile(r"^version:[ \t]*(\S+)[ \t]*$", re.MULTILINE)

# Every platform this project scaffolds (<platform>/ at the repository root), and which host operating
# system can actually build each one. `flutter build` for a platform absent from this
# host's toolchain fails hard with its own diagnostic; this script refuses before ever
# invoking it, so a misconfigured host fails fast with a clear, single-line reason.
_PLATFORM_HOSTS = {
    "linux": {"Linux"},
    "web": {"Linux", "Darwin", "Windows"},
    "android": {"Linux", "Darwin", "Windows"},
    "windows": {"Windows"},
    "macos": {"Darwin"},
    "ios": {"Darwin"},
}

# Installed into the bundle by linux/CMakeLists.txt; the client's updater runs them.
_LINUX_LAUNCHER_SCRIPTS = ("share/artalized-ui/launcher.sh", "share/artalized-ui/install-version.sh")


# The newest system library versions a published Linux package may need: those of Ubuntu 22.04, the
# oldest system the download supports (scripts/linux-build.Dockerfile). Debian 12 has newer ones.
_NEWEST_LINUX_LIBRARY_VERSIONS = {"GLIBC": (2, 35), "GLIBCXX": (3, 4, 30)}
_LIBRARY_VERSION_RE = re.compile(rb"\0(GLIBC|GLIBCXX)_(\d+(?:\.\d+)+)(?=\0)")


class BuildStep(NamedTuple):
    """One `flutter build <flutter_target>` run and the artifact it leaves in the checkout."""

    flutter_target: str
    relative_output: Path
    package_suffix: str


_LINUX_BUNDLE = Path("build/linux/x64/release/bundle")

# The builds each platform name (as used above and in --platforms) runs, in order. Android runs
# two: the App Bundle a store upload takes, and the universal APK a user installs directly from
# the artalized.com downloads page.
_BUILD_TARGETS: dict[str, list[BuildStep]] = {
    "linux": [BuildStep("linux", _LINUX_BUNDLE, "linux-x64.tar.gz")],
    "web": [BuildStep("web", Path("build/web"), "web.tar.gz")],
    "android": [
        BuildStep("appbundle", Path("build/app/outputs/bundle/release/app-release.aab"), "android.aab"),
        BuildStep("apk", Path("build/app/outputs/flutter-apk/app-release.apk"), "android.apk"),
    ],
    "windows": [BuildStep("windows", Path("build/windows/x64/runner/Release"), "windows-x64.zip")],
    "macos": [BuildStep("macos", Path("build/macos/Build/Products/Release/artalized_ui.app"), "macos.zip")],
    # Build-only per REQ-UI-073's recorded default: no signing identity, no store submission --
    # --no-codesign is what makes this runnable without a real Apple developer account.
    "ios": [BuildStep("ipa --no-codesign", Path("build/ios/ipa"), "ios.ipa")],
}

# Compiled into every client for the Google sign-in token exchange (lib/src/app.dart). A client
# built without it can only reach a --no-auth server, so a release build refuses to go without it.
GOOGLE_CLIENT_SECRET_VARIABLE = "GOOGLE_CLIENT_SECRET"

# The release signing key android/app/build.gradle.kts reads. Android refuses to install an
# update signed with a different key, so a published APK must always carry this one signature.
ANDROID_SIGNING_VARIABLES = (
    "ARTALIZED_ANDROID_KEYSTORE_PATH",
    "ARTALIZED_ANDROID_KEYSTORE_PASSWORD",
    "ARTALIZED_ANDROID_KEY_ALIAS",
    "ARTALIZED_ANDROID_KEY_PASSWORD",
)

_UNKNOWN_BUILD_COMMIT = "unknown"


def resolve_build_commit(repo_root: Path = _REPO_ROOT) -> str:
    """The short commit this build comes from: ARTALIZED_BUILD_COMMIT, else git, else `unknown`.

    The client embeds it at compile time (`--dart-define`), so an installed build with no
    repository checkout still reports it on its licence page (REQ-PLATFORM-056 AC-005).
    Never an empty string.
    """
    from_environment = os.environ.get("ARTALIZED_BUILD_COMMIT", "").strip()
    if from_environment:
        return from_environment[:12]
    try:
        result = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return _UNKNOWN_BUILD_COMMIT
    commit = result.stdout.strip()
    return commit if result.returncode == 0 and commit else _UNKNOWN_BUILD_COMMIT


class ReleaseUiError(Exception):
    """Raised for any validation or build failure -- no file is modified once this is raised."""


def validate_version(version: str) -> None:
    if not _VERSION_RE.match(version):
        raise ReleaseUiError(
            f"'{version}' is not a valid Flutter version -- expected 'X.Y.Z' or "
            "'X.Y.Z+build', e.g. '1.1.0' or '1.1.0+2'"
        )


def _build_number(version: str) -> int:
    return int(version.partition("+")[2] or "0")


def resolve_version(requested: str | None, pubspec_path: Path = _PUBSPEC_PATH) -> str:
    """Resolve the pubspec version to apply.

    An omitted request keeps the current version; a request without `+B` keeps the current
    build number. A build number lower than the current one is refused: it is the Android
    versionCode, and an installed client never accepts an update whose versionCode went down.
    """
    current = read_version(pubspec_path)
    if requested is None:
        return current
    validate_version(requested)
    base, _separator, requested_build = requested.partition("+")
    resolved = f"{base}+{requested_build or _build_number(current) or 1}"
    if _build_number(resolved) < _build_number(current):
        raise ReleaseUiError(
            f"requested client version {requested} lowers the build number below the current "
            f"{current} -- the build number is the Android versionCode and never goes backwards"
        )
    return resolved


def check_tag(tag: str, pubspec_path: Path = _PUBSPEC_PATH) -> str:
    """Return pubspec.yaml's X.Y.Z when `tag` is exactly `vX.Y.Z` for it; refuse anything else."""
    base = read_version(pubspec_path).partition("+")[0]
    if tag != f"v{base}":
        raise ReleaseUiError(
            f"tag {tag!r} disagrees with pubspec.yaml's version {base} -- tag the commit v{base}, "
            "or bump pubspec.yaml first (scripts/release-ui.py --version X.Y.Z+B)"
        )
    return base


def require_release_credentials(platforms: list[str], environ: Mapping[str, str] | None = None) -> None:
    """Refuse a publishable build that lacks the OAuth client secret or the Android release key.

    The values arrive as environment variables scripts/release.sh reads from the owner's local
    secrets; this function only checks that they are present and never prints them.
    """
    env = os.environ if environ is None else environ
    missing = [GOOGLE_CLIENT_SECRET_VARIABLE] if not env.get(GOOGLE_CLIENT_SECRET_VARIABLE, "").strip() else []
    if "android" in platforms:
        missing += [name for name in ANDROID_SIGNING_VARIABLES if not env.get(name, "").strip()]
    if missing:
        raise ReleaseUiError(
            "refusing to build a publishable client: not set: " + ", ".join(missing)
            + " (see doc/client-release.md, 'Local secrets')"
        )
    if "android" in platforms and not Path(env["ARTALIZED_ANDROID_KEYSTORE_PATH"]).is_file():
        raise ReleaseUiError("ARTALIZED_ANDROID_KEYSTORE_PATH names no file")


def build_defines() -> list[str]:
    """The --dart-define arguments every release build receives.

    The client secret is not among them: secret_define_arguments() passes it in a file.
    """
    return [
        f"--dart-define=ARTALIZED_BUILD_COMMIT={resolve_build_commit()}",
        f"--dart-define=ARTALIZED_BUILD_VERSION={read_version()}",
    ]


def read_version(pubspec_path: Path = _PUBSPEC_PATH) -> str:
    content = pubspec_path.read_text(encoding="utf-8")
    match = _PUBSPEC_VERSION_LINE_RE.search(content)
    if match is None:
        raise ReleaseUiError(f"no 'version: ...' line found in {pubspec_path}")
    return match.group(1)


def write_version(version: str, pubspec_path: Path = _PUBSPEC_PATH) -> None:
    content = pubspec_path.read_text(encoding="utf-8")
    new_content, count = _PUBSPEC_VERSION_LINE_RE.subn(f"version: {version}", content, count=1)
    if count != 1:
        raise ReleaseUiError(f"no 'version: ...' line found in {pubspec_path}")
    pubspec_path.write_text(new_content, encoding="utf-8")


def bump_version(version: str, pubspec_path: Path = _PUBSPEC_PATH) -> None:
    """Validate, then rewrite pubspec.yaml's version line. A no-op if already current."""
    validate_version(version)
    current = read_version(pubspec_path)
    if current == version:
        print(f"pubspec.yaml is already at {version} -- nothing to do.")
        return
    write_version(version, pubspec_path)
    print(f"Bumped pubspec.yaml from {current} to {version}.")


def host_os() -> str:
    return platform.system()


def buildable_platforms(host: str | None = None) -> list[str]:
    """Every scaffolded platform this host's toolchain can build, in a stable order."""
    current_host = host if host is not None else host_os()
    return [name for name in _BUILD_TARGETS if current_host in _PLATFORM_HOSTS[name]]


def _resolve_platforms(requested: list[str] | None, host: str) -> list[str]:
    if requested is None:
        return buildable_platforms(host)
    unknown = sorted(set(requested) - set(_BUILD_TARGETS))
    if unknown:
        raise ReleaseUiError(f"unknown platform(s): {', '.join(unknown)} -- choose from {sorted(_BUILD_TARGETS)}")
    unbuildable = sorted(name for name in requested if host not in _PLATFORM_HOSTS[name])
    if unbuildable:
        raise ReleaseUiError(
            f"cannot build {', '.join(unbuildable)} on host OS {host!r} -- "
            f"this host can build: {', '.join(buildable_platforms(host)) or '(none)'}"
        )
    return list(requested)


def _package_name(step: BuildStep, version: str) -> str:
    return f"artalized_ui-{version}-{step.package_suffix}"


def _find_single_file(directory: Path, glob_pattern: str) -> Path:
    """Locate exactly one file below `directory` matching `glob_pattern`; error otherwise.

    Xcode's export step names the produced `.ipa` after the build scheme/export options
    rather than a fixed literal, so the exact filename inside `build/ios/ipa/` cannot be
    predicted ahead of time -- only that the directory holds exactly one.
    """
    matches = sorted(directory.glob(glob_pattern))
    if len(matches) != 1:
        raise ReleaseUiError(
            f"expected exactly one '{glob_pattern}' file in {directory}, found {len(matches)}: "
            f"{[str(match) for match in matches]}"
        )
    return matches[0]


def _require_launcher(bundle: Path) -> None:
    """Refuse a Linux bundle that could not install itself or go back to its previous version."""
    for relative_path in _LINUX_LAUNCHER_SCRIPTS:
        if not os.access(bundle / relative_path, os.X_OK):
            raise ReleaseUiError(f"the Linux bundle has no executable {relative_path} (linux/CMakeLists.txt installs it)")


def newer_linux_library_versions(bundle: Path) -> list[str]:
    """The system library versions the bundle's programs need and the oldest supported Linux lacks.

    An ELF file names each version it needs as a string, e.g. `GLIBC_2.34`.
    """
    found = set()
    for binary in [bundle / "artalized_ui", *sorted((bundle / "lib").glob("*.so"))]:
        if not binary.is_file():
            continue
        for library, number in _LIBRARY_VERSION_RE.findall(binary.read_bytes()):
            version = tuple(int(part) for part in number.split(b"."))
            if version > _NEWEST_LINUX_LIBRARY_VERSIONS[library.decode()]:
                found.add(f"{binary.name} needs {library.decode()}_{number.decode()}")
    return sorted(found)


def check_linux_library_versions(publishable: bool, bundle: Path = _UI_DIR / _LINUX_BUNDLE) -> None:
    """Refuse a publishable bundle that would not start on the oldest supported Linux; else warn."""
    too_new = newer_linux_library_versions(bundle)
    if not too_new:
        return
    message = (
        "the Linux package would not start on Ubuntu 22.04: " + ", ".join(too_new)
        + " -- build it with scripts/build-linux-package.sh"
    )
    if publishable:
        raise ReleaseUiError(message)
    print(f"WARNING: {message}", file=sys.stderr)


def _package_artifact(built_path: Path, dest_dir: Path, package_name: str) -> Path:
    """Archive (or copy, for a single file) the built artifact to dest_dir/package_name."""
    dest_path = dest_dir / package_name
    if built_path.is_file():
        shutil.copy2(built_path, dest_path)
        return dest_path
    if package_name.endswith(".ipa"):
        # `flutter build ipa` writes the .ipa file inside a build/ios/ipa/ directory
        # rather than at the directory path itself -- locate it before copying.
        shutil.copy2(_find_single_file(built_path, "*.ipa"), dest_path)
        return dest_path
    if package_name.endswith("linux-x64.tar.gz"):
        _require_launcher(built_path)
    if package_name.endswith(".tar.gz"):
        with tarfile.open(dest_path, "w:gz") as archive:
            archive.add(built_path, arcname=built_path.name)
        return dest_path
    if package_name.endswith(".zip"):
        base_name = str(dest_path).removesuffix(".zip")
        produced = shutil.make_archive(base_name, "zip", root_dir=built_path.parent, base_dir=built_path.name)
        return Path(produced)
    raise ReleaseUiError(f"don't know how to package {built_path} as {package_name}")


def read_google_client_secret() -> str:
    """The Google OAuth client secret from the environment, or an empty string when unset."""
    return os.environ.get(GOOGLE_CLIENT_SECRET_VARIABLE, "").strip()


@contextmanager
def secret_define_arguments() -> Iterator[list[str]]:
    """Yield the `flutter build` arguments that compile the Google client secret in.

    The secret travels in a dart-define JSON file in a private scratch directory (never under
    dist/, so no artifact can carry the file), removed when the build ends. Without the secret
    the build proceeds without the define and a warning names the variable: a client built that
    way reports a misconfigured Google sign-in, which --require-release-credentials
    refuses beforehand.
    """
    secret = read_google_client_secret()
    if not secret:
        print(
            f"WARNING: {GOOGLE_CLIENT_SECRET_VARIABLE} is not set -- the built client's Google sign-in "
            "will report a misconfigured build.",
            file=sys.stderr,
        )
        yield []
        return
    scratch_dir = Path(tempfile.mkdtemp(prefix="artalized-ui-define-"))
    try:
        define_file = scratch_dir / "dart-define.json"
        descriptor = os.open(define_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            json.dump({GOOGLE_CLIENT_SECRET_VARIABLE: secret}, handle)
        yield [f"--dart-define-from-file={define_file}"]
    finally:
        shutil.rmtree(scratch_dir, ignore_errors=True)


def _redact_secret(text: str) -> str:
    """Replace any occurrence of the Google client secret in `text` with a mask."""
    secret = read_google_client_secret()
    return text.replace(secret, "***") if secret else text


def _run_build_step(step: BuildStep, dist_dir: Path) -> Path:
    """Run one `flutter build` and package its output into dist_dir."""
    print(f"Building {step.package_suffix} (flutter build {step.flutter_target} --release)...")
    with secret_define_arguments() as secret_arguments:
        result = subprocess.run(
            ["flutter", "build", *step.flutter_target.split(), "--release", *build_defines(), *secret_arguments],
            cwd=str(_UI_DIR),
            capture_output=True,
            text=True,
            check=False,
        )
    if result.returncode != 0:
        raise ReleaseUiError(f"'flutter build {step.flutter_target}' failed:\n{_redact_secret(result.stderr)}")
    built_path = _UI_DIR / step.relative_output
    if not built_path.exists():
        raise ReleaseUiError(
            f"flutter build reported success but the expected output is missing: {built_path}"
        )
    dist_dir.mkdir(parents=True, exist_ok=True)
    packaged = _package_artifact(built_path, dist_dir, _package_name(step, read_version()))
    print(f"  packaged: {packaged}")
    return packaged


def build_platform(platform_name: str, dist_dir: Path) -> list[Path]:
    """Run every `flutter build` one platform needs and package each output into dist_dir."""
    return [_run_build_step(step, dist_dir) for step in _BUILD_TARGETS[platform_name]]


def build_all(platforms: list[str], dist_dir: Path) -> list[Path]:
    packaged = []
    for platform_name in platforms:
        packaged.extend(build_platform(platform_name, dist_dir))
    return packaged


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--version",
        default=None,
        help="Version to apply, e.g. 0.2.0 or 0.2.0+5 (default: keep pubspec.yaml's version)",
    )
    parser.add_argument("--check-tag", default=None, help="Refuse unless this tag is v<pubspec X.Y.Z>, then exit")
    parser.add_argument("--build", action="store_true", help="Build and package the buildable platforms")
    parser.add_argument(
        "--platforms",
        default=None,
        help=(
            "Comma-separated platforms to build (subset of "
            f"{sorted(_BUILD_TARGETS)}). Defaults to every platform this host's OS can build."
        ),
    )
    parser.add_argument(
        "--require-release-credentials",
        action="store_true",
        help="Refuse to build without GOOGLE_CLIENT_SECRET (and, for android, the release signing key)",
    )
    parser.add_argument(
        "--dist-dir",
        default=None,
        help="Output directory for --build (defaults to dist/<version>/)",
    )
    return parser.parse_args(argv)


def _run(args: argparse.Namespace) -> None:
    if args.check_tag is not None:
        print(f"Tag {args.check_tag} matches pubspec.yaml ({check_tag(args.check_tag)}).")
        return
    version = resolve_version(args.version)
    bump_version(version)
    if not args.build:
        return
    requested = args.platforms.split(",") if args.platforms else None
    platforms = _resolve_platforms(requested, host_os())
    if not platforms:
        raise ReleaseUiError(f"no platform in {sorted(_BUILD_TARGETS)} is buildable on host OS {host_os()!r}")
    if args.require_release_credentials:
        require_release_credentials(platforms)
    dist_dir = Path(args.dist_dir) if args.dist_dir else _REPO_ROOT / "dist" / version
    build_all(platforms, dist_dir)
    if "linux" in platforms:
        check_linux_library_versions(publishable=args.require_release_credentials)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])
    try:
        _run(args)
    except ReleaseUiError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
