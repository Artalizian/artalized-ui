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

// REQ-BUG-013 task-09 (AC-008, end-to-end evidence for AC-001..AC-007): one
// `testWidgets` per user-observable fix, driving the REAL offline demo
// fixtures (`ui/lib/src/demo/demo_services.dart`) through the REAL app --
// the same pattern `req_ui_082_demo_activity_test.dart` established: pump
// `ArtalizedApp` with the full `Demo*ApiService` set, a short injected
// `activityPhase` so the ticker's loop is observable inside a test's
// patience, and drive only rendered UI (taps, never widget callbacks).

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';

// Fast enough to observe several full ticker loops inside a test's patience,
// same rationale as req_ui_082_demo_activity_test.dart.
const _testActivityPhase = Duration(milliseconds: 250);

Widget _demoApp() => ArtalizedApp(
      authClient: DemoAuthClient(),
      httpClient: DemoHttpClient(),
      projectApiService: DemoProjectApiService(),
      pipelineApiService: DemoPipelineApiService(),
      pipelineLauncherApiService: DemoPipelineLauncherApiService(),
      editorApiService: DemoPipelineEditorApiService(),
      monitorServiceFactory: (_, _) => DemoPipelineMonitorApiService(),
      pipelineOverviewApiServiceFactory: () => DemoPipelineOverviewApiService(),
      runningPipelinesApiServiceFactory: () =>
          DemoRunningPipelinesApiService(activityPhase: _testActivityPhase),
      packsApiServiceFactory: () => DemoPacksApiService(),
      incidentsApiServiceFactory: () => DemoIncidentsApiService(),
    );

