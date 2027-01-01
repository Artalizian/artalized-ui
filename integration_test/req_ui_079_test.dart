// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// REQ-UI-079 AC-001 to AC-005 — end-to-end coverage for the pipeline editor's
// one-click copy-into-workspace affordance.
//
// Driven through the REAL WebSocketPipelineEditorApiService (no `editorService`
// override is passed to ArtalizedApp) against a MockServer whose fixtures
// mirror `server/artalized_server/api.py`'s `_handle_pipeline_read`,
// `_handle_pipeline_write` and `_handle_workspace_browse` handlers exactly —
// a fake PipelineEditorApiService would pass whether or not the client
// actually reads the wire `code` field task-01 added, which is precisely the
// false-green this suite exists to rule out.
//
// This suite needs no live server (unlike req_ui_077_test.dart), so it does
// not use helpers/server_check.dart and never skips — it is part of the
// always-on regression net.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/fake_auth_client.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _testProject = Project(
  id: 'proj-1',
  name: 'Test Project',
  workspacePath: '/tmp/test-project',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _packConfig = 'reference:pipelines/example-fan-out-static.yaml';
const _copyTargetPath = '.artalized/pipelines/example-fan-out-static.yaml';

/// The open pipeline's name in the breadcrumb above the editor.
final _breadcrumbName = find.descendant(
  of: find.byType(WorkbenchBreadcrumbs),
  matching: find.text('example-fan-out-static'),
);

const _testPipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: _packConfig,
  status: 'registered',
);

const _packYaml = '''
pipeline:
  id: example-fan-out-static

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
''';

// The server's own wording, copied verbatim from `_handle_pipeline_write`
// (server/artalized_server/api.py) so the fixture — and the banner it drives
// — carry the real message rather than an invented one.
String _refusalMessage(String config, String pack) =>
    "Pipeline '$config' belongs to pack '$pack', which ships with the "
    'platform and is not editable in this project. Copy the pipeline into '
    '.artalized/pipelines/ and edit that copy instead.';

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

