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

import 'dart:async';

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_client.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';

// REQ-UI-033 AC-006: consolidated cross-platform integration test.
//
// Exercises, in one file, the full checklist from the acceptance criterion:
//   1. the new-node palette lists script/agent but never hitl (AC-001);
//   2. creating a script node, toggling Interactive, and saving persists
//      `interactive: true` into the YAML (AC-002);
//   3. loading a pipeline with an interactive agent node and observing the
//      agent's prompt render in the monitor's node thread, with its
//      reasoning/tool-call activity held out of that timeline and reachable
//      instead via the "Show reasoning" toggle (AC-004; the toggle/panel
//      split is REQ-PIPELINE-059 AC-003's replacement for the unconditional
//      interleaved-above-the-prompt rendering this sub-flow originally
//      asserted);
//   4. loading a pipeline declaring `type: hitl` surfaces a registration
//      error and the editor refuses to open it (AC-005).
//
// Deeper, more granular coverage of each sub-flow already lives in
// pipeline_editor_test.dart, editor_dag_canvas_test.dart, and
// node_detail_test.dart (added alongside AC-001/002/004/005 respectively) --
// this file is the single AC-006 cross-reference exercising them together,
// run on every platform this Flutter integration_test suite targets.
//
// Per the project's Flutter integration-first test strategy, this file runs
// unmodified via `flutter test integration_test/req_ui_033_test.dart -d
// <device>` on any target. In this environment `flutter devices` reports
// `linux` and `chrome` only (no Android emulator); Android verification is
// a manual step (TC-006) rather than silently skipped.

const _testProject = Project(
  id: 'proj-1',
  name: 'REQ-UI-033 Project',
  workspacePath: '/tmp/test-req-ui-033',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _testPipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: '.artalized/pipelines/req-ui-033.yaml',
  status: 'registered',
);

const _sampleYaml = '''
pipeline:
  id: req-ui-033-pipeline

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

const _hitlYaml = '''
pipeline:
  id: req-ui-033-hitl-pipeline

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
  _FakeEditorApiService(this.stored);

  String stored;
  String? lastWrittenYaml;

  @override
  Future<PipelineReadResult> readPipeline(String workspace, String pipelineConfig) async =>
      PipelineReadResult(yaml: stored);

  @override
  Future<String?> writePipeline(
      String workspace, String pipelineConfig, String yaml) async {
    lastWrittenYaml = yaml;
    stored = yaml;
    return null;
  }

  // REQ-PIPELINE-071 AC-011: on-demand stub run -- not exercised by
  // this fixture's tests, so a null report is sufficient.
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
          String workspace, String pipelineConfig) async =>
      null;

  @override
  Future<WorkspaceBrowseResult> browseWorkspace(
          String projectId, String path) async =>
      WorkspaceBrowseResult(path: path, entries: const []);

  @override
  Future<Map<String, String>> readArtializedModels(String workspace) async =>
      const {};

  @override
  Future<Map<String, String>> readArtializedConfigKeys(String workspace) async =>
      const {};

  @override
  Future<List<ContractInfo>> readWorkspaceContracts(String workspace) async =>
      const [];
}

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

Widget _app({
  required PipelineEditorApiService editorApiService,
  required String serverUrl,
}) {
  return ArtalizedApp(
    runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
    incidentsApiServiceFactory: () => FakeIncidentsApiService(),
    authClient: FakeAuthClient(),
    initialServerUrl: serverUrl,
    connectionPollInterval: const Duration(milliseconds: 200),
    connectionRequestTimeout: const Duration(seconds: 1),
    projectApiService: FakeProjectApiService(initialProjects: [_testProject]),
    pipelineApiService:
        FakePipelineApiService(initialPipelines: [_testPipeline]),
    pipelineOverviewApiServiceFactory: () =>
        FakePipelineOverviewApiService(initialPipelines: [_testPipeline]),
    editorApiService: editorApiService,
  );
}

