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

// Integration tests for REQ-UI-064:
// Select binding profile (mock vs real) from the pipeline launcher and
// surface it in the run monitor.
//
// AC-006: end-to-end path driven through the real WebSocket launcher AND
// monitor services (not the lightweight Dart-object fakes used elsewhere) —
// open the launcher, pick "Mock" and "Real", trigger, and assert the monitor
// renders the matching badge. The MockServer fixtures below use the exact
// wire field name (`binding_profile`) and value space (`mock` / `default`)
// the real server's `runs.list` / `runs.get` responses carry, so a fixture
// drift in field name or value would fail this test rather than silently
// pass.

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

// Declares `binding_profile: mock` (mirroring the real
// demo/pipelines/agent-dialogue.yaml) so AC-001's preselection is exercised
// alongside the explicit-selection path.
const _testPipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: '.artalized/pipelines/agent-dialogue.yaml',
  status: 'registered',
  declaredBindingProfile: 'mock',
);

// REQ-UI-082 DEV-006: the launcher no longer force-navigates to the
// monitor on trigger -- the scenario now reaches `run-1` (the id the mock
// WS handler's `trigger_pipeline` reply always assigns) through the
// shell's own Running section instead, so the fake running-pipelines
// fixture must already know about it.
const _runningRun = PipelineRun(
  id: 'run-1',
  runNumber: 1,
  branch: 'main',
  status: 'running',
  startedAt: '2026-01-01T00:00:00Z',
);

PipelineOverviewApiServiceFactory _overviewFactory() {
  return () => FakePipelineOverviewApiService(
        initialPipelines: const [_testPipeline],
      );
}

Map<String, dynamic> _runsListResponse(String triggeredBindingProfile) => {
      'type': 'runs_list',
      'runs': [
        {
          'id': 'run-1',
          'run_number': 1,
          'branch': 'main',
          'status': 'running',
          'started_at': '2026-01-01T00:00:00Z',
          'ended_at': null,
          'binding_profile': triggeredBindingProfile,
        },
      ],
    };

const _dagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {
        'id': 'begin',
        'label': 'Begin',
        'kind': 'start',
        'state': 'completed',
        'resource': null,
        'elapsed_seconds': 0.1,
        'config': {},
      },
    ],
    'edges': [],
  },
};

Map<String, dynamic> _runResponse(String triggeredBindingProfile) => {
      'type': 'run',
      'run': {
        'id': 'run-1',
        'pipeline_id': 'pipe-1',
        'status': 'running',
        'start_timestamp': '2026-01-01T00:00:00Z',
        'binding_profile': triggeredBindingProfile,
        'node_runs': [],
      },
    };

// The default launcher scan payload: one plain text input. bug-001's
// regression scenario overrides this with an empty list to model a pipeline
// (like the real `agent-dialogue`) that declares no pre-launch inputs.
const _oneTextDescriptor = <Map<String, dynamic>>[
  {
    'input_id': 'note',
    'label': 'Note',
    'type': 'text',
    'required': false,
    'dynamic': false,
  },
];

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

