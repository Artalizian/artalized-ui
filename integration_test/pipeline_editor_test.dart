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

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/fake_auth_client.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _testProject = Project(
  id: 'proj-1',
  name: 'Editor Project',
  workspacePath: '/tmp/test-editor',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _testPipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: '.artalized/pipelines/development.yaml',
  status: 'registered',
);

// Use explicit uuid+name fields so the parser does not trigger a migration
// (which would rewrite node keys and invalidate the EditorDagCanvas.nodeKey
// lookups below).
const _sampleYaml = '''
pipeline:
  id: dev-pipeline

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    build:
      uuid: build
      name: 'Agent #2'
      type: agent
      skill: build
      input: start.output
    deploy:
      uuid: deploy
      name: 'Script #3'
      type: script
      script: deploy.sh
      input: build.output
''';

// Fake editor API service that tracks read/write/review calls.
class _FakeEditorApiService implements PipelineEditorApiService {

  @override
  Future<List<BindingCopyTarget>> bindingCopyTargets(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <BindingCopyTarget>[];

  @override
  Future<List<String>> copyBindings(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <String>[];
  String stored = _sampleYaml;
  int readCount = 0;
  int writeCount = 0;
  int reviewCount = 0;
  String? lastWrittenYaml;
  ReviewReport? nextReviewReport;

  // Models returned by readArtializedModels (empty map = no config).
  Map<String, String> modelsFixture = {};

  // Fake workspace tree used by browseWorkspace (keyed by path).
  Map<String, WorkspaceBrowseResult> browseFixtures = {};

  @override
  Future<PipelineReadResult> readPipeline(
      String workspace, String pipelineConfig) async {
    readCount++;
    return PipelineReadResult(yaml: stored);
  }

  @override
  Future<String?> writePipeline(
      String workspace, String pipelineConfig, String yaml) async {
    writeCount++;
    lastWrittenYaml = yaml;
    stored = yaml;
    return null;
  }

  // REQ-PIPELINE-071 AC-011: on-demand stub run -- not exercised by this
  // fixture's tests, so a null report is sufficient.
  @override
  Future<StubRunReport?> stubRunPipeline(
          String workspace, String pipelineConfig) async =>
      null;

  @override
  Future<PipelineValidationResult> validatePipeline(
          String workspace, String pipelineConfig, String yaml) async =>
      const PipelineValidationResult(valid: true);

  @override
  Future<ReviewReport?> reviewPipeline(
      String workspace, String pipelineConfig) async {
    reviewCount++;
    return nextReviewReport;
  }

  @override
  Future<WorkspaceBrowseResult> browseWorkspace(
      String projectId, String path) async {
    if (browseFixtures.containsKey(path)) {
      return browseFixtures[path]!;
    }
    return WorkspaceBrowseResult(path: path, entries: const []);
  }

  @override
  Future<Map<String, String>> readArtializedModels(String workspace) async =>
      modelsFixture;

  @override
  Future<Map<String, String>> readArtializedConfigKeys(String workspace) async =>
      const {};

  @override
  Future<List<ContractInfo>> readWorkspaceContracts(String workspace) async =>
      const [];
}

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

/// The property panel scrolls, and its lower sections start below the fold.
Future<void> _tapScrolledIntoView(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

Future<void> _navigateToEditor(WidgetTester tester) async {
  // Log in.
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();

  // Tap project tile.
  await openProjectInShell(tester);

  // Wait for the pipeline overview's available list to populate.
  await pumpUntil(
    tester,
    () => find
        .byKey(ProjectOverviewTab.availableTileKey)
        .evaluate()
        .isNotEmpty,
    description: 'available pipeline tile',
  );

  // REQ-UI-041 AC-001: tapping the available tile opens the editor.
  await tester.tap(find.byKey(ProjectOverviewTab.availableTileKey));
  await tester.pumpAndSettle();

  // Wait for editor to finish loading.
  await pumpUntil(
    tester,
    () =>
        find.byKey(PipelineEditorScreen.canvasViewKey).evaluate().isNotEmpty ||
        find.byKey(PipelineEditorScreen.yamlViewKey).evaluate().isNotEmpty,
    description: 'editor loaded',
    timeout: const Duration(seconds: 10),
  );
}

// REQ-UI-033 AC-005: same navigation path as [_navigateToEditor], but for a
// pipeline whose YAML fails to parse (e.g. a `type: hitl` node) -- neither
// the canvas nor the YAML view ever renders in that case, so this waits for
// the registration-error surface instead.
Future<void> _navigateToEditorExpectingParseError(WidgetTester tester) async {
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();

  await openProjectInShell(tester);

  await pumpUntil(
    tester,
    () => find
        .byKey(ProjectOverviewTab.availableTileKey)
        .evaluate()
        .isNotEmpty,
    description: 'available pipeline tile',
  );

  await tester.tap(find.byKey(ProjectOverviewTab.availableTileKey));
  await tester.pumpAndSettle();

  await pumpUntil(
    tester,
    () => find.byKey(PipelineEditorScreen.parseErrorKey).evaluate().isNotEmpty,
    description: 'parse error surfaced',
    timeout: const Duration(seconds: 10),
  );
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

  group('PipelineEditorScreen integration', () {
    testWidgets(
      'full editor flow: load, select node, edit property, toggle views, save',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
          runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Verify: canvas view rendered with nodes (AC-001).
        expect(
          find.byKey(PipelineEditorScreen.canvasViewKey),
          findsOneWidget,
        );
        expect(
          find.byKey(EditorDagCanvas.nodeKey('start')),
          findsOneWidget,
        );
        expect(
          find.byKey(EditorDagCanvas.nodeKey('build')),
          findsOneWidget,
        );
        expect(
          find.byKey(EditorDagCanvas.nodeKey('deploy')),
          findsOneWidget,
        );
        expect(fakeEditor.readCount, 1);

        // Tap a node to open property panel (AC-003).
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        // REQ-UI-092: the Contract field lives on the right panel's own
        // Contract tab now, not alongside the other properties -- switch to
        // it before checking/editing the contract value.
        await tester.tap(find.byKey(EditorRightPanel.contractTabKey));
        await tester.pumpAndSettle();

        // Verify Contract field populated with 'build'.
        expect(find.text('build'), findsWidgets); // node id + contract value

        // Edit the contract field in the property panel. The former 'Skill'
        // field was renamed to 'Contract' by the editor/server schema
        // alignment (REQ-UI-026); a agent node's editable text field is
        // now labelled 'Contract'.
        final contractField = find.widgetWithText(TextField, 'Contract');
        expect(contractField, findsOneWidget);
        await tester.enterText(contractField, 'new-skill');
        await tester.pump();

        // Toggle to YAML view (AC-005).
        await tester.tap(find.byKey(PipelineEditorScreen.toggleKey));
        await tester.pumpAndSettle();
        expect(
          find.byKey(PipelineEditorScreen.yamlViewKey),
          findsOneWidget,
        );

        // Toggle back to canvas view (AC-007).
        // Tap the 'Canvas' segment label explicitly: the SegmentedButton center
        // falls on the YAML segment boundary so tapping the key alone is not
        // reliable for re-selecting Canvas when YAML is already selected.
        await tester.tap(find.text('Canvas'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(PipelineEditorScreen.canvasViewKey),
          findsOneWidget,
        );
        // Nodes still present after round-trip.
        expect(
          find.byKey(EditorDagCanvas.nodeKey('start')),
          findsOneWidget,
        );

        // Save (AC-008).
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeEditor.writeCount, 1);
        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(fakeEditor.lastWrittenYaml, contains('new-skill'));
      },
    );

    // REQ-UI-021 AC-001/AC-004: tapping empty canvas space deselects the
    // active node and collapses the property panel. Exercises the
    // PipelineEditorScreen end-to-end on the integration_test target.
    testWidgets(
      'tap on empty canvas clears node selection and collapses property panel',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Pre-condition: canvas rendered, no property panel yet.
        expect(find.byKey(EditorDagCanvas.canvasKey), findsOneWidget);
        expect(find.byKey(NodePropertyPanel.panelKey), findsNothing);

        // Tap a node — property panel opens.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        // Tap empty canvas in the gap between 'start' and 'build'. The
        // canvas-level GestureDetector's onTap fires only when no per-node
        // detector claimed the tap, so picking a point strictly between
        // two node rects guarantees an empty-space hit.
        final startRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('start')));
        final buildRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('build')));
        final emptyPoint = Offset(
          startRect.center.dx,
          (startRect.bottom + buildRect.top) / 2,
        );
        await tester.tapAt(emptyPoint);
        await tester.pumpAndSettle();

        // Property panel is no longer rendered.
        expect(find.byKey(NodePropertyPanel.panelKey), findsNothing);

        // Tapping the same node again selects it (no toggle-off regression
        // — the controller's setSelectedNode no-ops on equal id but here we
        // are coming from a cleared selection, so the panel returns).
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);
      },
    );

    // REQ-UI-021 Bug #1 regression: the prior integration test used
    // tester.tapAt (synthetic, zero-jitter), which masked an editor-mode
    // gesture-arena starvation. This test drives a real mouse click with
    // natural sub-slop jitter so the failure path reproduces in CI.
    testWidgets(
      'jittery mouse tap on empty canvas clears node selection (REQ-UI-021 Bug #1)',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        expect(find.byKey(EditorDagCanvas.canvasKey), findsOneWidget);
        expect(find.byKey(NodePropertyPanel.panelKey), findsNothing);

        // Select 'build' via a jittery mouse tap. This exercises the same
        // per-node detector path that real clicks hit.
        Future<void> jitteryMouseTap(Offset point) async {
          final TestGesture gesture =
              await tester.startGesture(point, kind: PointerDeviceKind.mouse);
          await tester.pump();
          await gesture.moveBy(const Offset(2, 1));
          await tester.pump();
          await gesture.moveBy(const Offset(-1, 1));
          await tester.pump();
          await gesture.up();
          await tester.pumpAndSettle();
        }

        await jitteryMouseTap(
          tester.getCenter(find.byKey(EditorDagCanvas.nodeKey('build'))),
        );
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget,
            reason: 'Jittery tap on a node must still select it.');

        // Now the bug path: jittery mouse tap on empty canvas. Without the
        // fix the InteractiveViewer's scale recognizer wins the arena and
        // onTapEmptyCanvas never fires.
        final startRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('start')));
        final buildRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('build')));
        final emptyPoint = Offset(
          startRect.center.dx,
          (startRect.bottom + buildRect.top) / 2,
        );

        await jitteryMouseTap(emptyPoint);

        expect(find.byKey(NodePropertyPanel.panelKey), findsNothing,
            reason:
                'Jittery mouse tap on empty canvas must clear the selection '
                'and collapse the property panel (REQ-UI-021 Bug #1).');
      },
    );

    // REQ-UI-017 AC-006: end-to-end right-click → menu → insert flow on the
    // web build target via the integration_test harness.
    testWidgets(
      'right-click empty canvas inserts a node end-to-end (REQ-UI-017)',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
          runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Sanity: canvas view rendered with the seed nodes.
        expect(find.byKey(EditorDagCanvas.canvasKey), findsOneWidget);
        final initialNodeCount = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key as ValueKey<String>).value.startsWith('editor-node-') &&
                  // Exclude the REQ-UI-018 drag-handle wrapper, whose
                  // `editor-node-drag-<id>` key shares the card prefix —
                  // counting it doubles every node.
                  !(w.key as ValueKey<String>)
                      .value
                      .startsWith('editor-node-drag-'),
            )
            .evaluate()
            .length;

        // Pick an empty-canvas point: the vertical gap between the seed
        // 'start' and 'build' nodes.
        final startRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('start')));
        final buildRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('build')));
        final emptyPoint = Offset(
          startRect.center.dx,
          (startRect.bottom + buildRect.top) / 2,
        );

        // Right-click via secondary mouse button.
        final TestGesture gesture = await tester.startGesture(
          emptyPoint,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();

        // Menu opened — pick the Agent entry.
        final agentItem = find.byKey(
          EditorDagCanvas.contextMenuItemKey(DagNodeKind.agent),
        );
        expect(agentItem, findsOneWidget);
        await tester.tap(agentItem);
        await tester.pumpAndSettle();

        // A new node tile was added.
        final afterNodeCount = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key as ValueKey<String>).value.startsWith('editor-node-') &&
                  // Exclude the REQ-UI-018 drag-handle wrapper, whose
                  // `editor-node-drag-<id>` key shares the card prefix —
                  // counting it doubles every node.
                  !(w.key as ValueKey<String>)
                      .value
                      .startsWith('editor-node-drag-'),
            )
            .evaluate()
            .length;
        expect(afterNodeCount, initialNodeCount + 1);

        // Save and verify the new node ends up in the persisted YAML.
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeEditor.lastWrittenYaml, isNotNull);
        // The shared insertion path names new agent nodes 'Agent #N';
        // the seed YAML already has 'Agent #2', so the new one is #4
        // (next index after start, build, deploy).
        expect(fakeEditor.lastWrittenYaml, contains('Agent #4'));
      },
    );

    // REQ-UI-033 AC-001: `hitl` was collapsed into `script`/`agent` +
    // `interactive: true` (REQ-PIPELINE-027) — neither new-node entry point
    // (canvas right-click menu, AppBar "+" dialog) may offer it.
    testWidgets(
      'REQ-UI-033 AC-001: neither new-node menu offers hitl',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Canvas right-click context menu.
        final startRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('start')));
        final buildRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('build')));
        final emptyPoint = Offset(
          startRect.center.dx,
          (startRect.bottom + buildRect.top) / 2,
        );
        final TestGesture gesture = await tester.startGesture(
          emptyPoint,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();

        expect(
          find.byKey(EditorDagCanvas.contextMenuItemKey(DagNodeKind.hitl)),
          findsNothing,
          reason: 'Canvas context menu must not offer hitl',
        );
        expect(
          find.byKey(EditorDagCanvas.contextMenuItemKey(DagNodeKind.script)),
          findsOneWidget,
          reason: 'Canvas context menu must still offer script',
        );

        // Dismiss the open menu before opening the AppBar dialog.
        // The menu's barrier covers the editor page only, not the rail or the
        // sidebar, so the dismissing tap has to land on the page.
        await tester.tapAt(
          tester.getTopLeft(find.byKey(EditorDagCanvas.canvasKey)) +
              const Offset(10, 10),
        );
        await tester.pumpAndSettle();

        // AppBar "+" node-type picker dialog.
        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();

        expect(
          find.widgetWithText(ListTile, 'HITL'),
          findsNothing,
          reason: 'Node-type picker dialog must not offer HITL',
        );
        expect(
          find.widgetWithText(ListTile, 'Script'),
          findsOneWidget,
          reason: 'Node-type picker dialog must still offer Script',
        );
      },
    );

    // REQ-UI-016 AC-005: end-to-end drag-to-link from a source out-port to
    // a target node body. Drives the gesture against the seed pipeline,
    // saves, and asserts the new edge appears in the persisted YAML.
    testWidgets(
      'drag-to-link from out-port to target body persists edge in YAML',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            authClient: FakeAuthClient(),
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Seed pipeline: start -> build -> deploy. Drag start's out-port
        // directly onto deploy's body. The single-input-per-target
        // invariant means the previous build->deploy edge is replaced
        // by start->deploy.
        final portCenter =
            tester.getCenter(find.byKey(EditorDagCanvas.outPortKey('start')));
        final targetCenter =
            tester.getCenter(find.byKey(EditorDagCanvas.nodeKey('deploy')));

        // Grab a few px inside the node: the out-port circle is centred on the
        // node card's bottom border, which RenderStack (Clip.none) does not
        // hit-test, so a raw portCenter pointer-down is dropped and the pan
        // never starts. Matches the passing widget test (editor_dag_canvas_test).
        final gesture =
            await tester.startGesture(portCenter - const Offset(0, 4));
        // Two moves so the pan gesture is accepted with the cursor over
        // the target — the canvas detects hover during onPanStart so a
        // single accept-on-target is sufficient, but two moves better
        // mirror an actual user gesture.
        await gesture.moveTo(portCenter + const Offset(0, 30));
        await tester.pump();
        await gesture.moveTo(targetCenter);
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        // Save and assert the new edge is in the YAML.
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(
          fakeEditor.lastWrittenYaml,
          contains('nodes.start.output'),
          reason:
              'After dragging start->deploy, deploy must reference '
              'nodes.start.output (serialized in map form).',
        );
        expect(
          fakeEditor.lastWrittenYaml,
          isNot(contains('nodes.build.output')),
          reason:
              'The replaced build->deploy edge must be gone — nothing should '
              'consume build.output any more.',
        );
        // No cycle error banner: this drag was valid.
        expect(
          find.byKey(PipelineEditorScreen.linkErrorBannerKey),
          findsNothing,
        );
      },
    );

    // REQ-UI-016 AC-003: cycle-creating drag is rejected with the inline
    // error banner; YAML is unchanged.
    testWidgets(
      'cycle-creating drag is rejected with the inline error banner',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            authClient: FakeAuthClient(),
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Drag deploy's out-port onto build — this closes the
        // start->build->deploy chain into a build->deploy->build cycle.
        // (Dragging onto the start node is a deliberate silent no-op: start
        // nodes reject incoming edges — REQ-UI-029 AC-002 — so no banner
        // would appear.)
        final portCenter =
            tester.getCenter(find.byKey(EditorDagCanvas.outPortKey('deploy')));
        final targetCenter =
            tester.getCenter(find.byKey(EditorDagCanvas.nodeKey('build')));

        // Grab a few px inside the node (see the drag-to-link test above): the
        // out-port centre sits on the non-hit-testable card border.
        final gesture =
            await tester.startGesture(portCenter - const Offset(0, 4));
        await gesture.moveTo(portCenter + const Offset(0, -30));
        await tester.pump();
        await gesture.moveTo(targetCenter);
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        // Banner is visible.
        expect(
          find.byKey(PipelineEditorScreen.linkErrorBannerKey),
          findsOneWidget,
        );

        // REQ-UI-102 AC-3: the rejected drag made no change, so the
        // document stays clean -- Save stays the *secondary* action (an
        // `OutlinedButton`, not the `FilledButton` a dirty document would
        // render), which itself proves the rejected edge was never applied
        // to the in-memory state (a real edit would have dirtied it and
        // promoted Save to primary). The spec (AC-3) only ties Save's
        // primary/secondary *styling* to dirty state, not its enablement --
        // Save stays clickable even on a clean document (REQ-UI-028 AC-005
        // relies on exactly that, to force a validation pass with no prior
        // edit), so `tester.widget<OutlinedButton>` succeeding here (a
        // `FilledButton` would throw) is the proof, not `onPressed`.
        expect(
          tester
              .widget<OutlinedButton>(
                  find.byKey(PipelineEditorScreen.saveButtonKey))
              .onPressed,
          isNotNull,
          reason: 'Save stays clickable even on a clean document.',
        );

        // Tapping the banner dismisses it.
        await tester.tap(find.byKey(PipelineEditorScreen.linkErrorBannerKey));
        await tester.pumpAndSettle();
        expect(
          find.byKey(PipelineEditorScreen.linkErrorBannerKey),
          findsNothing,
        );
      },
    );

    // REQ-PIPELINE-015 AC-006: pipeline-level auto_start toggle in the editor
    // settings dialog persists into YAML on save.
    testWidgets(
      'auto_start toggle in settings dialog round-trips through save',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
          runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Open the pipeline settings dialog.
        await tester.tap(find.byKey(PipelineEditorScreen.settingsButtonKey));
        await tester.pumpAndSettle();

        // The auto-start switch is visible and starts off.
        final switchFinder =
            find.byKey(PipelineEditorScreen.autoStartSwitchKey);
        expect(switchFinder, findsOneWidget);
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

        // Toggle auto-start on, dismiss the dialog, save the pipeline.
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(fakeEditor.lastWrittenYaml, contains('auto_start: true'));
      },
    );

    // REQ-UI-033 AC-002: the properties panel's "Interactive" toggle persists
    // `interactive: true` on save, and removes the field again when disabled.
    testWidgets(
      'Interactive toggle on a script node round-trips through save',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Select the 'deploy' (script) node.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        final switchFinder =
            find.byKey(NodePropertyPanel.interactiveSwitchKey);
        expect(switchFinder, findsOneWidget);
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

        // Toggle Interactive on and save.
        await tester.ensureVisible(switchFinder);
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(fakeEditor.lastWrittenYaml, contains('interactive: true'));

        // Toggle it back off and save again — the field must disappear
        // entirely rather than persisting as `interactive: false`.
        await tester.ensureVisible(switchFinder);
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(fakeEditor.lastWrittenYaml, isNot(contains('interactive:')));
      },
    );

    // REQ-UI-033 AC-005: a pipeline declaring `type: hitl` must surface a
    // registration error and never open in the editor.
    testWidgets(
      'a pipeline with type: hitl surfaces a registration error and does '
      'not open',
      (tester) async {
        const hitlYaml = '''
pipeline:
  id: dev-pipeline

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    approve:
      uuid: approve
      name: 'Gate #2'
      type: hitl
      label: "Approve the result"
      input: start.output
''';
        final fakeEditor = _FakeEditorApiService()..stored = hitlYaml;
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditorExpectingParseError(tester);

        expect(find.byKey(PipelineEditorScreen.parseErrorKey), findsOneWidget);
        expect(find.byKey(EditorDagCanvas.canvasKey), findsNothing,
            reason: 'the canvas must not render for a rejected pipeline');
        expect(find.textContaining('interactive: true'), findsOneWidget,
            reason: 'the error must reference the new spelling');
      },
    );

    // TC-007 (REQ-PIPELINE-013 AC-003' + AC-007): the review surface is
    // visible on the canvas, save fires a review, node-focus changes fire a
    // review, and the panel renders the fatal findings the service returns.
    testWidgets(
      'review surface: save and node focus loss trigger reviewPipeline; '
      'findings panel renders fatal items',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();
        fakeEditor.nextReviewReport = const ReviewReport(
          rootPipeline: '/p.yaml',
          pipelinesVisited: ['/p.yaml'],
          findings: [
            ReviewFinding(
              severity: ReviewSeverity.fatal,
              category: 'broken-reference',
              message: "Nested pipeline 'ghost' not found",
              path: 'p > ghost',
              nodeId: 'build',
            ),
          ],
          fatalCount: 1,
          warningCount: 0,
          infoCount: 0,
        );
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            authClient: FakeAuthClient(),
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Findings panel is mounted in the canvas view from the start.
        expect(find.byKey(ReviewFindingsPanel.panelKey), findsOneWidget);

        // REQ-UI-102 AC-2: opening an existing pipeline already fires a
        // review on its own, before any save or node selection.
        expect(fakeEditor.reviewCount, 1);
        final reviewsBefore = fakeEditor.reviewCount;

        // Trigger 1: save action. REQ-UI-102 AC-3 disables Save while the
        // document is clean (nothing to persist), so dirty it first via
        // Add node -- after saving, the service must be invoked and the
        // fatal finding must appear in the rendered panel.
        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Script').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeEditor.reviewCount, reviewsBefore + 1);
        expect(
          find.textContaining("Nested pipeline 'ghost' not found"),
          findsOneWidget,
        );

        // Trigger 2: select a node -> focus change fires a review.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(fakeEditor.reviewCount, reviewsBefore + 2);

        // Trigger 3: focus loss to a different node fires another review.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();
        expect(fakeEditor.reviewCount, reviewsBefore + 3);

        // Re-selecting the same node must NOT trigger another review
        // (selection unchanged).
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();
        expect(fakeEditor.reviewCount, reviewsBefore + 3);
      },
    );

    // REQ-UI-022 AC-001/AC-004/AC-005: workspace file picker end-to-end flow.
    // Covers: pick action opens dialog, navigation into subdirectory works,
    // path-outside-workspace error is surfaced, chosen path appears in `script`
    // field. Exercises the mocked browseWorkspace boundary so the test is
    // target-agnostic (web, Linux, Android).
    testWidgets(
      'REQ-UI-022: file picker opens dialog, navigation and selection write path into script field',
      (tester) async {
        final fakeEditor = _FakeEditorApiService();

        // Root listing: one dir and one file.
        fakeEditor.browseFixtures[''] = const WorkspaceBrowseResult(
          path: '',
          entries: [
            WorkspaceEntry(name: 'scripts', kind: 'dir'),
            WorkspaceEntry(name: 'validate.py', kind: 'file'),
          ],
        );
        // scripts/ subdirectory listing.
        fakeEditor.browseFixtures['scripts'] = const WorkspaceBrowseResult(
          path: 'scripts',
          entries: [
            WorkspaceEntry(name: 'run.sh', kind: 'file'),
          ],
        );

        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Tap the 'deploy' script node to open its property panel.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();

        // Property panel is open with the script node selected.
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        // The "Pick file..." button must be visible (AC-001).
        expect(
          find.byKey(NodePropertyPanel.browseScriptKey),
          findsOneWidget,
        );

        // Tap "Pick file..." to open the browser dialog.
        await tester.tap(find.byKey(NodePropertyPanel.browseScriptKey));
        await tester.pumpAndSettle();

        // Dialog opened with root entries (AC-001).
        expect(
          find.byKey(WorkspaceFileBrowserDialog.dialogKey),
          findsOneWidget,
        );
        expect(
          find.byKey(WorkspaceFileBrowserDialog.entryKey('scripts')),
          findsOneWidget,
        );
        expect(
          find.byKey(WorkspaceFileBrowserDialog.entryKey('validate.py')),
          findsOneWidget,
        );

        // Up button is hidden at the workspace root (AC-004).
        expect(
          find.byKey(WorkspaceFileBrowserDialog.upButtonKey),
          findsNothing,
        );

        // Navigate into 'scripts/' directory (AC-004).
        await tester.tap(
            find.byKey(WorkspaceFileBrowserDialog.entryKey('scripts')));
        await tester.pumpAndSettle();

        // Dialog now shows the contents of scripts/.
        expect(
          find.byKey(WorkspaceFileBrowserDialog.entryKey('run.sh')),
          findsOneWidget,
        );

        // Up button is now visible since we are inside a subdirectory (AC-004).
        expect(
          find.byKey(WorkspaceFileBrowserDialog.upButtonKey),
          findsOneWidget,
        );

        // Select 'run.sh' — dialog closes and path written into script field.
        await tester.tap(
            find.byKey(WorkspaceFileBrowserDialog.entryKey('run.sh')));
        await tester.pumpAndSettle();

        // Dialog dismissed.
        expect(
          find.byKey(WorkspaceFileBrowserDialog.dialogKey),
          findsNothing,
        );

        // The chosen path appears in the script field (the node's card on
        // the canvas shows it too).
        expect(
          find.descendant(
            of: find.byKey(NodePropertyPanel.panelKey),
            matching: find.text('scripts/run.sh'),
          ),
          findsOneWidget,
        );
      },
    );

    // REQ-UI-022 AC-003/AC-005: path-outside-workspace error is surfaced in
    // the dialog. This exercises the error-envelope path through the mocked
    // browse boundary.
    testWidgets(
      'REQ-UI-022: browse error is displayed inside the dialog',
      (tester) async {
        final fakeEditor = _FakeEditorApiService()
          ..browseFixtures[''] = const WorkspaceBrowseResult(
            path: '',
            entries: [WorkspaceEntry(name: 'escape', kind: 'dir')],
          );

        // 'escape' dir triggers an exception (simulates path_outside_workspace
        // server rejection, which the service layer translates to an exception).
        final fakeEditorWithError = _FakeEditorWithError(fakeEditor);

        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditorWithError,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(NodePropertyPanel.browseScriptKey));
        await tester.pumpAndSettle();

        // Navigate into 'escape' — triggers the exception.
        await tester.tap(
            find.byKey(WorkspaceFileBrowserDialog.entryKey('escape')));
        await tester.pumpAndSettle();

        // The error message is surfaced inside the dialog (AC-003).
        expect(
          find.byKey(WorkspaceFileBrowserDialog.errorKey),
          findsOneWidget,
        );
        expect(
          find.textContaining('path resolves outside workspace'),
          findsOneWidget,
        );
      },
    );

    // REQ-UI-023 AC-005: end-to-end exercise of the property-panel outputs
    // section through the editor: switch a script node to return_code mode,
    // add a success/failure mapping, observe two labelled outgoing edges;
    // switch to stdout mode, add a YES/NO mapping, observe edges relabel;
    // introduce a duplicate output name, observe inline validation error.
    testWidgets(
      'REQ-UI-023: outputs section authors block; duplicate name surfaces inline error',
      (tester) async {
        // Seed the editor with a script node that already has two downstream
        // consumers — one per output channel. This lets us assert relabelling
        // and the duplicate-name validation flow.
        const seededYaml = '''
pipeline:
  id: outputs-edit

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    src:
      uuid: src
      name: 'Script #2'
      type: script
      script: validate.py
      input: start.output
    ok:
      uuid: ok
      name: 'Agent #3'
      type: agent
      skill: ok
      input: src.success
    ko:
      uuid: ko
      name: 'Agent #4'
      type: agent
      skill: ko
      input: src.failure
''';
        final fakeEditor = _FakeEditorApiService()..stored = seededYaml;
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Open the script node's property panel.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('src')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        // The Outputs section is visible. Initially the node has no
        // outputs declared (the seed YAML omits the block), so the
        // configure-outputs entry-point is shown.
        expect(find.byKey(OutputsSection.sectionKey), findsOneWidget);
        expect(find.byKey(OutputsSection.enableButtonKey), findsOneWidget);

        // Click Configure outputs — section expands into editing mode in
        // return_code mode.
        await _tapScrolledIntoView(tester, find.byKey(OutputsSection.enableButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(OutputsSection.modeDropdownKey), findsOneWidget);
        expect(find.byKey(OutputsSection.addRowButtonKey), findsOneWidget);

        // Add a success row.
        await _tapScrolledIntoView(tester, find.byKey(OutputsSection.addRowButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(OutputsSection.patternFieldKey(0)),
          'success',
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(OutputsSection.nameFieldKey(0)),
          'success',
        );
        await tester.pump();

        // Add a failure row.
        await _tapScrolledIntoView(tester, find.byKey(OutputsSection.addRowButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(OutputsSection.patternFieldKey(1)),
          'failure',
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(OutputsSection.nameFieldKey(1)),
          'failure',
        );
        await tester.pump();

        // Save and verify the persisted YAML carries the outputs block.
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(fakeEditor.lastWrittenYaml, contains('outputs:'));
        expect(fakeEditor.lastWrittenYaml, contains('mode: return_code'));
        expect(fakeEditor.lastWrittenYaml, contains('success: success'));
        expect(fakeEditor.lastWrittenYaml, contains('failure: failure'));

        // Switch to stdout mode — the existing success/failure patterns
        // become invalid and the section surfaces an inline error.
        await _tapScrolledIntoView(tester, find.byKey(OutputsSection.modeDropdownKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('stdout').last);
        await tester.pumpAndSettle();
        expect(find.byKey(OutputsSection.errorKey), findsOneWidget);

        // Rewrite the patterns to YES / NO with new output names.
        await tester.enterText(
          find.byKey(OutputsSection.patternFieldKey(0)),
          'YES',
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(OutputsSection.nameFieldKey(0)),
          'yes_branch',
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(OutputsSection.patternFieldKey(1)),
          'NO',
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(OutputsSection.nameFieldKey(1)),
          'no_branch',
        );
        await tester.pump();
        // The reserved-word error clears once the offending patterns are
        // rewritten.
        expect(find.byKey(OutputsSection.errorKey), findsNothing);

        // Introduce a duplicate output name on the second row — the
        // inline error surfaces and the user cannot rely on save persisting
        // a broken state.
        await tester.enterText(
          find.byKey(OutputsSection.nameFieldKey(1)),
          'yes_branch',
        );
        await tester.pump();
        expect(find.byKey(OutputsSection.errorKey), findsOneWidget);
        expect(
          find.textContaining("Duplicate output name 'yes_branch'"),
          findsOneWidget,
        );
      },
    );

    // REQ-UI-023 AC-004: end-to-end save-block — when the user removes a
    // declared output that is still referenced downstream and clicks Save,
    // the controller refuses to write and the screen surfaces the
    // `_SaveValidationErrorBanner` above the canvas. Unit and widget tests
    // cover the controller and section in isolation; this exercises the
    // banner wiring through the screen so a future refactor of the
    // Stack/Column ordering cannot break the surface without a test failure.
    testWidgets(
      'REQ-UI-023 AC-004: save-block banner appears when a referenced output is removed',
      (tester) async {
        const seededYaml = '''
pipeline:
  id: outputs-save-block

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    src:
      uuid: src
      name: 'Script #2'
      type: script
      script: validate.py
      input: start.output
      outputs:
        mode: return_code
        map:
          success: validated
        default: validation_failed
    sink:
      uuid: sink
      name: 'Agent #3'
      type: agent
      skill: noop
      input: src.validated
''';
        final fakeEditor = _FakeEditorApiService()..stored = seededYaml;
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () =>
                FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // No save-validation banner yet.
        expect(
          find.byKey(PipelineEditorScreen.saveValidationErrorBannerKey),
          findsNothing,
        );
        final writesBefore = fakeEditor.writeCount;

        // Open the script node's property panel.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('src')));
        await tester.pumpAndSettle();
        expect(find.byKey(OutputsSection.sectionKey), findsOneWidget);
        expect(find.byKey(OutputsSection.patternFieldKey(0)), findsOneWidget);

        // Delete the only declared output row. The downstream sink's input
        // (`src.validated`) is now dangling.
        await _tapScrolledIntoView(tester, find.byKey(OutputsSection.deleteRowKey(0)));
        await tester.pumpAndSettle();
        expect(find.byKey(OutputsSection.errorKey), findsOneWidget);

        // Click Save. The controller refuses; the banner surfaces above the
        // canvas with the node-qualified message; nothing is written.
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(
          find.byKey(PipelineEditorScreen.saveValidationErrorBannerKey),
          findsOneWidget,
        );
        expect(
          find.textContaining("Node 'Script #2'"),
          findsOneWidget,
          reason:
              'Banner carries the controller message that prefixes the failing node display name',
        );
        expect(fakeEditor.writeCount, writesBefore,
            reason: 'save() must not have written the broken YAML');

        // Tap the banner to dismiss — matches the cycle-banner dismiss UX.
        await tester.tap(
          find.byKey(PipelineEditorScreen.saveValidationErrorBannerKey),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(PipelineEditorScreen.saveValidationErrorBannerKey),
          findsNothing,
        );
      },
    );

    // REQ-UI-026 AC-001/AC-003: selecting a model alias from the dropdown
    // persists the alias key (not the resolved value) in the saved YAML.
    testWidgets(
      'REQ-UI-026 AC-001/AC-003: select model alias → alias key in saved YAML',
      (tester) async {
        // Seed a agent node with no model initially.
        const seedYaml = '''
pipeline:
  id: model-test

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    build:
      uuid: build
      name: 'Agent #2'
      type: agent
      skill: build
      input: start.output
''';
        final fakeEditor = _FakeEditorApiService()
          ..stored = seedYaml
          ..modelsFixture = {'haiku': 'claude-haiku-4-5', 'sonnet': 'claude-sonnet-4-6'};
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Select the 'build' agent node.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        // Wait for models to load.
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.modelDropdownKey), findsOneWidget);
        expect(find.byKey(NodePropertyPanel.modelDisabledHintKey), findsNothing);

        // Open the model dropdown and select 'haiku'.
        await tester.tap(find.byKey(NodePropertyPanel.modelDropdownKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('haiku').last);
        await tester.pumpAndSettle();

        // Save.
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        expect(fakeEditor.lastWrittenYaml, isNotNull);
        // AC-001: alias key 'haiku' is in the YAML, not the resolved value.
        expect(fakeEditor.lastWrittenYaml, contains('model: haiku'));
        expect(fakeEditor.lastWrittenYaml, isNot(contains('claude-haiku')));
      },
    );

    // REQ-UI-026 AC-002: when models fixture is empty, the panel shows
    // the disabled dropdown with the inline hint.
    testWidgets(
      'REQ-UI-026 AC-002: empty models fixture shows disabled dropdown with hint',
      (tester) async {
        final fakeEditor = _FakeEditorApiService()
          ..modelsFixture = {};
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Open the 'build' agent node panel.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);
        await tester.pumpAndSettle();

        // AC-002: hint is shown. The config-file reference is asserted inside
        // the model hint itself: the `when`-gate hint names the same file, so
        // a panel-wide substring search matches both and proves neither.
        expect(find.byKey(NodePropertyPanel.modelDisabledHintKey), findsOneWidget);
        expect(find.textContaining('No models configured'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(NodePropertyPanel.modelDisabledHintKey),
            matching: find.textContaining('.artalized/config.json'),
          ),
          findsOneWidget,
        );
      },
    );

    // REQ-UI-026 AC-004: opening a second agent node reloads the models.
    testWidgets(
      'REQ-UI-026 AC-004: reload-on-panel-open — switching nodes reloads models',
      (tester) async {
        const seedYaml = '''
pipeline:
  id: reload-test

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    build:
      uuid: build
      name: 'Agent #2'
      type: agent
      skill: build
      input: start.output
    deploy:
      uuid: deploy
      name: 'Script #3'
      type: script
      script: deploy.sh
      input: build.output
''';
        int loadCount = 0;
        final fakeEditor = _FakeEditorApiService()..stored = seedYaml;

        // Track calls via a wrapper.
        final trackingEditor = _TrackingEditor(fakeEditor, onLoadModels: () {
          loadCount++;
          return {'haiku': 'claude-haiku'};
        });

        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: trackingEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        // Open the agent node — first load.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(loadCount, 1);

        // Tap on the script node (not agent) — no reload expected.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();
        expect(loadCount, 1, reason: 'script nodes do not trigger model load');

        // Tap back on the agent node — reload triggered.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(loadCount, 2, reason: 'AC-004: reload on panel open');
      },
    );

    // REQ-UI-026 AC-006: the agent node panel has no free-form text field
    // for model.
    testWidgets(
      'REQ-UI-026 AC-006: no text field for model in agent property panel',
      (tester) async {
        final fakeEditor = _FakeEditorApiService()
          ..modelsFixture = {'haiku': 'claude-haiku'};
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineOverviewApiServiceFactory: () =>
                FakePipelineOverviewApiService(
              initialPipelines: [_testPipeline],
            ),
            editorApiService: fakeEditor,
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();

        // AC-006: no TextField labelled 'Model'.
        expect(find.widgetWithText(TextField, 'Model'), findsNothing);
        // Dropdown is present instead.
        expect(find.byKey(NodePropertyPanel.modelDropdownKey), findsOneWidget);
      },
    );
  });
}

