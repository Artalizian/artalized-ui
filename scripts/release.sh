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
# Cut a client release from the owner's machine and publish it on artalized.com.
#
# A release is made here, not by a workflow on GitHub. In order, the script:
#
#   1. refuses a tag that is not vX.Y.Z or disagrees with pubspec.yaml (scripts/release-ui.py
#      --check-tag), an uncommitted tree, a tag that already exists, and missing credentials;
#   2. runs scripts/check.sh, without the credentials in its environment;
#   3. builds the Linux package in a container with the oldest supported Ubuntu
#      (scripts/build-linux-package.sh) and smoke-tests it; --platforms adds the web and Android
#      packages (the APK and App Bundle signed with the release key from the owner's local
#      secrets), which scripts/release-ui.py --build makes on this machine;
#   4. writes latest.json and SHA256SUMS with scripts/release_manifest.py, signs latest.json into
#      latest.json.sig with scripts/release_signature.py and stages the upload under
#      dist/release/vX.Y.Z/stage/ exactly as it will sit on the host, with the .htaccess that lets
#      a web client on another origin read latest.json and its signature;
#   5. uploads the versioned directory to <ARTALIZED_DEPLOY_ROOT>/vX.Y.Z/ over SSH/rsync, then
#      replaces <ARTALIZED_DEPLOY_ROOT>/.htaccess, latest.json and its signature, fetches the
#      manifest and every asset back over HTTPS, and verifies the published signature;
#   6. creates the local annotated tag vX.Y.Z.
#
# --dry-run stops after step 4: it builds and stages the upload locally, prints what it would
# upload, makes no network call and creates no tag. Without the local secrets a dry run still
# builds, but the result is not publishable: its APK is debug-signed or its manifest unsigned.
#
# Paths and secret locations come from scripts/release.conf (non-secret defaults), which an
# environment variable of the same name overrides. The upload host, user and folder are the owner's
# to set; a dry run works without them. No secret value is ever printed or written into
# the repository.
#
# Usage:
#   scripts/release.sh [--dry-run] [--skip-check] [--platforms linux,web,android] vX.Y.Z

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${SCRIPT_DIR}")"
# A platform joins this list when its requirement is delivered: latest.json offers what is built here.
DEFAULT_PLATFORMS="linux"
ANDROID_SIGNING_VARIABLES=(
    ARTALIZED_ANDROID_KEYSTORE_PATH
    ARTALIZED_ANDROID_KEYSTORE_PASSWORD
    ARTALIZED_ANDROID_KEY_ALIAS
    ARTALIZED_ANDROID_KEY_PASSWORD
)

DRY_RUN=0
SKIP_CHECK=0
PLATFORMS="${DEFAULT_PLATFORMS}"
TAG=""
CREDENTIALS_FLAG=""

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

