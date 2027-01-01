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

// Integration tests for REQ-PIPELINE-056 AC-004: the run monitor surfaces the
// actual failure on a failed run -- the engine's reason text plus the
// machine-readable classification -- instead of only a generic top-level
// literal.
//
// The `run_state_changed` fixture below mirrors the real wire shape emitted by
// `server/artalized_server/api.py`: every broadcast carries `failure_reason`
// and `failure_kind` alongside `run_id` / `status`, both NULL while the run has
// not failed. A fixture invented from assumptions would pass green against a
// server that never sends `failure_kind`, which is the false-green this
// project's testing rules call out explicitly.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/fake_auth_client.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_launcher_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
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

// REQ-UI-086: the workbench sidebar's Runs section is driven by
// `RunningPipelinesController`, a separate data source from
// `PipelineOverviewApiService.initialRunning` below -- both need the same
// fixture seeded so `_navigateToMonitor`'s sidebar row actually appears.
RunningPipelinesApiServiceFactory _runningPipelinesFactory() {
  return () => FakeRunningPipelinesApiService(
        pipelinesByProject: const {
          'proj-1': [_testPipeline],
        },
        runsByPipeline: const {
          'pipe-1': [_testRunningRun],
        },
      );
}

PipelineOverviewApiServiceFactory _overviewFactory() {
  return () => FakePipelineOverviewApiService(
        initialPipelines: const [_testPipeline],
        initialRunning: const [
          RunningRunSummary(pipelineId: 'pipe-1', run: _testRunningRun),
        ],
      );
}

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
  ],
};

final _dagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {
        'id': 'node-check',
        'label': 'Check Preconditions',
        'kind': 'script',
        'state': 'running',
      },
    ],
    'edges': <Map<String, dynamic>>[],
  },
};

final _nodeOutputsResponse = {
  'type': 'run',
  'run_id': 'run-1',
  'node_runs': <Map<String, dynamic>>[],
};

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

/// Installs a WS handler that drives the run to `failed` with the given
/// classification, using the real broadcast field names.
Future<void> _installFailingWsHandler(
  MockServer server, {
  required String failureReason,
  required String? failureKind,
}) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});

    // REQ-UI-086: seeding the fixture's running run into
    // `FakeRunningPipelinesApiService` (so it appears in the sidebar) also
    // makes `WorkbenchShell`'s `RunningPipelinesThreadUnreadSource` open its
    // own real monitor connection for it (to seed the unread-thread badge),
    // entirely independent of the connection this test drives through to
    // the monitor tab (see req_ui_064_test.dart's own rationale for the same
    // pattern). That second connection only ever asks for a project
    // subscribe and a chat thread list, never a DAG, so it stalls partway
    // through this fixed sequence and closes at test teardown -- wrap the
    // sequence so that expected close never surfaces as an uncaught
    // exception on the wrong connection.
    try {
      final projectSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': projectSub['scope'],
        'scope_id': projectSub['scope_id'],
      });

      await session.receiveJson();
      session.sendJson(_runsListResponse);

      await session.receiveJson();
      session.sendJson(_dagResponse);

      await session.receiveJson();
      session.sendJson(_nodeOutputsResponse);

      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      return;
    }

    // Give the monitor time to settle on the running state before failing it,
    // so the assertion proves the banner appeared in response to the
    // broadcast rather than having always been there.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    session.sendJson({
      'type': 'run_state_changed',
      'pipeline_id': 'pipe-1',
      'run_id': 'run-1',
      'status': 'failed',
      'failure_reason': failureReason,
      'failure_kind': failureKind,
    });

    await session.done.catchError((_) {});
  });
}

Future<void> _navigateToMonitor(WidgetTester tester) async {
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();

  await openProjectInShell(tester);

  // REQ-UI-086: the running pipeline's doorway to its monitor is now the
  // workbench sidebar's Runs section, not a `ProjectOverviewTab` tile.
  await openRunMonitorFromSidebar(tester, _testRunningRun.id);

  await pumpUntil(
    tester,
    () => find.byType(DropdownButtonFormField<PipelineRun>).evaluate().isNotEmpty
        || find.byKey(PipelineMonitorScreen.errorKey).evaluate().isNotEmpty,
    description: 'monitor loaded',
    timeout: const Duration(seconds: 10),
  );
}

Widget _app(MockServer server) => ArtalizedApp(
      runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
      incidentsApiServiceFactory: () => FakeIncidentsApiService(),
      authClient: FakeAuthClient(),
      initialServerUrl: server.url,
      connectionPollInterval: const Duration(milliseconds: 200),
      connectionRequestTimeout: const Duration(seconds: 1),
      projectApiService: FakeProjectApiService(initialProjects: [_testProject]),
      pipelineApiService:
          FakePipelineApiService(initialPipelines: [_testPipeline]),
      pipelineLauncherApiService: FakePipelineLauncherApiService(),
      pipelineOverviewApiServiceFactory: _overviewFactory(),
    );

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

  group('REQ-PIPELINE-056 AC-004: failure reason and classification', () {
    testWidgets(
      'a runtime node failure shows the node reason and the node-failure label',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installFailingWsHandler(
          server,
          failureReason:
              "node 'node-check': PRECONDITION FAILED: Nothing to optimize.",
          failureKind: 'node_failure',
        );
        addTearDown(server.stop);

        await tester.pumpWidget(_app(server));
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await pumpUntil(
          tester,
          () => find
              .byKey(PipelineMonitorScreen.runFailureBannerKey)
              .evaluate()
              .isNotEmpty,
          description: 'run failure banner',
          timeout: const Duration(seconds: 10),
        );

        expect(find.text('Node failure'), findsOneWidget);
        expect(
          find.text(
            "node 'node-check': PRECONDITION FAILED: Nothing to optimize.",
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a startup validation refusal is labelled a configuration error',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installFailingWsHandler(
          server,
          failureReason:
              r"node 'build': undeclared reference ${pipeline.missing}",
          failureKind: 'configuration_error',
        );
        addTearDown(server.stop);

        await tester.pumpWidget(_app(server));
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await pumpUntil(
          tester,
          () => find
              .byKey(PipelineMonitorScreen.runFailureBannerKey)
              .evaluate()
              .isNotEmpty,
          description: 'run failure banner',
          timeout: const Duration(seconds: 10),
        );

        expect(find.text('Configuration error'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(PipelineMonitorScreen.runFailureBannerKey),
            matching: find.text(
              r"node 'build': undeclared reference ${pipeline.missing}",
            ),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a run failed without a classification still renders its reason',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installFailingWsHandler(
          server,
          failureReason: 'legacy failure text',
          failureKind: null,
        );
        addTearDown(server.stop);

        await tester.pumpWidget(_app(server));
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await pumpUntil(
          tester,
          () => find
              .byKey(PipelineMonitorScreen.runFailureBannerKey)
              .evaluate()
              .isNotEmpty,
          description: 'run failure banner',
          timeout: const Duration(seconds: 10),
        );

        expect(find.text('legacy failure text'), findsOneWidget);
        expect(find.text('Node failure'), findsNothing);
        expect(find.text('Configuration error'), findsNothing);
      },
    );
  });
}
