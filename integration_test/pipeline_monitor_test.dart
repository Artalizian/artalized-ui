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

// Shared test fixtures.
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

// DAG fixture: three nodes (agent → script → logic), no parallel branches.
// Response types follow the asymmetric request/response naming the client
// expects (see `WebSocketPipelineMonitorApiService._routeMessage`): requests
// use dotted names, responses use underscored / shorter names.
final _dagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {'id': 'node-workflow', 'label': 'Research', 'kind': 'agent', 'state': 'completed'},
      {'id': 'node-script', 'label': 'Build', 'kind': 'script', 'state': 'running'},
      {'id': 'node-logic', 'label': 'Decide', 'kind': 'agent_router', 'state': 'idle'},
    ],
    'edges': [
      {'source': 'node-workflow', 'target': 'node-script'},
      {'source': 'node-script', 'target': 'node-logic'},
    ],
  },
};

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

// The router resolves 'run' by completing the outputs completer with an empty
// map; actual outputs accumulate via node.output_chunk streaming.
final _nodeOutputsResponse = {
  'type': 'run',
  'run_id': 'run-1',
  'node_runs': [],
};

// REQ-PIPELINE-057: a `runs.get` response whose node_runs carry captured
// output + output_detail. This is the at-rest retrieval path the requirement
// adds — completed/historical nodes render their real output with no live
// output chunks. node-workflow is completed with an agent transcript;
// node-logic is completed with a branch + rationale; node-script is completed
// with genuinely no output (to exercise the explicit no-output state).
final _capturedNodeOutputsResponse = {
  'type': 'run',
  'run': {
    'id': 'run-1',
    'pipeline_id': 'pipe-1',
    'status': 'completed',
    'start_timestamp': '2026-01-01T00:00:00Z',
    'node_runs': [
      {
        'id': 'nr-workflow',
        'run_id': 'run-1',
        'node_id': 'node-workflow',
        'status': 'completed',
        'start_timestamp': '2026-01-01T00:00:01Z',
        'output': 'The change is a one-line docs fix.',
        'output_detail': '{"kind": "agent"}',
      },
      {
        'id': 'nr-logic',
        'run_id': 'run-1',
        'node_id': 'node-logic',
        'status': 'completed',
        'start_timestamp': '2026-01-01T00:00:02Z',
        'output': 'branch-a',
        'output_detail':
            '{"kind": "agent_router", "selected_channel": "branch-a", '
            '"criteria": "Is the change safe to merge?"}',
      },
      {
        'id': 'nr-script',
        'run_id': 'run-1',
        'node_id': 'node-script',
        'status': 'completed',
        'start_timestamp': '2026-01-01T00:00:03Z',
        'output': null,
        'output_detail': null,
      },
      // bug-001: a routing script node (outputs_config). Its `output` is the
      // matched channel key, but the detail carries the real stdout/stderr so
      // the monitor renders the script output, not the channel key, under STDOUT.
      {
        'id': 'nr-routing',
        'run_id': 'run-1',
        'node_id': 'node-routing',
        'status': 'completed',
        'start_timestamp': '2026-01-01T00:00:04Z',
        'output': 'validated',
        'output_detail': '{"kind": "script", "routed_channel": "validated", '
            '"stdout": "all checks passed", "stderr": ""}',
      },
    ],
  },
};

// DAG where all three nodes are completed, so the at-rest output path drives
// the detail pane (the running/idle states would otherwise short-circuit).
final _completedDagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {'id': 'node-workflow', 'label': 'Research', 'kind': 'agent', 'state': 'completed'},
      {'id': 'node-script', 'label': 'Build', 'kind': 'script', 'state': 'completed'},
      {'id': 'node-logic', 'label': 'Decide', 'kind': 'agent_router', 'state': 'completed'},
      {'id': 'node-routing', 'label': 'Validate', 'kind': 'script', 'state': 'completed'},
    ],
    'edges': [
      {'source': 'node-workflow', 'target': 'node-script'},
      {'source': 'node-script', 'target': 'node-logic'},
      {'source': 'node-logic', 'target': 'node-routing'},
    ],
  },
};

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

// Drives the monitor: logs in, navigates project → sidebar run row →
// monitor. Tapping the sidebar's running row opens the monitor directly for
// the already-running run; the launcher path (REQ-UI-015) only applies when
// invoking a NEW run from the pipelines table.
Future<void> _navigateToMonitor(WidgetTester tester) async {
  // Log in.
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();

  // Tap project tile.
  await openProjectInShell(tester);

  // REQ-UI-086: wait for the fixture's running run to appear in the
  // sidebar's Runs section, then tap it to open the monitor.
  await openRunMonitorFromSidebar(tester, _testRunningRun.id);

  // Wait for the monitor to finish loading (WS round-trip completes async).
  await pumpUntil(
    tester,
    () => find.byType(DropdownButtonFormField<PipelineRun>).evaluate().isNotEmpty
        || find.byKey(PipelineMonitorScreen.errorKey).evaluate().isNotEmpty,
    description: 'monitor loaded',
    timeout: const Duration(seconds: 10),
  );
}