// Delegates all methods to [_base]; overrides readArtializedModels with a
// configurable callback so integration tests can track call counts.
class _TrackingEditor implements PipelineEditorApiService {

  @override
  Future<List<BindingCopyTarget>> bindingCopyTargets(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <BindingCopyTarget>[];

  @override
  Future<List<String>> copyBindings(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <String>[];
  _TrackingEditor(this._base, {required this.onLoadModels});

  final _FakeEditorApiService _base;
  final Map<String, String> Function() onLoadModels;

  @override
  Future<PipelineReadResult> readPipeline(
          String workspace, String pipelineConfig) =>
      _base.readPipeline(workspace, pipelineConfig);

  @override
  Future<String?> writePipeline(
          String workspace, String pipelineConfig, String yaml) =>
      _base.writePipeline(workspace, pipelineConfig, yaml);

  @override
  Future<StubRunReport?> stubRunPipeline(
          String workspace, String pipelineConfig) =>
      _base.stubRunPipeline(workspace, pipelineConfig);

  @override
  Future<PipelineValidationResult> validatePipeline(
          String workspace, String pipelineConfig, String yaml) async =>
      const PipelineValidationResult(valid: true);

  @override
  Future<ReviewReport?> reviewPipeline(
          String workspace, String pipelineConfig) =>
      _base.reviewPipeline(workspace, pipelineConfig);

  @override
  Future<WorkspaceBrowseResult> browseWorkspace(
          String projectId, String path) =>
      _base.browseWorkspace(projectId, path);

  @override
  Future<Map<String, String>> readArtializedModels(String workspace) async =>
      onLoadModels();

  @override
  Future<Map<String, String>> readArtializedConfigKeys(String workspace) =>
      _base.readArtializedConfigKeys(workspace);

  @override
  Future<List<ContractInfo>> readWorkspaceContracts(String workspace) =>
      _base.readWorkspaceContracts(workspace);
}

// Wraps [_FakeEditorApiService] and throws a [PipelineEditorApiException] for
// any path that is not in the underlying fixture map (simulates a server-side
// path_outside_workspace rejection).
class _FakeEditorWithError implements PipelineEditorApiService {

  @override
  Future<List<BindingCopyTarget>> bindingCopyTargets(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <BindingCopyTarget>[];

  @override
  Future<List<String>> copyBindings(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <String>[];
  _FakeEditorWithError(this._base);

  final _FakeEditorApiService _base;

  @override
  Future<PipelineReadResult> readPipeline(
          String workspace, String pipelineConfig) =>
      _base.readPipeline(workspace, pipelineConfig);

  @override
  Future<String?> writePipeline(
          String workspace, String pipelineConfig, String yaml) =>
      _base.writePipeline(workspace, pipelineConfig, yaml);

  @override
  Future<StubRunReport?> stubRunPipeline(
          String workspace, String pipelineConfig) =>
      _base.stubRunPipeline(workspace, pipelineConfig);

  @override
  Future<PipelineValidationResult> validatePipeline(
          String workspace, String pipelineConfig, String yaml) async =>
      const PipelineValidationResult(valid: true);

  @override
  Future<ReviewReport?> reviewPipeline(
          String workspace, String pipelineConfig) =>
      _base.reviewPipeline(workspace, pipelineConfig);

  @override
  Future<WorkspaceBrowseResult> browseWorkspace(
      String projectId, String path) async {
    if (_base.browseFixtures.containsKey(path)) {
      return _base.browseFixtures[path]!;
    }
    throw PipelineEditorApiException('path resolves outside workspace');
  }

  @override
  Future<Map<String, String>> readArtializedModels(String workspace) =>
      _base.readArtializedModels(workspace);

  @override
  Future<Map<String, String>> readArtializedConfigKeys(String workspace) =>
      _base.readArtializedConfigKeys(workspace);

  @override
  Future<List<ContractInfo>> readWorkspaceContracts(String workspace) =>
      _base.readWorkspaceContracts(workspace);
}
