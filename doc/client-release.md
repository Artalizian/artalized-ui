# Client release procedure

How the Artalized client is versioned, built into installable artifacts for every platform it
targets, and published on artalized.com, where anyone can download it without a
GitHub account.

## Client versioning

The client carries its own SemVer, independent of the platform's. `pubspec.yaml`'s
`version: X.Y.Z+B` is the client version plus its build number `B` (Flutter's own convention);
`B` is the Android `versionCode`, and Android upgrades an installed app only to a higher one, so
**every release must raise `B`**, also when only `X.Y.Z` changes. `scripts/release-ui.py` writes the
version and refuses a lower build number, but not an unchanged one:

```bash
python3 scripts/release-ui.py --version 0.2.0+5    # a release: name a higher build number
python3 scripts/release-ui.py --version 0.2.0      # keeps the current build number; not for a release
```

Compatibility with the platform is not a matching version number but the public API major the
client pins in `platform-pin.json` (see [test.md](test.md#platform-pin)). The login screen shows
both: `v<version>+<build> (<commit>) - API major N`.

### Build commit

Every `flutter build` made by `scripts/release-ui.py` is compiled with
`--dart-define=ARTALIZED_BUILD_COMMIT=<short sha>`, taken from the `ARTALIZED_BUILD_COMMIT`
environment variable if set, else `git rev-parse --short HEAD`, else `unknown`. The value is
embedded at compile time, so an installed build still reports it.

`--dart-define=ARTALIZED_BUILD_VERSION=<version>+<build>` embeds the version in the same way. The web
client needs it: a browser can run an old build from its cache while the host already serves the
`version.json` of a newer one.

## Building and packaging

```bash
# Every platform this host's OS can build, into dist/<version>/:
python3 scripts/release-ui.py --build
# An explicit subset:
python3 scripts/release-ui.py --build --platforms linux,web,android
```

| Platform | Packages | Needs | Runs on |
|---|---|---|---|
| `linux` | `artalized_ui-<v>-linux-x64.tar.gz` | Linux toolchain (clang, cmake, ninja) | Linux host |
| `web` | `artalized_ui-<v>-web.tar.gz` | the Flutter SDK | any host |
| `android` | `artalized_ui-<v>-android.apk`, `artalized_ui-<v>-android.aab` | Android SDK | any host |
| `windows` | `artalized_ui-<v>-windows-x64.zip` | MSVC / Windows toolchain | Windows host only |
| `macos` | `artalized_ui-<v>-macos.zip` | Xcode | macOS host only |
| `ios` | `artalized_ui-<v>-ios.ipa` (unsigned, build-only) | Xcode | macOS host only |

### The Linux package

The published Linux package supports x64 systems from **Ubuntu 22.04** and **Debian 12** on. A program
built on a newer Linux can need newer system libraries and then does not start on an older one, so a
release never packages a Linux build made directly on the release machine:

```bash
scripts/build-linux-package.sh --dist-dir dist/0.1.0+1
```

This runs the `linux` build of `scripts/release-ui.py` in a container with Ubuntu 22.04
([linux-build.Dockerfile](../scripts/linux-build.Dockerfile)), using this machine's Flutter SDK and pub
cache. It needs Docker or Podman. `scripts/release-ui.py` reads which library versions the bundle needs:
with `--require-release-credentials` it refuses one that Ubuntu 22.04 cannot run, otherwise it warns.

On the user's system the package needs GTK 3, libsecret and EGL, which desktop installations have. On a
minimal Ubuntu or Debian:

```bash
sudo apt install libgtk-3-0 libsecret-1-0 libegl1
```

### Android

Set `ANDROID_HOME` to the Android SDK for an Android build. Without it Flutter can pick another SDK it
finds, such as `/usr/lib/android-sdk` of the Debian packages, which has no platform and no NDK.

`--require-release-credentials` refuses to build without `GOOGLE_CLIENT_SECRET` (a client without
it can only reach a `--no-auth` server) and, for Android, without the release signing key
(`ARTALIZED_ANDROID_KEYSTORE_PATH`, `..._KEYSTORE_PASSWORD`, `..._KEY_ALIAS`, `..._KEY_PASSWORD`,
read by `android/app/build.gradle.kts`). Without the key, a local `flutter build apk --release`
falls back to the debug key; such an APK is never published, because Android refuses to install an
update signed with a different key. See [Android release signing key](#android-release-signing-key).

### The Google OAuth client secret in a build

`scripts/release-ui.py` hands `GOOGLE_CLIENT_SECRET` to `flutter build` through a
`--dart-define-from-file` JSON file in a private scratch directory outside `dist/`, removed after
the build, so the secret is on no command line, in no build failure message and in no packaged
artifact. `scripts/verify-ui-release-linux.py` reads the same variable and fails unless the
bundle's compiled snapshot (`lib/libapp.so`) contains the value, without printing it.

The secret still ships inside every released client, in plain text in the web build. Google
documents that the secret of a Desktop-type OAuth client is not confidential; do not reuse it
where a confidential one is needed.

## Cutting a release

A release is cut on the owner's Linux machine with `scripts/release.sh`, not by a workflow on
GitHub:

1. Bump `pubspec.yaml` with `scripts/release-ui.py --version X.Y.Z+B`, commit, and merge to
   `main`.
2. Rehearse: `scripts/release.sh --dry-run vX.Y.Z`.
3. Release: `scripts/release.sh vX.Y.Z`.

`scripts/release.sh vX.Y.Z`, in order:

- refuses a tag that is not `vX.Y.Z` or disagrees with `pubspec.yaml`
  (`scripts/release-ui.py --check-tag`), an uncommitted tree, a tag that already exists, and any
  missing credential (below), before anything runs;
- runs `scripts/check.sh` (analyze, tests, tool tests, integration tests against the installed
  platform package);
- builds the Linux package in its container ([The Linux package](#the-linux-package)) into
  `dist/release/vX.Y.Z/packages/` and smoke-tests it (`scripts/verify-ui-release-linux.py`).
  `--platforms linux,web,android` adds the other packages, the APK and App Bundle signed with the
  release key;
- writes `latest.json` and `SHA256SUMS` with `scripts/release_manifest.py`, signs `latest.json`
  into `latest.json.sig` ([Manifest signature](#manifest-signature)) and stages the upload under
  `dist/release/vX.Y.Z/stage/` exactly as it will sit on the host (`stage/vX.Y.Z/`,
  `stage/latest.json`, `stage/latest.json.sig` and `stage/.htaccess`);
- uploads `stage/vX.Y.Z/` to `<ARTALIZED_DEPLOY_ROOT>/vX.Y.Z/` and then `.htaccess` over SSH/rsync, writes
  `latest.json.new` and only then moves it and its signature into place, so the download page
  never points at a release whose files are still arriving. It then fetches the manifest and every
  asset URL back over HTTPS and verifies the published signature, so a broken upload fails the run;
- creates the local annotated tag `vX.Y.Z`.

`--dry-run` stops after staging: it builds, signs (when the local secrets are present) and stages
the upload, prints the upload plan, and makes no network call and no tag. Without the local secrets
a dry run still builds and says that the result is not publishable: its APK is debug-signed, or its
`latest.json` is unsigned.
A release offers Linux only, because `latest.json` lists every package that was built. Another platform
joins the default of `scripts/release.sh` when the requirement that supports it is delivered. For a
rehearsal, `--platforms` names others. `--skip-check` skips `scripts/check.sh`; it is refused outside a
dry run.

Windows, macOS and iOS packages need their own host OS and are not part of a release made on the
Linux machine; `scripts/release-ui.py --build` on such a host still packages them.

### Release configuration

Host and paths come from [scripts/release.conf](../scripts/release.conf), a non-secret file of
defaults; an environment variable of the same name overrides each one, and
`ARTALIZED_RELEASE_CONFIG` names another file in the same format.

| Variable | Default | Purpose |
|---|---|---|
| `ARTALIZED_DEPLOY_HOST` | set by the maintainer | the artalized.com SSH host |
| `ARTALIZED_DEPLOY_USER` | set by the maintainer | the deploy account |
| `ARTALIZED_DEPLOY_ROOT` | set by the maintainer | the downloads directory on the host |
| `ARTALIZED_DOWNLOADS_BASE_URL` | `https://artalized.com/downloads/client` | its public URL, written into `latest.json` |

## Where releases are published

The artifacts live on the artalized.com host, not in GitHub releases:

- `https://artalized.com/downloads/client/vX.Y.Z/<package>` -- every package of a release, plus
  `SHA256SUMS`.
- `https://artalized.com/downloads/client/latest.json` -- the latest-release manifest the site's
  download page reads: `version`, `build`, `tag`, `published_at`, `release_url`,
  `public_api_major`, and one entry per asset (`platform`, `name`, `url`, `sha256`, `size`).
- `https://artalized.com/downloads/client/latest.json.sig` -- its signature.

### Manifest signature

`SHA256SUMS` proves only that a download is intact. `latest.json.sig` proves that the manifest, and
so the checksums in it, came from the owner, even if the host is compromised. It holds the base64
Ed25519 signature over the exact bytes of `latest.json`, so verify the file as downloaded, before
parsing it. The client does the same in
[client_manifest_source.dart](../lib/src/updates/client_manifest_source.dart), and only when a user
checks for updates and "Look for client updates" is on in Settings (the default).

The signing key is the Artalized publisher key, which also signs the first-party packs. Its public
half is built into the client as `releaseManifestPublicKey`
([release_manifest_public_key.dart](../lib/src/config/release_manifest_public_key.dart)), and
`scripts/release_signature.py` refuses to sign with a key that does not match it.

Until the first client is released, the key can be replaced by changing the key file and that
constant. After that, a released client trusts only the key it was built with: signing with another
key ends update checks for every client already installed. Back the key up with the Android key.

### Reading the manifest from a web client

A web client runs on its user's own host, and a browser lets it read the manifest on artalized.com only
when artalized.com allows other origins. The release therefore uploads an `.htaccess` that sends
`Access-Control-Allow-Origin: *` with `latest.json` and `latest.json.sig`, and with nothing else. It
needs Apache's `mod_headers`; without that module the web client shows its update check as unavailable.
After the first release, check that the header is there:

```bash
curl -sI https://artalized.com/downloads/client/latest.json | grep -i access-control-allow-origin
```

## Publishing the house style

The house-style tokens ([house-style.md](house-style.md)) have their own version and release, apart
from the client's, so the website and add-ons can pin a version.

1. Set `version` in `house-style/tokens.json`, and in `house-style/CHANGELOG.md` add a section for it
   that names every token that changed. Commit, and merge to `main`.
2. Rehearse: `scripts/release-house-style.sh --dry-run vX.Y.Z`. It stages the files under
   `dist/house-style/vX.Y.Z/`, needs no secret and makes no network call.
3. Release: `scripts/release-house-style.sh vX.Y.Z`.

A release refuses a stale generated file, a version that is not above the last released one, a
changed token without a changelog entry, an uncommitted tree and an existing tag. It then runs
`scripts/check.sh --no-integration`, uploads the files, verifies the published checksums and creates
the local tag `house-style-vX.Y.Z`. Push that tag: the next release compares its tokens with it.

A published version never changes, so the script refuses a version that is already on the host. If
the check after the upload fails, release the fix as a new version.

The files are at `https://artalized.com/downloads/house-style/vX.Y.Z/`;
[house-style/README.md](../house-style/README.md) describes them and is published with them.
`ARTALIZED_HOUSE_STYLE_DEPLOY_ROOT` and `ARTALIZED_HOUSE_STYLE_BASE_URL` in
[scripts/release.conf](../scripts/release.conf) set the host directory and its URL.

## Local secrets

Every credential stays on the owner's machine, outside every repository, and no CI service holds
it. `scripts/release.sh` reads each from the location below into its own process environment and
never prints it:

| Variable (location) | Default | Holds |
|---|---|---|
| `ARTALIZED_CLIENT_ENV_FILE` | `~/.artalized/dev.env.json` | `GOOGLE_CLIENT_SECRET`, compiled into the client (a `GOOGLE_CLIENT_SECRET` environment variable wins) |
| `ARTALIZED_ANDROID_SIGNING_ENV` | `~/.artalized-secrets/android-release.env` | shell exports of `ARTALIZED_ANDROID_KEYSTORE_PATH`, `..._KEYSTORE_PASSWORD`, `..._KEY_ALIAS`, `..._KEY_PASSWORD` (variables already set win) |
| `ARTALIZED_MANIFEST_SIGNING_KEY` | `~/.artalized-secrets/artalized-publisher.key` | the Artalized publisher key (base64 Ed25519 seed), which signs `latest.json` |
| `ARTALIZED_DEPLOY_SSH_KEY` | (empty: your normal SSH login) | optional private SSH key for the deploy host; when empty the upload logs in the way the website's own deploy does (`~/.ssh/config`, the agent, the default keys) |
| `ARTALIZED_DEPLOY_KNOWN_HOSTS` | (empty: `~/.ssh/known_hosts`) | known_hosts file for the deploy host; the upload uses `StrictHostKeyChecking=yes` |
| `ARTALIZED_SECRETS_DIR` | `~/.artalized-secrets` | the directory the Android signing env file and the publisher key sit in |

## Android release signing key

Every published APK is signed with one permanent release key. Android installs an update only when
it carries the same signature as the installed app. **Losing the key, or its password, blocks every
future upgrade:** everyone who installed a published APK would have to uninstall it, losing the
app's data, before a newer one installs.

The keystore and its password live in `~/.artalized-secrets/`, never in this repository:

| File | Holds |
|---|---|
| `artalized-android-release.p12` | the PKCS12 keystore with the key, alias `artalized-release` |
| `android-release.env` | the four `ARTALIZED_ANDROID_*` exports, including the password |

The project's key was generated on 2026-11-21. Its certificate SHA-256 fingerprint is
`49:3C:AD:E2:D7:40:B8:87:13:6D:22:BF:95:4B:98:C8:07:3F:06:5B:60:41:3B:28:2A:54:34:A8:98:00:8E:1B`.

### Generating the key

This is done once in the project's life. On a new release machine, restore the backup instead: a
newly generated key cannot update any published APK.

```bash
(
    set -e
    umask 077
    keystore="$HOME/.artalized-secrets/artalized-android-release.p12"
    env_file="$HOME/.artalized-secrets/android-release.env"
    if [ -e "$keystore" ] || [ -e "$env_file" ]; then
        echo "a release key is already here; not replacing it" >&2
        exit 1
    fi
    mkdir -p "$HOME/.artalized-secrets"
    ARTALIZED_ANDROID_KEYSTORE_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
    export ARTALIZED_ANDROID_KEYSTORE_PASSWORD
    keytool -genkeypair -storetype PKCS12 -keystore "$keystore" -alias artalized-release \
        -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=Artalized, O=Artalized" \
        -storepass:env ARTALIZED_ANDROID_KEYSTORE_PASSWORD \
        -keypass:env ARTALIZED_ANDROID_KEYSTORE_PASSWORD
    cat > "$env_file" <<EOF
export ARTALIZED_ANDROID_KEYSTORE_PATH='$keystore'
export ARTALIZED_ANDROID_KEYSTORE_PASSWORD='$ARTALIZED_ANDROID_KEYSTORE_PASSWORD'
export ARTALIZED_ANDROID_KEY_ALIAS='artalized-release'
export ARTALIZED_ANDROID_KEY_PASSWORD='$ARTALIZED_ANDROID_KEYSTORE_PASSWORD'
EOF
)
```

A PKCS12 keystore has one password, so the store and key passwords are the same value.

### Backing it up

Keep both files in the owner's password manager and a second copy offline. Back them up before the
first release that publishes an APK. Check a restored copy by comparing its fingerprint with the one
above:

```bash
source ~/.artalized-secrets/android-release.env
keytool -list -v -keystore ~/.artalized-secrets/artalized-android-release.p12 \
    -storepass:env ARTALIZED_ANDROID_KEYSTORE_PASSWORD | grep SHA256:
```

### Checking a published APK

```bash
"$ANDROID_HOME"/build-tools/<version>/apksigner verify --print-certs artalized_ui-<v>-android.apk
```

The certificate DN is `CN=Artalized, O=Artalized` and the SHA-256 digest is the fingerprint above,
printed without colons. `CN=Android Debug` means the APK was signed with a debug key and must not
be published.

## Verifying a build locally

Prove a built artifact runs before it is ever published:

```bash
mkdir -p .temp/verify-ui && tar -xzf dist/0.1.0+1/artalized_ui-0.1.0+1-linux-x64.tar.gz -C .temp/verify-ui
GOOGLE_CLIENT_SECRET=... python3 scripts/verify-ui-release-linux.py --tarball dist/0.1.0+1/artalized_ui-0.1.0+1-linux-x64.tar.gz

mkdir -p .temp/verify-web && tar -xzf dist/0.1.0+1/artalized_ui-0.1.0+1-web.tar.gz -C .temp/verify-web
python3 -m http.server 8901 --bind 127.0.0.1 --directory .temp/verify-web/web &
curl -sf http://127.0.0.1:8901/version.json
```

## Mobile artifacts

The Android APK is signed with the release key and installable directly from the downloads page;
the App Bundle is built for a future store upload. The iOS `.ipa` is unsigned and build-only. No
store listing or developer account is created by the release script.

## Installing a released version

- **Desktop (Linux/Windows/macOS)**: download the platform's archive from artalized.com, extract
  it, and run the executable inside.
- **Linux, from the client itself**: Check for updates in Settings downloads the archive, checks it
  against the signed manifest and installs it as described below.
- **Web**: extract the web archive and serve it from any static host. To update it, replace the files on
  that host.
- **Web, from the client itself**: Check for updates in Settings fetches the page's entry files past the
  browser cache and reloads. The host decides which version that gives. When it is still the old one,
  the dialog says that the host has not been updated and goes on to the server upgrade; it offers the
  reload again once the host serves another version or a newer release exists.
- **Android**: install the `.apk` from artalized.com.
- **Android, from the client itself**: Check for updates in Settings downloads the APK to the app's
  private storage, checks it against the signed manifest and opens the system installer, which asks
  the user and replaces the app in place. The first time, Android wants the user to allow Artalized
  to install apps; the client opens that setting. The upgrade needs the same
  [signing key](#android-release-signing-key) and a higher [build number](#client-versioning). It
  uses the `REQUEST_INSTALL_PACKAGES` permission, which a store can restrict.

### The installed Linux client

The client's updater and `scripts/install-ui-linux.sh` both install with
[install-version.sh](../linux/launcher/install-version.sh), which every Linux bundle carries in
`share/artalized-ui/`. The client is installed in `~/.local/opt/artalized-ui`, or in
`ARTALIZED_UI_PREFIX`:

| Path | Holds |
|---|---|
| `artalized_ui` | the launcher; the menu entry points at it |
| `versions/<version>+<build>/` | one bundle for each version |
| `current`, `previous` | links to the version to start and the one to go back to |
| `unproven` | the version that has not reported a start yet |

A new version goes beside the running one, and the first start is a trial. The client reports its
start after its first frame. When it exits before that, or does not report within 60 seconds
(`ARTALIZED_UI_START_TIMEOUT`), [launcher.sh](../linux/launcher/launcher.sh) goes back to the
previous version, and Check for updates there names the version that did not start. After a good
start only that version and the previous one are kept, and the launcher is replaced by the one the
new version carries.

A client that runs from an unpacked archive is copied in as the previous version, and the update
adds a menu entry. The unpacked copy stays as it is: start Artalized from the menu from then on.

`scripts/release-ui.py` refuses to package a Linux bundle without these scripts, and
`scripts/verify-ui-release-linux.py` starts the packaged client through them and fails when it does
not report its start.
