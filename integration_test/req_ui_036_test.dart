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
import 'helpers/monitor_navigation.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

// REQ-UI-036 AC-008: the node detail panel surfaces Configuration, Resolved
// Inputs, Status Timeline, Failure Detail, Source, and Output Preview as
// structured sub-sections. Driven end to end through the real WebSocket service
// against a MockServer whose `runs.dag` (per-node `config`) and `runs.get`
// (per-node-run `resolved_inputs` + timeline) fixtures mirror the real wire
// shape produced by the server changes in this requirement.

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

PipelineOverviewApiServiceFactory _overviewFactory() {
  return () => FakePipelineOverviewApiService(
        initialPipelines: const [_testPipeline],
        initialRunning: const [
          RunningRunSummary(pipelineId: 'pipe-1', run: _testRunningRun),
        ],
      );
}

// REQ-UI-086: the workbench sidebar's Runs section is driven by
// `RunningPipelinesController`, a separate data source from
// `PipelineOverviewApiService.initialRunning` above -- both need the same
// fixture seeded so `_pumpMonitor`'s sidebar row actually appears.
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

// A large value to exercise the collapse / view-raw affordance (AC-003).
final _largeInputValue = 'x' * 400;

// runs.dag: one node per type, each carrying its `config` blob. Interactive
// nodes are intentionally excluded — they route to the dedicated thread view,
// not the structured detail — so the Configuration interactive flag is
// exercised on a non-interactive node ('interactive: false').
final _dagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {
        'id': 'agent',
        'label': 'Plan',
        'kind': 'agent',
        'state': 'completed',
        'resource': 'planner',
        'elapsed_seconds': 1.2,
        'interactive': false,
        'config': {
          'model': 'sonnet',
          'contract': '.artalized/contracts/plan.md',
          'inputs': {'goal': '\${pipeline.goal}'},
        },
      },
      {
        'id': 'script',
        'label': 'Build',
        'kind': 'script',
        'state': 'completed',
        'resource': 'scripts/build.py',
        'elapsed_seconds': 0.5,
        'interactive': false,
        'config': {
          'script': 'scripts/build.py',
          'outputs': {
            'mode': 'routing',
            'map': {'pass': 'ok', 'fail': 'bad'},
          },
        },
      },
      {
        'id': 'gate',
        'label': 'Schedule gate',
        'kind': 'watch',
        'state': 'idle',
        'config': {
          'condition': {'type': 'schedule', 'cron': '0 * * * *'},
        },
      },
      {
        'id': 'inline',
        'label': 'Summarise',
        'kind': 'agent',
        'state': 'completed',
        'elapsed_seconds': 0.9,
        // REQ-UI-037: the server sends the full prompt text alongside the
        // inline-prompt flag so the Configuration section can render it.
        'config': {
          'has_inline_prompt': true,
          'prompt': 'Summarise the upstream output.\n'
              '\n'
              'Keep it to one sentence.',
        },
      },
      {
        'id': 'deploy',
        'label': 'Deploy',
        'kind': 'script',
        'state': 'failed',
        'resource': 'scripts/deploy.py',
        'elapsed_seconds': 0.3,
        'failure_reason': 'Deploy failed: exited non-zero',
        'config': {'script': 'scripts/deploy.py'},
      },
      {
        'id': 'idle_script',
        'label': 'Package',
        'kind': 'script',
        'state': 'running',
        'config': {'script': 'scripts/package.py'},
      },
      {
        'id': 'stdout_fail',
        'label': 'Publish',
        'kind': 'script',
        'state': 'failed',
        'resource': 'scripts/publish.py',
        'elapsed_seconds': 0.2,
        'failure_reason': 'Publish failed: exited non-zero',
        'config': {'script': 'scripts/publish.py'},
      },
    ],
    'edges': [
      {'source': 'agent', 'target': 'script'},
      {'source': 'script', 'target': 'gate'},
      {'source': 'gate', 'target': 'inline'},
      {'source': 'inline', 'target': 'deploy'},
      {'source': 'deploy', 'target': 'idle_script'},
      {'source': 'idle_script', 'target': 'stdout_fail'},
    ],
  },
};