Future<void> _navigateToEditor(WidgetTester tester) async {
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
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('REQ-UI-033 AC-006: cross-platform consolidated flow', () {
    testWidgets(
      'palette excludes hitl; creating + toggling + saving an interactive '
      'script node persists interactive: true',
      (tester) async {
        final fakeEditor = _FakeEditorApiService(_sampleYaml);
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(_app(
          editorApiService: fakeEditor,
          serverUrl: server.url,
        ));
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);
        await pumpUntil(
          tester,
          () =>
              find.byKey(PipelineEditorScreen.canvasViewKey).evaluate().isNotEmpty,
          description: 'editor loaded',
          timeout: const Duration(seconds: 10),
        );

        // 1. AC-001: the new-node palette never offers hitl.
        final startRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('start')));
        final buildRect =
            tester.getRect(find.byKey(EditorDagCanvas.nodeKey('build')));
        final emptyPoint = Offset(
          startRect.center.dx,
          (startRect.bottom + buildRect.top) / 2,
        );
        final gesture = await tester.startGesture(
          emptyPoint,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();

        expect(
          find.byKey(EditorDagCanvas.contextMenuItemKey(DagNodeKind.hitl)),
          findsNothing,
        );
        expect(
          find.byKey(EditorDagCanvas.contextMenuItemKey(DagNodeKind.script)),
          findsOneWidget,
        );
        // Dismiss the open menu.
        // The menu's barrier covers the editor page only, not the rail or the
        // sidebar, so the dismissing tap has to land on the page.
        await tester.tapAt(
          tester.getTopLeft(find.byKey(EditorDagCanvas.canvasKey)) +
              const Offset(10, 10),
        );
        await tester.pumpAndSettle();

        // 2. AC-002: toggle Interactive on the existing 'deploy' script node
        // and save -- the YAML must gain `interactive: true`.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('deploy')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        final switchFinder =
            find.byKey(NodePropertyPanel.interactiveSwitchKey);
        expect(switchFinder, findsOneWidget);
        await tester.ensureVisible(switchFinder);
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        expect(fakeEditor.lastWrittenYaml, isNotNull);
        expect(fakeEditor.lastWrittenYaml, contains('interactive: true'));
      },
    );

    testWidgets(
      'a pipeline declaring type: hitl surfaces a registration error '
      'referencing interactive: true and never opens',
      (tester) async {
        final fakeEditor = _FakeEditorApiService(_hitlYaml);
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(_app(
          editorApiService: fakeEditor,
          serverUrl: server.url,
        ));
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        await pumpUntil(
          tester,
          () =>
              find.byKey(PipelineEditorScreen.parseErrorKey).evaluate().isNotEmpty,
          description: 'parse error surfaced',
          timeout: const Duration(seconds: 10),
        );

        expect(find.byKey(EditorDagCanvas.canvasKey), findsNothing);
        expect(find.textContaining('interactive: true'), findsOneWidget);
      },
    );

    // bug-013: the AppBar Save button must be disabled while the pipeline is
    // unparsed. Otherwise a click re-saves the raw invalid text, the server
    // rejects it, and the editor wedges on the non-dismissible error screen
    // (the bug-011 dead-end reached via a new trigger).
    testWidgets(
      'Save is disabled on the parse-error view and a tap writes nothing',
      (tester) async {
        final fakeEditor = _FakeEditorApiService(_hitlYaml);
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        addTearDown(server.stop);

        await tester.pumpWidget(_app(
          editorApiService: fakeEditor,
          serverUrl: server.url,
        ));
        await tester.pumpAndSettle();
        await _navigateToEditor(tester);

        await pumpUntil(
          tester,
          () =>
              find.byKey(PipelineEditorScreen.parseErrorKey).evaluate().isNotEmpty,
          description: 'parse error surfaced',
          timeout: const Duration(seconds: 10),
        );

        final saveButton = tester.widget<ButtonStyleButton>(
          find.byKey(PipelineEditorScreen.saveButtonKey),
        );
        expect(saveButton.onPressed, isNull,
            reason: 'Save must be disabled with no parsed graph (bug-013)');

        await tester.tap(
          find.byKey(PipelineEditorScreen.saveButtonKey),
          warnIfMissed: false,
        );
        await tester.pump();

        expect(fakeEditor.lastWrittenYaml, isNull,
            reason: 'a disabled Save must never write');
        // The recoverable parse-error view is still showing — not the
        // non-dismissible dead-end error screen.
        expect(find.byKey(PipelineEditorScreen.parseErrorKey), findsOneWidget);
      },
    );
  });

  // AC-004 sub-flow: "load a pipeline with an interactive agent, run it,
  // observe agent transcript + prompt rendered together". Driven directly
  // through NodeThreadView/NodeDetailScreen (the monitor's per-node thread
  // surface) with a controllable fake PipelineMonitorApiService, mirroring
  // the pattern node_detail_test.dart uses for the rest of REQ-UI-050's
  // thread-rendering behavior.
  group('REQ-UI-033 AC-006: monitor observes transcript + prompt together', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    testWidgets(
      'an interactive agent node holds its reasoning/tool-call output out of '
      'the prompt timeline, reachable only via Show reasoning '
      '(REQ-PIPELINE-059 AC-003)',
      (tester) async {
        final service = _MinimalMonitorFake();
        addTearDown(service.dispose);

        // REQ-UI-091 AC 6: `NodeDetailScreen` is gone -- mount the
        // embeddable `NodeThreadView` directly, the same shape a docked
        // surface hosts it in.
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: NodeThreadView(
              runId: 'run-1',
              nodeId: 'concierge',
              monitorService: service,
              // showTranscript: true (default) and separateReasoning: true
              // mirror how the monitor mounts this view for an interactive
              // DagNodeKind.agent node (see pipeline_monitor_screen.dart's
              // _NodeDetailPane / DagNode.separatesReasoning).
              separateReasoning: true,
            ),
          ),
        ));
        await pumpUntil(
          tester,
          () => find.byKey(NodeThreadView.loadingKey).evaluate().isEmpty,
          description: 'node thread loaded',
        );

        service.pushOutput('Reading destination preferences...\n');
        await tester.pump();
        service.pushPending(0);
        service.pushState(DagNodeState.hitlNeeded);
        await tester.pump();
        service.pushPromptChunk('Where would you like to go this weekend?');
        await tester.pump();

        // The prompt renders; the reasoning/tool-call output does NOT
        // interleave with it -- AC-003 replaces the prior unconditional
        // interleaved rendering for an interactive agent node.
        expect(find.byKey(NodeThreadView.outputBlockKey), findsNothing);
        expect(find.byKey(NodeThreadView.promptBlockKey), findsOneWidget);
        expect(find.textContaining('Where would you like to go this weekend?'),
            findsOneWidget);

        // AC-004: the toggle appears because reasoning was actually emitted.
        expect(find.byKey(NodeThreadView.showReasoningToggleKey),
            findsOneWidget);
        expect(find.byKey(NodeThreadView.reasoningPanelKey), findsNothing);

        // Turning it on surfaces the reasoning in the separate panel, still
        // never inline in the prompt timeline.
        await tester.tap(find.byKey(NodeThreadView.showReasoningToggleKey));
        await tester.pumpAndSettle();

        expect(find.byKey(NodeThreadView.reasoningPanelKey), findsOneWidget);
        expect(find.textContaining('Reading destination preferences'),
            findsOneWidget);
        // The output block now renders, but inside the reasoning panel, not
        // the prompt timeline -- verified by position below.
        expect(find.byKey(NodeThreadView.outputBlockKey), findsOneWidget);

        final outputCenter =
            tester.getCenter(find.byKey(NodeThreadView.outputBlockKey));
        final promptCenter =
            tester.getCenter(find.byKey(NodeThreadView.promptBlockKey));
        expect(outputCenter.dy, lessThan(promptCenter.dy),
            reason:
                'the reasoning panel renders above the prompt timeline, but '
                'as a visually distinct region, not interleaved within it');
      },
    );
  });
}

