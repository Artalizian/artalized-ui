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

// REQ-UI-098 task-07: end-to-end coverage for the human-readable
// run/node-status labels, the shared error and truncated-name widgets, and
// the counting helper, driven through the HTTP/WS boundary the same way the
// rest of this suite mocks it (helpers/fake_*_api_service.dart and
// helpers/mock_server.dart) rather than by unit-testing the copy module in
// isolation (that lives in ui/test/).

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_client.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_packs_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_editor_api_service.dart';
import 'helpers/fake_pipeline_launcher_api_service.dart';
import 'helpers/fake_pipeline_monitor_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/fake_secure_session_store.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';

const _userId = 'test-user'; // FakeAuthClient's default userId.

const _project = Project(
  id: 'proj-1',
  name: 'Test Project',
  workspacePath: '/tmp/test-project',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _pipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: '.artalized/pipelines/development.yaml',
  status: 'registered',
  userInvocable: true,
);

/// A pipeline whose agent node is `interactive: true` -- the shape of the
/// reference pack's `example-interactive-agent-streaming` node `converse`.
const _interactiveAgentYaml = '''
pipeline:
  id: req-ui-098-interactive

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    converse:
      uuid: converse
      name: 'Converse'
      type: agent
      contract: example-interactive-agent-streaming
      interactive: true
      input: start.output
''';

/// Counts every `loadProjects` call and can be told to fail: the sole thing
/// `FakeProjectApiService` cannot do (its `shouldFail` is fixed at
/// construction), needed here to assert "Retry re-invokes the load".
class _RetryTrackingProjectApiService implements ProjectApiService {
  int loadCalls = 0;
  bool shouldFail = true;

  @override
  Future<List<Project>> loadProjects() async {
    loadCalls++;
    if (shouldFail) {
      throw ProjectApiException('boom: disk unreachable');
    }
    return const [_project];
  }

  @override
  Future<AddProjectResult> addProject(
    String name,
    String workspacePath, {
    String ignoreMode = 'tracked',
    String? configRoot,
  }) =>
      throw UnimplementedError();

  @override
  Future<Project> renameProject(String projectId, String newName) =>
      throw UnimplementedError();

  @override
  Future<RemoveProjectResult> removeProject(String projectId) =>
      throw UnimplementedError();

  @override
  Future<void> repairProjectConfig(String workspacePath) =>
      throw UnimplementedError();
}

/// Minimal editor fake: serves [yaml] (empty by default, for tests that
/// never open an editor tab) and accepts every write.
class _NoopEditorApiService implements PipelineEditorApiService {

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
  _NoopEditorApiService({this.yaml = ''});

  final String yaml;

  @override
  Future<PipelineReadResult> readPipeline(
    String workspace,
    String pipelineConfig,
  ) async => PipelineReadResult(yaml: yaml);

  @override
  Future<String?> writePipeline(
    String workspace,
    String pipelineConfig,
    String yaml,
  ) async => null;

  @override
  Future<StubRunReport?> stubRunPipeline(
    String workspace,
    String pipelineConfig,
  ) async => null;

  @override
  Future<PipelineValidationResult> validatePipeline(
          String workspace, String pipelineConfig, String yaml) async =>
      const PipelineValidationResult(valid: true);

  @override
  Future<ReviewReport?> reviewPipeline(
    String workspace,
    String pipelineConfig,
  ) async => null;

  @override
  Future<WorkspaceBrowseResult> browseWorkspace(
    String projectId,
    String path,
  ) async => const WorkspaceBrowseResult(path: '', entries: []);

  @override
  Future<Map<String, String>> readArtializedModels(String workspace) async =>
      const {};

  @override
  Future<Map<String, String>> readArtializedConfigKeys(
    String workspace,
  ) async => const {};

  @override
  Future<List<ContractInfo>> readWorkspaceContracts(String workspace) async =>
      const [];
}

