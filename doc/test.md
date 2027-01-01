# Testing the client

How the Artalized client is tested, what `scripts/check.sh` runs, and how the client stays
compatible with the platform it pins. The platform's own server, engine and API test setups are
documented in the platform repository's `doc/test.md`.

## What runs where

`scripts/check.sh` is the check. Run it by hand or from the opt-in pre-push hook;
`scripts/release.sh` runs it before every release. It stops at the first failing step.

GitHub runs the same script on every pull request and every push to `main`
([ci.yml](../.github/workflows/ci.yml)). One job runs steps 1 to 6 and `app_launch_test.dart`; eight
parallel jobs share the integration suite, because each file is a build of its own
(`scripts/check.sh --integration-only --shard K/8`). The workflow pins the Flutter version that
`pubspec.lock` was made with; change the two together.

| Suite | Command | `scripts/check.sh` step |
| --- | --- | --- |
| Static analysis | `dart analyze` | 1 |
| Widget and unit tests | `flutter test` | 2 (corpus tests skip there) |
| Tool tests (release, installer, MCP rig, pin, check and release scripts) | `uv run --no-project --with pytest --with websockets python -m pytest -q tools/tests` | 3 |
| Public API declaration | `python3 tools/platform_pin.py check-declaration` | 4 |
| Installed-platform checks | `python tools/platform_pin.py check-installed`, `sync-fixtures --check`, `pytest tools/tests/platform` | 5 (integration) |
| Corpus tests (parser, editor) | `flutter test test/pipeline_*_test.dart` with a platform corpus | 6 (integration) |
| Integration suite | `./run_integration_tests.sh` against `tools/platform_server.py start` | 7 (integration) |

```bash
scripts/check.sh                                   # every step
scripts/check.sh --no-integration                  # steps 1-4, no server, no platform package
scripts/check.sh --integration-only --shard 1/8    # the first eighth of step 7
scripts/check.sh integration_test/foo_test.dart    # every step, step 7 on the named files only
ARTALIZED_PLATFORM_DIST=../artalized/dist/artalized-0.1.0-py3-none-any.whl scripts/check.sh
```

`ARTALIZED_PLATFORM_DIST` installs a built platform distribution instead of the pinned index
release, for a platform release that is built but not yet published; `check-installed` still
refuses an install from a platform checkout. `ARTALIZED_CHECK_PORT` (default 8799) is the port of
the server step 7 starts.

### Pre-push hook

`scripts/install-hooks.sh` installs a pre-push hook that runs `scripts/check.sh`; nothing installs
it automatically. `ARTALIZED_PRE_PUSH_CHECK_ARGS=--no-integration git push` runs only the quick
steps, `git push --no-verify` skips the hook once, and `scripts/install-hooks.sh --uninstall`
removes it. The installer never overwrites or removes a pre-push hook it did not write.

## Platform pin

`platform-pin.json` declares the platform this client builds against:

- `public_api_major` -- the public add-on API major the client speaks. It must equal
  `kClientPublicApiMajor` in `lib/src/config/public_api_version.dart`
  (`python3 tools/platform_pin.py check-declaration`). A server serving another major is reported
  incompatible by the endpoint probe.
- `platform_package`, `platform_version`, `package_index` -- the published `artalized`
  distribution the integration tests install, from PyPI. `check-installed` refuses a
  copy installed from a local directory, so the tests never run against a platform checkout.
- `platform_repository` -- the public platform repository whose `v<platform_version>` tag is the
  pipeline corpus (below).

Moving to a new platform release is one commit: bump `platform_version` (and
`public_api_major` together with the Dart constant when the major changes), run
`tools/platform_pin.py sync-fixtures` against the newly installed package, and commit the updated
`integration_test/fixtures/`.

### Running the integration steps by hand

`scripts/check.sh` runs these; by hand they are:

```bash
uv venv --python ">=3.12.7" .temp/platform-venv
uv pip install --python .temp/platform-venv/bin/python \
  --index-url "$(python3 tools/platform_pin.py show package_index)" \
  --extra-index-url https://pypi.org/simple/ --index-strategy unsafe-best-match \
  "artalized==$(python3 tools/platform_pin.py show platform_version)" pytest websockets
export PATH="$PWD/.temp/platform-venv/bin:$PATH"
python tools/platform_pin.py check-installed
python tools/platform_pin.py sync-fixtures --check
python -m pytest -q tools/tests/platform
python tools/platform_server.py start        # no-auth server from the installed package
./run_integration_tests.sh
python tools/platform_server.py stop
```