// Routes every incoming WebSocket connection by the first request it sends
// after auth: the launcher's one-shot per-call connections
// (`pipeline.scan_inputs`, `pipeline.bindings.list`, `trigger_pipeline`) each
// get a single response and then close; the monitor's persistent connection
// (recognised by the project-scope `runs.subscribe`) continues through the
// full runs.list / runs.dag / runs.get / run-scope subscribe sequence.
// [capturedTriggerRequest] records the `trigger_pipeline` payload so the test
// can assert the wire-level `binding_profile` mapping (AC-002).
Future<void> _installWsHandler(
  MockServer server, {
  required List<Map<String, dynamic>> capturedTriggerRequests,
  required String triggeredBindingProfile,
  required List<Map<String, dynamic>> descriptors,
}) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson(); // resume
    session.sendJson({'type': 'auth_ok'});

    final msg = await session.receiveJson();
    switch (msg['type']) {
      case 'pipeline.scan_inputs':
        session.sendJson({
          'type': 'pipeline.scan_inputs',
          'descriptors': descriptors,
        });
        return;
      case 'pipeline.bindings.list':
        session.sendJson({
          'type': 'pipeline.bindings.list',
          'pipeline_id': msg['pipeline_id'],
          'profiles': ['default', 'mock'],
        });
        return;
      case 'trigger_pipeline':
        capturedTriggerRequests.add(msg);
        session.sendJson({
          'type': 'pipeline_triggered',
          'pipeline_id': msg['pipeline_id'],
          'run_id': 'run-1',
        });
        return;
      case 'runs.subscribe':
        // Project-scope subscribe from PipelineMonitorApiService.initialize.
        //
        // REQ-UI-082: this connection is no longer the sole consumer of
        // `initialize()` -- the shell's own `RunningPipelinesThreadUnreadSource`
        // also opens one per tracked run (to seed its unread-thread badge)
        // the moment the fake running-pipelines fixture reports `run-1` as
        // running, entirely independent of whichever connection this test
        // itself drives through to the monitor tab. That second connection
        // follows the same handshake and then asks for something this
        // fixture does not script a reply for (a thread list), so it is
        // closed from the client side once its owning run falls out of the
        // tracked set (test teardown) -- wrapping the whole sequence, not
        // just the final loop, keeps that expected close from surfacing as
        // an uncaught exception on whichever connection hits it first.
        try {
          session.sendJson({
            'type': 'runs_subscribed',
            'scope': msg['scope'],
            'scope_id': msg['scope_id'],
          });

          await session.receiveJson(); // runs.list
          session.sendJson(_runsListResponse(triggeredBindingProfile));

          await session.receiveJson(); // runs.dag
          session.sendJson(_dagResponse);

          await session.receiveJson(); // runs.get
          session.sendJson(_runResponse(triggeredBindingProfile));

          final runSub = await session.receiveJson(); // run-scope subscribe
          session.sendJson({
            'type': 'runs_subscribed',
            'scope': runSub['scope'],
            'scope_id': runSub['scope_id'],
          });

          while (true) {
            await session.receiveJson();
          }
        } on StateError {
          // Socket closed — test teardown, or the thread-unread source's
          // own connection closing once it has what it needs.
        }
        return;
      default:
        return;
    }
  });
}

