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
# Smoke-tests the packaged Linux release artifact from scripts/release-ui.py: extracts the
# tarball to a scratch directory outside the checkout and runs the binary standalone, headless,
# with no Artalized server reachable -- exactly the end-user scenario described in
# requirements/ui/REQ-UI-073.md and demonstrated by demo.md. `flutter test integration_test/`
# (run via `flutter run`/`flutter test -d linux`) does not cover this: it neither runs the
# AOT-compiled release binary nor exercises the real WebSocketAnonymousSessionClient (the
# integration test stubs auth out entirely). REQ-UI-073 review finding bug-002 found the
# packaged release binary can fail to reach the login screen (crash or hang) in exactly this
# scenario while `flutter run --debug` did not reproduce it -- this script is the regression
# guard for that class of native-only startup failure. See arch-001 for the companion
# `runZonedGuarded` startup safety net in lib/main.dart.
#
# The bundle is installed below the scratch directory with its own install-version.sh and started
# through its launcher, as an installed client is. The run fails when the client does not report its
# start to the launcher: such a release would be rolled back on every machine that updates to it.
#
# The bundle must also carry the Google OAuth client secret it was built with (REQ-CI-010): the
# value is read from GOOGLE_CLIENT_SECRET in this script's environment and searched for in the
# AOT snapshot (lib/libapp.so), where `String.fromEnvironment` compiles it. A bundle built without
# the secret, or a run with the variable unset, fails. The value is never printed.
#
# Usage:
#   GOOGLE_CLIENT_SECRET=... scripts/verify-ui-release-linux.py --tarball dist/0.1.0+1/artalized_ui-0.1.0+1-linux-x64.tar.gz

from __future__ import annotations

import argparse
import os
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

# Set in linux/CMakeLists.txt; stable across builds -- used to find the app's window
# in the X window tree without depending on window title text (which the app may localize
# or otherwise change independently of this script).
_APPLICATION_ID = "com.artalized.artalized_ui"

# How long the app is given to create its window with no server reachable, and how long it
# must then stay alive afterward to rule out a crash immediately following window creation.
_WINDOW_TIMEOUT_SECONDS = 45
_POST_WINDOW_GRACE_SECONDS = 3
_START_REPORT_TIMEOUT_SECONDS = 15
_POLL_INTERVAL_SECONDS = 0.5

GOOGLE_CLIENT_SECRET_VARIABLE = "GOOGLE_CLIENT_SECRET"
_COMPILED_SNAPSHOT_RELATIVE_PATH = Path("lib") / "libapp.so"


class VerificationError(Exception):
    pass


def _extract_bundle(tarball: Path, scratch_dir: Path) -> Path:
    with tarfile.open(tarball, "r:gz") as archive:
        archive.extractall(scratch_dir)  # noqa: S202 -- own build output, not third-party input
    bundle_dir = scratch_dir / "bundle"
    executable = bundle_dir / "artalized_ui"
    if not executable.exists():
        raise VerificationError(f"extracted archive has no {executable} -- unexpected package layout")
    return executable


def _install_bundle(executable: Path, root: Path, environment: dict[str, str]) -> Path:
    """Install the bundle below `root` and return its launcher."""
    script = executable.parent / "share" / "artalized-ui" / "install-version.sh"
    result = subprocess.run(
        [str(script), str(root), str(executable.parent)], env=environment, capture_output=True, text=True, check=False
    )
    if result.returncode != 0:
        raise VerificationError(f"the bundle's install-version.sh failed: {result.stderr.strip()}")
    return root / "artalized_ui"


def _wait_for_start_report(root: Path) -> None:
    """The launcher removes `unproven` when the client reports its start."""
    deadline = time.monotonic() + _START_REPORT_TIMEOUT_SECONDS
    while (root / "unproven").exists():
        if time.monotonic() > deadline:
            raise VerificationError(
                f"the client did not report its start to the launcher within {_START_REPORT_TIMEOUT_SECONDS}s"
            )
        time.sleep(_POLL_INTERVAL_SECONDS)


def verify_bundle_carries_secret(executable: Path, secret: str) -> None:
    """Fail unless the bundle's compiled snapshot contains `secret`; never reveals the value."""
    if not secret:
        raise VerificationError(
            f"{GOOGLE_CLIENT_SECRET_VARIABLE} is not set in the environment, so the bundle cannot be "
            "checked for the Google client secret -- a release must be built and verified with it"
        )
    snapshot = executable.parent / _COMPILED_SNAPSHOT_RELATIVE_PATH
    if not snapshot.is_file():
        raise VerificationError(f"bundle has no {_COMPILED_SNAPSHOT_RELATIVE_PATH} -- unexpected package layout")
    if secret.encode("utf-8") not in snapshot.read_bytes():
        raise VerificationError(
            f"the bundle was built without the Google client secret: {GOOGLE_CLIENT_SECRET_VARIABLE} "
            f"is not compiled into {_COMPILED_SNAPSHOT_RELATIVE_PATH} (misconfigured build -- sign-in "
            "would fail)"
        )


def _free_display_number(start: int = 90) -> int:
    x11_socket_dir = Path("/tmp/.X11-unix")
    for candidate in range(start, start + 200):
        if not (x11_socket_dir / f"X{candidate}").exists():
            return candidate
    raise VerificationError("no free X display number found in range")