/// Builds an [ArtalizedApp] with every API surface faked (or overridden),
/// matching the shape `req_ui_094_test.dart` already establishes for this
/// suite.
Widget _buildApp({
  required List<Project> projects,
  ProjectApiService? projectApiService,
  FakeRunningPipelinesApiService? runningApi,
  FakePipelineOverviewApiService? overviewApi,
  PipelineEditorApiService? editorApi,
  List<Pipeline> pipelines = const [_pipeline],
  String serverUrl = 'http://localhost:8765',
}) {
  return ArtalizedApp(
    initialServerUrl: serverUrl,
    authClient: FakeAuthClient(userId: _userId),
    sessionStore: FakeSecureSessionStore(),
    projectApiService: projectApiService ?? FakeProjectApiService(
      initialProjects: projects,
    ),
    pipelineApiService: FakePipelineApiService(initialPipelines: pipelines),
    pipelineLauncherApiService: FakePipelineLauncherApiService(),
    editorApiService: editorApi ?? _NoopEditorApiService(),
    monitorServiceFactory: (_, _) => FakePipelineMonitorApiService(),
    pipelineOverviewApiServiceFactory: () =>
        overviewApi ?? FakePipelineOverviewApiService(),
    runningPipelinesApiServiceFactory: () =>
        runningApi ?? FakeRunningPipelinesApiService(),
    packsApiServiceFactory: () => FakePacksApiService(),
    incidentsApiServiceFactory: () => FakeIncidentsApiService(),
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('TC: a node in hitl_needed renders "Waiting for you", never raw '
      'hitl_needed text; interactive-agent kind label is consistent across '
      'surfaces', () {
    testWidgets('canvas card and inspector Type row show the same label; '
        'the paused node reads "Waiting for you"', (tester) async {
      final server = await MockServer.start();
      server.respondTo(
        '/health',
        (_) => MockResponse(statusCode: 200, body: '{"status":"ok"}'),
      );
      server.respondToWebSocket('/', (session) async {
        await session.receiveJson();
        session.sendJson({'type': 'auth_ok'});
        try {
          final projectSub = await session.receiveJson();
          session.sendJson({
            'type': 'runs_subscribed',
            'scope': projectSub['scope'],
            'scope_id': projectSub['scope_id'],
          });

          await session.receiveJson();
          session.sendJson({
            'type': 'runs_list',
            'runs': [
              {
                'id': 'run-1',
                'run_number': 1,
                'branch': 'main',
                'status': 'running',
                'started_at': '2026-01-01T00:00:00Z',
                'ended_at': null,
              },
            ],
          });

          await session.receiveJson();
          session.sendJson({
            'type': 'run_dag',
            'run_id': 'run-1',
            'dag': {
              'run_id': 'run-1',
              'nodes': [
                {
                  'id': 'node-agent',
                  'label': 'Concierge',
                  'kind': 'agent',
                  'state': 'running',
                  'interactive': true,
                },
                {
                  'id': 'node-paused',
                  'label': 'Review',
                  'kind': 'agent',
                  'state': 'hitl_needed',
                },
              ],
              'edges': [],
            },
          });

          await session.receiveJson();
          session.sendJson({
            'type': 'run',
            'run_id': 'run-1',
            'node_runs': [],
          });

          final runSub = await session.receiveJson();
          session.sendJson({
            'type': 'runs_subscribed',
            'scope': runSub['scope'],
            'scope_id': runSub['scope_id'],
          });
        } on StateError {
          return;
        }
        await session.done.catchError((_) {});
      });
      addTearDown(server.stop);

      final runningApi = FakeRunningPipelinesApiService(
        pipelinesByProject: {
          _project.id: const [_pipeline],
        },
        runsByPipeline: {
          _pipeline.id: const [
            PipelineRun(
              id: 'run-1',
              runNumber: 1,
              branch: 'main',
              status: 'running',
              startedAt: '2026-01-01T00:00:00Z',
            ),
          ],
        },
      );

      await tester.pumpWidget(ArtalizedApp(
        authClient: FakeAuthClient(userId: _userId),
        sessionStore: FakeSecureSessionStore(),
        initialServerUrl: server.url,
        connectionPollInterval: const Duration(milliseconds: 200),
        connectionRequestTimeout: const Duration(seconds: 1),
        projectApiService: FakeProjectApiService(initialProjects: const [_project]),
        pipelineApiService: FakePipelineApiService(initialPipelines: const [_pipeline]),
        pipelineLauncherApiService: FakePipelineLauncherApiService(),
        editorApiService: _NoopEditorApiService(),
        pipelineOverviewApiServiceFactory: () => FakePipelineOverviewApiService(
          initialPipelines: const [_pipeline],
        ),
        runningPipelinesApiServiceFactory: () => runningApi,
        packsApiServiceFactory: () => FakePacksApiService(),
        incidentsApiServiceFactory: () => FakeIncidentsApiService(),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LoginScreen.loginButtonKey));
      await tester.pumpAndSettle();
      await openProjectInShell(tester);
      await openRunMonitorFromSidebar(tester, 'run-1');
      await pumpUntil(
        tester,
        () => find.byKey(DagNodeWidget.nodeKey('node-agent')).evaluate().isNotEmpty,
        description: 'agent node card rendered',
        timeout: const Duration(seconds: 10),
      );

      // The canvas card's own kind-label text.
      expect(find.text('Interactive agent'), findsWidgets);

      // Selecting the node opens the inspector, which also subscribes for
      // the node's own thread history over the mock WS -- a request this
      // server never answers. `pumpAndSettle` waits for every scheduled
      // frame to quiesce and would hang forever on that never-resolving
      // subscription (as `pipeline_monitor_test.dart`'s own node-tap steps
      // avoid for the same reason), so a single bounded `pump` is used
      // instead.
      await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-agent')));
      await tester.pump();

      // The inspector's Configuration/Overview "Type" row uses the same
      // mapping, rendered as "Type: Interactive agent".
      expect(find.textContaining('Interactive agent'), findsWidgets);

      // The second node, paused on `hitl_needed`, reads the shared label
      // and never leaks the raw engine status string.
      expect(find.text('Waiting for you'), findsWidgets);
      expect(find.textContaining('hitl_needed'), findsNothing);
    });
  });

  group('TC: editor canvas card and inspector agree on an interactive agent '
      'node\'s kind label and state Interactive as Yes', () {
    // bug-006 / bug-007: the editor canvas labelled an interactive agent
    // from its colour/icon kind ("Human input") while the inspector read
    // "Interactive agent", and the inspector's Interactive row carried no
    // Yes/No value.
    testWidgets('canvas card reads "Interactive agent", never "Human input"; '
        'the Properties tab Interactive row reads Yes', (tester) async {
      final server = await MockServer.start();
      server.respondTo(
        '/health',
        (_) => const MockResponse(body: '{"status":"ok"}'),
      );
      addTearDown(server.stop);

      await tester.pumpWidget(ArtalizedApp(
        authClient: FakeAuthClient(userId: _userId),
        sessionStore: FakeSecureSessionStore(),
        initialServerUrl: server.url,
        connectionPollInterval: const Duration(milliseconds: 200),
        connectionRequestTimeout: const Duration(seconds: 1),
        projectApiService: FakeProjectApiService(initialProjects: const [_project]),
        pipelineApiService: FakePipelineApiService(initialPipelines: const [_pipeline]),
        pipelineLauncherApiService: FakePipelineLauncherApiService(),
        editorApiService: _NoopEditorApiService(yaml: _interactiveAgentYaml),
        pipelineOverviewApiServiceFactory: () => FakePipelineOverviewApiService(
          initialPipelines: const [_pipeline],
        ),
        runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
        packsApiServiceFactory: () => FakePacksApiService(),
        incidentsApiServiceFactory: () => FakeIncidentsApiService(),
      ));
      await tester.pumpAndSettle();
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
        () => find
            .byKey(EditorDagCanvas.nodeKey('converse'))
            .evaluate()
            .isNotEmpty,
        description: 'editor canvas rendered the interactive agent node',
        timeout: const Duration(seconds: 10),
      );

      final card = find.byKey(EditorDagCanvas.nodeKey('converse'));
      expect(
        find.descendant(of: card, matching: find.text('Interactive agent')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Human input')),
        findsNothing,
      );

      await tester.tap(card);
      await tester.pumpAndSettle();

      // The inspector header carries the same label as the card.
      expect(
        find.descendant(
          of: find.byKey(EditorRightPanel.panelKey),
          matching: find.text('Interactive agent'),
        ),
        findsOneWidget,
      );

      // The Interactive row sits at the foot of the agent's Properties
      // list, which builds lazily: scroll it into view as a user would.
      final interactiveValue =
          find.byKey(NodePropertyPanel.interactiveValueKey);
      await tester.scrollUntilVisible(
        interactiveValue,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(NodePropertyPanel.panelKey),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(interactiveValue).data, 'Yes');

      // Toggling it off flips the stated value to No.
      await tester.tap(find.byKey(NodePropertyPanel.interactiveSwitchKey));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(interactiveValue).data, 'No');
    });
  });

  group('TC: load-error surface -- sentence + Retry, raw exception behind '
      'Details', () {
    testWidgets('The no-project workbench shows ErrorNotice, hides the raw exception '
        'until Details is tapped, and Retry re-invokes the load',
        (tester) async {
      // The server answers; only the project list fails. An unreachable
      // server has its own panel.
      final server = await MockServer.start();
      server.respondTo(
        '/health',
        (_) => const MockResponse(body: '{"status":"ok"}'),
      );
      addTearDown(server.stop);
      final api = _RetryTrackingProjectApiService();

      await tester.pumpWidget(_buildApp(
        projects: const [],
        projectApiService: api,
        serverUrl: server.url,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LoginScreen.loginButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(WorkbenchNoProjectShell.rootKey), findsOneWidget);
      expect(api.loadCalls, 1);
      expect(find.byType(ErrorNotice), findsOneWidget);
      expect(find.text('Could not load projects.'), findsOneWidget);
      expect(find.byKey(ErrorNotice.retryKey), findsOneWidget);
      expect(find.textContaining('boom: disk unreachable'), findsNothing);

      await tester.tap(find.byKey(ErrorNotice.detailsKey));
      await tester.pumpAndSettle();
      expect(find.textContaining('boom: disk unreachable'), findsOneWidget);

      api.shouldFail = false;
      await tester.tap(find.byKey(ErrorNotice.retryKey));
      await tester.pumpAndSettle();

      expect(api.loadCalls, 2);
      expect(find.byType(ErrorNotice), findsNothing);
      expect(find.byType(WorkbenchShell), findsOneWidget);
    });
  });

  group('TC: long pipeline names truncate with ellipsis and a full-name '
      'tooltip', () {
    testWidgets('the Pipelines table row caps the name, the editor breadcrumb shows it in full',
        (tester) async {
      final longName = 'P${'x' * 118}Z'; // 120 characters.
      final longPipeline = Pipeline(
        id: 'pipe-long',
        // `Pipeline.name` derives from the config filename minus its
        // extension, so the 120-char name has to live there.
        pipelineConfig: '.artalized/pipelines/$longName.yaml',
        status: 'registered',
        userInvocable: true,
      );

      await tester.pumpWidget(_buildApp(
        projects: const [_project],
        pipelines: [longPipeline],
        overviewApi: FakePipelineOverviewApiService(
          initialPipelines: [longPipeline],
        ),
        editorApi: FakePipelineEditorApiService(
          yamlByPipelineConfig: {longPipeline.pipelineConfig: 'nodes: []'},
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LoginScreen.loginButtonKey));
      await tester.pumpAndSettle();
      await openProjectInShell(tester);

      // Pipelines table row (the sidebar no longer lists pipelines).
      final tableText = tester.widget<Text>(
        find.descendant(
          of: find.byKey(ValueKey('available-${longPipeline.id}')),
          matching: find.text(longName),
        ),
      );
      expect(tableText.maxLines, 1);
      expect(tableText.overflow, TextOverflow.ellipsis);

      // The editor's breadcrumb shows the full name: the bar scrolls.
      await openPipelineEditor(tester, longPipeline.id);
      expect(
        find.descendant(
          of: find.byKey(WorkbenchBreadcrumbs.surfaceCrumbKey),
          matching: find.text(longName),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('TC: singular/plural node count', () {
    test('countLabel itself never pluralizes a count of one', () {
      expect(countLabel(1, 'node'), '1 node');
      expect(countLabel(0, 'node'), '0 nodes');
      expect(countLabel(2, 'node'), '2 nodes');
    });

    testWidgets('the compact Active-runs card for a 1-of-1-completed run '
        'reads "1 node", never "1 nodes"', (tester) async {
      final runningApi = FakeRunningPipelinesApiService(
        pipelinesByProject: {
          _project.id: const [_pipeline],
        },
        runsByPipeline: {
          _pipeline.id: const [
            PipelineRun(
              id: 'run-1',
              runNumber: 1,
              branch: 'main',
              status: 'running',
              startedAt: '2026-01-01T00:00:00Z',
            ),
          ],
        },
        dagsByRun: {
          'run-1': const DagSnapshot(
            runId: 'run-1',
            nodes: [
              DagNode(
                id: 'node-1',
                label: 'Only step',
                kind: DagNodeKind.script,
                state: DagNodeState.completed,
              ),
            ],
            edges: [],
          ),
        },
      );

      await pumpCompactApp(
        tester,
        _buildApp(projects: const [_project], runningApi: runningApi),
      );
      await openCompactDestination(tester, 'runs');
      await tester.pumpAndSettle();

      expect(find.textContaining('1 node'), findsWidgets);
      expect(find.text('1 nodes'), findsNothing);
    });
  });
}