Future<void> _installWsHandler(MockServer server) async {
  server.respondToWebSocket('/', (session) async {
    // 1. Auth.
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
      // 2. Project subscription (initialize → _subscribeProject).
      final projectSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': projectSub['scope'],
        'scope_id': projectSub['scope_id'],
      });

      // 3. Runs list.
      await session.receiveJson();
      session.sendJson(_runsListResponse);

      // 4. DAG for the selected run.
      await session.receiveJson();
      session.sendJson(_dagResponse);

      // 5. Node outputs (lifecycle).
      await session.receiveJson();
      session.sendJson(_nodeOutputsResponse);

      // 6. Per-run subscription (selectRun → subscribeRun).
      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      // Socket closed — test teardown, or the thread-unread source's own
      // connection closing once it has what it needs.
      return;
    }

    // 7. Push node output chunks so TC-003 can find transcript / stdout /
    //    branch-decision text when a node is selected.
    session.sendJson({
      'type': 'node.output_chunk',
      'run_id': 'run-1',
      'node_id': 'node-workflow',
      'content': 'Researching the topic...\nDone.',
    });
    session.sendJson({
      'type': 'node.output_chunk',
      'run_id': 'run-1',
      'node_id': 'node-script',
      'content': 'Building...\nSuccess.',
    });
    session.sendJson({
      'type': 'node.output_chunk',
      'run_id': 'run-1',
      'node_id': 'node-logic',
      'content': 'branch-a',
    });

    // 8. Push a state transition after a delay long enough for the test to
    //    verify the "before" state first (2s), but short enough to fit within
    //    the pumpUntil 5s timeout in TC-007.
    await Future<void>.delayed(const Duration(milliseconds: 2000));
    session.sendJson({
      'type': 'node_run_state_changed',
      'run_id': 'run-1',
      'node_id': 'node-script',
      'state': 'completed',
    });

    // Keep the socket open for the lifetime of the test.
    await session.done.catchError((_) {});
  });
}

// REQ-PIPELINE-057: WS handler that returns captured at-rest node output via
// `runs.get` and pushes NO output chunks, so the detail pane must render from
// the persisted output_detail alone.
Future<void> _installCapturedOutputWsHandler(MockServer server) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});

    // REQ-UI-086: swallow the stray thread-unread connection's early close
    // (see _installWsHandler's rationale above).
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
      session.sendJson(_completedDagResponse);

      await session.receiveJson();
      session.sendJson(_capturedNodeOutputsResponse);

      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      return;
    }

    // No node.output_chunk pushes: output must come from runs.get alone.
    await session.done.catchError((_) {});
  });
}

// REQ-PIPELINE-058: DAG with a single running agent (agent-kind,
// non-interactive) node, used to verify live streaming render in the detail
// pane while the node is running.
final _runningAgentDagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {'id': 'node-agent', 'label': 'Reason', 'kind': 'agent', 'state': 'running'},
    ],
    'edges': [],
  },
};

// REQ-PIPELINE-058: a `runs.get` response for a completed agent node carrying
// the persisted incremental stream in `output_chunks`. No live pushes: the
// detail pane must replay the full reasoning/tool-call transcript (AC-005).
final _replayAgentDagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {'id': 'node-agent', 'label': 'Reason', 'kind': 'agent', 'state': 'completed'},
    ],
    'edges': [],
  },
};

final _replayAgentOutputsResponse = {
  'type': 'run',
  'run': {
    'id': 'run-1',
    'pipeline_id': 'pipe-1',
    'status': 'completed',
    'start_timestamp': '2026-01-01T00:00:00Z',
    'node_runs': [
      {
        'id': 'nr-agent',
        'run_id': 'run-1',
        'node_id': 'node-agent',
        'status': 'completed',
        'start_timestamp': '2026-01-01T00:00:01Z',
        'output': 'FINAL ANSWER',
        'output_detail': '{"kind": "agent"}',
        'output_chunks': _replayAgentChunkContents,
      },
    ],
  },
};

// Live streaming: a running agent node that receives node.output_chunk frames.
Future<void> _installRunningAgentWsHandler(MockServer server) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});
    // REQ-UI-086: swallow the stray thread-unread connection's early close
    // (see _installWsHandler's rationale above).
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
      session.sendJson(_runningAgentDagResponse);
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
    // Stream incremental agent reasoning/tool-call chunks while running.
    session.sendJson({
      'type': 'node.output_chunk',
      'run_id': 'run-1',
      'node_id': 'node-agent',
      'content': 'Reasoning: step one\n',
    });
    session.sendJson({
      'type': 'node.output_chunk',
      'run_id': 'run-1',
      'node_id': 'node-agent',
      'content': '[tool] Grep {"q": "x"}\n',
    });
    await session.done.catchError((_) {});
  });
}