`tools/platform_server.py start` refuses a port that is already in use (pass `--port`), keeps its
state under `.temp/platform-server/`, and records the port in `.artalized/dev.json`, which
`integration_test/helpers/live_server.dart` reads.

`run_integration_tests.sh` keeps the tests away from the computer they run on. Every file gets an
empty data directory and no session bus, so the tests neither read nor change the saved settings and
keyring of an installed client. Port 8765 answers as if no server runs there, unless
`.artalized/dev.json` names it: your own server would refuse the tests' fake sign-in, and the app
would sign out in the middle of a test (`integration_test/flutter_test_config.dart`).

### Wire fixtures

The fixtures under `integration_test/fixtures/` that the platform captures from its real server
handlers ship as package data of the `artalized` distribution
(`artalized_server.wire_fixtures`). The client keeps a copy for offline runs;
`tools/platform_pin.py sync-fixtures --check` fails when that copy differs from the installed
package of the pinned version. Fixtures the platform does not capture (for example
`discovery_document_wire.json`, `run_edge_kinds_wire.json` until the platform sends edge kinds, and
`run_fix_helper_wire.json` until the platform ships `runs.fix`) are the client's own. So are the ones with node groups:

- `run_groups_wire.json` is the `runs.dag` reply for a completed run of the reference pipeline
  `example-group`, with one nested group and three skipped nodes.

`pipeline_audit_wire.json` is one of those: its replies were captured by running the platform's own
pipeline audit and deep audit code over a seeded run history, with ids and clock times replaced by
stable ones. `deep_audit_wire.json` and `audit_patch_wire.json` are the platform's captures of the deep
audit and the audit patch verbs, copied before the pinned release ships them; `sync-fixtures` takes over
once that release is pinned. `test/audit_patch_models_test.dart` and
`test/audit_patch_screen_test.dart` read the second one.

`test/updates/fixtures/update_check_wire.json` is an exact copy of
`artalized_server/wire_fixtures/update_check_wire.json` of the platform (REQ-PLATFORM-081).
`test/updates/server_update_api_test.dart` reads every `update.check_ok` reply it finds in it.

## Platform corpus

The parser and editor tests check that every pipeline the platform ships parses and round-trips,
and the scenario tests replay the platform demo's scenario YAMLs. They read those files from a
corpus directory laid out like the platform tree (`packs/`, `packs-dist/`, `demo/pipelines/`):
`ARTALIZED_PLATFORM_CORPUS` when set, otherwise `.platform-corpus/` at the client root
(`test/support/platform_corpus.dart`). When neither exists, `scripts/check.sh` fetches the
platform repository's `demo/`, `packs/` and `packs-dist/` at the `v<platform_version>` tag into
`.platform-corpus/`; point the variable or a `.platform-corpus` symlink at a platform checkout to
use that instead. Without a corpus a plain `flutter test` skips those tests; with
`ARTALIZED_REQUIRE_PLATFORM_CORPUS=1` (set by `scripts/check.sh`) they never skip, so a corpus that
failed to check out fails them instead.

The corpus is data only: no server, engine or test code is taken from it.

---

## Rendering offscreen and simulating input

**Rule: nothing an agent or a script launches ever renders on the user's display.** Every Flutter
process that opens a window — `flutter test <file> -d linux`, `flutter run -d linux`,
`flutter drive`, or a bundle built under `build/` — runs on a private Xvfb display. Never start
one against the inherited `DISPLAY`, and never run `flutter run -d linux` from an agent session.
The only Flutter command that needs no display at all is `flutter test` without `-d`: widget and
unit tests render headless inside `flutter_tester`.

### Which command for which job

| Job | Command | Where it renders |
| --- | --- | --- |
| Widget and unit tests | `flutter test` | nowhere — headless |
| One integration test file | `scripts/offscreen-ui.sh exec — flutter test integration_test/<name>_test.dart -d linux` | a fresh private display, removed afterwards |
| The integration suite | `./run_integration_tests.sh` | `xvfb-run`, built in |
| Scenario suites (setup 2) | `./run_scenario_tests.sh [--with-server] <file>` | `xvfb-run`, built in |
| Agent verification through the MCP driver (setup 3) | `python3 tools/mcp/app_launcher.py launch` | `xvfb-run`, built in |
| Driving the real demo or server app with real input | `scripts/offscreen-ui.sh start` (below) | a private display, `:99` or the next free one |
| A human demo or sign-off | the agent hands the user `flutter run -d linux -t lib/main_demo.dart` and never runs it itself | the user's display, started by the user |