// runs.get: node_runs carry resolved inputs (folded server-side from the
// variable store) and lifecycle timestamps. The idle 'gate' node has no
// node_run (never started). 'idle_script' is running with no output.
final _runResponse = {
  'type': 'run',
  'run': {
    'id': 'run-1',
    'pipeline_id': 'pipe-1',
    'status': 'running',
    'start_timestamp': '2026-01-01T00:00:00Z',
    'node_runs': [
      {
        'id': 'nr-agent',
        'run_id': 'run-1',
        'node_id': 'agent',
        'status': 'completed',
        'start_timestamp': '2026-01-01T10:00:00Z',
        'end_timestamp': '2026-01-01T10:00:01Z',
        'output': 'A concise implementation plan.',
        'output_detail': '{"kind": "agent"}',
        'resolved_inputs': {
          'goal': 'ship the detail panel',
          'context': _largeInputValue,
        },
      },
      {
        'id': 'nr-script',
        'run_id': 'run-1',
        'node_id': 'script',
        'status': 'completed',
        'start_timestamp': '2026-01-01T10:00:02Z',
        'end_timestamp': '2026-01-01T10:00:03Z',
        'output': 'build ok',
        'output_detail': null,
        'resolved_inputs': const {},
      },
      {
        'id': 'nr-deploy',
        'run_id': 'run-1',
        'node_id': 'deploy',
        'status': 'failed',
        'start_timestamp': '2026-01-01T10:00:04Z',
        'end_timestamp': '2026-01-01T10:00:05Z',
        'output': 'deploying...',
        'output_detail':
            '{"kind": "script", "stdout": "deploying...", '
            '"stderr": "connection refused on port 8080"}',
        'resolved_inputs': const {},
        // REQ-PIPELINE-072: the composed failed-node diagnostic — declared
        // input/output contract beside observed values, plus the granted
        // capability boundary.
        'failure_diagnostic': '{"node_id": "deploy", "node_type": "script", '
            '"declared_inputs": [], '
            '"declared_outputs": [{"name": "deploy_status", "type": "string", '
            '"required": true, "observed": null, "supplied": false}], '
            '"granted_capabilities": [], '
            '"capability_boundary_note": "these are the capabilities this '
            'node\'s execution was granted; they are a fixed boundary for '
            'this run and may not be exceeded by recovery", '
            '"configuration_finding": false, '
            '"configuration_finding_detail": null}',
      },
      {
        'id': 'nr-idle-script',
        'run_id': 'run-1',
        'node_id': 'idle_script',
        'status': 'running',
        'start_timestamp': '2026-01-01T10:00:06Z',
        'output': null,
        'output_detail': null,
        'resolved_inputs': const {},
      },
      {
        // A failed script that printed its diagnostic to stdout and left
        // stderr empty (AC-005 "stderr or stdout" fallback).
        'id': 'nr-stdout-fail',
        'run_id': 'run-1',
        'node_id': 'stdout_fail',
        'status': 'failed',
        'start_timestamp': '2026-01-01T10:00:07Z',
        'end_timestamp': '2026-01-01T10:00:08Z',
        'output': 'publishing...',
        'output_detail':
            '{"kind": "script", "stdout": "uploading artifact\\n'
            'registry rejected: quota exceeded", "stderr": ""}',
        'resolved_inputs': const {},
      },
    ],
  },
};

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

Future<void> _installWsHandler(MockServer server) async {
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
      session.sendJson(_runResponse);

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
}

