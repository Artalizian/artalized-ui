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
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/fake_auth_client.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_launcher_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

// REQ-PIPELINE-123 AC-006: a node the Agent Watchdog recovered with a proven
// repair links to the patch integration run the server started for it, in the
// run detail. Driven through the real WebSocket service against a MockServer.
//
// Fixture origin: derived from the dict the server asserts in
// `server/tests/test_repair_integration.py`, not captured from a live
// `runs.get` (no demo stack was launched for this task). The recovered
// `deploy` node run carries `output_detail.repair_finding`
// (`{"path", "integration_pipeline"}`) as the engine writes it and the
// top-level `integration` object documented in `doc/server-websocket-api.md`
// ("Node run integration"). The server-side seam test
// `server/tests/test_watchdog_integration_e2e.py` asserts the same shape from
// a real server.

const _testProject = Project(
  id: 'proj-1',
  name: 'Test Project',
  workspacePath: '/tmp/test-project',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _testPipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: '.artalized/pipelines/development.yaml',
  status: 'registered',
);

const _testRunningRun = PipelineRun(
  id: 'run-1',
  runNumber: 1,
  branch: 'main',
  status: 'running',
  startedAt: '2026-01-01T00:00:00Z',
);

const _integrationRunId = 'integration-run-0001-aaaa-bbbb-cccc';
const _findingPath = '/tmp/test-project/.artalized/findings/deploy.json';

final _runsListResponse = {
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
    {
      'id': _integrationRunId,
      'run_number': 2,
      'branch': 'main',
      'status': 'running',
      'started_at': '2026-01-01T00:01:00Z',
      'ended_at': null,
    },
  ],
};

Map<String, dynamic> _dagResponse(Object? runId) => {
  'type': 'run_dag',
  'dag': {
    'run_id': runId,
    'nodes': [
      {
        'id': 'deploy',
        'label': 'Deploy',
        'kind': 'script',
        'state': 'completed',
        'resource': 'scripts/deploy_needs_recovery.py',
        'elapsed_seconds': 1.1,
        'config': {'script': 'scripts/deploy_needs_recovery.py'},
      },
    ],
    'edges': <Map<String, String>>[],
  },
};

Map<String, dynamic> _runResponse(Map<String, dynamic> integration) => {
  'type': 'run',
  'run': {
    'id': 'run-1',
    'pipeline_id': 'pipe-1',
    'status': 'running',
    'start_timestamp': '2026-01-01T00:00:00Z',
    'node_runs': [
      {
        'id': 'nr-deploy',
        'run_id': 'run-1',
        'node_id': 'deploy',
        'status': 'completed',
        'start_timestamp': '2026-01-01T10:00:02Z',
        'end_timestamp': '2026-01-01T10:00:03Z',
        'output': 'repaired output',
        'output_detail':
            '{"kind": "script", "stdout": "repaired output", '
            '"stderr": "", "recovered_by_watchdog": true, '
            '"watchdog_confidence": 0.87, '
            '"repair_finding": {"path": "$_findingPath", '
            '"integration_pipeline": "reference:example-watchdog-integrate"}}',
        'integration': integration,
        'resolved_inputs': const {},
      },
    ],
  },
};

Map<String, dynamic> _startedIntegration() => {
  'status': 'started',
  'pipeline': 'reference:example-watchdog-integrate',
  'integration_run_id': _integrationRunId,
  'reason': null,
  'finding_path': _findingPath,
};

Map<String, dynamic> _notStartedIntegration() => {
  'status': 'not_started',
  'pipeline': 'reference:example-watchdog-integrate',
  'integration_run_id': null,
  'reason':
      'the watchdog_integration setting is off in .artalized/server.json',
  'finding_path': _findingPath,
};

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