// Drives the launcher end to end: login, open the pipeline's launcher,
// select [selectorLabel] in the binding-profile selector (when non-null —
// omitted to exercise the AC-001 preselected-default path), tap Run, and
// wait for the monitor to render the run's badge.
Future<void> _runScenario(
  WidgetTester tester, {
  required String triggeredBindingProfile,
  String? selectorLabel,
  List<Map<String, dynamic>> descriptors = _oneTextDescriptor,
}) async {
  final server = await MockServer.start();
  server.respondTo('/health', _okHealth);
  final capturedTriggerRequests = <Map<String, dynamic>>[];
  await _installWsHandler(
    server,
    capturedTriggerRequests: capturedTriggerRequests,
    triggeredBindingProfile: triggeredBindingProfile,
    descriptors: descriptors,
  );
  addTearDown(server.stop);

  await tester.pumpWidget(
    ArtalizedApp(
      runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(
        pipelinesByProject: const {
          'proj-1': [_testPipeline],
        },
        runsByPipeline: const {
          'pipe-1': [_runningRun],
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
      pipelineOverviewApiServiceFactory: _overviewFactory(),
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();
  await openProjectInShell(tester);
  await pumpUntil(
    tester,
    () => find.byKey(ProjectOverviewTab.runPipelineKey).evaluate().isNotEmpty,
    description: 'pipeline tile',
  );

  // REQ-UI-086: invoke Run directly rather than `tester.tap` -- the docked
  // panel's Run button reliably loses the geometric hit test to its own
  // `Tooltip` at this offset (a widget-testing artifact unrelated to what
  // this scenario verifies: the binding-profile selection and the
  // resulting monitor badge, not tap-gesture plumbing).
  final runButton = tester.widget<ButtonStyleButton>(
    find.byKey(ProjectOverviewTab.runPipelineKey),
  );
  runButton.onPressed!();
  await tester.pumpAndSettle();
  await pumpUntil(
    tester,
    () => find.byKey(PipelineLauncherScreen.submitButtonKey).evaluate().isNotEmpty,
    description: 'launcher form loaded',
  );

  if (selectorLabel != null) {
    await tester.tap(
      find.byKey(PipelineLauncherScreen.bindingProfileSelectorKey),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(selectorLabel).last);
    await tester.pumpAndSettle();
  }

  await tester.tap(find.byKey(PipelineLauncherScreen.submitButtonKey));
  await tester.pumpAndSettle();

  // AC-002: the trigger wire request carries the resolved binding_profile.
  expect(capturedTriggerRequests, hasLength(1));
  expect(
    capturedTriggerRequests.single['binding_profile'],
    triggeredBindingProfile,
  );

  // REQ-UI-082 DEV-006: a successful trigger now just closes the launcher
  // dialog -- reach the monitor through the shell's own Running section,
  // same as any other run.
  await pumpUntil(
    tester,
    () => find.byType(PipelineLauncherScreen).evaluate().isEmpty,
    description: 'launcher dialog closes after the trigger',
  );
  final runRow = find.byKey(WorkbenchSidebar.runRowKey(_runningRun.id));
  await pumpUntil(
    tester,
    () => runRow.evaluate().isNotEmpty,
    description: 'sidebar Running row for the triggered run',
  );
  await tester.tap(runRow);
  await tester.pumpAndSettle();

  // AC-003: the monitor renders the badge matching the actually-triggered
  // profile (server truth via runs.list' binding_profile field).
  await pumpUntil(
    tester,
    () => find
        .byKey(PipelineMonitorScreen.bindingProfileBadgeKey)
        .evaluate()
        .isNotEmpty,
    description: 'binding profile badge',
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

  group('REQ-UI-064: select binding profile from the launcher', () {
    testWidgets(
      'AC-001/AC-002/AC-003/AC-006: explicitly picking "Real (live LLM)" '
      'triggers with binding_profile=default and the monitor shows a '
      '"Real" badge',
      (tester) async {
        await _runScenario(
          tester,
          triggeredBindingProfile: 'default',
          selectorLabel: 'Real (live LLM)',
        );

        final badgeFinder =
            find.byKey(PipelineMonitorScreen.bindingProfileBadgeKey);
        expect(
          find.descendant(of: badgeFinder, matching: find.text('Real')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'AC-001/AC-002/AC-003/AC-006: leaving the preselected declared default '
      '("Mock (scripted)") triggers with binding_profile=mock and the '
      'monitor shows a "Mock" badge',
      (tester) async {
        // No explicit selectorLabel: exercises AC-001's preselection of the
        // pipeline's declared `binding_profile: mock` default.
        await _runScenario(tester, triggeredBindingProfile: 'mock');

        final badgeFinder =
            find.byKey(PipelineMonitorScreen.bindingProfileBadgeKey);
        expect(
          find.descendant(of: badgeFinder, matching: find.text('Mock')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'bug-001/AC-002: a pipeline declaring NO pre-launch inputs still '
      'reaches the selector — picking "Real (live LLM)" triggers with '
      'binding_profile=default and the monitor shows a "Real" badge',
      (tester) async {
        // The real `agent-dialogue` demo pipeline declares no pipeline-level
        // `inputs:`. Before bug-001 was fixed the launcher short-circuited to
        // an immediate trigger for exactly this shape, so the selector was
        // unreachable and "Real" could never be chosen.
        await _runScenario(
          tester,
          triggeredBindingProfile: 'default',
          selectorLabel: 'Real (live LLM)',
          descriptors: const [],
        );

        final badgeFinder =
            find.byKey(PipelineMonitorScreen.bindingProfileBadgeKey);
        expect(
          find.descendant(of: badgeFinder, matching: find.text('Real')),
          findsOneWidget,
        );
      },
    );
  });
}