### Driving the app offscreen with real input

`scripts/offscreen-ui.sh` builds the app, starts it on a private display, and sends it real X
input events. Every subcommand targets the display `start` recorded, and refuses to touch the
inherited `DISPLAY`:

```bash
scripts/offscreen-ui.sh start                       # build lib/main_demo.dart, run it on :99 (or the next free display)
scripts/offscreen-ui.sh screenshot .temp/ui-01.png  # look before clicking
scripts/offscreen-ui.sh click 720 522               # "Sign in with Google" (fake auth in the demo build)
scripts/offscreen-ui.sh click 220 84                # the "Jump to run" search field
scripts/offscreen-ui.sh type "fan"                  # typed into the field under the pointer
scripts/offscreen-ui.sh key ctrl+a BackSpace        # any xdotool key names: Return, Escape, Tab, ctrl+s
scripts/offscreen-ui.sh screenshot .temp/ui-02.png
scripts/offscreen-ui.sh status                      # display, window, PID, and any URL the app tried to open
scripts/offscreen-ui.sh stop
```

- **Options for `start`.** `--entrypoint lib/main.dart` runs the real-server build; point it at a
  `--no-auth` server (`demo/launch.sh --no-auth --no-flutter` in a platform checkout), because OAuth sign-in hands off
  to a browser. `--no-build` reuses the existing bundle, and `--size WxH` changes the screen size
  (default `1920x1080`).
- **Coordinates.** There is no window manager, so the 1440x900 app window sits at `0,0` and window
  coordinates equal screen coordinates. Take a screenshot to find a target.
- **Keys go to the window under the pointer.** Click the field first, then `type` or `key`.
- **One-off commands.** `scripts/offscreen-ui.sh exec — <command>` runs any command on a fresh
  private display with the same isolated environment, and removes the display when it exits.

### The manual recipe, and why each part is there

This is what `scripts/offscreen-ui.sh start` does. Use the script; the recipe is here so the
reasons stay visible.

```bash
Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp &
( exec env -u WAYLAND_DISPLAY -u XMODIFIERS -u QT_IM_MODULE \
    DISPLAY=:99 GDK_BACKEND=x11 GTK_IM_MODULE=gtk-im-context-simple LIBGL_ALWAYS_SOFTWARE=1 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$PWD/.temp/offscreen-ui/no-session-bus" \
    XDG_CONFIG_HOME="$PWD/.temp/offscreen-ui/xdg-config" \
    XDG_DATA_DIRS="$PWD/.temp/offscreen-ui/xdg-data:/usr/local/share:/usr/share" \
    BROWSER="$PWD/.temp/offscreen-ui/shim/open-url" PATH="$PWD/.temp/offscreen-ui/shim:$PATH" \
    build/linux/x64/debug/bundle/artalized_ui ) &
DISPLAY=:99 xdotool mousemove 720 491 click 1
DISPLAY=:99 xdotool type --delay 40 "fan"
import -display :99 -window root .temp/shot.png
```

- **A display number from `:99` up.** `:0` and `:1` are where real desktop sessions live.
- **`GDK_BACKEND=x11` with `WAYLAND_DISPLAY` removed.** Otherwise GTK prefers Wayland and opens
  the window on the desktop, whatever `DISPLAY` says.
- **No input method.** The desktop exports `XMODIFIERS=@im=ibus`, which routes key events through
  the desktop session's ibus, so typed keys never reach the app. `gtk-im-context-simple` is GTK's
  built-in one.