def _start_xvfb(display_number: int) -> subprocess.Popen:
    process = subprocess.Popen(
        ["Xvfb", f":{display_number}", "-screen", "0", "1280x1024x24"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    socket_path = Path(f"/tmp/.X11-unix/X{display_number}")
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if socket_path.exists():
            return process
        if process.poll() is not None:
            raise VerificationError(f"Xvfb exited immediately (rc={process.returncode})")
        time.sleep(0.1)
    process.terminate()
    raise VerificationError(f"Xvfb did not open its socket at {socket_path} in time")


def _application_window_exists(display: str) -> bool:
    result = subprocess.run(
        ["xwininfo", "-root", "-tree", "-display", display],
        capture_output=True,
        text=True,
        check=False,
    )
    return result.returncode == 0 and _APPLICATION_ID in result.stdout


def _run_app_and_wait_for_window(executable: Path, xdg_runtime_dir: Path, display: str, log_path: Path) -> None:
    xdg_runtime_dir.mkdir(parents=True, exist_ok=True)
    xdg_runtime_dir.chmod(0o700)
    environment = {
        "PATH": os.environ.get("PATH", os.defpath),
        "DISPLAY": display,
        "GDK_BACKEND": "x11",  # never a window on a Wayland desktop
        "HOME": str(xdg_runtime_dir.parent),
        "XDG_RUNTIME_DIR": str(xdg_runtime_dir),
    }
    root = xdg_runtime_dir.parent / "installed"
    launcher = _install_bundle(executable, root, environment)
    with log_path.open("wb") as log_file:
        app_process = subprocess.Popen(
            [str(launcher)],
            cwd=str(root),
            env=environment,
            stdout=log_file,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            _wait_for_window_or_fail(app_process, display, log_path)
            _wait_for_start_report(root)
        finally:
            _stop_process_group(app_process)


def _stop_process_group(launcher_process: subprocess.Popen) -> None:
    """Stop the launcher and the client it started, which share a process group."""
    if launcher_process.poll() is None:
        os.killpg(launcher_process.pid, signal.SIGTERM)
        try:
            launcher_process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(launcher_process.pid, signal.SIGKILL)


def _wait_for_window_or_fail(app_process: subprocess.Popen, display: str, log_path: Path) -> None:
    deadline = time.monotonic() + _WINDOW_TIMEOUT_SECONDS
    while time.monotonic() < deadline:
        exit_code = app_process.poll()
        if exit_code is not None:
            raise VerificationError(
                f"binary exited (rc={exit_code}) before creating its window -- log:\n{log_path.read_text(errors='replace')}"
            )
        if _application_window_exists(display):
            break
        time.sleep(_POLL_INTERVAL_SECONDS)
    else:
        raise VerificationError(
            f"no window with application id '{_APPLICATION_ID}' appeared within "
            f"{_WINDOW_TIMEOUT_SECONDS}s -- log:\n{log_path.read_text(errors='replace')}"
        )
    # A window existing does not rule out an immediate follow-up crash (e.g. a race between
    # window creation and an async startup error) -- confirm the process survives past it.
    time.sleep(_POST_WINDOW_GRACE_SECONDS)
    exit_code = app_process.poll()
    if exit_code is not None:
        raise VerificationError(
            f"binary created its window but then exited (rc={exit_code}) within "
            f"{_POST_WINDOW_GRACE_SECONDS}s -- log:\n{log_path.read_text(errors='replace')}"
        )


def verify(tarball: Path, keep: bool, expect_secret: bool = True) -> None:
    if not tarball.exists():
        raise VerificationError(f"tarball not found: {tarball}")
    scratch_dir = Path(tempfile.mkdtemp(prefix="artalized-ui-release-verify-"))
    xvfb_process: subprocess.Popen | None = None
    try:
        print(f"Extracting {tarball} to {scratch_dir} (outside the checkout, matching the end-user scenario)")
        executable = _extract_bundle(tarball, scratch_dir)
        if expect_secret:
            verify_bundle_carries_secret(executable, os.environ.get(GOOGLE_CLIENT_SECRET_VARIABLE, "").strip())
            print(f"Bundle carries the Google client secret ({GOOGLE_CLIENT_SECRET_VARIABLE} is compiled in)")

        display_number = _free_display_number()
        display = f":{display_number}"
        print(f"Starting Xvfb on {display}")
        xvfb_process = _start_xvfb(display_number)

        log_path = scratch_dir / "artalized_ui.log"
        print(f"Installing and running {executable} standalone with no Artalized server reachable")
        _run_app_and_wait_for_window(executable, scratch_dir / "xdg-runtime", display, log_path)

        print(
            f"PASS: packaged Linux release binary created its window (application id "
            f"'{_APPLICATION_ID}') and stayed running with no server reachable, and reported its start"
        )
    finally:
        if xvfb_process is not None and xvfb_process.poll() is None:
            xvfb_process.terminate()
            xvfb_process.wait(timeout=5)
        if keep:
            print(f"(kept scratch directory for inspection: {scratch_dir})")
        else:
            shutil.rmtree(scratch_dir, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tarball", required=True, type=Path, help="Path to artalized_ui-<version>-linux-x64.tar.gz")
    parser.add_argument("--keep", action="store_true", help="Keep the scratch directory for inspection")
    parser.add_argument(
        "--without-client-secret",
        action="store_true",
        help="Skip the client-secret check: a rehearsal build made without the local secrets",
    )
    args = parser.parse_args()

    exit_code = 0
    try:
        verify(args.tarball, args.keep, expect_secret=not args.without_client_secret)
    except (VerificationError, OSError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        exit_code = 1
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