// Installs the mocked wire protocol for the editor's WebSocket calls.
// `workspaceFiles` and `writes` are captured from OUTSIDE this closure —
// `WebSocketPipelineEditorApiService._withAuth` opens a brand-new connection
// for every single call and closes it once answered, so state scoped to one
// connection would not survive across the read/write/browse sequence a
// single test drives.
void _installWsHandler(
  MockServer server, {
  required Map<String, String> workspaceFiles,
  required List<(String, String)> writes,
}) {
  server.respondToWebSocket('/', (session) async {
    try {
      while (true) {
        final msg = await session.receiveJson();
        switch (msg['type']) {
          case 'resume':
            session.sendJson({'type': 'auth_ok'});
            break;
          case 'pipeline.read':
            final config = msg['pipeline_config'] as String;
            final yaml = workspaceFiles[config];
            if (yaml == null) {
              session.sendJson({
                'type': 'error',
                'message': 'Pipeline file not found: $config',
              });
            } else {
              session.sendJson({
                'type': 'pipeline.read_ok',
                'workspace': msg['workspace'],
                'pipeline_config': config,
                'yaml': yaml,
              });
            }
            break;
          // REQ-UI-107: the copy flow now probes and copies the pack
          // pipeline's bindings; this pipeline ships none.
          case 'pipeline.bindings.copy_targets':
            session.sendJson({
              'type': 'pipeline.bindings.copy_targets',
              'pipeline_config': msg['pipeline_config'],
              'targets': <Map<String, dynamic>>[],
            });
            break;
          case 'pipeline.bindings.copy':
            session.sendJson({
              'type': 'pipeline.bindings.copy_ok',
              'pipeline_config': msg['pipeline_config'],
              'written': <String>[],
            });
            break;
          case 'pipeline.write':
            // Recorded regardless of outcome (mirrors task-04's fake
            // service): a refused write is still evidence a test compares
            // the eventual copy's bytes against (AC-002).
            final config = msg['pipeline_config'] as String;
            final yaml = msg['yaml'] as String;
            writes.add((config, yaml));
            final colon = config.indexOf(':');
            final pack = colon >= 0 ? config.substring(0, colon) : null;
            if (pack == 'reference') {
              session.sendJson({
                'type': 'pipeline.write_error',
                'code': 'pack_is_first_party',
                'message': _refusalMessage(config, pack!),
                'field': 'pipeline_config',
              });
            } else {
              workspaceFiles[config] = yaml;
              session.sendJson({
                'type': 'pipeline.write_ok',
                'workspace': msg['workspace'],
                'pipeline_config': config,
              });
            }
            break;
          case 'workspace.browse':
            final path = msg['path'] as String;
            final prefix = '$path/';
            final matches = workspaceFiles.keys
                .where((k) => !k.contains(':') && k.startsWith(prefix));
            if (matches.isEmpty) {
              // The realistic first run of this feature: no
              // `.artalized/pipelines` directory exists yet. The real
              // server answers this with its miss, not an empty listing
              // (see `_handle_workspace_browse`) — the client's probe must
              // tolerate this branch rather than only an empty entries list.
              session.sendJson({
                'type': 'error',
                'message': 'path is not a directory',
                'field': 'path',
              });
            } else {
              session.sendJson({
                'type': 'workspace.browse',
                'path': path,
                'entries': [
                  for (final key in matches)
                    {'name': key.substring(prefix.length), 'kind': 'file'},
                ],
              });
            }
            break;
          case 'review_pipeline':
            // Fired fire-and-forget after every successful save/copy; left
            // unanswered it would stall the socket the next call opens.
            session.sendJson({'type': 'review_pipeline', 'report': null});
            break;
          default:
            break;
        }
      }
    } on StateError {
      // Socket closed — the normal end of one `_withAuth` round-trip, or
      // test teardown.
    }
  });
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required Map<String, String> workspaceFiles,
  required List<(String, String)> writes,
}) async {
  final server = await MockServer.start();
  server.respondTo('/health', _okHealth);
  _installWsHandler(server, workspaceFiles: workspaceFiles, writes: writes);
  addTearDown(server.stop);

  await tester.pumpWidget(
    ArtalizedApp(
      runningPipelinesApiServiceFactory: () =>
          FakeRunningPipelinesApiService(),
      authClient: FakeAuthClient(),
      initialServerUrl: server.url,
      connectionPollInterval: const Duration(milliseconds: 200),
      connectionRequestTimeout: const Duration(seconds: 1),
      projectApiService:
          FakeProjectApiService(initialProjects: [_testProject]),
      pipelineApiService:
          FakePipelineApiService(initialPipelines: [_testPipeline]),
      pipelineOverviewApiServiceFactory: () => FakePipelineOverviewApiService(
        initialPipelines: [_testPipeline],
      ),
      incidentsApiServiceFactory: () => FakeIncidentsApiService(),
      // REQ-UI-079: deliberately no `editorService` override — the editor
      // must run on the real WebSocketPipelineEditorApiService so the `code`
      // propagation task-01 added is exercised over the wire.
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();
  await openProjectInShell(tester);
  await pumpUntil(
    tester,
    () =>
        find.byKey(ProjectOverviewTab.availableTileKey).evaluate().isNotEmpty,
    description: 'available pipeline tile',
  );
  await tester.tap(find.byKey(ProjectOverviewTab.availableTileKey));
  await tester.pumpAndSettle();
  await pumpUntil(
    tester,
    () => find.byKey(PipelineEditorScreen.canvasViewKey).evaluate().isNotEmpty,
    description: 'editor loaded',
    timeout: const Duration(seconds: 10),
  );
}

// The Save button is enabled as soon as a document is loaded regardless of
// [PipelineEditorController.dirty] (see `_buildBody`'s save IconButton), so
// no prior edit is needed to exercise a save attempt.
Future<void> _tap(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

// `WebSocketPipelineEditorApiService._withAuth` opens a real socket per
// call, and `_copyIntoWorkspace` chains up to three of them (browse, write,
// the fire-and-forget review) behind a single tap — real wall-clock work
// that can straddle `pumpAndSettle`'s frame-scheduling heuristic and make it
// return before the round trip lands (observed as flaky premature reads of
// `writes`). Waiting on the actual recorded side effect — the next entry
// landing in `writes` — is the reliable completion signal for every
// network-bound step below; purely local steps (a dialog Cancel, the
// dismiss button) need no such wait since they touch no socket.
Future<void> _waitForWriteCount(
  WidgetTester tester,
  List<(String, String)> writes,
  int count,
) =>
    pumpUntil(
      tester,
      () => writes.length >= count,
      description: '$count recorded pipeline.write attempt(s)',
    );

Future<void> _saveExpectingRefusal(
  WidgetTester tester,
  List<(String, String)> writes,
) async {
  final before = writes.length;
  await _tap(tester, PipelineEditorScreen.saveButtonKey);
  await _waitForWriteCount(tester, writes, before + 1);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // REQ-UI-082: WorkbenchShell persists per-project tab/geometry state
  // through real SharedPreferences by default -- unmocked, that store
  // is backed by an on-disk file that survives across separate
  // `flutter test` process invocations (and is shared by every test
  // file that happens to reuse a project id), so a tab left open by an
  // earlier run can silently restore into this one. Reset per test so
  // every project shell here starts from a clean slate.
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group(
    'REQ-UI-079: pipeline editor offers one-click copy into workspace',
    () {
      testWidgets(
        'AC-001: a refused save shows one actionable banner instead of the '
        'generic save-error banner',
        (tester) async {
          final workspaceFiles = <String, String>{_packConfig: _packYaml};
          final writes = <(String, String)>[];
          await _pumpEditor(
            tester,
            workspaceFiles: workspaceFiles,
            writes: writes,
          );

          await _saveExpectingRefusal(tester, writes);

          final bannerFinder =
              find.byKey(PipelineEditorScreen.firstPartyCopyBannerKey);
          expect(bannerFinder, findsOneWidget);
          expect(
            find.descendant(
              of: bannerFinder,
              matching: find.textContaining(
                _refusalMessage(_packConfig, 'reference'),
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(PipelineEditorScreen.copyIntoWorkspaceButtonKey),
            findsOneWidget,
          );
          expect(
            find.byKey(PipelineEditorScreen.saveErrorBannerKey),
            findsNothing,
            reason: 'exactly one banner must render, not two',
          );
        },
      );

      testWidgets(
        'AC-002: copying with no existing target writes the refused content '
        'unchanged and keeps the user on the editor',
        (tester) async {
          final workspaceFiles = <String, String>{_packConfig: _packYaml};
          final writes = <(String, String)>[];
          await _pumpEditor(
            tester,
            workspaceFiles: workspaceFiles,
            writes: writes,
          );

          await _saveExpectingRefusal(tester, writes);
          expect(writes, hasLength(1),
              reason: 'the refused attempt is recorded even though refused');
          final refusedYaml = writes.single.$2;

          await tester
              .tap(find.byKey(PipelineEditorScreen.copyIntoWorkspaceButtonKey));
          await tester.pumpAndSettle();
          await _waitForWriteCount(tester, writes, 2);

          expect(
            find.byKey(PipelineEditorScreen.overwriteConfirmDialogKey),
            findsNothing,
          );
          expect(writes, hasLength(2));
          expect(writes.last.$1, _copyTargetPath);
          expect(writes.last.$2, refusedYaml,
              reason: 'the copy must carry the editor\'s current content, '
                  'unchanged from what Save would have written');
          expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget,
              reason: 'the user never left the editor');
        },
      );

      testWidgets(
        'AC-003: an existing target prompts for overwrite confirmation; '
        'cancel writes nothing, confirm replaces it',
        (tester) async {
          final workspaceFiles = <String, String>{
            _packConfig: _packYaml,
            _copyTargetPath: 'pipeline:\n  id: pre-existing\n',
          };
          final writes = <(String, String)>[];
          await _pumpEditor(
            tester,
            workspaceFiles: workspaceFiles,
            writes: writes,
          );

          await _saveExpectingRefusal(tester, writes);
          await tester
              .tap(find.byKey(PipelineEditorScreen.copyIntoWorkspaceButtonKey));
          await tester.pumpAndSettle();
          // The browse probe (one socket round trip) precedes the dialog;
          // wait for the dialog itself rather than assuming pumpAndSettle
          // already covered that round trip.
          await pumpUntil(
            tester,
            () => find
                .byKey(PipelineEditorScreen.overwriteConfirmDialogKey)
                .evaluate()
                .isNotEmpty,
            description: 'overwrite confirmation dialog',
          );

          await tester.tap(find.byKey(PipelineEditorScreen.overwriteCancelKey));
          await tester.pumpAndSettle();

          expect(writes, hasLength(1),
              reason: 'cancelling the overwrite must write nothing');
          expect(
            workspaceFiles[_copyTargetPath],
            'pipeline:\n  id: pre-existing\n',
            reason: 'the seeded target must be untouched',
          );

          await tester
              .tap(find.byKey(PipelineEditorScreen.copyIntoWorkspaceButtonKey));
          await tester.pumpAndSettle();
          await pumpUntil(
            tester,
            () => find
                .byKey(PipelineEditorScreen.overwriteConfirmDialogKey)
                .evaluate()
                .isNotEmpty,
            description: 'overwrite confirmation dialog (retry)',
          );
          await tester.tap(find.byKey(PipelineEditorScreen.overwriteConfirmKey));
          await tester.pumpAndSettle();
          await _waitForWriteCount(tester, writes, 2);

          expect(writes, hasLength(2));
          expect(writes.last.$1, _copyTargetPath);
          expect(
            workspaceFiles[_copyTargetPath],
            isNot('pipeline:\n  id: pre-existing\n'),
            reason: 'confirming the overwrite must replace the seeded content',
          );
        },
      );

      testWidgets(
        'AC-004: after a successful copy the editor retargets to the '
        'workspace copy and a subsequent save lands there with no second '
        'refusal',
        (tester) async {
          final workspaceFiles = <String, String>{_packConfig: _packYaml};
          final writes = <(String, String)>[];
          await _pumpEditor(
            tester,
            workspaceFiles: workspaceFiles,
            writes: writes,
          );

          await _saveExpectingRefusal(tester, writes);
          await tester
              .tap(find.byKey(PipelineEditorScreen.copyIntoWorkspaceButtonKey));
          await tester.pumpAndSettle();
          await _waitForWriteCount(tester, writes, 2);
          // The server has the copy before the editor has its answer; the offer
          // goes away with the answer.
          await pumpUntil(
            tester,
            () => find
                .byKey(PipelineEditorScreen.firstPartyCopyBannerKey)
                .evaluate()
                .isEmpty,
            description: 'copy offer closed',
          );

          // The copy carries the pack pipeline's own name, so the breadcrumb
          // reads the same either way — the real evidence of the retarget is
          // where the NEXT save lands.
          expect(_breadcrumbName, findsOneWidget);

          await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
          await tester.pumpAndSettle();
          await _waitForWriteCount(tester, writes, 3);

          expect(writes.last.$1, _copyTargetPath);
          expect(
            find.byKey(PipelineEditorScreen.firstPartyCopyBannerKey),
            findsNothing,
            reason: 'the workspace copy is not a first-party pack address',
          );
        },
      );

      testWidgets(
        'AC-005: dismissing the offer writes nothing further and leaves the '
        'pack pipeline and the editor untouched',
        (tester) async {
          final workspaceFiles = <String, String>{_packConfig: _packYaml};
          final writes = <(String, String)>[];
          await _pumpEditor(
            tester,
            workspaceFiles: workspaceFiles,
            writes: writes,
          );

          await _saveExpectingRefusal(tester, writes);
          expect(writes, hasLength(1));

          await tester.tap(find.byKey(PipelineEditorScreen.copyOfferDismissKey));
          await tester.pumpAndSettle();

          expect(writes, hasLength(1),
              reason: 'dismiss must not write anything further');
          expect(
            workspaceFiles.containsKey(_copyTargetPath),
            isFalse,
            reason: 'no workspace copy is created by a dismiss',
          );
          expect(
            find.byKey(PipelineEditorScreen.firstPartyCopyBannerKey),
            findsNothing,
          );
          expect(
            _breadcrumbName,
            findsOneWidget,
            reason: 'the editor still shows the pack pipeline, unchanged',
          );
          expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);
        },
      );
    },
  );
}