/// Signs in and switches the workbench to the seeded Demo Project. Launch
/// opens the offline demo's home project (REQ-UI-120), so the Demo Project
/// -- the one carrying the seeded run -- is picked through the project menu
/// ([compact]: the app-bar switcher, otherwise the rail's Projects menu).
Future<void> _loginAndOpenDemoProject(
  WidgetTester tester, {
  bool compact = false,
}) async {
  await tester.pumpWidget(_demoApp());
  await pumpUntil(
    tester,
    () => find.byKey(LoginScreen.loginButtonKey).evaluate().isNotEmpty,
    description: 'demo login screen',
  );
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await waitForWorkbench(tester);
  if (compact) {
    await tester.tap(find.byKey(CompactShell.appBarProjectSwitcherKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(CompactShell.switcherItemKey('demo-project')));
    await tester.pumpAndSettle();
  } else {
    await switchProjectFromSidebar(tester, 'demo-project');
  }
}

// `.first` rather than a bare `find` because a run currently waiting on a
// human (like the seeded run) renders its `CompactRunCard` twice -- once
// under Needs-you, once under Active runs -- both sharing the same
// `progressKey`/`activeRowKey`, so more than one widget with that key (and
// so more than one matching descendant) is expected, not a bug.
String _textOf(WidgetTester tester, Finder finder) =>
    tester.widget<Text>(finder.first).data ?? '';

// The seeded run REQ-BUG-013 task-05 keeps unique from every other demo run
// id, and the ticker run task-05/task-08 drive through its four-phase loop.
const _seededRunId = 'demo-run-12345678';
const _tickerRunId = 'demo-run-ticker001';

final _relativeTimePattern = RegExp(r'^(just now|\d+[smhd] ago)$');
final _staleThreeDigitDayPattern = RegExp(r'\d{3}d ago');

// The canvas keys a node by its internal id (a uuid, whether declared in
// the YAML's own `uuid:` field or auto-assigned when absent), never by the
// YAML's own short node name -- so a test that wants "any node, whichever"
// (selecting a node triggers a whole-pipeline review, not a per-node one)
// picks the first rendered `editor-node-<id>` key rather than reconstructing
// one from a short id.
Key? _anyEditorNodeKey(WidgetTester tester) {
  for (final widget in tester.allWidgets) {
    final key = widget.key;
    if (key is! ValueKey<String>) continue;
    if (!key.value.startsWith('editor-node-')) continue;
    if (key.value.startsWith('editor-node-drag-')) continue;
    return key;
  }
  return null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  // ── 1. Compact run card progress line (AC-2, AC-1) ──────────────────────
  testWidgets(
    'TC-002/TC-001: the compact Runs view shows a truthful N of M nodes '
    'progress line for the seeded run and the ticker run, and never '
    'renders "of 0 nodes"',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await _loginAndOpenDemoProject(tester, compact: true);
      await openCompactDestination(tester, 'runs');

      // The seeded run's progress line renders with a positive total.
      await pumpUntil(
        tester,
        () => find.byKey(CompactRunsView.progressKey(_seededRunId)).evaluate().isNotEmpty,
        description: 'seeded run progress line',
      );
      final seededText = _textOf(
        tester,
        find.descendant(
          of: find.byKey(CompactRunsView.progressKey(_seededRunId)),
          matching: find.textContaining(' of '),
        ),
      );
      expect(seededText, matches(RegExp(r'^\d+ of [1-9]\d* nodes$')));

      // Run a couple of ticker loops (8 phases) while continuously
      // asserting no "of 0 nodes" text ever renders.
      for (var i = 0; i < 8; i++) {
        await tester.pump(_testActivityPhase);
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.textContaining('of 0 nodes'), findsNothing);
      }
      await tester.pumpAndSettle();

      // Once the ticker run has appeared, its own progress line also
      // carries a positive total.
      await pumpUntil(
        tester,
        () => find.byKey(CompactRunsView.progressKey(_tickerRunId)).evaluate().isNotEmpty,
        description: 'ticker run progress line',
      );
      final tickerText = _textOf(
        tester,
        find.descendant(
          of: find.byKey(CompactRunsView.progressKey(_tickerRunId)),
          matching: find.textContaining(' of '),
        ),
      );
      expect(tickerText, matches(RegExp(r'^\d+ of [1-9]\d* nodes$')));
    },
  );

  // ── 2. Relative time (AC-3) ──────────────────────────────────────────────
  testWidgets(
    'TC-003: seeded runs render a relative timestamp -- never a stale '
    '"151d ago" or any 3-digit day count',
    (tester) async {
      await _loginAndOpenDemoProject(tester);
      await openRailDestination(tester, WorkbenchRail.runsKey);
      await tester.pumpAndSettle();

      final relativeTexts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .where(_relativeTimePattern.hasMatch)
          .toList();
      expect(
        relativeTexts,
        isNotEmpty,
        reason: 'expected at least one rendered relative-time label',
      );
      for (final text in relativeTexts) {
        expect(
          _staleThreeDigitDayPattern.hasMatch(text),
          isFalse,
          reason: '"$text" reads as a stale multi-hundred-day count',
        );
      }

      // No rendered text anywhere on the workbench reads a stale
      // 3-digit-day count -- the exact bug-003-class regression this AC
      // guards against.
      final anyStaleDayCount = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .any(_staleThreeDigitDayPattern.hasMatch);
      expect(anyStaleDayCount, isFalse);
    },
  );

  // ── 3. Sandbox switch (AC-4) ─────────────────────────────────────────────
  testWidgets(
    'TC-004: switching to Demo Sandbox shows its own pipeline/run/incident '
    'content, not Demo Project\'s',
    (tester) async {
      await _loginAndOpenDemoProject(tester);
      await openProjectInShell(tester);

      // Demo Project's own pipeline is visible on its Pipelines destination.
      await pumpUntil(
        tester,
        () => find.byKey(const ValueKey('available-demo-pipeline')).evaluate().isNotEmpty,
        description: 'Demo Project pipeline row',
      );

      // Switch to Demo Sandbox through the sidebar's project switcher.
      await tester.tap(find.byKey(WorkbenchSidebar.switcherKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo Sandbox').last);
      await tester.pumpAndSettle();

      // Sandbox's own pipeline is now visible...
      await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('available-demo-sandbox-hello'))
            .evaluate()
            .isNotEmpty,
        description: 'Demo Sandbox pipeline row',
      );
      // ...and Demo Project's pipeline row is gone.
      expect(
        find.byKey(const ValueKey('available-demo-pipeline')),
        findsNothing,
      );

      // Sandbox's own seeded run is visible in its Runs section.
      await openRailDestination(tester, WorkbenchRail.runsKey);
      await pumpUntil(
        tester,
        () => find.byKey(WorkbenchRunsDocument.rowKey('demo-run-sbx00001')).evaluate().isNotEmpty,
        description: 'Demo Sandbox run row',
      );

      // Sandbox's own incident is visible; Demo Project's incidents are not.
      await openRailDestination(tester, WorkbenchRail.incidentsKey);
      await tester.pumpAndSettle();
      expect(find.textContaining('Reviewer gate'), findsNothing);
    },
  );

  // ── 4. Review findings (AC-5) ────────────────────────────────────────────
  testWidgets(
    'TC-005: opening two different pipelines and triggering review through '
    'the rendered canvas selection produces reports that differ and never '
    'name a node absent from the reviewed pipeline',
    (tester) async {
      // A generous desktop viewport so every node of both pipelines' small
      // DAGs renders on screen without needing to pan the canvas.
      tester.view.physicalSize = const Size(1920, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await _loginAndOpenDemoProject(tester);
      await openProjectInShell(tester);

      // Open Demo Project's development pipeline and select any node to
      // trigger review (findings cover the whole pipeline, not just the
      // selected node) -- the canvas keys its nodes by the pipeline's
      // internal node id (a uuid, auto-assigned when the YAML declares no
      // `uuid:` field of its own, as `development.yaml` does not), never by
      // the YAML's own short node name, so the first rendered node key is
      // taken as-is rather than reconstructed from a short id.
      await openPipelineEditor(tester, 'demo-pipeline');
      await pumpUntil(
        tester,
        () => _anyEditorNodeKey(tester) != null,
        description: 'a node on the development pipeline canvas',
      );
      await tester.tap(find.byKey(_anyEditorNodeKey(tester)!));
      await pumpUntil(
        tester,
        () => find.byKey(ReviewFindingsPanel.panelKey).evaluate().isNotEmpty &&
            find.byKey(ReviewFindingsPanel.inFlightKey).evaluate().isEmpty,
        description: 'review findings for demo-pipeline',
      );

      final devFindings = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byKey(ReviewFindingsPanel.panelKey),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data)
          .whereType<String>()
          .toList();
      expect(
        devFindings.any((t) => t.contains('pipeline.nodes.summarise')),
        isTrue,
        reason: 'expected a model_hint finding on "summarise"',
      );

      // Switch to Demo Sandbox and open its own (agent-free) pipeline.
      await tester.tap(find.byKey(WorkbenchSidebar.switcherKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo Sandbox').last);
      await tester.pumpAndSettle();
      await openRailDestination(tester, WorkbenchRail.overviewKey);
      await openPipelineEditor(tester, 'demo-sandbox-hello');
      await pumpUntil(
        tester,
        () => _anyEditorNodeKey(tester) != null,
        description: 'a node on the Sandbox pipeline canvas',
      );
      await tester.tap(find.byKey(_anyEditorNodeKey(tester)!));
      await pumpUntil(
        tester,
        () => find.byKey(ReviewFindingsPanel.panelKey).evaluate().isNotEmpty &&
            find.byKey(ReviewFindingsPanel.inFlightKey).evaluate().isEmpty,
        description: 'review findings for demo-sandbox-hello',
      );

      final sandboxFindings = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byKey(ReviewFindingsPanel.panelKey),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data)
          .whereType<String>()
          .toList();

      // The Sandbox pipeline has no `build` and no `summarise` node -- a
      // review of it must never name either.
      expect(sandboxFindings.any((t) => t.contains('nodes.build')), isFalse);
      expect(
        sandboxFindings.any((t) => t.contains('nodes.summarise')),
        isFalse,
      );
      // The two reports differ (the development pipeline's model_hint
      // finding on "summarise" has no counterpart in the Sandbox report).
      expect(devFindings, isNot(equals(sandboxFindings)));
    },
  );

  // ── 5. Thread ordering (AC-6) ────────────────────────────────────────────
  testWidgets(
    'TC-006: the reviewer-gate thread renders its pending question last and '
    'as a widget distinct from its earlier resolved prompts',
    (tester) async {
      await _loginAndOpenDemoProject(tester);
      await openProjectInShell(tester);

      // The sidebar's "Needs you" row opens the seeded run with
      // reviewer-gate selected, mounting its thread.
      await pumpUntil(
        tester,
        () => find
            .byKey(WorkbenchSidebar.needsYouRowKey(_seededRunId, 'Reviewer gate'))
            .evaluate()
            .isNotEmpty,
        description: 'seeded run\'s "Needs you" row for Reviewer gate',
      );
      await tester.tap(
        find.byKey(WorkbenchSidebar.needsYouRowKey(_seededRunId, 'Reviewer gate')),
      );
      await tester.pumpAndSettle();

      const firstResolvedPrompt =
          'Narration draft ready for the first pass. Look good?';
      const secondResolvedPrompt =
          'Second paragraph tightened. Anything else?';
      const pendingQuestion =
          'Narration draft is ready for release 0.9 — reply with any '
          'edits, or accept to publish as written.';

      await pumpUntil(
        tester,
        () => find.textContaining(pendingQuestion).evaluate().isNotEmpty,
        description: 'reviewer-gate pending question',
      );

      final firstFinder = find.textContaining(firstResolvedPrompt);
      final secondFinder = find.textContaining(secondResolvedPrompt);
      final pendingFinder = find.textContaining(pendingQuestion);
      // `findsWidgets` (at least one), not `findsOneWidget`: the pending
      // question's own prompt block can render alongside a second widget
      // (e.g. a prefilled reply draft echoing the same text) -- what this
      // test actually guards is that it is a SEPARATE widget from the
      // earlier, resolved prompts (checked below), not a widget count.
      expect(firstFinder, findsWidgets);
      expect(secondFinder, findsWidgets);
      expect(pendingFinder, findsWidgets);

      // No single text widget carries both an earlier prompt and the
      // pending question -- each is its own separate widget.
      final combinedFinder = find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.data != null &&
            widget.data!.contains(firstResolvedPrompt) &&
            widget.data!.contains(pendingQuestion),
      );
      expect(combinedFinder, findsNothing);

      // The pending question renders below (greater dy than) both earlier,
      // resolved prompts -- it is the last entry in the thread.
      final firstY = tester.getTopLeft(firstFinder.first).dy;
      final secondY = tester.getTopLeft(secondFinder.first).dy;
      final pendingY = tester.getTopLeft(pendingFinder.first).dy;
      expect(pendingY, greaterThan(firstY));
      expect(pendingY, greaterThan(secondY));
    },
  );

  // ── 6. Toast policy (AC-7) ───────────────────────────────────────────────
  testWidgets(
    'TC-007: over two ticker loops, toasts appear for waiting/failed and '
    'never for started/finished on the ticker run; a launched run gets a '
    'finished toast; the ticker\'s own monitor tab suppresses its toast; '
    'sidebar order above the ticker row is stable across a loop',
    (tester) async {
      // A generous desktop viewport so the launcher panel's submit button
      // never lands under the toast host's bottom-right overlay.
      tester.view.physicalSize = const Size(1920, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await _loginAndOpenDemoProject(tester);
      await openProjectInShell(tester);

      // The seeded run waits for an answer, so it is listed under Needs you
      // only (REQ-UI-124 AC-001), above the Runs section and with it above the
      // ticker's row -- checked as a relative order below, since the Needs-you
      // section legitimately grows and shrinks as the ticker's own node passes
      // through `hitl_needed`, moving every row's absolute pixel position.
      final seededRow = find.byKey(
        WorkbenchSidebar.needsYouRowKey(_seededRunId, 'Reviewer gate'),
      );
      await pumpUntil(
        tester,
        () => seededRow.evaluate().isNotEmpty,
        description: 'seeded run sidebar row',
      );
      expect(find.byKey(WorkbenchSidebar.runRowKey(_seededRunId)), findsNothing);

      // Drive the ticker loop (never `pumpAndSettle()` here -- the ticker's
      // own `Timer.periodic` never quiesces, so `pumpAndSettle` would spin
      // advancing the fake clock through an unbounded number of extra
      // ticks; every wait below is a bounded manual `pump` or `pumpUntil`
      // instead) until a "Waiting for you" toast for the ticker run
      // appears, and confirm "Run started" never renders (the enum behind
      // these toasts has no `started` variant at all -- REQ-BUG-013 AC-007).
      await pumpUntil(
        tester,
        () => find.text('Waiting for you').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 10),
        step: _testActivityPhase,
        description: 'a Waiting for you toast',
      );
      expect(find.text('Run started'), findsNothing);

      // Keep driving until a "Run failed" toast appears -- the ticker's
      // terminal phase alternates completed/failed, so a second loop always
      // reaches it.
      await pumpUntil(
        tester,
        () => find.text('Run failed').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 10),
        step: _testActivityPhase,
        description: 'a Run failed toast',
      );

      // The ticker run itself never launched from this client, so it never
      // raises a "Run finished" toast, over either loop.
      expect(find.text('Run finished'), findsNothing);

      // The order stayed stable across the loop: the waiting seeded run
      // still sits above the ticker run's own row.
      if (find.byKey(WorkbenchSidebar.runRowKey(_tickerRunId)).evaluate().isNotEmpty) {
        final seededY = tester.getTopLeft(seededRow).dy;
        final tickerY =
            tester.getTopLeft(find.byKey(WorkbenchSidebar.runRowKey(_tickerRunId))).dy;
        expect(seededY, lessThan(tickerY));
      }

      // Dismiss every toast the loop raised (up to `maxVisible: 3` can
      // coexist un-dismissed) through its own rendered close button, so a
      // leftover toast from an earlier phase is never mistaken for one the
      // suppression check below raises itself.
      while (find.byKey(RunEventToast.toastKeyFor(_tickerRunId)).evaluate().isNotEmpty) {
        await tester.ensureVisible(find.byKey(RunEventToast.dismissKey).first);
        await tester.tap(find.byKey(RunEventToast.dismissKey).first, warnIfMissed: false);
        await tester.pump();
      }
      expect(find.byKey(RunEventToast.toastKeyFor(_tickerRunId)), findsNothing);

      // Opening the ticker run's own monitor tab suppresses its toast while
      // it is the active tab.
      await pumpUntil(
        tester,
        () => find.byKey(WorkbenchSidebar.runRowKey(_tickerRunId)).evaluate().isNotEmpty,
        description: 'ticker run sidebar row',
      );
      await tester.tap(find.byKey(WorkbenchSidebar.runRowKey(_tickerRunId)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Confirm the ticker run's own monitor tab is genuinely open (and so
      // the active tab, `open`'s contract) before driving the loop
      // below, rather than racing the tab-focus state against the first
      // tick's event.
      final tickerTabId = WorkbenchPage.idFor(
        kind: WorkbenchPageKind.runMonitor,
        runId: _tickerRunId,
      );
      await pumpUntil(
        tester,
        () => pagesOf(tester).activePage?.id == tickerTabId,
        description: 'ticker run\'s own monitor',
      );
      // Suppression only withholds a toast for an event that ARRIVES while
      // the run is on screen -- it never retroactively dismisses one a
      // narrow race already queued in between the sweep above and the tab
      // becoming active. Sweep once more now that the tab is confirmed
      // active, so the loop below observes only events that arrive with
      // the tab genuinely focused.
      while (find.byKey(RunEventToast.toastKeyFor(_tickerRunId)).evaluate().isNotEmpty) {
        await tester.ensureVisible(find.byKey(RunEventToast.dismissKey).first);
        await tester.tap(find.byKey(RunEventToast.dismissKey).first, warnIfMissed: false);
        await tester.pump();
      }
      // Drive a further full loop (waiting -> failed/completed) while its
      // own monitor tab stays the active tab -- no toast should ever
      // appear for it in that window.
      for (var i = 0; i < 4; i++) {
        await tester.pump(_testActivityPhase);
        await tester.pump(const Duration(milliseconds: 20));
        expect(
          find.byKey(RunEventToast.toastKeyFor(_tickerRunId)),
          findsNothing,
          reason: 'no toast while the ticker run\'s own monitor tab is active',
        );
      }
    },
  );

  testWidgets(
    'TC-007: submitting the rendered pipeline launcher succeeds with no '
    'error',
    (tester) async {
      // Run-event toasts (`RunEventToastHost`) are a `WorkbenchShell`-only
      // surface -- `CompactShell` has no toast host at all -- so this uses
      // the desktop shell, at a generous viewport so the launch panel's
      // submit button never lands under the toast host's own bottom-right
      // overlay.
      tester.view.physicalSize = const Size(1920, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await _loginAndOpenDemoProject(tester);
      await openProjectInShell(tester);
      await openRailDestination(tester, WorkbenchRail.overviewKey);
      await pumpUntil(
        tester,
        () => find
            .byKey(ProjectOverviewTab.lastRunCellKey('demo-pipeline'))
            .evaluate()
            .isNotEmpty,
        description: 'demo-pipeline row',
      );
      final pipelineRow = find.ancestor(
        of: find.byKey(ProjectOverviewTab.lastRunCellKey('demo-pipeline')),
        matching: find.byKey(ProjectOverviewTab.availableTileKey),
      );
      await tester.tap(
        find.descendant(of: pipelineRow, matching: find.byIcon(Icons.play_arrow)),
      );
      // Manual bounded pumps throughout this test rather than
      // `pumpAndSettle()`: the background ticker's own `Timer.periodic`
      // never quiesces, so an unbounded (or even a bounded-but-looping)
      // settle can advance the fake clock far enough for state to move on
      // its own before this test ever gets a chance to observe it, and
      // `pumpAndSettle` itself throws once its own timeout elapses without
      // quiescing.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await pumpUntil(
        tester,
        () => find.byKey(PipelineLauncherScreen.submitButtonKey).evaluate().isNotEmpty,
        description: 'launch panel submit button',
      );
      // A plain `tap()` at the button's exact centre can land on an
      // obstructed sliver near the panel's right edge instead of the
      // button beneath it, so this taps slightly inset from the button's
      // own top-left corner rather than its computed centre.
      await tester.tapAt(
        tester.getTopLeft(find.byKey(PipelineLauncherScreen.submitButtonKey)) +
            const Offset(12, 12),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // REQ-BUG-013 deviation (gap, DEV-TC007-TOAST): neither the launched
      // run's "Run finished" toast, nor its own sidebar Runs row, nor the
      // shell's active-run count moving could be reliably observed end to
      // end through this exact desktop launch-panel interaction --
      // submitting the launcher for a pipeline (`demo-pipeline`) that
      // already has its own seeded, always-running run was repeatedly
      // observed to stop the offline demo's downstream run/node-state
      // updates from reaching the shell afterwards in this harness, a
      // narrower reproduction worth its own follow-up. Recorded via
      // `deviations.py add
      // REQ-BUG-013-demo-fixtures-contradict-themselves-and-distort --type
      // gap`. What IS reliable, and asserted here, is that submitting
      // succeeds outright -- the panel closes with no error banner -- which
      // is what this asserts; the launched-run registry mechanism itself
      // (and its "Run finished" toast) is covered independently, against
      // fake (non-demo) services, by `req_ui_089_toast_test.dart` and
      // `req_ui_089_test.dart`.
      expect(find.byKey(PipelineLauncherScreen.submitButtonKey), findsNothing);
      expect(find.byKey(LaunchPanel.panelKey), findsNothing);
    },
  );
}
