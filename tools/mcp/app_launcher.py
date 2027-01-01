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

"""Headless launcher for the driver-enabled Flutter app used by MCP verification.

Starts `test_driver/mcp_app.dart` on the Linux desktop under a headless Xvfb
display and leaves it running, so an MCP client can attach to it and drive it.

The Xvfb recipe is deliberately the same one `run_integration_tests.sh` uses
(`xvfb-run -a -s "-screen 0 1280x1024x24"` plus `LIBGL_ALWAYS_SOFTWARE=1`): a
headless display isolates the window from stray host key events, and software
GL keeps the run reproducible on machines without a usable GPU. Introducing a
second headless-display convention would only create drift.

Usage:
    python3 tools/mcp/app_launcher.py launch [--target demo|server]
    python3 tools/mcp/app_launcher.py status
    python3 tools/mcp/app_launcher.py stop
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
UI_DIR = REPO_ROOT
STATE_DIR = REPO_ROOT / ".temp" / "mcp"
STATE_FILE = STATE_DIR / "app.json"
LOG_FILE = STATE_DIR / "app.log"

ENTRYPOINT = "test_driver/mcp_app.dart"
XVFB_SCREEN = "-screen 0 1280x1024x24"
VM_SERVICE_PATTERN = re.compile(r"A Dart VM Service on \S+ is available at: (\S+)")

DEFAULT_LAUNCH_TIMEOUT_SECONDS = 300.0


class LaunchError(Exception):
    """Raised when the app cannot be launched or stopped."""


def read_state() -> dict | None:
    """Return the recorded launch state, or None when no app was launched."""
    if not STATE_FILE.exists():
        return None
    try:
        return json.loads(STATE_FILE.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        return None


def is_running(state: dict | None) -> bool:
    """Report whether the process recorded in `state` is still alive."""
    if not state:
        return False
    try:
        os.kill(state["pid"], 0)
    except (OSError, KeyError):
        return False
    return True


def launch(
    target: str,
    timeout_seconds: float = DEFAULT_LAUNCH_TIMEOUT_SECONDS,
    server_url: str | None = None,
) -> dict:
    """Launch the driver-enabled app headless and return its launch state.

    The first launch on a clean checkout compiles the Linux desktop bundle,
    which is why the default timeout is generous.

    `server_url`, when set, points the `server` target at an explicit
    Artalized server instead of letting it discover one from the workspace.
    It is rejected for the `demo` target, which has no server to point at —
    silently ignoring it would be the same class of quiet drift this launcher
    exists to close.
    """
    if server_url and target == "demo":
        raise LaunchError("--server-url is not valid with --target demo (demo has no server).")
    if shutil.which("xvfb-run") is None:
        raise LaunchError("xvfb-run not found. Install it (e.g. 'sudo apt-get install xvfb').")
    if shutil.which("flutter") is None:
        raise LaunchError("flutter not found on PATH.")

    existing = read_state()
    if is_running(existing):
        raise LaunchError(
            f"An MCP app is already running (pid {existing['pid']}). Stop it first."
        )

    STATE_DIR.mkdir(parents=True, exist_ok=True)
    log_handle = LOG_FILE.open("w", encoding="utf-8")
    # GTK prefers a Wayland desktop over the Xvfb display, so it is told to use X11.
    environment = {**os.environ, "LIBGL_ALWAYS_SOFTWARE": "1", "GDK_BACKEND": "x11"}
    environment.pop("WAYLAND_DISPLAY", None)
    command = [
        "xvfb-run",
        "-a",
        "-s",
        XVFB_SCREEN,
        "flutter",
        "run",
        "-d",
        "linux",
        "-t",
        ENTRYPOINT,
        f"--dart-define=MCP_TARGET={target}",
    ]
    if server_url:
        command.append(f"--dart-define=MCP_SERVER_URL={server_url}")

    # start_new_session detaches the app from this script's process group, so
    # stopping it later kills the whole flutter/xvfb tree and nothing else.
    process = subprocess.Popen(
        command,
        cwd=UI_DIR,
        stdin=subprocess.DEVNULL,
        stdout=log_handle,
        stderr=subprocess.STDOUT,
        env=environment,
        start_new_session=True,
    )

    vm_service_uri = _await_vm_service(process, timeout_seconds)
    state = {
        "pid": process.pid,
        "target": target,
        "server_url": server_url,
        "vm_service_uri": vm_service_uri,
        "log": str(LOG_FILE),
        "entrypoint": ENTRYPOINT,
    }
    STATE_FILE.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    return state


def _await_vm_service(process: subprocess.Popen, timeout_seconds: float) -> str:
    """Poll the run log until the app reports its VM Service URI."""
    deadline = time.monotonic() + timeout_seconds
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise LaunchError(
                f"flutter run exited with code {process.returncode}. See {LOG_FILE}."
            )
        match = VM_SERVICE_PATTERN.search(LOG_FILE.read_text(encoding="utf-8", errors="replace"))
        if match:
            return match.group(1)
        time.sleep(1.0)

    _terminate(process.pid)
    raise LaunchError(f"App did not report a VM Service URI within {timeout_seconds:.0f}s.")


def stop() -> bool:
    """Stop a previously launched app. Returns False when none was running."""
    state = read_state()
    running = is_running(state)
    if running:
        _terminate(state["pid"])
    STATE_FILE.unlink(missing_ok=True)
    return running


def _terminate(pid: int) -> None:
    """Terminate the detached process group, escalating to SIGKILL if needed."""
    try:
        os.killpg(os.getpgid(pid), signal.SIGTERM)
    except OSError:
        return

    deadline = time.monotonic() + 10.0
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except OSError:
            return
        time.sleep(0.2)

    try:
        os.killpg(os.getpgid(pid), signal.SIGKILL)
    except OSError:
        pass


def main() -> int:
    """Parse arguments and dispatch the requested command."""
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    subparsers = parser.add_subparsers(dest="command", required=True)

    launch_parser = subparsers.add_parser("launch", help="launch the app headless")
    launch_parser.add_argument(
        "--target",
        choices=("demo", "server"),
        default="demo",
        help="app variant: hermetic fakes (default) or a real Artalized server",
    )
    launch_parser.add_argument(
        "--timeout",
        type=float,
        default=DEFAULT_LAUNCH_TIMEOUT_SECONDS,
        help="seconds to wait for the app to report its VM Service URI",
    )
    launch_parser.add_argument(
        "--server-url",
        default=None,
        help="explicit server URL for --target server (rejected with --target demo)",
    )
    subparsers.add_parser("status", help="print the current launch state")
    subparsers.add_parser("stop", help="stop a previously launched app")

    args = parser.parse_args()

    if args.command == "status":
        state = read_state()
        if not is_running(state):
            print("No MCP app is running.")
            return 1
        print(json.dumps(state, indent=2))
        return 0

    if args.command == "stop":
        print("Stopped the MCP app." if stop() else "No MCP app was running.")
        return 0

    try:
        state = launch(args.target, args.timeout, server_url=args.server_url)
    except LaunchError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(json.dumps(state, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
