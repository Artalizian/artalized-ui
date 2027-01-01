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
"""Tests for the check and release scripts.

`scripts/check.sh` runs the checks, locally and on GitHub, `scripts/install-hooks.sh` installs an opt-in
pre-push hook that runs it, and `scripts/release.sh vX.Y.Z` builds, signs, stages, uploads and
tags a release from the owner's machine.

Every test runs the real shell scripts inside a throwaway copy of the repository with stub
`flutter`, `dart`, `uv`, `ssh`, `rsync` and `curl` executables first on PATH, and a fake HOME
and secrets directory, so nothing is built, nothing leaves the machine and the owner's real
secrets are never read.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
TAG = "v0.1.0"
FAKE_CLIENT_SECRET = "GOCSPX-fake-test-value-0000"
FAKE_KEY_PASSWORD = "fake-store-password-0000"
# RFC 8032 section 7.1, TEST 2: a published key pair, so no real key is needed here.
FAKE_MANIFEST_KEY = "TM0Imyj/ltqdtsNG7BFOD1uKMZ81q6Yk2oz27U+4pvs="
FAKE_MANIFEST_PUBLIC_KEY = "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw="

# The release-copy layout: the real scripts and the files they read, nothing else.
_COPIED_FILES = (
    "pubspec.yaml",
    "platform-pin.json",
    "tools/platform_pin.py",
    "lib/src/config/public_api_version.dart",
)

_LOGGING_STUB = """#!/usr/bin/env bash
echo "{name} $*" >> "$CALL_LOG"
"""

# `flutter build <target>` leaves the output scripts/release-ui.py packages; `flutter test`
# and every other subcommand only log. STUB_FAIL names a command line prefix that exits 1.
_FLUTTER_STUB = """#!/usr/bin/env bash
echo "flutter $*" >> "$CALL_LOG"
if [ -n "${STUB_FAIL:-}" ] && [[ "flutter $*" == "$STUB_FAIL"* ]]; then exit 1; fi
if [ "$1" = "build" ]; then
    case "$2" in
        linux)
            scripts=build/linux/x64/release/bundle/share/artalized-ui
            mkdir -p "$scripts" && echo bin > build/linux/x64/release/bundle/artalized_ui
            install -m 755 /dev/null "$scripts/launcher.sh"
            install -m 755 /dev/null "$scripts/install-version.sh"
            ;;
        web) mkdir -p build/web && echo '<html></html>' > build/web/index.html ;;
        appbundle) mkdir -p build/app/outputs/bundle/release && echo aab > build/app/outputs/bundle/release/app-release.aab ;;
        apk) mkdir -p build/app/outputs/flutter-apk && echo apk > build/app/outputs/flutter-apk/app-release.apk ;;
    esac
fi
"""

# Runs the command that follows the image name on this machine, as the real tool does in a container.
_DOCKER_STUB = """#!/usr/bin/env bash
echo "docker $*" >> "$CALL_LOG"
if [ -n "${STUB_FAIL:-}" ] && [[ "docker $*" == "$STUB_FAIL"* ]]; then exit 1; fi
if [ "$1" = "run" ]; then
    while [ "$1" != "artalized-ui-linux-build" ]; do shift; done
    shift
    exec "$@"
fi
"""

_DART_STUB = """#!/usr/bin/env bash
echo "dart $*" >> "$CALL_LOG"
if [ -n "${STUB_FAIL:-}" ] && [[ "dart $*" == "$STUB_FAIL"* ]]; then exit 1; fi
"""

# The manifest the "published" latest.json returns: the one the release staged.
_CURL_STUB = """#!/usr/bin/env bash
echo "curl $*" >> "$CALL_LOG"
for argument in "$@"; do
    if [[ "$argument" == *latest.json ]] && [[ " $* " != *" -I "* ]] && [[ " $* " != *" -fsSI "* ]]; then
        cat "$STUB_MANIFEST"
    fi
    if [[ "$argument" == *latest.json.sig ]]; then cat "$STUB_SIGNATURE"; fi
