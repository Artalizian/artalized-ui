#!/usr/bin/env bash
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
# Scenario-driven Flutter UI e2e runner.
#
# The UI sibling of the platform's server-API runner (demo/run-tests.sh): it drives the same
# canonical demo scenario YAMLs (happy_path, review_reject, validation_fail) end
# to end THROUGH the UI against a running server in the mock binding profile, and
# covers the live-run UI paths the headless API runner is blind to (canvas state,
# draft panel, connection recovery, editor mutations).
#
# scenario_full_stack_test.dart goes one layer further (REQ-UI-057): it boots the
# REAL application and drives happy_path from the launcher screen, answering every
# HITL gate through the app's own widgets, rather than driving the run over a raw
# WebSocket client alongside the UI.
#
# Runs each scenario integration_test/scenario_*_test.dart file in its own
# `flutter test -d linux` invocation under a headless Xvfb display — the same
# shape as run_integration_tests.sh (per-file isolation avoids the desktop
# app-restart cascade; Xvfb isolates the window from stray host key events).
#
# Server-dependent scenarios skip gracefully when no server is reachable; the
# server-independent contract checks (single-source parsing, failure detail) run
# regardless. The scenario YAMLs come from the platform corpus
# (test/support/platform_corpus.dart). The mock-profile demo workspace these
# scenarios register against is the platform demo's, so a full live run needs a
# platform checkout (ARTALIZED_PLATFORM_DIR, default ../artalized). Either start
# its mock-profile server yourself:
#
#   (cd "$ARTALIZED_PLATFORM_DIR" && ./demo/launch.sh --no-auth --no-flutter)
#   ./run_scenario_tests.sh                    # then run this
#
# ...or let this runner bootstrap one (REQ-UI-057 AC-005):
#
#   ./run_scenario_tests.sh --with-server
#
# --with-server makes the runner self-bootstrapping: it launches the platform
# demo's mock-profile server (`demo/launch.sh --no-auth --no-flutter`), runs the
# tests, and tears the server down again on every exit path. It is a local
# development path; scripts/check.sh runs the integration tests against the
# installed published platform package instead (tools/platform_server.py).
#
# Usage:
#   ./run_scenario_tests.sh [--with-server] [test_file ...]
#
# With no test files, runs every integration_test/scenario_*_test.dart file. Pass
# one or more file paths to run only those.

set -u

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${SCRIPT_PATH}")"

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "ERROR: xvfb-run not found. Install it (e.g. 'sudo apt-get install xvfb')." >&2
    exit 1
fi

ENV_FILE="${HOME}/.artalized/dev.env.json"
[ -f "$ENV_FILE" ] || ENV_FILE="dev.env.json"
SECRET="$(jq -r .GOOGLE_CLIENT_SECRET "$ENV_FILE" 2>/dev/null || true)"

PLATFORM_DIR="${ARTALIZED_PLATFORM_DIR:-$(cd .. && pwd)/artalized}"
WITH_SERVER=false

files=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --with-server) WITH_SERVER=true; shift ;;
        -h|--help)
            # Reprint this script's own usage block: every comment line from the
            # title through the last usage line, with the leading '# ' stripped.
            sed -n '/^# Scenario-driven Flutter UI e2e runner\./,/^$/p' "${SCRIPT_PATH}" \
                | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        -*) echo "Unknown option: $1" >&2; exit 2 ;;
        *) files+=("$1"); shift ;;
    esac
done

if [ "${#files[@]}" -eq 0 ]; then
    for f in integration_test/scenario_*_test.dart; do
        files+=("$f")
    done
fi

# --with-server: bring up the mock-profile server this run needs and guarantee it
# is stopped again, whatever the outcome. stop_dev_server.py frees the port
# recorded in the platform checkout's .artalized/dev.json by the PID actually
# bound to it, so the teardown is the same one demo/launch.sh uses.
stop_bootstrapped_server() {
    echo ""
    echo "=== Stopping the bootstrapped server ==="
    python3 "${PLATFORM_DIR}/demo/scripts/stop_dev_server.py" "${PLATFORM_DIR}" || true
}

if [ "$WITH_SERVER" = true ]; then
    echo "=== Launching the mock-profile server (--no-auth, no UI) ==="
    if [ ! -x "${PLATFORM_DIR}/demo/launch.sh" ]; then
        echo "ERROR: no platform demo at ${PLATFORM_DIR}; set ARTALIZED_PLATFORM_DIR to a platform checkout." >&2
        exit 1
    fi
    if ! "${PLATFORM_DIR}/demo/launch.sh" --no-auth --no-flutter; then
        echo "ERROR: failed to launch the mock-profile server." >&2
        stop_bootstrapped_server
        exit 1
    fi
    trap stop_bootstrapped_server EXIT
fi

if [ "${#files[@]}" -eq 0 ]; then
    echo "No scenario test files found (integration_test/scenario_*_test.dart)." >&2
    exit 1
fi

failed=()
for f in "${files[@]}"; do
    echo ""
    echo "===== ${f} ====="
    # Without X11 named, GTK opens the window on a Wayland desktop instead of under Xvfb.
    if env -u WAYLAND_DISPLAY GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a -s "-screen 0 1280x1024x24" \
        flutter test "$f" -d linux --dart-define=GOOGLE_CLIENT_SECRET="$SECRET"; then
        :
    else
        failed+=("$f")
    fi
done

echo ""
echo "================================================================"
if [ "${#failed[@]}" -eq 0 ]; then
    echo "All ${#files[@]} scenario test file(s) passed."
    exit 0
fi
echo "FAILED (${#failed[@]} of ${#files[@]}):"
printf '  %s\n' "${failed[@]}"
exit 1