// bug-002: a `runs.get` response for a STILL-RUNNING agent node whose
// getNodeOutputs already carries partial output_chunks folded from persisted
// storage. This is the pre-fix worst case: it populates nodeOutputs for a
// running node. The controller guard must NOT treat this partial transcript as
// terminal and freeze the pane — subsequent live chunks must keep rendering.
final _midStreamAttachOutputsResponse = {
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
        'node_id': 'node-agent',
        'status': 'running',
        'start_timestamp': '2026-01-01T00:00:01Z',
        'output': null,
        'output_detail': '{"kind": "agent"}',
        'output_chunks': _midStreamPartialChunks,
      },
    ],
  },
};

// The partial chunks already persisted when the UI attaches mid-stream.
const _midStreamPartialChunks = <String>[
  'PARTIAL: reasoning already streamed',
];

// The genuinely-new chunk pushed after the UI has attached mid-stream. It must
// render — the guard must not drop it because a partial transcript exists.
const _midStreamLiveChunk = 'LIVE: brand new chunk after attach';

// Mid-stream attach: runs.get returns a running node with partial output_chunks
// (populating nodeOutputs), then the server replays those partial chunks AND
// pushes a genuinely-new live chunk. Exercises the bug-002 regression: the
// later live chunk must render and the partial transcript must not double.
Future<void> _installMidStreamAttachWsHandler(MockServer server) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});
    // REQ-UI-086: swallow the stray thread-unread connection's early close
    // (see _installWsHandler's rationale above).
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
      session.sendJson(_runningAgentDagResponse);
      await session.receiveJson();
      session.sendJson(_midStreamAttachOutputsResponse);
      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      return;
    }
    // Real server behaviour on run-scope subscribe: replay the persisted
    // partial chunks as live frames, then continue with genuinely-new chunks
    // as the node keeps streaming.
    for (final chunk in _midStreamPartialChunks) {
      session.sendJson({
        'type': 'node.output_chunk',
        'run_id': 'run-1',
        'node_id': 'node-agent',
        'content': chunk,
      });
    }
    session.sendJson({
      'type': 'node.output_chunk',
      'run_id': 'run-1',
      'node_id': 'node-agent',
      'content': _midStreamLiveChunk,
    });
    await session.done.catchError((_) {});
  });
}

// Replay: a completed agent node whose persisted stream comes back via runs.get.
Future<void> _installReplayAgentWsHandler(MockServer server) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});
    // REQ-UI-086: swallow the stray thread-unread connection's early close
    // (see _installWsHandler's rationale above).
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
      session.sendJson(_replayAgentDagResponse);
      await session.receiveJson();
      session.sendJson(_replayAgentOutputsResponse);
      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      return;
    }
    // Match the real server: on run-scope subscribe, _replay_output_chunks_for_run
    // re-emits EVERY persisted chunk as a live node.output_chunk frame. runs.get
    // has already folded those same chunks into the node transcript, so the
    // controller must treat nodeOutputs as the single source of truth and drop
    // these replayed frames — otherwise the transcript renders twice (bug-001).
    for (final chunk in _replayAgentChunkContents) {
      session.sendJson({
        'type': 'node.output_chunk',
        'run_id': 'run-1',
        'node_id': 'node-agent',
        'content': chunk,
      });
    }
    await session.done.catchError((_) {});
  });
}

// The persisted chunk contents the real server replays on subscribe — the same
// strings runs.get folds into the node transcript via output_chunks.
const _replayAgentChunkContents = <String>[
  'Reasoning: inspect the file',
  '[tool] Read {"path": "a.py"}',
  'FINAL ANSWER',
];

// arch-002: the persisted chunk contents for a CANCELLED agent node. The server
// folds these into runs.get output_chunks (cancelled is in
// _TERMINAL_NODE_RUN_STATUSES) AND replays them as live frames on subscribe. The
// UI must treat DagNodeState.cancelled as terminal so the replayed frames are
// dropped and the transcript renders exactly once — the same drop branch as
// completed/failed, never the eviction path.
const _cancelledAgentChunkContents = <String>[
  'Reasoning: partial before cancel',
  '[tool] Read {"path": "b.py"}',
  'CANCELLED MIDWAY',
];

// runs.get DAG for a cancelled agent node: state 'cancelled' maps to the
// terminal DagNodeState.cancelled (not idle).
final _cancelledAgentDagResponse = {
  'type': 'run_dag',
  'dag': {
    'run_id': 'run-1',
    'nodes': [
      {'id': 'node-agent', 'label': 'Reason', 'kind': 'agent', 'state': 'cancelled'},
    ],
    'edges': [],
  },
};

final _cancelledAgentOutputsResponse = {
  'type': 'run',
  'run': {
    'id': 'run-1',
    'pipeline_id': 'pipe-1',
    'status': 'cancelled',
    'start_timestamp': '2026-01-01T00:00:00Z',
    'node_runs': [
      {
        'id': 'nr-agent',
        'run_id': 'run-1',
        'node_id': 'node-agent',
        'status': 'cancelled',
        'start_timestamp': '2026-01-01T00:00:01Z',
        'output': 'CANCELLED MIDWAY',
        'output_detail': '{"kind": "agent"}',
        'output_chunks': _cancelledAgentChunkContents,
      },
    ],
  },
};