done
"""


def _write_executable(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def _git(repo: Path, *arguments: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", *arguments],
        cwd=repo,
        capture_output=True,
        text=True,
        check=True,
    )


class Sandbox:
    """A copy of the repository's release surface plus stubs, a fake HOME and fake secrets."""

    def __init__(self, root: Path) -> None:
        self.repo = root / "repo"
        self.home = root / "home"
        self.bin = root / "bin"
        self.secrets = self.home / ".artalized-secrets"
        self.call_log = root / "calls.log"
        self.call_log.write_text("", encoding="utf-8")
        self._copy_repository()
        self._write_stubs()
        self._write_fake_secrets()
        _git(self.repo, "init", "-q", "-b", "main")
        _git(self.repo, "add", "-A")
        _git(self.repo, "commit", "-q", "-m", "chore: sandbox")

    def _copy_repository(self) -> None:
        shutil.copytree(REPO_ROOT / "scripts", self.repo / "scripts", ignore=shutil.ignore_patterns("__pycache__"))
        for relative in _COPIED_FILES:
            target = self.repo / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO_ROOT / relative, target)
        (self.repo / "lib/src/config/release_manifest_public_key.dart").write_text(
            f"const String releaseManifestPublicKey =\n    '{FAKE_MANIFEST_PUBLIC_KEY}';\n", encoding="utf-8"
        )
        (self.repo / ".gitignore").write_text("/dist/\n/build/\n/.temp/\n", encoding="utf-8")
        # check.sh and the Linux smoke test are exercised by their own tests; here they only log.
        _write_executable(self.repo / "scripts" / "check.sh", _LOGGING_STUB.format(name="check.sh"))
        _write_executable(
            self.repo / "scripts" / "verify-ui-release-linux.py",
            "#!/usr/bin/env python3\nimport os, sys\n"
            "open(os.environ['CALL_LOG'], 'a').write('verify-ui-release-linux ' + ' '.join(sys.argv[1:]) + '\\n')\n",
        )

    def _write_stubs(self) -> None:
        _write_executable(self.bin / "flutter", _FLUTTER_STUB)
        _write_executable(self.bin / "dart", _DART_STUB)
        _write_executable(self.bin / "docker", _DOCKER_STUB)
        _write_executable(self.bin / "curl", _CURL_STUB)
        for name in ("ssh", "rsync", "uv"):
            _write_executable(self.bin / name, _LOGGING_STUB.format(name=name))

    def _write_fake_secrets(self) -> None:
        self.secrets.mkdir(parents=True)
        keystore = self.secrets / "fake-release.p12"
        keystore.write_text("not a real keystore", encoding="utf-8")
        (self.secrets / "android-release.env").write_text(
            f"export ARTALIZED_ANDROID_KEYSTORE_PATH={keystore}\n"
            f"export ARTALIZED_ANDROID_KEYSTORE_PASSWORD={FAKE_KEY_PASSWORD}\n"
            "export ARTALIZED_ANDROID_KEY_ALIAS=fake-alias\n"
            f"export ARTALIZED_ANDROID_KEY_PASSWORD={FAKE_KEY_PASSWORD}\n",
            encoding="utf-8",
        )
        self.manifest_key = self.secrets / "artalized-publisher.key"
        self.manifest_key.write_text(FAKE_MANIFEST_KEY, encoding="utf-8")
        client_env = self.home / ".artalized" / "dev.env.json"
        client_env.parent.mkdir(parents=True)
        client_env.write_text(json.dumps({"GOOGLE_CLIENT_SECRET": FAKE_CLIENT_SECRET}), encoding="utf-8")

    def environment(self, **overrides: str) -> dict[str, str]:
        environment = {
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "HOME": str(self.home),
            "CALL_LOG": str(self.call_log),
            "STUB_MANIFEST": str(self.stage / "latest.json"),
            "STUB_SIGNATURE": str(self.stage / "latest.json.sig"),
            "LANG": "C.UTF-8",
            "ARTALIZED_DEPLOY_HOST": "ssh.example.test",
            "ARTALIZED_DEPLOY_USER": "deploy",
            "ARTALIZED_DEPLOY_ROOT": "/srv/downloads/client",
            # The fake HOME has no git identity; the release's annotated tag needs one.
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }
        environment.update(overrides)
        return environment

    @property
    def stage(self) -> Path:
        return self.repo / "dist" / "release" / TAG / "stage"

    def run(self, script: str, *arguments: str, **overrides: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", str(self.repo / "scripts" / script), *arguments],
            cwd=self.repo,
            env=self.environment(**overrides),
            capture_output=True,
            text=True,
            check=False,
            timeout=120,
        )

    def calls(self) -> list[str]:
        return self.call_log.read_text(encoding="utf-8").splitlines()

    def tags(self) -> list[str]:
        return _git(self.repo, "tag", "--list").stdout.split()


