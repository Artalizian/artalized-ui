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
# Run the client's checks: by hand, from the opt-in pre-push hook (scripts/install-hooks.sh), from
# scripts/release.sh before every release, and on GitHub with the integration tests split over
# parallel jobs (.github/workflows/ci.yml). It stops at the first failing step; the Dart packages
# of pubspec.lock are installed first:
#
#   1. dart analyze
#   2. flutter test (corpus tests skip here; step 6 runs them)
#   3. the Python tool tests (tools/tests); one fails when a house-style file is stale
#   4. kClientPublicApiMajor agrees with platform-pin.json
#   5. installs the pinned platform package into .temp/platform-venv -- the published `artalized`
#      distribution from the pinned index, never a platform checkout -- and checks that it is the
#      pinned one and that the wire fixtures match it
#   6. the parser and editor tests against the platform pipeline corpus
#   7. starts a no-auth server from that installed package and runs the integration tests under
#      Xvfb (./run_integration_tests.sh), then stops the server
#
# Steps 5 to 7 are the integration half; --no-integration skips them for a quick loop, and
# --integration-only runs steps 5 and 7 alone. --shard K/N runs the K-th of N equal parts of the
# integration tests. Any further arguments are integration_test files passed to
# ./run_integration_tests.sh.
#
# Environment:
#   ARTALIZED_PLATFORM_DIST    a built `artalized` wheel or sdist to install instead of the index
#                              (for a platform release that is built but not yet published)
#   ARTALIZED_PLATFORM_CORPUS  the platform corpus directory; default .platform-corpus, fetched at
#                              the pinned tag when absent (doc/test.md, "Platform corpus")
#   ARTALIZED_CHECK_PORT       the port of the server step 7 starts (default 8799)
#
# Usage:
#   scripts/check.sh [--no-integration | --integration-only] [--shard K/N] [integration_test/<name>_test.dart ...]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLATFORM_VENV=".temp/platform-venv"
PLATFORM_PYTHON="${PLATFORM_VENV}/bin/python"
CORPUS_TESTS=(
    test/pipeline_yaml_parser_test.dart
    test/pipeline_editor_controller_test.dart
    test/pipeline_launch_summary_test.dart
    test/pipeline_node_round_trip_sweep_test.dart
)

RUN_UNIT=1
RUN_INTEGRATION=1
INTEGRATION_ARGUMENTS=()

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

step() {
    echo ""
    echo "==> $*"
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --no-integration) RUN_INTEGRATION=0 ;;
            --integration-only) RUN_UNIT=0 ;;
            --shard)
                [ "$#" -gt 1 ] || fail "--shard needs K/N"
                INTEGRATION_ARGUMENTS+=(--shard "$2")
                shift
                ;;
            -h | --help)
                sed -n '/^# Usage:/,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
                exit 0
                ;;
            -*) fail "unknown option $1" ;;
            *) INTEGRATION_ARGUMENTS+=("$1") ;;
        esac
        shift
    done
    [ "${RUN_UNIT}" -eq 1 ] || [ "${RUN_INTEGRATION}" -eq 1 ] \
        || fail "--no-integration and --integration-only leave nothing to run"
    if [ -n "${ARTALIZED_PLATFORM_DIST:-}" ] && [ ! -f "${ARTALIZED_PLATFORM_DIST}" ]; then
        fail "ARTALIZED_PLATFORM_DIST names no file: ${ARTALIZED_PLATFORM_DIST}"
    fi
}

pin() {
    python3 tools/platform_pin.py show "$1"
}

# A Flutter version that pubspec.lock was not made for stops here, instead of changing that file.
install_packages() {
    step "flutter pub get --enforce-lockfile"
    flutter pub get --enforce-lockfile
}