Future<void> _pumpMonitor(WidgetTester tester) async {
  final server = await MockServer.start();
  server.respondTo('/health', _okHealth);
  await _installWsHandler(server);
  addTearDown(server.stop);

  await tester.pumpWidget(
    ArtalizedApp(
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
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();
  await openProjectInShell(tester);
  // REQ-UI-086: the running pipeline's doorway to its monitor is now the
  // workbench sidebar's Runs section, not a `ProjectOverviewTab` tile.
  await openRunMonitorFromSidebar(tester, _testRunningRun.id);
  await pumpUntil(
    tester,
    () => find.byType(DropdownButtonFormField<PipelineRun>).evaluate().isNotEmpty,
    description: 'monitor loaded',
    timeout: const Duration(seconds: 10),
  );
}

// REQ-UI-083 DEV-002: the inspector is now tabbed (task-05), so a section
// this file asserts on is only mounted once its own tab is active -- the
// inspector opens on Output by default for a non-HITL node (every node this
// file selects), and stays on whichever tab was last switched to across a
// later `selectDagNode` within the same test (no key ties `MonitorInspector` to
// the selected node, so its `State` -- and the active tab -- persists across
// reselection).
Future<void> _selectTab(WidgetTester tester, String tabName) async {
  await tester.tap(find.byKey(MonitorInspector.tabKey(tabName)));
  await tester.pumpAndSettle();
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

  group('REQ-UI-036: node detail panel sub-sections', () {
    testWidgets('AC-002: Configuration renders type-specific fields per node',
        (tester) async {
      await _pumpMonitor(tester);

      // Agent: type + model + contract-derived resource. Configuration lives
      // on the Overview tab (DEV-002) -- switch once; it stays active across
      // the later reselections below.
      await selectDagNode(tester, 'agent');
      await _selectTab(tester, 'Overview');
      expect(find.byKey(PipelineMonitorScreen.configurationSectionKey),
          findsOneWidget);
      // REQ-UI-083 AC-002: the Overview tab's own "at a glance" summary row
      // set (task-05) also shows a "Type"/"Model" row in the same format,
      // so these now render twice on this tab -- once from the summary,
      // once from the pre-existing Configuration sub-section below it.
      expect(find.textContaining('Type: Agent'), findsWidgets);
      expect(find.textContaining('Model: sonnet'), findsWidgets);
      expect(find.textContaining('Interactive: No'), findsOneWidget);

      // Watch: condition.type.
      await selectDagNode(tester, 'gate');
      expect(find.textContaining('Type: Watch'), findsWidgets);
      expect(find.textContaining('Condition: schedule'), findsOneWidget);

      // Script: interactive flag + routing outputs schema.
      await selectDagNode(tester, 'script');
      expect(find.textContaining('Type: Script'), findsWidgets);
      expect(find.textContaining('Script: scripts/build.py'), findsOneWidget);
      expect(find.textContaining('routing'), findsWidgets);
    });

    testWidgets(
        'AC-003: Resolved Inputs shown for a started node, absent before start',
        (tester) async {
      await _pumpMonitor(tester);

      // Resolved Inputs lives on the Inputs tab (DEV-002).
      await selectDagNode(tester, 'agent');
      await _selectTab(tester, 'Inputs');
      expect(find.byKey(PipelineMonitorScreen.resolvedInputsSectionKey),
          findsOneWidget);
      expect(find.textContaining('goal'), findsWidgets);
      expect(find.textContaining('ship the detail panel'), findsOneWidget);
      // A large value collapses with an Expand affordance (AC-003).
      expect(find.text('Expand'), findsWidgets);
      expect(find.text('View raw'), findsWidgets);

      // The idle watch node never started: no Resolved Inputs sub-section.
      await selectDagNode(tester, 'gate');
      expect(find.byKey(PipelineMonitorScreen.resolvedInputsSectionKey),
          findsNothing);
    });

    testWidgets(
        'AC-004: Status Timeline rendered for a started node, absent when idle',
        (tester) async {
      await _pumpMonitor(tester);

      // Status Timeline lives on the Overview tab (DEV-002).
      await selectDagNode(tester, 'agent');
      await _selectTab(tester, 'Overview');
      expect(find.byKey(PipelineMonitorScreen.statusTimelineSectionKey),
          findsOneWidget);
      // REQ-UI-083 AC-002: the Overview tab's own summary row also shows a
      // "Started" row in the same "Started: <humanTime>" format, so this now
      // renders twice on this tab -- once from the summary, once from the
      // Status Timeline sub-section below it.
      expect(find.textContaining('Started:'), findsWidgets);
      expect(find.textContaining('Duration: 1.2s'), findsOneWidget);

      // Completed script node reports a zero exit code.
      await selectDagNode(tester, 'script');
      expect(find.textContaining('Exit code: 0'), findsOneWidget);

      // Idle watch node has not started: no Status Timeline.
      await selectDagNode(tester, 'gate');
      expect(find.byKey(PipelineMonitorScreen.statusTimelineSectionKey),
          findsNothing);
    });

    testWidgets('AC-005: Failure Detail shown only on failure', (tester) async {
      await _pumpMonitor(tester);

      await selectDagNode(tester, 'deploy');
      expect(find.byKey(PipelineMonitorScreen.failureDetailSectionKey),
          findsOneWidget);
      expect(find.textContaining('Deploy failed: exited non-zero'),
          findsOneWidget);
      // The stderr surfaces in the Failure Detail tail and again in the full
      // Output Preview body — assert presence, not a single occurrence.
      expect(find.textContaining('connection refused on port 8080'),
          findsWidgets);
      // stderr present -> the tail is labelled STDERR, not STDOUT.
      // REQ-UI-081 AC-005 (pre-existing, unmasked by this task's own
      // DEV-005 hit-test fix above): every `SectionHeader` title renders
      // upper-cased, so the header text is "STDERR (LAST 20 LINES)", not
      // the mixed-case string this assertion checked for previously
      // (unreachable until now, since the test never got this far).
      expect(find.text('STDERR (LAST 20 LINES)'), findsOneWidget);
      expect(find.text('STDOUT (LAST 20 LINES)'), findsNothing);

      // REQ-PIPELINE-072: the declared-contract-vs-observed diagnostic
      // renders as its own sub-section — the declared output that was never
      // produced, and the granted-capability boundary.
      expect(find.byKey(PipelineMonitorScreen.failureDiagnosticSectionKey),
          findsOneWidget);
      expect(find.textContaining('deploy_status'), findsOneWidget);
      expect(find.textContaining('not produced'), findsOneWidget);
      expect(find.textContaining('Granted capabilities: none'),
          findsOneWidget);

      // AC-005 fallback: a failed script with empty stderr surfaces its
      // stdout tail under a STDOUT header instead of the empty-state note.
      await selectDagNode(tester, 'stdout_fail');
      expect(find.byKey(PipelineMonitorScreen.failureDetailSectionKey),
          findsOneWidget);
      expect(find.text('STDOUT (LAST 20 LINES)'), findsOneWidget);
      expect(find.textContaining('registry rejected: quota exceeded'),
          findsWidgets);
      expect(
          find.text('Node failed; no additional detail was captured.'),
          findsNothing);

      // A completed (non-failed) node has no Failure Detail sub-section.
      await selectDagNode(tester, 'agent');
      expect(find.byKey(PipelineMonitorScreen.failureDetailSectionKey),
          findsNothing);
    });

    testWidgets(
        'AC-006: Source link on script, declared contract on agent, '
        '"(inline prompt)" for inline',
        (tester) async {
      await _pumpMonitor(tester);

      // Source lives on the Overview tab (DEV-002).
      await selectDagNode(tester, 'agent');
      await _selectTab(tester, 'Overview');
      expect(find.byKey(PipelineMonitorScreen.sourceSectionKey), findsOneWidget);
      // The server names no file for this contract, so it reads as declared,
      // without a link.
      expect(
          find.byKey(PipelineMonitorScreen.sourceDeclaredKey), findsOneWidget);
      expect(find.byKey(PipelineMonitorScreen.sourceLinkKey), findsNothing);
      // REQ-UI-083 AC-002: the Overview tab's own summary row also shows a
      // "Contract" row with the raw config value -- both contain this
      // substring.
      expect(find.textContaining('.artalized/contracts/plan.md'),
          findsWidgets);

      await selectDagNode(tester, 'script');
      expect(find.byKey(PipelineMonitorScreen.sourceLinkKey), findsOneWidget);
      expect(find.textContaining('scripts/build.py'), findsWidgets);

      // Inline-prompt agent: no file link, reads "(inline prompt)".
      await selectDagNode(tester, 'inline');
      expect(find.byKey(PipelineMonitorScreen.sourceInlinePromptKey),
          findsOneWidget);
      expect(find.text('(inline prompt)'), findsOneWidget);
      expect(find.byKey(PipelineMonitorScreen.sourceLinkKey), findsNothing);
    });

    testWidgets(
        'REQ-UI-037 AC-004: Configuration renders the full inline prompt '
        'read-only for inline-prompt agents', (tester) async {
      await _pumpMonitor(tester);

      // Configuration lives on the Overview tab (DEV-002).
      await selectDagNode(tester, 'inline');
      await _selectTab(tester, 'Overview');
      expect(find.byKey(PipelineMonitorScreen.configurationSectionKey),
          findsOneWidget);
      // The full multi-paragraph prompt renders verbatim in the code-block
      // style row, alongside the "(inline prompt)" Source sub-section.
      final promptFinder =
          find.byKey(PipelineMonitorScreen.configPromptKey);
      expect(promptFinder, findsOneWidget);
      expect(
        tester.widget<SelectableText>(promptFinder).data,
        'Summarise the upstream output.\n'
        '\n'
        'Keep it to one sentence.',
      );
      expect(find.text('(inline prompt)'), findsOneWidget);

      // A contract-bound agent shows no prompt row.
      await selectDagNode(tester, 'agent');
      expect(find.byKey(PipelineMonitorScreen.configPromptKey), findsNothing);
    });

    testWidgets(
        'AC-007: Output Preview preserves the "No output recorded" empty state',
        (tester) async {
      await _pumpMonitor(tester);

      // The running node with no captured output shows the preserved note,
      // scoped to the Output Preview sub-section (not the whole panel).
      // Output is the inspector's default tab for a non-HITL node, so no
      // explicit switch is needed to see it.
      await selectDagNode(tester, 'idle_script');
      expect(find.byKey(PipelineMonitorScreen.outputPreviewSectionKey),
          findsOneWidget);
      expect(find.text('No output recorded for this node.'), findsOneWidget);

      // REQ-UI-083 DEV-002: Configuration is no longer visible in the same
      // screen at the same time -- it moved to its own Overview tab -- but
      // it still renders for this node once that tab is selected.
      await _selectTab(tester, 'Overview');
      expect(find.byKey(PipelineMonitorScreen.configurationSectionKey),
          findsOneWidget);
    });
  });
}