usage() {
    sed -n '/^# Usage:/,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            --skip-check) SKIP_CHECK=1 ;;
            --platforms)
                [ "$#" -ge 2 ] || fail "--platforms needs a comma-separated list"
                PLATFORMS="$2"
                shift
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            -*) fail "unknown option $1" ;;
            *)
                [ -z "${TAG}" ] || fail "one tag only, got ${TAG} and $1"
                TAG="$1"
                ;;
        esac
        shift
    done
    [ -n "${TAG}" ] || fail "no tag given -- usage: scripts/release.sh [--dry-run] vX.Y.Z"
    [[ "${TAG}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "tag '${TAG}' is not vX.Y.Z"
    if [ "${SKIP_CHECK}" -eq 1 ] && [ "${DRY_RUN}" -eq 0 ]; then
        fail "--skip-check is only allowed with --dry-run: a release always runs scripts/check.sh"
    fi
}

builds_linux() {
    [[ ",${PLATFORMS}," == *",linux,"* ]]
}

builds_android() {
    [[ ",${PLATFORMS}," == *",android,"* ]]
}

pubspec_version() {
    sed -n 's/^version:[[:space:]]*\([^[:space:]]*\).*/\1/p' "${REPO_ROOT}/pubspec.yaml" | head -1
}

# A dry run may run anywhere; a real release must come from a committed tree and a new tag.
check_repository_state() {
    local dirty tag_exists=0
    dirty="$(git -C "${REPO_ROOT}" status --porcelain --untracked-files=no)"
    git -C "${REPO_ROOT}" rev-parse -q --verify "refs/tags/${TAG}" >/dev/null && tag_exists=1
    if [ "${DRY_RUN}" -eq 1 ]; then
        [ -z "${dirty}" ] || echo "WARNING: uncommitted changes; a real release refuses this tree"
        [ "${tag_exists}" -eq 0 ] || echo "WARNING: tag ${TAG} already exists; a real release refuses it"
        return
    fi
    [ -z "${dirty}" ] || fail "uncommitted changes in the working tree; commit them before releasing"
    [ "${tag_exists}" -eq 0 ] || fail "tag ${TAG} already exists; bump pubspec.yaml for a new release"
}

# Reads the OAuth client secret and the Android signing key from the owner's local secrets into
# this process's environment only; the values are never echoed.
load_release_credentials() {
    if [ -z "${GOOGLE_CLIENT_SECRET:-}" ] && [ -f "${ARTALIZED_CLIENT_ENV_FILE}" ]; then
        GOOGLE_CLIENT_SECRET="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("GOOGLE_CLIENT_SECRET", ""))' "${ARTALIZED_CLIENT_ENV_FILE}")"
        export GOOGLE_CLIENT_SECRET
    fi
    if builds_android && [ -z "${ARTALIZED_ANDROID_KEYSTORE_PATH:-}" ] && [ -f "${ARTALIZED_ANDROID_SIGNING_ENV}" ]; then
        # shellcheck source=/dev/null
        source "${ARTALIZED_ANDROID_SIGNING_ENV}"
    fi
}

# Prints why latest.json cannot be signed; prints nothing when the key is there and matches the
# public key built into the client.
manifest_key_problem() {
    local problem
    problem="$(python3 "${SCRIPT_DIR}/release_signature.py" check-key \
        --key-file "${ARTALIZED_MANIFEST_SIGNING_KEY}" 2>&1)" || echo "${problem#FAIL: }"
}

missing_release_credentials() {
    local missing=() key_problem
    key_problem="$(manifest_key_problem)"
    [ -z "${key_problem}" ] || missing+=("manifest signing key: ${key_problem}")
    [ -n "${GOOGLE_CLIENT_SECRET:-}" ] || missing+=("GOOGLE_CLIENT_SECRET (from ${ARTALIZED_CLIENT_ENV_FILE})")
    if builds_android; then
        local name
        for name in "${ANDROID_SIGNING_VARIABLES[@]}"; do
            [ -n "${!name:-}" ] || missing+=("${name} (from ${ARTALIZED_ANDROID_SIGNING_ENV})")
        done
        if [ -n "${ARTALIZED_ANDROID_KEYSTORE_PATH:-}" ] && [ ! -f "${ARTALIZED_ANDROID_KEYSTORE_PATH}" ]; then
            missing+=("ARTALIZED_ANDROID_KEYSTORE_PATH names no file")
        fi
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        printf '%s; ' "${missing[@]}"
    fi
}

require_credentials() {
    local missing
    missing="$(missing_release_credentials)"
    if [ "${DRY_RUN}" -eq 1 ]; then
        if [ -n "${missing}" ]; then
            echo "release credentials: missing -- ${missing}the dry run goes on without them, so its result is not publishable"
        else
            echo "release credentials: present"
            CREDENTIALS_FLAG="--require-release-credentials"
        fi
        return
    fi
    if [ -z "${ARTALIZED_DEPLOY_HOST}" ] || [ -z "${ARTALIZED_DEPLOY_USER}" ] || [ -z "${ARTALIZED_DEPLOY_ROOT}" ]; then
        fail "set ARTALIZED_DEPLOY_HOST, ARTALIZED_DEPLOY_USER and ARTALIZED_DEPLOY_ROOT: a release needs a place to go"
    fi
    [ -z "${missing}" ] || fail "release credentials missing: ${missing}see doc/client-release.md, 'Local secrets'"
    if [ -n "${ARTALIZED_DEPLOY_SSH_KEY}" ] && [ ! -f "${ARTALIZED_DEPLOY_SSH_KEY}" ]; then
        fail "ARTALIZED_DEPLOY_SSH_KEY names no file: ${ARTALIZED_DEPLOY_SSH_KEY}"
    fi
    CREDENTIALS_FLAG="--require-release-credentials"
}

build_packages() {
    local packages_dir="$1"
    local other_platforms
    other_platforms="$(tr ',' '\n' <<<"${PLATFORMS}" | grep -vx linux | paste -sd, -)" || true
    if [ -n "${other_platforms}" ]; then
        python3 "${SCRIPT_DIR}/release-ui.py" --build ${CREDENTIALS_FLAG} --platforms "${other_platforms}" --dist-dir "${packages_dir}"
    fi
    if builds_linux; then
        "${SCRIPT_DIR}/build-linux-package.sh" ${CREDENTIALS_FLAG} --dist-dir "${packages_dir}"
        # A dry run without the local secrets builds without the client secret, so there is
        # nothing for the bundle check to find.
        local secret_check=()
        [ -n "${GOOGLE_CLIENT_SECRET:-}" ] || secret_check=(--without-client-secret)
        python3 "${SCRIPT_DIR}/verify-ui-release-linux.py" "${secret_check[@]}" \
            --tarball "${packages_dir}/artalized_ui-$(pubspec_version)-linux-x64.tar.gz"
    fi
}

# A browser lets a web client on another origin read the manifest only with this header. Without
# mod_headers on the host it is left out, and such a client shows its update check as unavailable.
write_htaccess() {
    cat >"$1" <<'HTACCESS'
<IfModule mod_headers.c>
    <FilesMatch "^latest\.json(\.sig)?$">
        Header set Access-Control-Allow-Origin "*"
    </FilesMatch>
</IfModule>
HTACCESS
}

stage_upload() {
    local packages_dir="$1" manifest_dir="$2" stage_dir="$3"
    python3 "${SCRIPT_DIR}/release_manifest.py" --dist-dir "${packages_dir}" --tag "${TAG}" \
        --output-dir "${manifest_dir}" --base-url "${ARTALIZED_DOWNLOADS_BASE_URL}"
    mkdir -p "${stage_dir}/${TAG}"
    cp "${packages_dir}"/* "${manifest_dir}/SHA256SUMS" "${stage_dir}/${TAG}/"
    cp "${manifest_dir}/latest.json" "${stage_dir}/latest.json"
    write_htaccess "${stage_dir}/.htaccess"
    # Only a dry run gets here without a usable key: require_credentials stops a real release.
    if [ "${DRY_RUN}" -eq 1 ] && [ -n "$(manifest_key_problem)" ]; then
        echo "WARNING: latest.json is unsigned"
        return
    fi
    python3 "${SCRIPT_DIR}/release_signature.py" sign --key-file "${ARTALIZED_MANIFEST_SIGNING_KEY}" "${stage_dir}/latest.json"
}

print_upload_plan() {
    local stage_dir="$1" remote="${ARTALIZED_DEPLOY_USER}@${ARTALIZED_DEPLOY_HOST}"
    echo "Upload plan:"
    echo "  ${stage_dir}/${TAG}/ -> ${remote}:${ARTALIZED_DEPLOY_ROOT}/${TAG}/"
    echo "  ${stage_dir}/.htaccess -> ${remote}:${ARTALIZED_DEPLOY_ROOT}/.htaccess"
    echo "  ${stage_dir}/latest.json -> ${remote}:${ARTALIZED_DEPLOY_ROOT}/latest.json (written as latest.json.new, moved last)"
    echo "  ${stage_dir}/latest.json.sig -> ${remote}:${ARTALIZED_DEPLOY_ROOT}/latest.json.sig (moved together with it)"
    echo "  then fetched back from ${ARTALIZED_DOWNLOADS_BASE_URL}/latest.json"
}

# The versioned directory is complete before latest.json moves, so the download page never
# points at a release whose files are still arriving.
upload() {
    local stage_dir="$1" remote="${ARTALIZED_DEPLOY_USER}@${ARTALIZED_DEPLOY_HOST}" root="${ARTALIZED_DEPLOY_ROOT}"
    local ssh_options=(-o BatchMode=yes -o StrictHostKeyChecking=yes)
    # The host drops a login that follows quickly on another one, so every step shares one connection.
    ssh_options+=(-o ControlMaster=auto -o "ControlPath=${HOME}/.ssh/artalized-release-%C" -o ControlPersist=60)
    # Without a named key the owner's normal SSH login applies, as for the website's deploy.
    [ -z "${ARTALIZED_DEPLOY_SSH_KEY}" ] || ssh_options+=(-i "${ARTALIZED_DEPLOY_SSH_KEY}" -o IdentitiesOnly=yes)
    [ -z "${ARTALIZED_DEPLOY_KNOWN_HOSTS}" ] || ssh_options+=(-o "UserKnownHostsFile=${ARTALIZED_DEPLOY_KNOWN_HOSTS}")
    local remote_shell
    remote_shell="ssh $(printf '%q ' "${ssh_options[@]}")"
    ssh "${ssh_options[@]}" "${remote}" "mkdir -p '${root}/${TAG}'"
    rsync -a --checksum -e "${remote_shell}" "${stage_dir}/${TAG}/" "${remote}:${root}/${TAG}/"
    rsync -a -e "${remote_shell}" "${stage_dir}/.htaccess" "${remote}:${root}/.htaccess"
    rsync -a -e "${remote_shell}" "${stage_dir}/latest.json" "${remote}:${root}/latest.json.new"
    rsync -a -e "${remote_shell}" "${stage_dir}/latest.json.sig" "${remote}:${root}/latest.json.sig.new"
    ssh "${ssh_options[@]}" "${remote}" \
        "mv '${root}/latest.json.sig.new' '${root}/latest.json.sig' && mv '${root}/latest.json.new' '${root}/latest.json'"
}

verify_published() {
    local published="$1" url
    curl -fsS "${ARTALIZED_DOWNLOADS_BASE_URL}/latest.json" >"${published}"
    curl -fsS "${ARTALIZED_DOWNLOADS_BASE_URL}/latest.json.sig" >"${published}.sig"
    python3 "${SCRIPT_DIR}/release_signature.py" verify --signature "${published}.sig" "${published}"
    python3 - "${published}" "${TAG}" <<'PYTHON'
import json
import sys

manifest = json.load(open(sys.argv[1], encoding="utf-8"))
if manifest.get("tag") != sys.argv[2]:
    sys.exit(f"FAIL: the published latest.json names {manifest.get('tag')!r}, not {sys.argv[2]}")
PYTHON
    while IFS= read -r url; do
        curl -fsSI -o /dev/null "${url}"
    done < <(python3 -c 'import json, sys; [print(asset["url"]) for asset in json.load(open(sys.argv[1]))["assets"]]' "${published}")
}

main() {
    parse_args "$@"
    # shellcheck source=release.conf
    source "${ARTALIZED_RELEASE_CONFIG:-${SCRIPT_DIR}/release.conf}"
    cd "${REPO_ROOT}"

    python3 "${SCRIPT_DIR}/release-ui.py" --check-tag "${TAG}"
    check_repository_state
    # Checked in a subshell first: scripts/check.sh runs installed packages, which must not see
    # the credentials.
    (load_release_credentials && require_credentials)
    if builds_linux; then
        "${SCRIPT_DIR}/build-linux-package.sh" --check-tool
    fi

    if [ "${SKIP_CHECK}" -eq 0 ]; then
        "${SCRIPT_DIR}/check.sh"
    else
        echo "Skipping scripts/check.sh (dry run only)."
    fi

    load_release_credentials
    require_credentials >/dev/null

    local release_dir="${REPO_ROOT}/dist/release/${TAG}"
    rm -rf "${release_dir}"
    build_packages "${release_dir}/packages"
    stage_upload "${release_dir}/packages" "${release_dir}/manifest" "${release_dir}/stage"
    print_upload_plan "${release_dir}/stage"

    if [ "${DRY_RUN}" -eq 1 ]; then
        echo "Dry run: nothing uploaded and no tag created. The staged upload is in ${release_dir}/stage."
        return
    fi

    upload "${release_dir}/stage"
    verify_published "${release_dir}/published-latest.json"
    git -C "${REPO_ROOT}" tag -a "${TAG}" -m "Client release ${TAG}"
    echo "Released ${TAG} to ${ARTALIZED_DOWNLOADS_BASE_URL}/${TAG}/ and created the local tag ${TAG}."
}

main "$@"