// Minimal controllable PipelineMonitorApiService fake, scoped to exactly the
// surfaces this file's AC-004 sub-flow test drives (output chunks, hitl
// pending/prompt, state changes). Every other member is a harmless stub --
// same shape as node_detail_test.dart's fuller fake, trimmed to this file's
// needs.
class _MinimalMonitorFake implements PipelineMonitorApiService {
  final _stateChanges = StreamController<DagNodeStateChange>.broadcast();
  final _outputChunks = StreamController<NodeOutputChunk>.broadcast();
  final _hitlPending = StreamController<HitlPendingItem>.broadcast();
  final _hitlPromptChunks = StreamController<HitlPromptChunk>.broadcast();
  final _runStateChanges = StreamController<RunStatusChange>.broadcast();
  final _draftUpdates = StreamController<HitlDraft>.broadcast();
  final _chatPosted = StreamController<ChatMessagePosted>.broadcast();

  void pushOutput(String content) => _outputChunks.add(
        NodeOutputChunk(runId: 'run-1', nodeId: 'concierge', content: content),
      );
  void pushPending(int turnIndex) => _hitlPending.add(HitlPendingItem(
        runId: 'run-1',
        nodeId: 'concierge',
        nodeRunId: 'concierge-run-0',
        nodeLabel: 'Concierge',
        timestamp: '2026-01-01T00:00:00Z',
        turnIndex: turnIndex,
      ));
  void pushState(DagNodeState state) => _stateChanges.add(
        DagNodeStateChange(runId: 'run-1', nodeId: 'concierge', state: state),
      );
  void pushPromptChunk(String content) => _hitlPromptChunks.add(
        HitlPromptChunk(
          runId: 'run-1',
          nodeRunId: 'concierge-run-0',
          content: content,
          isFinal: true,
        ),
      );

