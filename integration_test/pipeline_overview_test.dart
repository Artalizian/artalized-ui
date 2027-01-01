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
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_editor_launch_service.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';

const _testProject = Project(
  id: 'proj-1',
  name: 'Overview Project',
  workspacePath: '/tmp/overview',
  createdAt: '2026-04-27T00:00:00Z',
  updatedAt: '2026-04-27T00:00:00Z',
  status: 'idle',
);

const _alpha = Pipeline(
  id: 'alpha',
  pipelineConfig: '.artalized/pipelines/alpha.yaml',
  status: 'registered',
);
const _beta = Pipeline(
  id: 'beta',
  pipelineConfig: '.artalized/pipelines/beta.yaml',
  status: 'registered',
);
// REQ-UI-052: pack-badge fixtures -- one pipeline declares `pack:`, the
// other omits it, so both the badge-present and badge-absent paths are
// exercised in TC-011 below.
const _withPack = Pipeline(
  id: 'withpack',
  pipelineConfig: '.artalized/pipelines/withpack.yaml',
  status: 'registered',
  pack: 'artalized/demo',
);
const _withoutPack = Pipeline(
  id: 'nopack',
  pipelineConfig: '.artalized/pipelines/nopack.yaml',
  status: 'registered',
);
const _gamma = Pipeline(
  id: 'gamma',
  pipelineConfig: '.artalized/pipelines/gamma.yaml',
  status: 'registered',
  userInvocable: false,
);

// REQ-BUG-010: adversarial fixture for the narrow-viewport cases -- a name
// long enough to blow the available tile's title budget at a 360 px viewport
// (the ListTile already spends width on a leading badge, a trailing Run
// button and a reorder drag handle), plus a pack chip competing for the same
// row. `Pipeline.name` is derived from the config basename, so the length
// comes from the path rather than a separate field.
const _longNameWithPack = Pipeline(
  id: 'longpack',
  pipelineConfig:
      '.artalized/pipelines/'
      'very-long-reference-pipeline-name-that-overflows-a-narrow-row.yaml',
  status: 'registered',
  pack: 'artalized/reference',
);

const _runningRun = PipelineRun(
  id: 'run-aaaaaaaa-1234',
  runNumber: 1,
  branch: 'main',
  status: 'running',
  startedAt: '2026-04-27T00:00:00Z',
);

// REQ-UI-071: terminal-run fixtures for the last-run cell.
const _failedRun = PipelineRun(
  id: 'run-ffffffff-0001',
  runNumber: 3,
  branch: 'main',
  status: 'failed',
  startedAt: '2026-04-27T00:02:00Z',
  endedAt: '2026-04-27T00:02:05Z',
  failureReason: "node 'deploy': connection refused",
  failureKind: 'node_failure',
);
const _completedRunOlder = PipelineRun(
  id: 'run-cccccccc-0002',
  runNumber: 2,
  branch: 'main',
  status: 'completed',
  startedAt: '2026-04-27T00:01:00Z',
  endedAt: '2026-04-27T00:01:30Z',
);

