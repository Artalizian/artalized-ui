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

// REQ-UI-083 task-11: shared cockpit-navigation steps for the retargeted
// monitor suite. Tabbing the inspector (AC-002) means only one tab's content
// is mounted at a time, so every test that used to assert a sub-section
// visible the instant a node was selected now needs an explicit tab switch
// first (DEV-002). Routing those switches through one helper, rather than
// open-coding the tap in each file, keeps a future tab rename or reorder a
// one-file fix -- the same rationale as `shell_navigation.dart`.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pump_helpers.dart';

/// Closes every run-event toast on screen through its own close button.
///
/// The toasts stack bottom-right for a few seconds, and the canvas reaches
/// that corner whenever no inspector is open, so one of them can sit over
/// the fit-to-view control or a node card. A tap meant for the canvas would
/// then open the toast's run instead.
Future<void> dismissRunEventToasts(WidgetTester tester) async {
  final dismiss = find.byKey(RunEventToast.dismissKey);
  while (dismiss.evaluate().isNotEmpty) {
    await tester.tap(dismiss.first);
    await tester.pumpAndSettle();
  }
}

/// Frames the whole DAG in the canvas viewport via the renderer's
/// fit-to-view control, then settles.
///
/// The canvas renderer is the default view (AC-001) and its
/// `InteractiveViewer` is unconstrained, so a node can sit outside the
/// viewport -- doubly so now that the cockpit's bottom output panel takes
/// vertical room the DAG used to have. A `tester.tap` on such a node
/// resolves an offset that hit-tests against whatever is actually painted
/// there instead, which surfaces as a "would not hit test" warning followed
/// by an assertion on content that was never selected. Call this before
/// tapping nodes by key.
///
/// No-op when the list renderer is active (there is no fit-to-view control
/// to tap), so a test that toggles renderers can call it unconditionally.
Future<void> fitDagToView(WidgetTester tester) async {
  final fitToView = find.byKey(CanvasDagRenderer.fitToViewKey);
  if (fitToView.evaluate().isEmpty) return;
  await dismissRunEventToasts(tester);
  await tester.tap(fitToView);
  await tester.pumpAndSettle();
}

/// Switches the DAG area to the row-per-node `ListDagRenderer` through the
/// toolbar toggle, then settles.
///
/// The canvas is the default view (AC-001) and its overlays -- the zoom
/// controls bottom-right, the minimap bottom-left -- are painted above the
/// transformed canvas, so a node card laid out underneath one of them is
/// not hit-testable at that framing. A test whose subject is inspector
/// content rather than canvas geometry should select nodes from the list
/// renderer, where every row is a plain, always-reachable target; canvas
/// behaviour itself is covered by `req_ui_083_test.dart`'s AC-001 group and
/// `canvas_dag_renderer_test.dart`.
Future<void> useListRenderer(WidgetTester tester) async {
  if (find.byKey(CanvasDagRenderer.canvasKey).evaluate().isEmpty) return;
  await tester.tap(find.byKey(PipelineMonitorScreen.rendererToggleKey));
  await tester.pumpAndSettle();
}

/// Drags the canvas until the card found by [node] is inside its viewport.
///
/// Fit-to-view never zooms out past the scale at which a card stays legible,
/// so a tall DAG keeps its lower levels below the viewport and a user pans to
/// them.
Future<void> _panNodeIntoView(WidgetTester tester, Finder node) async {
  final canvas = find.ancestor(
    of: node,
    matching: find.byType(InteractiveViewer),
  );
  if (canvas.evaluate().isEmpty) return;
  final viewport = tester.getRect(canvas.first).deflate(24);
  final cardCenter = tester.getCenter(node);
  if (viewport.contains(cardCenter)) return;
  await tester.dragFrom(viewport.topLeft, viewport.center - cardCenter);
  await tester.pumpAndSettle();
}

/// Selects the DAG node [nodeId]: waits for its card to be seeded, frames
/// the DAG so the card is inside the viewport, then taps it.
///
/// Prefer this over a bare `tester.tap(find.byKey(DagNodeWidget.nodeKey(...)))`
/// on the cockpit -- [fitDagToView] has to run *after* the nodes arrive (the
/// canvas sizes itself to them), which a fit in the pump helper cannot
/// guarantee.
Future<void> selectDagNode(WidgetTester tester, String nodeId) async {
  final nodeFinder = find.byKey(DagNodeWidget.nodeKey(nodeId));
  await pumpUntil(
    tester,
    () => nodeFinder.evaluate().isNotEmpty,
    description: 'DAG node "$nodeId"',
  );
  await fitDagToView(tester);
  await _panNodeIntoView(tester, nodeFinder);
  await tester.tap(nodeFinder);
  await tester.pumpAndSettle();
}

/// Switches the tabbed inspector to [tabName] and settles.
///
/// [tabName] must be one of `MonitorInspector.tabNames` (Overview, Inputs,
/// Output, Incidents, Thread, or Interactions on an agent node). A non-HITL node opens on Output and a
/// HITL-capable one on Thread, so reaching any other tab's sub-sections
/// goes through here.
///
/// The inspector's `TabController` outlives node re-selection, so the tab
/// chosen here stays active until another call changes it -- switch back
/// explicitly when a later assertion targets a different tab.
Future<void> openInspectorTab(WidgetTester tester, String tabName) async {
  assert(
    MonitorInspector.tabNames.contains(tabName) ||
        tabName == MonitorInspector.interactionsTabName,
    '"$tabName" is not an inspector tab: ${MonitorInspector.tabNames}',
  );
  await tester.tap(find.byKey(MonitorInspector.tabKey(tabName)));
  await tester.pumpAndSettle();
}