// Replay: a cancelled agent node whose persisted stream comes back via runs.get
// and is then replayed as live frames — mirrors the real server for cancelled.
Future<void> _installCancelledAgentWsHandler(MockServer server) async {
  server.respondToWebSocket('/', (session) async {
    await session.receiveJson();
    session.sendJson({'type': 'auth_ok'});
    // REQ-UI-086: swallow the stray thread-unread connection's early close
    // (see _installWsHandler's rationale above).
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
      session.sendJson(_cancelledAgentDagResponse);
      await session.receiveJson();
      session.sendJson(_cancelledAgentOutputsResponse);
      final runSub = await session.receiveJson();
      session.sendJson({
        'type': 'runs_subscribed',
        'scope': runSub['scope'],
        'scope_id': runSub['scope_id'],
      });
    } on StateError {
      return;
    }
    for (final chunk in _cancelledAgentChunkContents) {
      session.sendJson({
        'type': 'node.output_chunk',
        'run_id': 'run-1',
        'node_id': 'node-agent',
        'content': chunk,
      });
    }
    await session.done.catchError((_) {});
  });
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

  group('PipelineMonitorScreen', () {
    testWidgets(
      'TC-001 + TC-002 + TC-007: navigates from pipeline list and renders '
      'DAG with colour-coded nodes; run selector is populated (AC-001, AC-002, AC-007)',
      (tester) async {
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
            projectApiService: FakeProjectApiService(
              initialProjects: [_testProject],
            ),
            pipelineApiService: FakePipelineApiService(
              initialPipelines: [_testPipeline],
            ),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        // Both panes are visible by default.
        expect(
          find.byKey(PipelineMonitorScreen.dagOverviewViewKey),
          findsOneWidget,
        );

        // All three nodes are rendered (AC-001).
        expect(find.byKey(DagNodeWidget.nodeKey('node-workflow')), findsOneWidget);
        expect(find.byKey(DagNodeWidget.nodeKey('node-script')), findsOneWidget);
        expect(find.byKey(DagNodeWidget.nodeKey('node-logic')), findsOneWidget);

        // Run selector is present and populated (AC-002).
        expect(
          find.byKey(PipelineMonitorScreen.runSelectorKey),
          findsOneWidget,
        );
        expect(find.text('#1 · main'), findsOneWidget);
      },
    );

    testWidgets(
      'TC-003: selecting a agent node shows LLM transcript (AC-003)',
      (tester) async {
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
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        // Tap the agent node.
        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-workflow')));
        await tester.pumpAndSettle();

        // Should have switched to node detail sub-view.
        expect(
          find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
          findsOneWidget,
        );
        expect(find.textContaining('Researching'), findsOneWidget);
      },
    );

    testWidgets(
      'TC-003: selecting a script node shows stdout/stderr output (AC-003)',
      (tester) async {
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
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-script')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
          findsOneWidget,
        );
        expect(find.textContaining('Building'), findsOneWidget);
      },
    );

    testWidgets(
      'TC-003: selecting an agent router node shows branch decision (AC-003)',
      (tester) async {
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
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-logic')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
          findsOneWidget,
        );
        expect(find.textContaining('branch-a'), findsOneWidget);
      },
    );

    // -- REQ-PIPELINE-057: captured at-rest output via runs.get -------------

    Future<void> pumpCapturedOutputMonitor(WidgetTester tester) async {
      final server = await MockServer.start();
      server.respondTo('/health', _okHealth);
      await _installCapturedOutputWsHandler(server);
      addTearDown(server.stop);

      await tester.pumpWidget(
        ArtalizedApp(
          runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
          authClient: FakeAuthClient(),
          initialServerUrl: server.url,
          connectionPollInterval: const Duration(milliseconds: 200),
          connectionRequestTimeout: const Duration(seconds: 1),
          projectApiService:
              FakeProjectApiService(initialProjects: [_testProject]),
          pipelineApiService:
              FakePipelineApiService(initialPipelines: [_testPipeline]),
          pipelineLauncherApiService: FakePipelineLauncherApiService(),
          pipelineOverviewApiServiceFactory: _overviewFactory(),
        ),
      );
      await tester.pumpAndSettle();
      await _navigateToMonitor(tester);
    }

    testWidgets(
      'TC-004: completed agent node renders captured transcript from runs.get '
      '(AC-002, AC-004)',
      (tester) async {
        await pumpCapturedOutputMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-workflow')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
          findsOneWidget,
        );
        // The captured agent transcript renders (no output chunks were sent).
        expect(
          find.textContaining('one-line docs fix'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'TC-003: completed agent router node renders selected branch + rationale from '
      'runs.get (AC-003)',
      (tester) async {
        await pumpCapturedOutputMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-logic')));
        await tester.pumpAndSettle();

        // REQ-UI-083 task-05: the fired branch now lives in two different
        // inspector tabs -- the Overview tab's Status Timeline sub-section
        // ("Branch fired: branch-a") and the Output tab's BRANCH DECISION
        // block ("Branch: branch-a") -- so only one is mounted at a time. A
        // agent router node is not HITL-capable, so the inspector opens on Output
        // by default (see MonitorInspector's default-tab rule).
        expect(find.textContaining('branch-a'), findsOneWidget);
        // AC-003: the evaluated criteria (rationale) is shown, not only the
        // branch key.
        expect(
          find.byKey(PipelineMonitorScreen.logicRationaleKey),
          findsOneWidget,
        );
        expect(
          find.textContaining('safe to merge'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'TC-002: completed node with no captured output states so explicitly',
      (tester) async {
        await pumpCapturedOutputMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-script')));
        await tester.pumpAndSettle();

        // AC-002: an output-bearing node that produced nothing says so
        // explicitly rather than the ambiguous "No output recorded".
        expect(
          find.byKey(PipelineMonitorScreen.noOutputKey),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'bug-001: routing script node renders real stdout + routed channel, '
      'not the channel key under STDOUT (AC-001)',
      (tester) async {
        await pumpCapturedOutputMonitor(tester);

        // REQ-UI-083 DEV-005: this DAG has four stacked levels (a straight
        // chain), and the canvas renderer -- now the default (AC-001) -- lays
        // every node out at its full-scale canvas position regardless of the
        // viewport's own size. Left un-fitted, 'node-routing' (the fourth
        // level) renders past the bottom of the InteractiveViewer's clipped
        // viewport: `tester.tap` still resolves a global offset for it (the
        // clip does not move the coordinate space, only what paints), and
        // that offset lands on whatever real content is visible there
        // instead (the bottom panel), so the node is never actually
        // selected. Fitting the view -- exactly the affordance AC-001 added
        // for this -- scales the whole DAG into the visible viewport first,
        // the same way a real user would before selecting a node that deep
        // in a tall DAG.
        await tester.tap(find.byKey(CanvasDagRenderer.fitToViewKey));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-routing')));
        await tester.pumpAndSettle();

        // The real script stdout is surfaced ...
        expect(find.textContaining('all checks passed'), findsOneWidget);
        // ... and the matched channel is shown as the routed channel ...
        expect(
          find.byKey(PipelineMonitorScreen.scriptRoutedChannelKey),
          findsOneWidget,
        );
        expect(find.textContaining('Routed to: validated'), findsOneWidget);
        // ... but the channel key is never mislabelled under STDOUT.
        expect(find.textContaining('STDOUT:\nvalidated'), findsNothing);
      },
    );

    testWidgets(
      'TC-006: selecting a node highlights it in the DAG and shows detail '
      'in the same view simultaneously (AC-006)',
      (tester) async {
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
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        // REQ-UI-125: the canvas is visible from the start and the detail
        // pane only joins it once a node is selected.
        expect(find.byKey(PipelineMonitorScreen.dagOverviewViewKey), findsOneWidget);
        expect(find.byKey(PipelineMonitorScreen.nodeDetailViewKey), findsNothing);

        // Select a node.
        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-workflow')));
        await tester.pumpAndSettle();

        // The agent node is highlighted in the DAG.
        final nodeWidget = tester.widget<DagNodeWidget>(
          find.byKey(DagNodeWidget.nodeKey('node-workflow')),
        );
        expect(nodeWidget.isSelected, isTrue);

        // The detail pane shows the transcript without any navigation.
        expect(find.textContaining('Researching'), findsOneWidget);

        // The DAG pane is still visible alongside the detail.
        expect(find.byKey(PipelineMonitorScreen.dagOverviewViewKey), findsOneWidget);
        expect(find.byKey(PipelineMonitorScreen.nodeDetailViewKey), findsOneWidget);
      },
    );

    testWidgets(
      'TC-007: real-time state transitions update the DAG colours (AC-007)',
      (tester) async {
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
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        // Initially node-script is 'running'.
        final scriptNodeBefore = tester.widget<DagNodeWidget>(
          find.byKey(DagNodeWidget.nodeKey('node-script')),
        );
        expect(scriptNodeBefore.node.state, DagNodeState.running);

        // Wait for the pushed 'completed' state change (300 ms delay in WS handler).
        await pumpUntil(
          tester,
          () {
            final widgets = tester.widgetList<DagNodeWidget>(
              find.byKey(DagNodeWidget.nodeKey('node-script')),
            );
            return widgets.any(
              (w) => w.node.state == DagNodeState.completed,
            );
          },
          description: 'node-script state → completed',
          timeout: const Duration(seconds: 5),
        );
      },
    );

    testWidgets(
      'TC-005: HITL node is flagged with a badge; selecting it embeds the '
      'unified thread view inline in the right panel '
      '(REQ-UI-050 AC-020)',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        // Provide a DAG snapshot with one HITL-paused node. Response types
        // follow the asymmetric request/response naming the client expects
        // (see `WebSocketPipelineMonitorApiService._routeMessage`).
        server.respondToWebSocket('/', (session) async {
          // 1. Auth resume.
          await session.receiveJson();
          session.sendJson({'type': 'auth_ok'});

          // REQ-UI-086: swallow the stray thread-unread connection's early
          // close (see _installWsHandler's rationale above).
          try {
            // 2. Project subscription.
            final projectSub = await session.receiveJson();
            session.sendJson({
              'type': 'runs_subscribed',
              'scope': projectSub['scope'],
              'scope_id': projectSub['scope_id'],
            });

            // 3. Runs list.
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

            // 4. DAG for run-1.
            await session.receiveJson();
            session.sendJson({
              'type': 'run_dag',
              'run_id': 'run-1',
              'dag': {
                'run_id': 'run-1',
                'nodes': [
                  {
                    'id': 'node-hitl',
                    'label': 'Review',
                    'kind': 'agent',
                    'state': 'hitl_needed',
                  },
                ],
                'edges': [],
              },
            });

            // 5. Per-run lifecycle (node_runs); outputs would stream via
            //    `node.output_chunk` pushes — empty here.
            await session.receiveJson();
            session.sendJson({
              'type': 'run',
              'run_id': 'run-1',
              'node_runs': [],
            });

            // 6. Run subscription.
            final runSub = await session.receiveJson();
            session.sendJson({
              'type': 'runs_subscribed',
              'scope': runSub['scope'],
              'scope_id': runSub['scope_id'],
            });
          } on StateError {
            return;
          }

          // Push hitl.pending so the controller can resolve node_run_id behind
          // the signpost's "Respond in thread" CTA (REQ-UI-050 arch-004).
          session.sendJson({
            'type': 'hitl.pending',
            'run_id': 'run-1',
            'node_id': 'node-hitl',
            'node_run_id': 'node-hitl-run-0',
            'node_label': 'Review',
            'timestamp': '2026-01-01T00:00:01Z',
          });

          await session.done.catchError((_) {});
        });
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
          runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        // HITL badge should be visible (AC-005).
        expect(
          find.byKey(DagNodeWidget.hitlBadgeKey('node-hitl')),
          findsOneWidget,
        );

        // Wait for the pending notification to land so the embedded thread
        // can resolve the node_run_id for the open turn.
        await tester.pump(const Duration(milliseconds: 100));

        // Selecting a HITL node embeds the unified thread view inline in the
        // right panel (AC-020): node output and the HITL conversation share one
        // surface — no signpost, no "Respond in thread" navigation hop. The
        // thread's reply input and conversation behaviour are covered in detail
        // by node_detail_test.dart; here we assert the pane embeds the view.
        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-hitl')));
        await tester.pump();
        await pumpUntil(
          tester,
          () => find.byType(NodeThreadView).evaluate().isNotEmpty,
          description: 'unified thread view embedded in right panel',
          timeout: const Duration(seconds: 5),
        );
      },
    );

    testWidgets(
      'TC-006: selecting a running interactive node keeps the unified thread '
      'inline (it does not collapse to "No output recorded") '
      '(REQ-UI-050 AC-020, bug-010)',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        // A single interactive agent node that has resumed between dialogue
        // turns: kind=agent, interactive=true, state=running. Before
        // bug-010 the monitor pane only embedded the thread while the node was
        // `hitl_needed`, so a resumed interactive node fell through to the
        // "No output recorded" empty state and the conversation disappeared.
        server.respondToWebSocket('/', (session) async {
          await session.receiveJson();
          session.sendJson({'type': 'auth_ok'});

          // REQ-UI-086: swallow the stray thread-unread connection's early
          // close (see _installWsHandler's rationale above).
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

            // The embedded thread reconstructs durable history on open
            // (AC-016). Answer the hitl.history request with one resolved
            // turn so the prior conversation renders read-only while the
            // node runs.
            await _drainUntilHistory(
              session,
              runId: 'run-1',
              nodeId: 'node-agent',
            );
          } on StateError {
            return;
          }

          await session.done.catchError((_) {});
        });
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
          runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-agent')));
        await tester.pump();
        await pumpUntil(
          tester,
          () => find.byType(NodeThreadView).evaluate().isNotEmpty,
          description: 'unified thread embedded for a running interactive node',
          timeout: const Duration(seconds: 5),
        );
        // The collapse-to-empty-state regression must be gone.
        expect(find.text('No output recorded for this node.'), findsNothing);
      },
    );

    testWidgets(
      'REQ-UI-033 bug-002: an interactive SCRIPT node drops a live '
      'node.output_chunk through the real showTranscript wiring in '
      'pipeline_monitor_screen.dart, while the prompt/response controls '
      'still render',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        // Unlike node_detail_test.dart's AC-004 group (which constructs
        // NodeThreadView directly with an explicit showTranscript param) and
        // req_ui_033_test.dart's AC-006 sub-flow, this drives the real
        // PipelineMonitorScreen so `showTranscript: node.kind ==
        // DagNodeKind.agent` is exercised end-to-end for a `kind: script`,
        // `interactive: true` node -- a regression in that comparison itself
        // would not be caught by any other test in this suite.
        server.respondToWebSocket('/', (session) async {
          await session.receiveJson();
          session.sendJson({'type': 'auth_ok'});

          // REQ-UI-086: swallow the stray thread-unread connection's early
          // close (see _installWsHandler's rationale above).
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
                    'id': 'node-script',
                    'label': 'Prompt Script',
                    'kind': 'script',
                    'state': 'hitl_needed',
                    'interactive': true,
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

            // Push hitl.pending so the embedded thread adopts the open turn
            // (same as TC-005) once the node is selected.
            session.sendJson({
              'type': 'hitl.pending',
              'run_id': 'run-1',
              'node_id': 'node-script',
              'node_run_id': 'node-script-run-0',
              'node_label': 'Prompt Script',
              'timestamp': '2026-01-01T00:00:01Z',
            });

            // Answer the embedded thread's `hitl.history` request (empty --
            // this is the node's first, still-open turn) so the pane
            // finishes loading and the input controls appear. The thread's
            // own `_outputSub` subscribes before this request is even sent,
            // so a live chunk pushed right after is guaranteed to reach it.
            for (var i = 0; i < 10; i++) {
              final msg = await session.receiveJson();
              if (msg['type'] == 'hitl.history') {
                session.sendJson({
                  'type': 'hitl.history',
                  'run_id': 'run-1',
                  'node_id': 'node-script',
                  'node_run_id': 'node-script-run-0',
                  'turns': <Map<String, dynamic>>[],
                });
                break;
              }
            }
          } on StateError {
            return;
          }

          // The interactive script's own stdout (its JSON prompt-request
          // line) must never surface as a transcript for a script-kind node.
          session.sendJson({
            'type': 'node.output_chunk',
            'run_id': 'run-1',
            'node_id': 'node-script',
            'content': '{"prompt": "Where would you like to go?"}\n',
          });

          await session.done.catchError((_) {});
        });
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
          runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
          incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-script')));
        await tester.pump();
        await pumpUntil(
          tester,
          () => find.byKey(NodeThreadView.inputFieldKey).evaluate().isNotEmpty,
          description:
              'prompt/response controls render for the interactive script node',
          timeout: const Duration(seconds: 5),
        );

        // The real showTranscript wiring must drop the script node's own
        // stdout entirely -- no output block, no leaked JSON text -- while
        // the response controls stay visible.
        expect(find.byKey(NodeThreadView.outputBlockKey), findsNothing);
        expect(find.textContaining('"prompt":'), findsNothing);
        expect(find.byKey(NodeThreadView.inputFieldKey), findsOneWidget);
      },
    );

    testWidgets(
      'REQ-PIPELINE-058 AC-004: a running agent node renders live '
      'node.output_chunk reasoning/tool-call output incrementally instead of '
      'the empty placeholder',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installRunningAgentWsHandler(server);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-agent')));
        await tester.pump();
        await pumpUntil(
          tester,
          () => find.textContaining('Reasoning: step one').evaluate().isNotEmpty,
          description: 'live agent reasoning chunk rendered while running',
          timeout: const Duration(seconds: 5),
        );

        expect(find.text('No output recorded for this node.'), findsNothing);
        expect(find.textContaining('Reasoning: step one'), findsOneWidget);
        expect(find.textContaining('[tool] Grep'), findsOneWidget);
      },
    );

    testWidgets(
      'REQ-PIPELINE-058 AC-005: a completed agent node opened fresh (no live '
      'pushes) replays its persisted reasoning/tool-call stream from runs.get '
      'output_chunks',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installReplayAgentWsHandler(server);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-agent')));
        await tester.pumpAndSettle();

        // The full persisted transcript (reasoning + tool call + final) is
        // replayed, not only the final structured result.
        expect(find.textContaining('Reasoning: inspect the file'),
            findsOneWidget);
        expect(find.textContaining('[tool] Read'), findsOneWidget);
        expect(find.text('No output recorded for this node.'), findsNothing);

        // bug-001: the server replays the persisted chunks as live
        // node.output_chunk frames while runs.get already folded them into the
        // transcript. The transcript must render EXACTLY once — a doubled
        // render would concatenate transcript + liveOutput into a single
        // scrollable Text, so the marker substring would appear twice.
        final transcriptWidget = tester.widget<Text>(
          find.descendant(
            of: find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
            matching: find.textContaining('FINAL ANSWER'),
          ),
        );
        final renderedText = transcriptWidget.data ?? '';
        expect(
          'FINAL ANSWER'.allMatches(renderedText).length,
          1,
          reason: 'transcript must not be doubled by replayed live chunks',
        );
      },
    );

    testWidgets(
      'REQ-PIPELINE-058 arch-002: a CANCELLED agent node with a folded '
      'transcript renders once (terminal drop branch, no eviction/doubling) '
      'and shows on the canvas as cancelled (not idle)',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installCancelledAgentWsHandler(server);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        // Canvas: the cancelled node parses to the terminal DagNodeState.cancelled,
        // not idle (fromJson maps 'cancelled' to its own member).
        final cancelledNodeWidget = tester.widget<DagNodeWidget>(
          find.byKey(DagNodeWidget.nodeKey('node-agent')),
        );
        expect(cancelledNodeWidget.node.state, DagNodeState.cancelled);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-agent')));
        await tester.pumpAndSettle();

        expect(find.textContaining('Reasoning: partial before cancel'),
            findsOneWidget);
        expect(find.text('No output recorded for this node.'), findsNothing);

        // The replayed live frames must be DROPPED (isTerminal is true for
        // cancelled), so the transcript renders exactly once — not re-accumulated
        // via the eviction path.
        final transcriptWidget = tester.widget<Text>(
          find.descendant(
            of: find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
            matching: find.textContaining('CANCELLED MIDWAY'),
          ),
        );
        final renderedText = transcriptWidget.data ?? '';
        expect(
          'CANCELLED MIDWAY'.allMatches(renderedText).length,
          1,
          reason: 'cancelled transcript must not be doubled by replayed frames',
        );
      },
    );

    testWidgets(
      'REQ-PIPELINE-058 bug-002: attaching mid-stream to a RUNNING agent node '
      'whose runs.get already carried partial output_chunks still renders '
      'subsequent live chunks (pane not frozen) without doubling the partial '
      'transcript',
      (tester) async {
        final server = await MockServer.start();
        server.respondTo('/health', _okHealth);
        await _installMidStreamAttachWsHandler(server);
        addTearDown(server.stop);

        await tester.pumpWidget(
          ArtalizedApp(
            runningPipelinesApiServiceFactory: _runningPipelinesFactory(),
            incidentsApiServiceFactory: () => FakeIncidentsApiService(),
            authClient: FakeAuthClient(),
            initialServerUrl: server.url,
            connectionPollInterval: const Duration(milliseconds: 200),
            connectionRequestTimeout: const Duration(seconds: 1),
            projectApiService:
                FakeProjectApiService(initialProjects: [_testProject]),
            pipelineApiService:
                FakePipelineApiService(initialPipelines: [_testPipeline]),
            pipelineLauncherApiService: FakePipelineLauncherApiService(),
            pipelineOverviewApiServiceFactory: _overviewFactory(),
          ),
        );
        await tester.pumpAndSettle();
        await _navigateToMonitor(tester);

        await tester.tap(find.byKey(DagNodeWidget.nodeKey('node-agent')));
        await tester.pump();

        // The genuinely-new live chunk pushed AFTER the partial transcript was
        // folded must render — the guard must not freeze the pane. Before the
        // fix the guard dropped every chunk for a node with any nodeOutputs
        // entry, so this marker never appeared for a mid-stream attach.
        await pumpUntil(
          tester,
          () =>
              find.textContaining(_midStreamLiveChunk).evaluate().isNotEmpty,
          description:
              'live chunk after mid-stream attach must render (pane not frozen)',
          timeout: const Duration(seconds: 5),
        );

        expect(find.text('No output recorded for this node.'), findsNothing);
        expect(find.textContaining(_midStreamLiveChunk), findsOneWidget);

        // The partial transcript must not be doubled: the replayed partial
        // chunk plus the live chunk render together exactly once each.
        final detailText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(PipelineMonitorScreen.nodeDetailViewKey),
            matching: find.textContaining(_midStreamLiveChunk),
          ),
        );
        final rendered = detailText.data ?? '';
        expect(
          'PARTIAL: reasoning already streamed'.allMatches(rendered).length,
          1,
          reason: 'partial transcript must not be doubled on mid-stream attach',
        );
      },
    );
  });
}

// Drains incoming WebSocket frames until the embedded thread's `hitl.history`
// request arrives, then replies with a single resolved turn for the node so the
// reconstructed conversation renders. Other requests in the window are answered
// only as far as needed to reach the history call.
Future<void> _drainUntilHistory(
  MockWebSocketSession session, {
  required String runId,
  required String nodeId,
}) async {
  for (var i = 0; i < 10; i++) {
    final msg = await session.receiveJson();
    if (msg['type'] == 'hitl.history') {
      session.sendJson({
        'type': 'hitl.history',
        'run_id': runId,
        'node_id': nodeId,
        'node_run_id': '$nodeId-run-0',
        'turns': [
          {
            'turn_index': 0,
            'prompt': 'Where would you like to travel?',
            'response': 'Lisbon',
          },
        ],
      });
      return;
    }
  }
}