Widget _harness({
  required FakePipelineOverviewApiService api,
  Project project = _testProject,
  // REQ-UI-082 (DEV-010): the running/recent-run tiles now open a run via
  // WorkbenchPageController.open rather than Navigator.push (task-09,
  // commit 41ec86d6), so a test that taps one needs a real controller in
  // scope for the tile's `context.read<WorkbenchPageController>()` to find --
  // the same object the test then asserts against, rather than rendering
  // the tab body ProjectOverviewTab no longer navigates to directly.
  WorkbenchPageController? pageController,
}) {
  // REQ-UI-111: ProjectOverviewTab reads the shell's own
  // PipelineOverviewController, so the harness provides (and initializes)
  // one the way WorkbenchShell does.
  return MultiProvider(
    providers: [
      Provider<PipelineOverviewApiServiceFactory>.value(value: () => api),
      ChangeNotifierProvider<PipelineOverviewController>(
        create: (_) =>
            PipelineOverviewController(projectId: project.id, api: api)
              ..initialize(),
      ),
      Provider<EditorLaunchServiceFactory>.value(
        value: () => FakeEditorLaunchService(available: false),
      ),
      Provider<IncidentsApiServiceFactory>.value(
        value: () => FakeIncidentsApiService(),
      ),
      Provider<PipelineApiService>.value(value: FakePipelineApiService()),
      if (pageController != null)
        ChangeNotifierProvider<WorkbenchPageController>.value(
          value: pageController,
        ),
    ],
    child: MaterialApp(home: ProjectOverviewTab(project: project)),
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // Mock-init does not flush the live singleton between tests, so clear
    // any preferences written by a prior case in the same process.
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
  });

  // REQ-UI-086 migration note: this file used to also cover two categories
  // of test that no longer have a matching subject on this screen --
  // deleted here rather than ported, per the requirement's own documented
  // defaults (see spec.md's "Recent terminal runs lose their dedicated
  // section"):
  //   - The three-stacked-list layout itself (former TC-001) and the
  //     running-tile rendering/per-run-key/current-node-update behaviour
  //     (former TC-005, TC-012): running runs no longer render on this
  //     screen at all -- they moved to `WorkbenchSidebar`'s "Runs" section,
  //     whose rendering, per-run `runRowKey` keying and live current-node
  //     updates are already covered by `req_ui_082_shell_test.dart` and
  //     `test/running_pipelines_controller_test.dart`.
  //   - The multi-row "Recent runs" list and its own empty state (former
  //     TC-008, TC-010): a pipeline's terminal-run history is no longer
  //     listed at all -- only the single newest run (across running and
  //     terminal) surfaces, via the table's last-run cell. The "never run"
  //     cell state this would have guarded is already covered by
  //     `req_ui_086_table_test.dart`.
  // What is NOT dropped is the REQ-UI-071 reachability guarantee itself (a
  // terminal run stays reachable and opens its own run's monitor tab) --
  // TC-009 and TC-013 below re-point that same property at the surviving
  // entry point, `ProjectOverviewTab.lastRunCellKey`.

  testWidgets(
    'TC-002: sort-mode toggle switches alphabetical and persists per project -- AC-002',
    (tester) async {
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_beta, _alpha],
      );
      await tester.pumpWidget(_harness(api: api));
      await tester.pumpAndSettle();

      // Manual mode + empty stored order -> alphabetical fallback.
      expect(_availableTitlesInOrder(tester), ['alpha', 'beta']);

      await tester.tap(find.byKey(ProjectOverviewTab.sortToggleKey));
      await tester.pumpAndSettle();
      expect(_availableTitlesInOrder(tester), ['alpha', 'beta']);
      final stored = await PipelineOverviewPreferences().load(_testProject.id);
      expect(stored.sortMode, PipelineSortMode.alphabetical);

      // Drag-to-reorder is exercised in detail in the controller unit tests
      // (PipelineOverviewController.reorderManual). The integration surface
      // here only asserts the sort-mode UI plus persistence; manual reorder
      // would require synthetic ReorderableListView gestures that are
      // brittle in widget tests.
    },
  );

  testWidgets(
    'TC-003: non-user-invocable pipelines are hidden by default and revealed by toggle -- AC-003',
    (tester) async {
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha, _gamma],
      );
      await tester.pumpWidget(_harness(api: api));
      await tester.pumpAndSettle();

      expect(_availableTitlesInOrder(tester), ['alpha']);

      await tester.tap(
        find.byKey(ProjectOverviewTab.showNonInvocableToggleKey),
      );
      await tester.pumpAndSettle();
      expect(_availableTitlesInOrder(tester), ['alpha', 'gamma']);
    },
  );

  testWidgets(
    'TC-004: sort-mode and show-non-invocable toggles persist per project -- AC-004',
    (tester) async {
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha, _gamma],
      );
      await tester.pumpWidget(_harness(api: api));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(ProjectOverviewTab.showNonInvocableToggleKey),
      );
      await tester.tap(find.byKey(ProjectOverviewTab.sortToggleKey));
      await tester.pumpAndSettle();

      final stored = await PipelineOverviewPreferences().load(_testProject.id);
      expect(stored.showNonInvocable, isTrue);
      expect(stored.sortMode, PipelineSortMode.alphabetical);

      // Tear down the current widget tree before re-mounting; pumpWidget
      // does not always trigger a full dispose when the root tree shape is
      // similar, which would leave the previous controller listening.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      // Re-mount the screen — preferences should be restored on init.
      final api2 = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha, _gamma],
      );
      await tester.pumpWidget(_harness(api: api2));
      await tester.pumpAndSettle();
      // Both pipelines visible again because non-invocable was persisted ON.
      expect(_availableTitlesInOrder(tester), ['alpha', 'gamma']);

      // Different project starts from defaults (independent storage).
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      const otherProject = Project(
        id: 'proj-2',
        name: 'Other Project',
        workspacePath: '/tmp/other',
        createdAt: '2026-04-27T00:00:00Z',
        updatedAt: '2026-04-27T00:00:00Z',
        status: 'idle',
      );
      final api3 = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha, _gamma],
      );
      await tester.pumpWidget(_harness(api: api3, project: otherProject));
      await tester.pumpAndSettle();
      expect(_availableTitlesInOrder(tester), ['alpha']);
    },
  );

  testWidgets('TC-006: header shows workspace path -- AC-002, AC-003', (
    tester,
  ) async {
    final api = FakePipelineOverviewApiService(
      initialPipelines: const [_alpha],
    );
    await tester.pumpWidget(_harness(api: api));
    await tester.pumpAndSettle();

    expect(find.text(_testProject.workspacePath), findsOneWidget);
  });

  testWidgets(
    'TC-007: long workspace path does not overflow header -- AC-004',
    (tester) async {
      final longPathProject = Project(
        id: _testProject.id,
        name: _testProject.name,
        workspacePath:
            '/home/user/workspaces/${'nested-directory-segment/' * 10}project',
        createdAt: _testProject.createdAt,
        updatedAt: _testProject.updatedAt,
        status: _testProject.status,
      );
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha],
      );
      await tester.pumpWidget(_harness(api: api, project: longPathProject));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final pathTextWidget = tester.widget<Text>(
        find.text(longPathProject.workspacePath),
      );
      expect(pathTextWidget.overflow, TextOverflow.ellipsis);
      expect(pathTextWidget.maxLines, 1);
    },
  );

  testWidgets(
    'TC-014: pipeline overview does not overflow at a 360 px viewport '
    '-- AC-001, AC-003',
    (tester) async {
      // devicePixelRatio must be pinned alongside physicalSize: without it
      // the physical size is divided by the ambient ratio and the case
      // silently runs at a width that is not 360 logical pixels. Both are
      // view-level state that leaks into later cases, hence the tear-downs.
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // REQ-UI-086: the three stacked-list section headers this originally
      // asserted on are gone (see the migration note above the group of
      // tests). The running run and both terminal runs stay seeded anyway
      // so the table's last-run cell renders a real run label -- alongside
      // the pack chip and long name in the same row -- at this width too.
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_longNameWithPack, _alpha, _gamma],
        initialRunning: const [
          RunningRunSummary(pipelineId: 'alpha', run: _runningRun),
        ],
        initialTerminal: const [
          RunningRunSummary(pipelineId: 'alpha', run: _completedRunOlder),
          RunningRunSummary(pipelineId: 'alpha', run: _failedRun),
        ],
      );
      await tester.pumpWidget(_harness(api: api));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(ProjectOverviewTab.filterFieldKey), findsOneWidget);
      expect(find.byKey(ProjectOverviewTab.availableTileKey), findsWidgets);
    },
  );

  testWidgets(
    'TC-015: available tile name truncates while the pack chip stays intact '
    '-- AC-002',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_longNameWithPack],
      );
      await tester.pumpWidget(_harness(api: api));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      // The name degrades by truncating, mirroring the TC-007 assertion
      // style for the header workspace path.
      // Read the table row's own name text.
      final nameText = tester.widget<Text>(
        find.descendant(
          of: find.byKey(ProjectOverviewTab.availableTileKey),
          matching: find.text(_longNameWithPack.name),
        ),
      );
      expect(nameText.overflow, TextOverflow.ellipsis);
      expect(nameText.maxLines, 1);

      // The chip keeps its intrinsic width: fully rendered, non-zero, and
      // still carrying its provenance tooltip (so it stays hit-testable).
      final chipLabel = find.text(_longNameWithPack.packLabel!);
      expect(chipLabel, findsOneWidget);
      expect(tester.getSize(chipLabel).width, greaterThan(0));
      expect(
        find.ancestor(of: chipLabel, matching: find.byType(Tooltip)),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'TC-009: tapping the last-run cell opens the monitor for that run '
    '-- AC-003',
    (tester) async {
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha],
        initialTerminal: const [
          RunningRunSummary(pipelineId: 'alpha', run: _failedRun),
        ],
      );
      final pageController = WorkbenchPageController(
        projectId: _testProject.id,
        preferences: WorkbenchPreferences(),
      );
      await tester.pumpWidget(_harness(api: api, pageController: pageController));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(ProjectOverviewTab.lastRunCellKey('alpha')),
      );
      await tester.pumpAndSettle();

      // REQ-UI-082 (DEV-010): the tile now opens a run via
      // WorkbenchPageController.open rather than pushing
      // PipelineMonitorScreen directly (task-09, commit 41ec86d6) -- assert
      // the resulting tab identity, which is what actually drives which
      // run's monitor a real WorkbenchPageBodyBuilder would render.
      final activePage = pageController.activePage;
      expect(activePage, isNotNull);
      expect(activePage!.kind, WorkbenchPageKind.runMonitor);
      expect(activePage.pipelineId, 'alpha');
      expect(activePage.runId, _failedRun.id);
      expect(
        activePage.id,
        WorkbenchPage.idFor(
          kind: WorkbenchPageKind.runMonitor,
          runId: _failedRun.id,
        ),
      );
    },
  );

  testWidgets(
    'TC-011: pack badge renders for a pipeline with pack, absent when pack '
    'is null -- REQ-UI-052 AC-005',
    (tester) async {
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_withPack, _withoutPack],
      );
      await tester.pumpWidget(_harness(api: api));
      await tester.pumpAndSettle();

      // The chip sits in the row's pack cell. Its label is the pack segment
      // ("demo"), not the full namespaced string, and the tooltip carries the
      // full provenance.
      final withPackCell = find.byKey(PipelinesTable.packCellKey(_withPack.id));
      expect(
        find.descendant(of: withPackCell, matching: find.text('demo')),
        findsOneWidget,
      );
      expect(find.text('artalized/demo'), findsNothing);
      final tooltip = tester.widget<Tooltip>(
        find.descendant(of: withPackCell, matching: find.byType(Tooltip)),
      );
      expect(tooltip.message, contains('artalized/demo'));

      final withoutPackCell =
          find.byKey(PipelinesTable.packCellKey(_withoutPack.id));
      expect(
        find.descendant(of: withoutPackCell, matching: find.byType(Tooltip)),
        findsNothing,
      );
      expect(
        find.descendant(of: withoutPackCell, matching: find.text('—')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'TC-013: the last-run cell reflects the newest run across running and '
    "terminal runs -- not merely the first one seeded -- and opens that "
    "specific run's monitor -- AC-003",
    (tester) async {
      // This is the cell the harness (tools/mcp/verify_ui_payload.py)
      // actually taps: its seeded run completes and leaves the running set
      // before the driver can act on it, so the last-run cell is the only
      // reachable path to that run's monitor.
      const runA = PipelineRun(
        id: 'run-cccccccc-0002',
        runNumber: 2,
        branch: 'main',
        status: 'completed',
        startedAt: '2026-04-27T00:01:00Z',
        endedAt: '2026-04-27T00:01:30Z',
      );
      const runB = PipelineRun(
        id: 'run-ffffffff-0001',
        runNumber: 3,
        branch: 'main',
        status: 'failed',
        startedAt: '2026-04-27T00:02:00Z',
        endedAt: '2026-04-27T00:02:05Z',
        failureReason: "node 'deploy': connection refused",
        failureKind: 'node_failure',
      );
      final api = FakePipelineOverviewApiService(
        initialPipelines: const [_alpha],
        initialTerminal: const [
          RunningRunSummary(pipelineId: 'alpha', run: runA),
          RunningRunSummary(pipelineId: 'alpha', run: runB),
        ],
      );
      final pageController = WorkbenchPageController(
        projectId: _testProject.id,
        preferences: WorkbenchPreferences(),
      );
      await tester.pumpWidget(_harness(api: api, pageController: pageController));
      await tester.pumpAndSettle();

      final cell = find.byKey(ProjectOverviewTab.lastRunCellKey('alpha'));
      expect(cell, findsOneWidget);

      await tester.tap(cell);
      await tester.pumpAndSettle();

      // REQ-UI-082 (DEV-010): opened via WorkbenchPageController.open,
      // and specifically run B -- the newer of the two terminal runs
      // by startedAt, proving the cell picks the newest run rather than
      // runs.first or an arbitrary one.
      final activePage = pageController.activePage;
      expect(activePage, isNotNull);
      expect(activePage!.kind, WorkbenchPageKind.runMonitor);
      expect(activePage.runId, runB.id);
      expect(activePage.runId, isNot(runA.id));
    },
  );
}

List<String> _availableTitlesInOrder(WidgetTester tester) {
  final tiles = tester
      .widgetList<InkWell>(find.byKey(ProjectOverviewTab.availableTileKey))
      .toList();
  return tiles.map((tile) => _nameTextOf(tile).data!).toList();
}

/// The name `Text` inside an available row: the first child of the `Column`
/// in the row's second cell, after the leading badge.
Text _nameTextOf(InkWell tile) {
  final row = (tile.child! as Padding).child! as Row;
  final nameColumn = (row.children[1] as Expanded).child as Column;
  return nameColumn.children.first as Text;
}