- **No session bus, and every URL open logged instead of opened.** A link or OAuth hand-off would
  otherwise start the desktop's default browser, which hands the URL to the instance already
  running on the user's screen. `url_launcher` opens links through GIO, which reads the default
  handler from `mimeapps.list` and never runs `xdg-open`, so the script gives the app a private
  `XDG_CONFIG_HOME` whose `mimeapps.list` makes a logging shim the handler for `http`, `https`,
  `mailto` and `vscode`, puts the same shim first on `PATH` as `xdg-open` and the browser
  commands, and sets `DBUS_SESSION_BUS_ADDRESS` to a socket that does not exist (unsetting it is
  not enough: GLib then falls back to the desktop's bus and its portals). Each URL is appended to
  `.temp/offscreen-ui/opened-urls.log`; `start` and `exec` print that path, `start` clears the
  file, and `status` prints its contents, so a test can assert which URL the app opened.
- **`LIBGL_ALWAYS_SOFTWARE=1`.** Xvfb has no GPU.
- **`exec`, so `$!` is the app's PID.** `./app &` backgrounds a subshell; killing that
  PID leaves the app running, and the next launch stacks a second instance on top of it, with
  clicks and keys then landing in different instances.
- **A screen at least 1440 pixels wide.** The app opens a 1440x900 window. The `1280x1024` screen
  the `xvfb-run` runners use is fine for tests that never take a screenshot, but crops the right
  edge of one.

Real X input (XTEST) is deterministic on a private Xvfb display because there is no compositor or
window manager in the way. On the desktop it is not: whether a click or key reaches the app
depends on the host's compositor, which is one more reason never to drive the visible desktop.

### Which input mechanism for which build

| Build | Simulate input with | Notes |
| --- | --- | --- |
| Widget tests (`flutter test`) | `WidgetTester`: `tap`, `enterText`, `sendKeyEvent` | synthetic events, no display |
| `integration_test` files | `WidgetTester`, same API | run them offscreen as in the table above |
| `test_driver/mcp_app.dart` (`app_launcher.py`) | `tools/mcp/ui_driver.py tap` / `enter-text` | its driver extension's text entry emulation swallows real key events |
| `lib/main_demo.dart` and `lib/main.dart` bundles | `scripts/offscreen-ui.sh click` / `type` / `key` | real X events; neither entrypoint registers a driver extension |

A screenshot taken on the private display is reliable, because no compositor sits in between, and
is useful for finding coordinates or attaching to a report. It is still never the assertion: assert
on the widget tree, the driver, or `WidgetTester`, as the TRD's
[Flutter](https://github.com/Artalized/artalized/blob/master/doc/test.md) section requires.


---

## Setup 2a: Scenario-driven Flutter UI e2e validation

A Flutter `integration_test` suite (`integration_test/scenario_*_test.dart`, run by
`run_scenario_tests.sh`) that drives the same demo scenarios end to end against the live server,
reusing the same scenario definitions as setup 1. This validates the supervision layer that setup 1
deliberately excludes.

**What it drives, precisely.** The run itself goes over `helpers/scenario_driver.dart` — a raw
WebSocket client that speaks the same protocol as the app but bypasses the app's services and
screens — and the rendered-state assertions pump widgets (a `CanvasDagRenderer`, a
`DraftOutputPanel`, a `PipelineEditorController`) in isolation against that live run. That is the
right shape for the paths it covers — draft panel, connection recovery, editor mutations — and the
wrong shape for proving the app can drive a run at all, which is what setup 2b adds.

```text
   ┌─────────────────────────────────────────────────────────────┐
   │  flutter integration_test  (integration_test/…)            │
   │  driver taps widgets, reads rendered state                  │
   └───────────────────────────┬─────────────────────────────────┘
   reuses the SAME scenario      │  drives via UI:
   YAMLs (single source of       │   • trigger from launcher
   truth)                        │   • answer describe text-HITL
   ─────────────────────────►    │   • send "Approve" choice
                                 │   • answer review gate
                                 ▼
                       ┌────────────────────┐
                       │   Flutter UI app   │  (the supervision layer
                       │  launcher · canvas │   under test)
                       │  HITL · draft panel│
                       └─────────┬──────────┘
                                 │  WebSocket (same server API)
                                 ▼
                       ┌────────────────────┐
                       │   Artalized Server │  binding_profile: mock
                       │   + Pipeline Engine│
                       └────────────────────┘

   Assertions: what the UI RENDERS — canvas state transitions, draft panel,
   connection banner on disconnect, editor edge-removal/undo-redo,
   terminal states per scenario.
```

- **Validates:** the supervision UI reflects real runs.
- **Adds:** the live-run UI paths setup 1 cannot see (draft panel, connection recovery, editor
  mutations).
- **Blind to:** whether the real application can trigger a run and answer a HITL gate at all —
  `ScenarioDriver` does both on its behalf. That is setup 2b.

---

## Setup 2b: Full-stack UI-driven e2e (REQ-UI-057)

One `integration_test` file — `integration_test/scenario_full_stack_test.dart` — in which the
REAL application drives the run. `ArtalizedApp` is booted with its real WebSocket services (no fake
API services, no `ScenarioDriver` on the run path) against the same live `--no-auth`,
`binding_profile: mock` server, and every action goes through the widgets a human uses.

```text
   ┌─────────────────────────────────────────────────────────────┐
   │  scenario_full_stack_test.dart                              │
   │  helpers/full_stack_ui_driver.dart                          │
   └───────────────────────────┬─────────────────────────────────┘
   reads the SAME happy_path     │  drives the REAL app:
   YAML as setup 1, via          │   • projects → overview → launcher
   helpers/scenario_loader.dart  │   • enter declared inputs, tap Run
   ─────────────────────────►    │   • answer describe / approve / review
                                 │     in the node-thread widgets
                                 │   • READ node state off the monitor
                                 ▼     screen's own DagNodeWidgets
                       ┌────────────────────┐
                       │  ArtalizedApp      │  real WebSocket services
                       │  launcher · monitor│  real screens, no fakes
                       │  node thread (HITL)│
                       └─────────┬──────────┘
                                 │  WebSocket (the app's own client)
                                 ▼
                       ┌────────────────────┐
                       │   Artalized Server │  binding_profile: mock
                       │   + Pipeline Engine│
                       └────────────────────┘

   Assertions: the run reaches `completed` in BOTH the server run store
   (queried over the API) and the monitor view the app rendered.
```

- **Validates:** that the whole stack works when the app is the thing driving it — the launcher
  triggers, the HITL widgets resume the run, and the monitor reflects it through to a terminal
  state.
- **Distinct from setup 2a:** nothing is hand-pumped in isolation and no raw WebSocket client
  stands in for the app. The superseded `ScenarioDriver`-based `happy_path` coverage was removed
  when this landed rather than left duplicated.
- **Skips gracefully** when no server is reachable (`helpers/server_check.dart`), so the ordinary
  `flutter test integration_test` suite stays green without one.

### Running it

```bash
# One command: launch the mock-profile server, run, assert, tear down. Exit 0 / 1.
./run_scenario_tests.sh --with-server integration_test/scenario_full_stack_test.dart

# Or against a server you already started
(cd "$ARTALIZED_PLATFORM_DIR" && ./demo/launch.sh --no-auth --no-flutter)
./run_scenario_tests.sh integration_test/scenario_full_stack_test.dart
```

`--with-server` extends the existing runner rather than adding a second one: it wraps the same
Xvfb / per-file `flutter test -d linux` invocation with a server launch and an `EXIT`-trap
teardown, so a passing run exits 0 and a failing run exits 1 with the server stopped either way.

> **Why `scripts/check.sh` does not run it.** `--with-server` starts the platform demo from a
> platform checkout, while `scripts/check.sh` tests against the installed published package only.
> The runner is hermetic and exits 0 or 1, so it can be added as a check step the day the demo
> server can be started from the installed package.

### Real-server check of the Agent Watchdog repair-run drill-down (REQ-UI-116)

`test/monitor/req_ui_116_live_server_test.dart` drives the run monitor's own WebSocket service and
controller against a real server that already ran the reference `example-watchdog-repair` pipeline:
the failed `deploy` node lists its repair run, opening it shows the repair pipeline's `begin` and
`patch` nodes. It skips unless four `REQ_UI_116_*` variables name that server, so the ordinary
`flutter test` stays green without one. `server/tests/serve_repair_run_for_ui.py` in a platform checkout
starts the server, runs the pipeline and prints the variables. Run the first command in the platform
checkout and the second in this repository:

```bash
(cd server && uv run --frozen --offline python -m tests.serve_repair_run_for_ui <empty scratch dir>) > serve.out &
# once serve.out holds the four REQ_UI_116_* lines:
env $(cat <platform checkout>/serve.out | xargs) flutter test test/monitor/req_ui_116_live_server_test.dart
```

Stop the server with SIGINT when done.

---

## Setup 3: MCP-driven runtime verification

A **dynamic** channel into a live app: an agent (or a script) connects to the running Flutter
client over the Model Context Protocol, reads the widget tree, acts on it, and asserts what
rendered. Where setups 1 and 2 run flows someone already wrote down, this one explores an app that
is running right now — tap a widget nobody anticipated, read the result back — which is what
per-requirement UI sign-off needs.

The MCP server is the Dart SDK's own (`dart mcp-server`, declared in `.mcp.json`).

```text
   ┌─────────────────────────────────────────────────────────────┐
   │  agent / script                                             │
   │  tools/mcp/ui_driver.py                                     │
   └───────────────────────────┬─────────────────────────────────┘
                               │  MCP over stdio
                               ▼
                     ┌────────────────────┐
                     │  dart mcp-server   │   widget_inspector · flutter_driver_command
                     └─────────┬──────────┘   hot_reload · get_runtime_errors
                               │  Dart Tooling Daemon
                               ▼
                     ┌────────────────────┐
                     │  Flutter UI app    │   test_driver/mcp_app.dart
                     │  under Xvfb        │   (driver extension enabled)
                     └─────────┬──────────┘
                               │  fakes by default
                               │  real server on --target server
                               ▼
                     ┌────────────────────┐
                     │  Artalized Server  │   (opt-in)
                     └────────────────────┘

   Assertions: the widget tree, get_text, driver waitFor. Never pixels.
```

### Running it

```bash
# One-shot end-to-end check (launch, drive, assert, tear down); 0/1 exit code
./run_mcp_tests.sh

# Same check against a real server; needs one running (see "The two targets" below)
./run_mcp_tests.sh --target server

# Interactive session: launch, explore, then stop
python3 tools/mcp/app_launcher.py launch          # add --target server for the real stack
python3 tools/mcp/ui_driver.py visible-keys
python3 tools/mcp/ui_driver.py tap --key login-button
python3 tools/mcp/ui_driver.py text --in-key pipeline-overview-available-header
python3 tools/mcp/app_launcher.py stop
```

The app runs headless under the same Xvfb recipe as `run_integration_tests.sh`, so no display
and no attached user session are needed. The runner is also registered as the VS Code task
"Artalized: Run Flutter UI MCP-driven verification", alongside its two sibling runners.

### The two targets

The `demo` and `server` variants reach a rendered state by different routes, so the runner asserts
different things against each. The difference is not cosmetic: the login button is tappable in one
and a dead end in the other.

| | `--target demo` (default) | `--target server` |
| --- | --- | --- |
| **Backed by** | in-memory fakes (`buildDemoApp()`) | a real Artalized server (`buildServerApp()`) |
| **Prerequisite** | none | a reachable no-auth server |
| **Gets past auth via** | tapping `login-button` (fake auth client) | the server's own anonymous session — no tap |
| **Asserts** | two taps navigate two screens; `Available pipelines` reads back | the workbench rendered (the rail, or the no-project workbench) and the connection reached `connected`; the rail's `Overview` label reads back |
| **No suitable server** | unaffected | skips gracefully, exits 0 |

Tapping `login-button` under `--target server` would start a browser OAuth round trip, which an
unattended headless run cannot complete — which is why that target asserts the anonymous-session
path instead. Start a suitable server with `demo/launch.sh --no-auth --no-flutter` in a platform checkout. Skipping
when no suitable server is reachable is the same convention the real-server cases in
`integration_test/scenario_*_test.dart` follow.

"Suitable" means no-auth, not merely alive. The runner reads the server's own pre-authentication
discovery document (`GET /api`, `authentication.connection`) before it builds and launches the
app, and skips when the reachable server authenticates connections (`dev-identities` or
`google-oauth`) — those modes strand the app on the login screen, which is a missing prerequisite
rather than a UI regression. Liveness alone would not do: every server answers `/health` whatever
its authentication mode.

### Three things that will otherwise cost an hour

- **The inspector shows more than the driver can reach.** `widget_inspector` returns the whole
  widget tree, including subtrees behind an `Offstage` boundary; the driver's finders only see
  what is on stage. Use `visible-keys` to get the reachable set, not `keys`.
- **A finder that matches nothing does not fail fast.** The driver re-tests its condition on the
  next frame, and an idle desktop app produces no frames, so an unmatched finder blocks until its
  timeout. Every helper in `ui_driver.py` passes an explicit timeout and raises on expiry, so this
  surfaces as an error rather than a hang.
- **This launcher's app ignores your keyboard, by design.** `app_launcher.py` uses the
  driver-enabled entrypoint, whose text entry emulation swallows real hardware key events in every
  text field — while `enter-text` keeps working. Never hand this build to a human for a demo or
  sign-off: give the user `flutter run -d linux -t lib/main_demo.dart` to run themselves. An agent
  that needs real keyboard input drives that entrypoint offscreen with `scripts/offscreen-ui.sh`
  (see [Rendering offscreen and simulating input](#rendering-offscreen-and-simulating-input)).
  Symptom and fix: [troubleshoot.md](troubleshoot.md).


### `scroll-into-view` and lazily-built lists

The Available pipelines list (`ListView.builder` / `ReorderableListView.builder` in
`PipelinesTable`) only mounts the rows inside the viewport plus its cache extent. flutter_driver's
`scrollIntoView` resolves its finder against *mounted* elements before it calls
`Scrollable.ensureVisible`, so for a row further down the list the finder never matches and the
command waits out its timeout (REQ-BUG-007). The fix is in the driver client, not the app: widening
`cacheExtent` or shrink-wrapping the list would only hide the cause.

`ui_driver.py scroll-into-view` therefore behaves like `WidgetTester.scrollUntilVisible`:

- A row that is already mounted takes the fast path: one short probe, then the plain
  `scrollIntoView`, with no drags.
- Otherwise it drags a scrollable in 300 px steps until the row mounts, forward first and then back,
  stopping at each end of the list. By default it tries every keyed `ListView`, `ReorderableListView`,
  `GridView`, `CustomScrollView` and `SingleChildScrollView` in the widget tree; pass
  `--within-key KEY` to name the list explicitly.
- The search is bounded by `--timeout-ms` and a pass cap. A key that matches nothing fails with an
  explicit "never mounted" error, and that is still a `Fail` for the demo step, never a pass.

`tools/mcp/verify_ui_drive.py --target demo` exercises all three cases against the real demo list.


---

## Setup 3b: Payload-fidelity harness

Setup 3 proves the MCP channel can drive the live app and read rendered state back — but it never
checks that state against anything but a literal the test itself supplies. `scenario_full_stack_test.dart`
(setup 2b) goes further, driving the real app against a real mock-profile server, but it asserts
terminal run/canvas state (did the run reach `completed`, did the expected screen render), never
the rendered node output *text* against the raw `runs.get` payload for that same run. Neither setup
closes the specific gap this one exists for: does the label and output the monitor renders for a
node match what the server's own reply for that run actually says?

That gap is not hypothetical. The monitor's node-detail pane looks output up by the **DAG node
id**, while the server's `node_runs` rows address output by `short_id or node_id` and carry the
display label separately as `node_name` — two different addressing schemes for the same node that
happen to agree in the common case and silently disagree when they don't. A mocked
`integration_test` fixture cannot catch that: the fixture *is* the thing that would have to drift
to expose the bug, and nothing forces it to track the real wire shape. `tools/mcp/verify_ui_payload.py`
closes it by removing the fixture from the loop entirely — it seeds a real run on a real server,
fetches that run's actual `runs.get` / `runs.dag` reply, drives the real app to that run's monitor,
and asserts the rendered label and output against the fetched payload, never against a literal
string in the harness itself.

It reuses setup 3's own scaffolding rather than starting a third convention: the same
`app_launcher.py` launch/teardown (including its headless recipe — `xvfb-run -a -s "-screen 0
1280x1024x24"` plus `LIBGL_ALWAYS_SOFTWARE=1`, unchanged from setup 3), the same `ui_driver.py`
MCP driver, the same `--target server` reachability probe. Its prerequisites are therefore the
same as setup 3's `--target server` case — a reachable `--no-auth` mock-profile server with the
demo workspace already registered (`demo/launch.sh --no-auth --no-flutter` in a platform checkout, or `--with-server`
below to have the harness bring one up itself) — plus the phase setup 3 has no notion of at all:
seed a run, fetch its payload, placed before the drive phase and reconciled against what gets
rendered afterward. The seeding itself is done by importing the coroutines from
`demo/scripts/trigger_and_watch.py`
(`Connection`, `authenticate`, `resolve_pipeline_id`, `trigger_run`) rather than opening a second
raw WebSocket client convention; that script is also runnable standalone as a small CLI to trigger
a registered pipeline and watch its run-scoped state to a terminal outcome or a HITL gate, which is
useful on its own when debugging a run outside the harness.

### Running it

```bash
# One command: bootstrap the server, seed a run, drive the app, assert, tear down
python3 tools/mcp/verify_ui_payload.py --with-server

# Against a server already running
(cd "$ARTALIZED_PLATFORM_DIR" && ./demo/launch.sh --no-auth --no-flutter)
python3 tools/mcp/verify_ui_payload.py
```

Without `--with-server` and no reachable no-auth server, it prints a `SKIP` line naming the
`demo/launch.sh --no-auth --no-flutter` in a platform checkout command and exits 0 — a missing prerequisite is a skip,
not a failure, the same convention setup 3 uses. Any assertion or driver failure exits 1 with a
`FAILED: <detail>` line on stderr naming the diverging field and printing both the payload value
and the rendered value.

The app opens the recorded or home project on launch (REQ-UI-120), so the drive phase switches to the
seeded project from the Projects page (`workbench-rail-projects`, then
`projects-page-open-<project id>`) before opening the Overview.

It seeds `demo/pipelines/development.yaml` under `binding_profile: mock` — the only pipeline in
the repository carrying both an `agent` node and a `script` node under a mock binding — answers its
first HITL gate, and asserts the `analyse` (agent) and `validate` (script) nodes once both
complete. It is a local/manual verification tool, not a step of `scripts/check.sh`, because it
seeds and drives a live app against a platform demo server. The 0/non-zero exit contract is still
honoured, so it can become a check step later.

---

## How the setups relate

All three e2e suites consume the same scenario YAMLs and hit the same backend, so a behavioural
change is caught at every layer and they cannot drift apart. This directly supports the
"Single Source of Truth per Concern" technical principle.

```text
            ┌──────────────────────────────────────────────┐
            │   Scenario YAMLs  (single source of truth)   │
            │   happy_path · review_reject · validation_fail│
            └──────┬────────────────┬───────────────┬──────┘
                   │                │               │
     consumed by   │                │               │  consumed by (REQ-UI-057)
                   ▼                ▼               ▼
      ┌──────────────────┐  ┌────────────────┐  ┌────────────────────┐
      │ 1. API e2e runner│  │ 2a. UI e2e     │  │ 2b. Full-stack e2e │
      │ (engine via WS)  │  │ (ScenarioDriver│  │ (REAL app → WS)    │
      │                  │  │  + pumped      │  │                    │
      │                  │  │  widgets)      │  │                    │
      └────────┬─────────┘  └───────┬────────┘  └─────────┬──────────┘
               └────────────────────┼─────────────────────┘
                                    ▼
                          ┌────────────────────┐
                          │ Same server + mock │  ← one backend for all three,
                          │ pipeline engine    │    so the layers can't drift
                          └────────────────────┘
```

The design intent, layer by layer:

| Layer | Drives | Answers |
| --- | --- | --- |
| UI widget tests (`flutter test`, fakes) | widgets, mocked server | does the screen render and behave correctly for a given payload? |
| Engine-runtime e2e ([REQ-PIPELINE-052]) | the engine, in-process | does a whole pipeline run to completion through the real runner and bindings? |
| Setup 1 (REQ-PIPELINE-044) | the server API, headlessly | does server + engine execute the scenario correctly with no UI attached? |
| Setup 2a | a raw WS client, plus widgets pumped in isolation | do the live-run UI surfaces render correctly against a real run? |
| Setup 2b (REQ-UI-057) | the real application | can the app itself trigger a run, answer its HITL gates, and reflect it to a terminal state? |
| Setup 3b | the real application, against a seeded run's real payload | does the rendered node label/output match what the server's `runs.get` / `runs.dag` reply for that run actually says? |

Setup 1 excludes the UI on purpose (per the "UI as Optional Supervision" product pillar — the
engine must be validated without a UI dependency), and REQ-PIPELINE-052 owns the engine layer
below it. Setup 2a and 2b fill the supervision gap from opposite ends: 2a proves each UI surface
against a live run, 2b proves the stitched UI-to-engine path only the manual demo covered before.
All of them reuse setup 1's scenario definitions so the layers stay in lockstep.

### Where setup 3 fits

**Setup 3 supplements the `integration_test` suite; it does not replace it.** They answer
different questions and are wrong substitutes for each other:

| | `integration_test` (setups 1–2) | MCP-driven (setup 3) |
| --- | --- | --- |
| **Question it answers** | "does the behaviour we already specified still work?" | "does what this requirement claims actually render, right now?" |
| **Written** | ahead of time, compiled into the suite | at verification time, against the live app |
| **Runs** | on every change, as a gate | per requirement, during demo/sign-off, and when debugging |
| **Scope** | fixed set of flows | whatever the app currently shows |
| **Outlives the run** | yes — it is the regression net | no — it is evidence for one sign-off |

The selection rule:

- **Adding or changing user-observable UI behaviour** — write an `integration_test`. That
  obligation is unchanged: the TRD's integration-first rule still governs, and MCP verification is
  never an excuse to skip it. The compiled test is what stops the behaviour regressing next month.
- **Signing off a requirement, or debugging "it passes but the app is wrong"** — drive it over
  MCP. A mocked suite goes green against a fixture whose wire shape has drifted; a live app driven
  against a real server does not.

The two also reinforce each other in one specific way: an MCP session is the cheapest way to find
the widget keys and the real rendered strings that a new `integration_test` should assert on, and
a defect found through MCP exploration should end up as a compiled test so it stays found.