Future<void> _installWsHandler(
  MockServer server,
  Map<String, dynamic> integration,
) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});
    // The sidebar's unread-thread source opens its own connection that stalls
    // partway through this fixed sequence and closes at teardown.
    try {
      final projectSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': projectSub['scope'],
        'scope_id': projectSub['scope_id'],
      });

      await session.receiveJson();
      session.sendJson(_runsListResponse);

      final dagRequest = await session.receiveJson();
      session.sendJson(_dagResponse(dagRequest['run_id']));

      await session.receiveJson();
      session.sendJson(_runResponse(integration));

      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      return;
    }

    try {
      while (true) {
        await session.receiveJson();
      }
    } on StateError {
      // Socket closed: test teardown.
    }
  });
}

Future<void> _pumpMonitor(
  WidgetTester tester,
  Map<String, dynamic> integration,
) async {
  final server = await MockServer.start();
  server.respondTo('/health', _okHealth);
  await _installWsHandler(server, integration);
  addTearDown(server.stop);

  await tester.pumpWidget(
    ArtalizedApp(
      runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(
        pipelinesByProject: const {
          'proj-1': [_testPipeline],
        },
        runsByPipeline: const {
          'pipe-1': [_testRunningRun],
        },
      ),
      incidentsApiServiceFactory: () => FakeIncidentsApiService(),
      authClient: FakeAuthClient(),
      initialServerUrl: server.url,
      connectionPollInterval: const Duration(milliseconds: 200),
      connectionRequestTimeout: const Duration(seconds: 1),
      projectApiService: FakeProjectApiService(initialProjects: [_testProject]),
      pipelineApiService: FakePipelineApiService(
        initialPipelines: [_testPipeline],
      ),
      pipelineLauncherApiService: FakePipelineLauncherApiService(),
      pipelineOverviewApiServiceFactory: () => FakePipelineOverviewApiService(
        initialPipelines: const [_testPipeline],
        initialRunning: const [
          RunningRunSummary(pipelineId: 'pipe-1', run: _testRunningRun),
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();
  await openProjectInShell(tester);
  await openRunMonitorFromSidebar(tester, _testRunningRun.id);
  await pumpUntil(
    tester,
    () =>
        find.byType(DropdownButtonFormField<PipelineRun>).evaluate().isNotEmpty,
    description: 'monitor loaded',
    timeout: const Duration(seconds: 10),
  );
  await tester.tap(find.byKey(DagNodeWidget.nodeKey('deploy')));
  await tester.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('REQ-PIPELINE-123: recovered node links to its patch integration', () {
    testWidgets('AC-006: the completed recovered node shows the recovered '
        'badge and the integration link, and tapping the link opens the '
        'integration run', (tester) async {
      await _pumpMonitor(tester, _startedIntegration());

      expect(
        find.byKey(PipelineMonitorScreen.recoveredByWatchdogBadgeKey),
        findsOneWidget,
      );
      final link = find.byKey(PipelineMonitorScreen.integrationLinkKey);
      expect(link, findsOneWidget);
      expect(
        find.descendant(
          of: link,
          matching: find.text('Patch integration: run integrat'),
        ),
        findsOneWidget,
      );

      final integrationPageId = WorkbenchPage.idFor(
        kind: WorkbenchPageKind.runMonitor,
        runId: _integrationRunId,
      );
      expect(pagesOf(tester).activePage?.id, isNot(integrationPageId));

      // Tap the rendered link, not a callback.
      await tester.ensureVisible(link);
      await tester.tap(link);
      await pumpUntil(
        tester,
        () =>
            pagesOf(tester).activePage?.id == integrationPageId &&
            find.byType(DagNodeWidget).evaluate().isNotEmpty,
        description: 'the integration run page',
      );
      await tester.pumpAndSettle();

      expect(pagesOf(tester).activePage?.id, integrationPageId);
    });

    testWidgets('AC-005/AC-006: a not-started integration states the reason '
        'and offers no link', (tester) async {
      await _pumpMonitor(tester, _notStartedIntegration());

      final chip = find.byKey(PipelineMonitorScreen.integrationLinkKey);
      expect(chip, findsOneWidget);
      expect(
        find.descendant(
          of: chip,
          matching: find.textContaining(
            'Patch integration not started: the watchdog_integration '
            'setting is off',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: chip, matching: find.byType(InkWell)),
        findsNothing,
      );
    });
  });
}