@pytest.fixture
def sandbox(tmp_path: Path) -> Sandbox:
    return Sandbox(tmp_path)


def _config_without_upload_target(sandbox: Sandbox) -> str:
    """The release configuration of someone who has set no upload host, user or folder."""
    config = sandbox.home / "release.conf"
    config.write_text(
        (sandbox.repo / "scripts" / "release.conf").read_text(encoding="utf-8")
        + "\nARTALIZED_DEPLOY_HOST=\nARTALIZED_DEPLOY_USER=\nARTALIZED_DEPLOY_ROOT=\n",
        encoding="utf-8",
    )
    return str(config)


def _network_calls(calls: list[str]) -> list[str]:
    return [line for line in calls if line.split(" ", 1)[0] in {"ssh", "rsync", "curl"}]


class TestGitHubActions:
    def test_the_only_workflow_runs_the_local_check_and_releases_nothing(self):
        workflows = sorted((REPO_ROOT / ".github" / "workflows").iterdir())
        assert [workflow.name for workflow in workflows] == ["ci.yml"]
        text = workflows[0].read_text(encoding="utf-8")
        assert "scripts/check.sh" in text
        assert "release.sh" not in text
        assert "secrets." not in text


class TestContributionTerms:
    def test_the_client_is_apache_licensed_and_asks_for_no_cla(self):
        licence = (REPO_ROOT / "LICENSE").read_text(encoding="utf-8")
        assert "Apache License" in licence and "Version 2.0, January 2004" in licence
        assert not (REPO_ROOT / "CLA.md").exists()
        assert "Signed-off-by" in (REPO_ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")


class TestReleaseRefusals:
    def test_a_tag_that_disagrees_with_pubspec_is_refused_before_anything_runs(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", "v9.9.9")
        assert result.returncode != 0
        assert "disagrees with pubspec.yaml" in result.stderr
        assert sandbox.calls() == []

    def test_a_malformed_tag_is_refused(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", "0.1.0")
        assert result.returncode != 0
        assert "vX.Y.Z" in result.stderr

    def test_skip_check_is_refused_outside_a_dry_run(self, sandbox):
        result = sandbox.run("release.sh", "--skip-check", TAG)
        assert result.returncode != 0
        assert "--skip-check" in result.stderr
        assert sandbox.calls() == []

    def test_a_named_deploy_key_that_does_not_exist_is_refused_before_building(self, sandbox):
        missing_key = sandbox.secrets / "no-such-key"
        result = sandbox.run("release.sh", TAG, ARTALIZED_DEPLOY_SSH_KEY=str(missing_key))
        assert result.returncode != 0
        assert "ARTALIZED_DEPLOY_SSH_KEY" in result.stderr
        assert sandbox.calls() == []

    def test_a_real_release_without_the_signing_key_is_refused_before_building(self, sandbox):
        (sandbox.secrets / "android-release.env").unlink()
        result = sandbox.run("release.sh", "--platforms", "linux,web,android", TAG)
        assert result.returncode != 0
        assert "ARTALIZED_ANDROID_KEYSTORE_PATH" in result.stderr
        assert sandbox.calls() == []

    def test_a_real_release_without_the_client_secret_is_refused_before_building(self, sandbox):
        (sandbox.home / ".artalized" / "dev.env.json").unlink()
        result = sandbox.run("release.sh", TAG)
        assert result.returncode != 0
        assert "GOOGLE_CLIENT_SECRET" in result.stderr
        assert sandbox.calls() == []

    @pytest.mark.parametrize(
        ("key", "reason"),
        [(None, "no signing key"), (FAKE_MANIFEST_PUBLIC_KEY, "does not match the public key built into the client")],
    )
    def test_a_real_release_without_the_matching_manifest_key_is_refused_before_building(self, sandbox, key, reason):
        sandbox.manifest_key.unlink()
        if key is not None:
            sandbox.manifest_key.write_text(key, encoding="utf-8")
        result = sandbox.run("release.sh", TAG)
        assert result.returncode != 0
        assert reason in result.stderr
        assert sandbox.calls() == []

    def test_a_real_release_from_a_dirty_tree_is_refused(self, sandbox):
        (sandbox.repo / "pubspec.yaml").write_text(
            (sandbox.repo / "pubspec.yaml").read_text(encoding="utf-8") + "\n", encoding="utf-8"
        )
        result = sandbox.run("release.sh", TAG)
        assert result.returncode != 0
        assert "uncommitted" in result.stderr
        assert sandbox.calls() == []

    def test_a_real_release_without_a_place_to_upload_to_is_refused_before_building(self, sandbox):
        result = sandbox.run("release.sh", TAG, ARTALIZED_RELEASE_CONFIG=_config_without_upload_target(sandbox))
        assert result.returncode != 0
        assert "ARTALIZED_DEPLOY_HOST" in result.stderr
        assert sandbox.calls() == []

    def test_an_existing_tag_is_refused(self, sandbox):
        _git(sandbox.repo, "tag", TAG)
        result = sandbox.run("release.sh", TAG)
        assert result.returncode != 0
        assert "already exists" in result.stderr
        assert sandbox.calls() == []


class TestDryRun:
    def test_offers_linux_only_unless_other_platforms_are_named(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", TAG)
        assert result.returncode == 0, result.stderr
        manifest = json.loads((sandbox.stage / "latest.json").read_text(encoding="utf-8"))
        assert [asset["platform"] for asset in manifest["assets"]] == ["linux"]

    def test_builds_the_linux_package_in_the_container_and_names_no_secret_there(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", TAG)
        assert result.returncode == 0, result.stderr
        runs = [line for line in sandbox.calls() if line.startswith("docker run")]
        assert len(runs) == 1
        assert "--env GOOGLE_CLIENT_SECRET " in runs[0]
        assert runs[0].endswith(
            "--build --platforms linux --require-release-credentials"
            f" --dist-dir {sandbox.repo}/dist/release/{TAG}/packages"
        )
        assert FAKE_CLIENT_SECRET not in runs[0]

    def test_stops_before_the_checks_when_the_container_tool_does_not_answer(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", TAG, STUB_FAIL="docker info")
        assert result.returncode != 0
        assert "does not answer" in result.stderr
        assert "check.sh " not in sandbox.calls()

    def test_builds_signs_and_stages_the_upload_with_no_network_call_and_no_tag(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", "--platforms", "linux,web,android", TAG)
        assert result.returncode == 0, result.stderr
        calls = sandbox.calls()
        assert calls[:2] == ["docker info", "check.sh "]
        builds = [line for line in calls if line.startswith("flutter build")]
        assert [line.split()[2] for line in builds] == ["web", "appbundle", "apk", "linux"]
        assert any(line.startswith("verify-ui-release-linux --tarball") for line in calls)
        assert _network_calls(calls) == []
        assert sandbox.tags() == []

        staged = sorted(path.name for path in (sandbox.stage / TAG).iterdir())
        assert staged == [
            "SHA256SUMS",
            "artalized_ui-0.1.0+1-android.aab",
            "artalized_ui-0.1.0+1-android.apk",
            "artalized_ui-0.1.0+1-linux-x64.tar.gz",
            "artalized_ui-0.1.0+1-web.tar.gz",
        ]
        manifest = json.loads((sandbox.stage / "latest.json").read_text(encoding="utf-8"))
        assert manifest["tag"] == TAG
        assert all(
            asset["url"].startswith(f"https://artalized.com/downloads/client/{TAG}/") for asset in manifest["assets"]
        )
        assert f"/srv/downloads/client/{TAG}/" in result.stdout

    def test_stages_an_htaccess_that_lets_other_origins_read_only_the_manifest(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", TAG)
        assert result.returncode == 0, result.stderr
        htaccess = (sandbox.stage / ".htaccess").read_text(encoding="utf-8")
        assert "<IfModule mod_headers.c>" in htaccess
        assert 'Header set Access-Control-Allow-Origin "*"' in htaccess
        pattern = re.search(r'<FilesMatch "(.+)">', htaccess).group(1)
        assert all(re.search(pattern, name) for name in ("latest.json", "latest.json.sig"))
        assert not re.search(pattern, "artalized_ui-0.1.0+1-web.tar.gz")

    def test_reads_the_release_credentials_from_the_local_secrets_and_never_prints_them(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", TAG)
        assert result.returncode == 0, result.stderr
        assert "release credentials: present" in result.stdout
        for secret in (FAKE_CLIENT_SECRET, FAKE_KEY_PASSWORD, FAKE_MANIFEST_KEY):
            assert secret not in result.stdout
            assert secret not in result.stderr

    def test_the_checks_run_without_the_release_credentials(self, sandbox):
        _write_executable(
            sandbox.repo / "scripts" / "check.sh",
            "#!/usr/bin/env bash\nenv >\"${HOME}/check-environment\"\n",
        )
        result = sandbox.run("release.sh", "--dry-run", TAG)
        assert result.returncode == 0, result.stderr
        environment = (sandbox.home / "check-environment").read_text(encoding="utf-8")
        assert "CALL_LOG=" in environment
        assert FAKE_CLIENT_SECRET not in environment
        assert FAKE_KEY_PASSWORD not in environment

    def test_a_dry_run_needs_no_place_to_upload_to(self, sandbox):
        config = _config_without_upload_target(sandbox)
        result = sandbox.run("release.sh", "--dry-run", TAG, ARTALIZED_RELEASE_CONFIG=config)
        assert result.returncode == 0, result.stderr

    def test_a_dry_run_without_local_secrets_still_stages_but_says_the_apk_is_not_publishable(self, sandbox):
        shutil.rmtree(sandbox.secrets)
        result = sandbox.run("release.sh", "--dry-run", TAG)
        assert result.returncode == 0, result.stderr
        assert "not publishable" in result.stdout
        assert (sandbox.stage / "latest.json").is_file()
        assert not (sandbox.stage / "latest.json.sig").exists()

    def test_host_paths_and_base_url_come_from_the_environment(self, sandbox):
        result = sandbox.run(
            "release.sh",
            "--dry-run",
            TAG,
            ARTALIZED_DOWNLOADS_BASE_URL="https://downloads.example.test/client",
            ARTALIZED_DEPLOY_ROOT="/srv/client",
        )
        assert result.returncode == 0, result.stderr
        manifest = json.loads((sandbox.stage / "latest.json").read_text(encoding="utf-8"))
        assert manifest["assets"][0]["url"].startswith(f"https://downloads.example.test/client/{TAG}/")
        assert f"/srv/client/{TAG}/" in result.stdout

    def test_skip_check_and_platforms_narrow_a_dry_run(self, sandbox):
        result = sandbox.run("release.sh", "--dry-run", "--skip-check", "--platforms", "web", TAG)
        assert result.returncode == 0, result.stderr
        calls = sandbox.calls()
        assert "check.sh " not in calls
        assert [line.split()[2] for line in calls if line.startswith("flutter build")] == ["web"]


class TestRealRelease:
    def test_uploads_the_versioned_directory_then_moves_latest_json_then_tags(self, sandbox):
        result = sandbox.run("release.sh", TAG)
        assert result.returncode == 0, result.stderr
        network = _network_calls(sandbox.calls())
        remote = "deploy@ssh.example.test"
        release_dir = f"/srv/downloads/client/{TAG}"
        assert network[0].startswith("ssh ") and f"mkdir -p '{release_dir}'" in network[0]
        assert network[1].startswith("rsync ") and network[1].endswith(f"{remote}:{release_dir}/")
        for call, name in zip(network[2:5], (".htaccess", "latest.json.new", "latest.json.sig.new"), strict=True):
            assert call.startswith("rsync ") and call.endswith(f"{remote}:/srv/downloads/client/{name}")
        assert network[5].startswith("ssh ")
        for name in ("latest.json", "latest.json.sig"):
            target = f"/srv/downloads/client/{name}"
            assert f"mv '{target}.new' '{target}'" in network[5]
        assert all(line.startswith("curl ") for line in network[6:]) and len(network) > 6
        assert " -i " not in network[0] and "IdentitiesOnly" not in network[0]
        assert sandbox.tags() == [TAG]

    def test_a_published_manifest_that_does_not_match_its_signature_fails_without_a_tag(self, sandbox, tmp_path):
        tampered = tmp_path / "tampered.json"
        tampered.write_text(json.dumps({"tag": TAG, "assets": []}), encoding="utf-8")
        result = sandbox.run("release.sh", TAG, STUB_MANIFEST=str(tampered))
        assert result.returncode != 0
        assert "is not a valid signature" in result.stderr
        assert sandbox.tags() == []

    def test_a_named_deploy_key_is_passed_to_every_ssh_call(self, sandbox):
        deploy_key = sandbox.secrets / "artalized-com-deploy"
        deploy_key.write_text("fake deploy key", encoding="utf-8")
        result = sandbox.run("release.sh", TAG, ARTALIZED_DEPLOY_SSH_KEY=str(deploy_key))
        assert result.returncode == 0, result.stderr
        upload_calls = [line for line in _network_calls(sandbox.calls()) if not line.startswith("curl ")]
        assert upload_calls and all(str(deploy_key) in line for line in upload_calls)

    def test_a_failed_build_uploads_nothing_and_creates_no_tag(self, sandbox):
        result = sandbox.run("release.sh", TAG, STUB_FAIL="flutter build linux")
        assert result.returncode != 0
        assert _network_calls(sandbox.calls()) == []
        assert sandbox.tags() == []


class TestInstallHooks:
    def test_installs_a_pre_push_hook_that_runs_check_sh(self, sandbox):
        result = sandbox.run("install-hooks.sh")
        assert result.returncode == 0, result.stderr
        hook = sandbox.repo / ".git" / "hooks" / "pre-push"
        assert os.access(hook, os.X_OK)
        run = subprocess.run([str(hook)], cwd=sandbox.repo, env=sandbox.environment(), check=False)
        assert run.returncode == 0
        assert sandbox.calls() == ["check.sh "]

    def test_installing_twice_is_idempotent_and_uninstall_removes_the_hook(self, sandbox):
        assert sandbox.run("install-hooks.sh").returncode == 0
        assert sandbox.run("install-hooks.sh").returncode == 0
        assert sandbox.run("install-hooks.sh", "--uninstall").returncode == 0
        assert not (sandbox.repo / ".git" / "hooks" / "pre-push").exists()

    def test_a_foreign_pre_push_hook_is_left_alone(self, sandbox):
        hook = sandbox.repo / ".git" / "hooks" / "pre-push"
        _write_executable(hook, "#!/bin/sh\necho mine\n")
        result = sandbox.run("install-hooks.sh")
        assert result.returncode != 0
        assert hook.read_text(encoding="utf-8") == "#!/bin/sh\necho mine\n"


class TestCheck:
    @pytest.fixture
    def check_sandbox(self, sandbox):
        shutil.copy2(REPO_ROOT / "scripts" / "check.sh", sandbox.repo / "scripts" / "check.sh")
        return sandbox

    def test_runs_analyze_flutter_test_and_the_tool_tests_without_integration(self, check_sandbox):
        result = check_sandbox.run("check.sh", "--no-integration")
        assert result.returncode == 0, result.stderr
        calls = check_sandbox.calls()
        assert calls[0] == "flutter pub get --enforce-lockfile"
        assert calls[1] == "dart analyze"
        assert calls[2].startswith("flutter test")
        assert any(line.startswith("uv run") and "tools/tests" in line for line in calls)

    def test_stops_at_the_first_failing_check(self, check_sandbox):
        result = check_sandbox.run("check.sh", "--no-integration", STUB_FAIL="dart analyze")
        assert result.returncode != 0
        assert check_sandbox.calls() == ["flutter pub get --enforce-lockfile", "dart analyze"]

    def test_a_run_without_any_checks_is_refused(self, check_sandbox):
        result = check_sandbox.run("check.sh", "--no-integration", "--integration-only")
        assert result.returncode != 0
        assert check_sandbox.calls() == []

    def test_a_platform_distribution_override_that_names_no_file_is_refused(self, check_sandbox):
        result = check_sandbox.run("check.sh", ARTALIZED_PLATFORM_DIST="/nonexistent/artalized.whl")
        assert result.returncode != 0
        assert "ARTALIZED_PLATFORM_DIST" in result.stderr


class TestIntegrationRunner:
    @pytest.fixture
    def runner(self, tmp_path):
        """Runs run_integration_tests.sh over five files with a stand-in for xvfb-run."""
        repo = tmp_path / "repo"
        (repo / "integration_test").mkdir(parents=True)
        for name in ("a", "b", "c", "d", "e", "all"):
            (repo / "integration_test" / f"{name}_test.dart").write_text("", encoding="utf-8")
        shutil.copy2(REPO_ROOT / "run_integration_tests.sh", repo)
        log = tmp_path / "calls"
        _write_executable(
            tmp_path / "bin" / "xvfb-run",
            '#!/usr/bin/env bash\necho "$XDG_DATA_HOME $(ls -A "$XDG_DATA_HOME") $DBUS_SESSION_BUS_ADDRESS backend=$GDK_BACKEND wayland=$WAYLAND_DISPLAY. $*"'
            f' >> "{log}"\ntouch "$XDG_DATA_HOME/left-behind"\n',
        )

        def run(*arguments):
            log.write_text("", encoding="utf-8")
            result = subprocess.run(
                [str(repo / "run_integration_tests.sh"), *arguments],
                env={
                    "PATH": f"{tmp_path / 'bin'}:{os.environ['PATH']}",
                    "HOME": str(tmp_path),
                    "WAYLAND_DISPLAY": "wayland-0",
                },
                capture_output=True,
                text=True,
                check=False,
            )
            return result, log.read_text(encoding="utf-8").splitlines()

        run.repo = repo
        return run

    def test_the_parts_together_run_every_file_once(self, runner):
        ran = []
        for part in ("1/2", "2/2"):
            result, calls = runner("--shard", part)
            assert result.returncode == 0, result.stderr
            ran += [re.search(r"integration_test/(\w+)_test", call).group(1) for call in calls]
        assert sorted(ran) == ["a", "b", "c", "d", "e"]

    @pytest.mark.parametrize("part", ["0/2", "3/2", "2", ""])
    def test_an_impossible_part_is_refused(self, runner, part):
        result, calls = runner("--shard", part)
        assert result.returncode != 0
        assert calls == []

    def test_every_file_starts_without_saved_settings_or_session_bus(self, runner):
        _, calls = runner()
        assert len(calls) == 5
        assert not any("left-behind" in call for call in calls)
        assert all("/no-session-bus" in call for call in calls)

    def test_no_window_opens_on_a_wayland_desktop(self, runner):
        _, calls = runner()
        assert all("backend=x11 wayland=. " in call for call in calls)

    def test_only_a_server_that_dev_json_names_is_used_on_the_default_port(self, runner):
        block = "ARTALIZED_TEST_BLOCK_DEFAULT_SERVER=true"
        assert all(block in call for call in runner()[1])
        (runner.repo / ".artalized").mkdir()
        (runner.repo / ".artalized" / "dev.json").write_text('{"port": 8765}', encoding="utf-8")
        assert not any(block in call for call in runner()[1])
