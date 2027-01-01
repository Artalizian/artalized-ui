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
# Flutter UI end-to-end (integration_test) runner.
#
# Runs every integration_test/*_test.dart file in its own `flutter test`
# invocation on the Linux desktop, under a headless Xvfb display.
#
# Why this shape (both matter for a green, repeatable run):
#   - Xvfb: the Linux/GTK embedder otherwise leaks stray host key events into
#     the live test window (a synthesized "Alt" KeyUp), which trips Flutter's
#     HardwareKeyboard assertion and flakily fails whatever test is current.
#     A headless display isolates the window from the host.
#     GTK prefers a Wayland desktop over that display, so the app is told to use
#     X11; without it every test opens a window on the user's screen.
#   - Per-file invocation: running several files in one `flutter test ... -d
#     linux` call fails to restart the desktop app between files ("Unable to
#     start the app on the device"), cascading the rest to load errors. A fresh
#     invocation per file avoids that and contains any single-file crash.
#   - all_test.dart (the aggregator) is skipped on purpose: it runs every file
#     in one isolate, so one crash cascades. Per-file isolation supersedes it.
#   - A private data directory per file and no desktop session bus: the app under test has the
#     application id of an installed client, so without this it would read and change the saved
#     settings and keyring of the person who runs the tests, and one file's settings would reach
#     the next.
#   - No server on the default port 8765, unless .artalized/dev.json names it: the developer's own
#     server would refuse the tests' fake sign-in (integration_test/flutter_test_config.dart).
#
# Real-server scenarios (those using helpers/server_check.dart) skip gracefully
# when the server that .artalized/dev.json names is not reachable; the rest drive
# the app against in-process fakes.
#
# Usage:
#   ./run_integration_tests.sh [--shard K/N] [test_file ...]
#
# With no arguments, runs all integration_test/*_test.dart files (except the
# all_test.dart aggregator). Pass one or more file paths to run only those.
# --shard K/N runs every N-th file, from the K-th on, so that N machines share them.

set -u

cd "$(dirname "${BASH_SOURCE[0]}")"

if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "ERROR: xvfb-run not found. Install it (e.g. 'sudo apt-get install xvfb')." >&2
    exit 1
fi

ENV_FILE="${HOME}/.artalized/dev.env.json"
[ -f "$ENV_FILE" ] || ENV_FILE="dev.env.json"
# The file is handed over, not the secret: a command line can be read by other users.
defines=()
[ ! -f "$ENV_FILE" ] || defines=(--dart-define-from-file="$ENV_FILE")

SHARD=""
if [ "${1:-}" = "--shard" ]; then
    SHARD="${2:-}"
    if ! [[ "${SHARD}" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] || [ "${BASH_REMATCH[1]}" -gt "${BASH_REMATCH[2]}" ]; then
        echo "ERROR: --shard needs K/N with K from 1 to N, not '${SHARD}'." >&2
        exit 1
    fi
    SHARD_NUMBER="${BASH_REMATCH[1]}"
    SHARD_COUNT="${BASH_REMATCH[2]}"
    shift 2
fi

# Build the file list: explicit args, or every *_test.dart minus the aggregator.
files=()
if [ "$#" -gt 0 ]; then
    files=("$@")
else
    for f in integration_test/*_test.dart; do
        [ "$(basename "$f")" = "all_test.dart" ] && continue
        files+=("$f")
    done
fi

if [ -n "${SHARD}" ]; then
    part=()
    for ((index = SHARD_NUMBER - 1; index < ${#files[@]}; index += SHARD_COUNT)); do
        part+=("${files[index]}")
    done
    files=("${part[@]}")
fi

SERVER_PORT="$(python3 -c 'import json; print(json.load(open(".artalized/dev.json")).get("port", ""))' 2>/dev/null)"
[ "${SERVER_PORT}" = "8765" ] || defines+=(--dart-define=ARTALIZED_TEST_BLOCK_DEFAULT_SERVER=true)

SCRATCH_DIR="$(mktemp -d)"
trap 'rm -rf "${SCRATCH_DIR}"' EXIT
# GLib falls back to the desktop's bus when the address is unset, so it names a missing socket.
isolation=(env -u WAYLAND_DISPLAY GDK_BACKEND=x11 "DBUS_SESSION_BUS_ADDRESS=unix:path=${SCRATCH_DIR}/no-session-bus"
    GSETTINGS_BACKEND=memory LIBGL_ALWAYS_SOFTWARE=1)

failed=()
for f in "${files[@]}"; do
    echo ""
    echo "===== ${f} ====="
    rm -rf "${SCRATCH_DIR}/data"
    mkdir "${SCRATCH_DIR}/data"
    if "${isolation[@]}" "XDG_DATA_HOME=${SCRATCH_DIR}/data" xvfb-run -a -s "-screen 0 1280x1024x24" \
        flutter test "$f" -d linux "${defines[@]}"; then
        :
    else
        failed+=("$f")
    fi
done

echo ""
echo "================================================================"
if [ "${#failed[@]}" -eq 0 ]; then
    echo "All ${#files[@]} integration test file(s) passed."
    exit 0
fi
echo "FAILED (${#failed[@]} of ${#files[@]}):"
printf '  %s\n' "${failed[@]}"
exit 1
