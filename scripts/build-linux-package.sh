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
# Build and package the Linux client in a container with the oldest Ubuntu the download supports
# (scripts/linux-build.Dockerfile), so that the package also starts on systems older than this one.
#
# The container runs `scripts/release-ui.py --build --platforms linux` as the current user, with
# this checkout, this machine's Flutter SDK and the pub cache mounted at their own paths. It has a
# build directory of its own, because CMake remembers the compiler of an earlier build. The Google
# client secret is handed over by the name of its variable, never on a command line. Git trusts every
# directory in the container, because a Flutter SDK of this machine can belong to another user.
#
# Environment:
#   ARTALIZED_CONTAINER_TOOL     docker or podman; default: the first one that is installed
#   ARTALIZED_LINUX_BUILD_IMAGE  an image to use instead of building scripts/linux-build.Dockerfile
#
# Usage:
#   scripts/build-linux-package.sh --dist-dir <directory in this checkout> [--require-release-credentials]
#   scripts/build-linux-package.sh --check-tool

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${SCRIPT_DIR}")"
IMAGE="${ARTALIZED_LINUX_BUILD_IMAGE:-}"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

container_tool() {
    local tool
    for tool in ${ARTALIZED_CONTAINER_TOOL:-docker podman}; do
        if command -v "${tool}" >/dev/null 2>&1; then
            echo "${tool}"
            return
        fi
    done
    fail "the Linux package is built in a container: install docker or podman"
}

flutter_root() {
    local flutter
    flutter="$(command -v flutter)" || fail "flutter is not on PATH"
    dirname "$(dirname "$(readlink -f "${flutter}")")"
}

build_image() {
    local tool="$1"
    IMAGE="artalized-ui-linux-build"
    echo "Preparing the build container (scripts/linux-build.Dockerfile)..."
    "${tool}" build --quiet --tag "${IMAGE}" - <"${SCRIPT_DIR}/linux-build.Dockerfile" >/dev/null
}

main() {
    local tool sdk pub_cache build_dir user_options
    tool="$(container_tool)"
    if [ "${1:-}" = "--check-tool" ]; then
        "${tool}" info >/dev/null 2>&1 || fail "${tool} is installed but does not answer; start it, or allow this user to use it"
        return
    fi
    sdk="$(flutter_root)"
    pub_cache="${PUB_CACHE:-${HOME}/.pub-cache}"
    build_dir="${REPO_ROOT}/.temp/linux-package-build"
    [ -n "${IMAGE}" ] || build_image "${tool}"
    rm -rf "${build_dir}"
    mkdir -p "${build_dir}" "${REPO_ROOT}/build" "${pub_cache}"
    # Files the build writes must belong to this user. Rootless podman needs its own way for that.
    user_options=(--user "$(id -u):$(id -g)")
    [ "${tool}" != "podman" ] || user_options+=(--userns=keep-id)
    "${tool}" run --rm "${user_options[@]}" \
        --volume "${REPO_ROOT}:${REPO_ROOT}" \
        --volume "${build_dir}:${REPO_ROOT}/build" \
        --volume "${sdk}:${sdk}" \
        --volume "${pub_cache}:${pub_cache}" \
        --workdir "${REPO_ROOT}" \
        --env HOME=/tmp \
        --env "PUB_CACHE=${pub_cache}" \
        --env "PATH=${sdk}/bin:/usr/local/bin:/usr/bin:/bin" \
        --env GIT_CONFIG_COUNT=1 --env GIT_CONFIG_KEY_0=safe.directory --env "GIT_CONFIG_VALUE_0=*" \
        --env GOOGLE_CLIENT_SECRET \
        --env ARTALIZED_BUILD_COMMIT \
        "${IMAGE}" \
        python3 scripts/release-ui.py --build --platforms linux "$@"
}

main "$@"