run_unit_checks() {
    step "dart analyze"
    dart analyze
    step "flutter test"
    flutter test --reporter=failures-only
    step "Python tool tests"
    # pytest creates --basetemp but not its parent.
    mkdir -p .temp
    uv run --no-project --python 3.12 --with pytest --with websockets \
        python -m pytest -q -p no:cacheprovider --basetemp=.temp/pytest tools/tests
    step "public API declaration"
    python3 tools/platform_pin.py check-declaration
}

install_platform() {
    local package version
    package="$(pin platform_package)"
    version="$(pin platform_version)"
    step "install ${package}==${version} into ${PLATFORM_VENV}"
    [ -x "${PLATFORM_PYTHON}" ] || uv venv --quiet --python ">=3.12.7" "${PLATFORM_VENV}"
    if [ -n "${ARTALIZED_PLATFORM_DIST:-}" ]; then
        uv pip install --quiet --python "${PLATFORM_PYTHON}" --reinstall-package "${package}" \
            "${ARTALIZED_PLATFORM_DIST}" pytest websockets
    else
        uv pip install --quiet --python "${PLATFORM_PYTHON}" \
            --index-url "$(pin package_index)" "${package}==${version}" pytest websockets
    fi
    step "installed platform package and wire fixtures"
    "${PLATFORM_PYTHON}" tools/platform_pin.py check-installed
    "${PLATFORM_PYTHON}" tools/platform_pin.py sync-fixtures --check
    ARTALIZED_REQUIRE_PLATFORM=1 "${PLATFORM_PYTHON}" -m pytest -q -p no:cacheprovider \
        --basetemp=.temp/pytest-platform tools/tests/platform
}

# The pipelines, demo scenarios and pack pipelines of the pinned platform release, as data only.
# Prints the directory, so messages go to standard error.
resolve_corpus() {
    local corpus="${ARTALIZED_PLATFORM_CORPUS:-.platform-corpus}"
    if [ ! -d "${corpus}" ]; then
        local repository tag
        repository="$(pin platform_repository)"
        tag="v$(pin platform_version)"
        step "fetch the platform corpus ${repository}@${tag} into ${corpus}" >&2
        git clone --quiet --depth 1 --branch "${tag}" --filter=blob:none --sparse \
            "https://github.com/${repository}.git" "${corpus}" \
            || fail "cannot fetch ${repository}@${tag}; point ARTALIZED_PLATFORM_CORPUS at a platform checkout"
        git -C "${corpus}" sparse-checkout set demo packs packs-dist
    fi
    (cd "${corpus}" && pwd)
}

run_corpus_tests() {
    local corpus
    corpus="$(resolve_corpus)"
    step "parser and editor tests against the platform corpus at ${corpus}"
    ARTALIZED_PLATFORM_CORPUS="${corpus}" ARTALIZED_REQUIRE_PLATFORM_CORPUS=1 \
        flutter test --reporter=failures-only "${CORPUS_TESTS[@]}"
}

stop_server() {
    "${PLATFORM_PYTHON}" tools/platform_server.py stop || true
}

run_integration_tests() {
    step "start a no-auth server from the installed platform package"
    PATH="${REPO_ROOT}/${PLATFORM_VENV}/bin:${PATH}" \
        "${PLATFORM_PYTHON}" tools/platform_server.py start --port "${ARTALIZED_CHECK_PORT:-8799}"
    trap stop_server EXIT
    step "integration tests (Linux desktop, Xvfb)"
    ./run_integration_tests.sh "${INTEGRATION_ARGUMENTS[@]}"
}

main() {
    parse_args "$@"
    cd "${REPO_ROOT}"
    install_packages
    [ "${RUN_UNIT}" -eq 0 ] || run_unit_checks
    if [ "${RUN_INTEGRATION}" -eq 0 ]; then
        echo ""
        echo "All checks passed (integration skipped: --no-integration)."
        return
    fi
    install_platform
    if [ "${RUN_UNIT}" -eq 1 ]; then
        run_corpus_tests
    else
        # Some integration tests read the corpus too.
        resolve_corpus >/dev/null
    fi
    run_integration_tests
    echo ""
    echo "All checks passed."
}

main "$@"