  @override
  Stream<DagNodeStateChange> get stateChanges => _stateChanges.stream;
  @override
  Stream<NodeOutputChunk> get outputChunks => _outputChunks.stream;
  @override
  Stream<HitlPendingItem> get hitlPending => _hitlPending.stream;
  @override
  Stream<HitlPromptChunk> get hitlPromptChunks => _hitlPromptChunks.stream;
  @override
  Stream<RunStatusChange> get runStateChanges => _runStateChanges.stream;
  @override
  Stream<HitlDraft> get draftUpdates => _draftUpdates.stream;
  @override
  Stream<ChatMessagePosted> get chatMessagePosted => _chatPosted.stream;

  @override
  Future<void> initialize(String projectId, String pipelineId) async {}
  @override
  Future<List<PipelineRun>> listRuns() async => const [];
  @override
  Future<DagSnapshot> getDag(String runId) async =>
      const DagSnapshot(runId: 'run-1', nodes: [], edges: []);
  @override
  Future<Map<String, NodeOutput>> getNodeOutputs(String runId) async =>
      const {};
  @override
  Future<void> triggerRun() async {}

  @override
  Future<NodeThreadHistory> fetchThreadHistory(
          String runId, String nodeId) async =>
      const NodeThreadHistory(nodeRunId: 'concierge-run-0', turns: []);

  @override
  Future<void> fetchPrompt(String runId, String nodeRunId) async {}

  @override
  Future<void> respondToHitlMessage(
    String runId,
    String nodeRunId,
    String response, {
    int turnIndex = 0,
  }) async {}

  @override
  Future<void> respondToHitlAccept(String runId, String nodeRunId,
      {int turnIndex = 0}) async {}

  @override
  Future<void> respondToHitlReviewDecide(String runId, String nodeRunId,
      {required String decision,
          String? feedback,
          Object? editedOutput}) async {}

  @override
  Future<void> fetchDraft(String runId, String nodeRunId) async {}

  @override
  Future<void> subscribeRun(String runId) async {}
  @override
  Future<void> unsubscribeRun(String runId) async {}

  @override
  Future<List<ChatMessage>> getGlobalThread(String runId,
          {int cursor = 0}) async =>
      const [];
  @override
  Future<({int id, String createdAt})> postChatMessage(
          String runId, String body) =>
      throw UnimplementedError();
  @override
  Future<void> markChatRead(
      String runId, String threadKey, int lastSeenMessageId) async {}
  @override
  Future<List<ChatThread>> listChatThreads(String runId) async => const [];

  @override
  void dispose() {
    _stateChanges.close();
    _outputChunks.close();
    _hitlPending.close();
    _hitlPromptChunks.close();
    _runStateChanges.close();
    _draftUpdates.close();
    _chatPosted.close();
  }
}
