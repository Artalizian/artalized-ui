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

// REQ-UI-130: the slim labelled workbench rail in the running demo build, at
// 1440, 1024 and 800 px. Runs on a desktop device, where the bundled fonts are
// loaded from the asset bundle, so the label-fit check measures real glyphs.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:artalized_ui/src/screens/monitor/monitor_cockpit_body.dart';
import 'package:artalized_ui/src/widgets/keyboard_focus_ring_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/pump_helpers.dart';

const _destinations = <(Key, String)>[
  (WorkbenchRail.projectsKey, 'Projects'),
  (WorkbenchRail.overviewKey, 'Overview'),
  (WorkbenchRail.runsKey, 'Runs'),
  (WorkbenchRail.incidentsKey, 'Incidents'),
  (WorkbenchRail.packsKey, 'Packs'),
  (WorkbenchRail.threadsKey, 'Threads'),
  (WorkbenchRail.settingsKey, 'Settings'),
];

/// The sidebar's left edge at 1440 px on the base branch, measured with the
/// same demo build before this change: the labelled rail with the endpoint
/// name was 153.3 px wide.
const _baseRailWidth = 153.3;

/// The demo's default sidebar width, unchanged by this requirement.
const _sidebarWidth = 280.0;

const _timeout = Duration(seconds: 90);

Finder get _rail => find.byKey(WorkbenchShell.railSlotKey);

Future<void> _pumpDemoAt(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(buildDemoApp());
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await pumpUntil(
    tester,
    () => _rail.evaluate().isNotEmpty,
    description: 'the demo workbench',
    timeout: _timeout,
  );
  await tester.pumpAndSettle();
}

bool _badgeShown(Key key) => find
    .descendant(of: find.byKey(key), matching: find.byType(Text))
    .evaluate()
    .isNotEmpty;

void _expectInsideRail(WidgetTester tester, Finder finder, String what) {
  final rail = tester.getRect(_rail);
  final rect = tester.getRect(finder);
  expect(rect.left, greaterThanOrEqualTo(rail.left), reason: what);
  expect(rect.right, lessThanOrEqualTo(rail.right), reason: what);
}

Future<void> _expectMarkersAndChip(WidgetTester tester) async {
  await pumpUntil(
    tester,
    () =>
        _badgeShown(WorkbenchRail.incidentsBadgeKey) &&
        _badgeShown(WorkbenchRail.threadsBadgeKey) &&
        find.byKey(WorkbenchRail.projectsAttentionKey).evaluate().isNotEmpty,
    description: 'the seeded rail badges and attention dot',
    timeout: _timeout,
  );
  for (final key in [
    WorkbenchRail.incidentsBadgeKey,
    WorkbenchRail.threadsBadgeKey,
  ]) {
    _expectInsideRail(
      tester,
      find.descendant(of: find.byKey(key), matching: find.byType(Text)),
      '$key',
    );
  }
  _expectInsideRail(
    tester,
    find.byKey(WorkbenchRail.projectsAttentionKey),
    'attention dot',
  );

  final chip = find.descendant(
    of: _rail,
    matching: find.byKey(EndpointChip.chipKey),
  );
  expect(
    find.descendant(of: chip, matching: find.byType(CircleAvatar)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: _rail, matching: find.text('Laptop (local)')),
    findsNothing,
  );
  expect(find.byTooltip('Server: Laptop (local), Connected'), findsOneWidget);
  _expectInsideRail(tester, chip, 'endpoint chip');
}

void _expectDestinationTargets(WidgetTester tester) {
  for (final (key, label) in _destinations) {
    final target = find
        .ancestor(
          of: find.byKey(key),
          matching: find.byWidgetPredicate((w) => w is InkResponse),
        )
        .first;
    final size = tester.getSize(target);
    expect(size.width, greaterThanOrEqualTo(40), reason: label);
    expect(size.height, greaterThanOrEqualTo(40), reason: label);
    _expectInsideRail(tester, target, label);
    expect(find.bySemanticsLabel(RegExp(label)), findsWidgets, reason: label);
  }
}

Future<void> _expectFocusRingInsideRail(WidgetTester tester) async {
  final ringed = <String>{};
  final visited = <String>{};
  for (var press = 0; press < 80 && ringed.isEmpty; press++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final focus = FocusManager.instance.primaryFocus;
    visited.add('${focus?.debugLabel} ${focus?.context?.widget.runtimeType} '
        '${focus?.context == null ? null : focus?.rect}');
    final paint = find.byKey(KeyboardFocusRingOverlay.ringKey);
    if (paint.evaluate().isEmpty) continue;
    final ring =
        (tester.widget<CustomPaint>(paint).painter! as FocusRingPainter).rect;
    for (final (key, label) in _destinations) {
      if (ring.contains(tester.getCenter(find.byKey(key)))) {
        final rail = tester.getRect(_rail);
        expect(ring.left, greaterThanOrEqualTo(rail.left), reason: label);
        expect(ring.right, lessThanOrEqualTo(rail.right), reason: label);
        ringed.add(label);
      }
    }
  }
  expect(
    ringed,
    isNotEmpty,
    reason: 'Tab never reached a rail destination with a ring '
        '(${FocusManager.instance.highlightMode}, '
        '${WidgetsBinding.instance.lifecycleState}). Focus was on:\n'
        '${visited.join('\n')}',
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  for (final width in [1440.0, 1024.0]) {
    testWidgets('labelled 64 px rail at ${width.toInt()} px', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pumpDemoAt(tester, width);

      expect(tester.getSize(_rail).width, AppSpacing.railWidth);
      for (final (_, label) in _destinations) {
        final finder = find.descendant(of: _rail, matching: find.text(label));
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        expect(paragraph.maxLines, 1, reason: label);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        expect(
          paragraph.getMaxIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(paragraph.size.width + 0.01),
          reason: '$label is truncated',
        );
        expect(
          paragraph.text.style!.fontSize,
          lessThanOrEqualTo(AppTypeScale.caption.fontSize!),
          reason: label,
        );
        _expectInsideRail(tester, finder, label);
      }
      await _expectMarkersAndChip(tester);
      _expectDestinationTargets(tester);
      await _expectFocusRingInsideRail(tester);
      semantics.dispose();
    });
  }

  testWidgets('icon-only 64 px rail with tooltips at 800 px', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpDemoAt(tester, 800);

    expect(tester.getSize(_rail).width, AppSpacing.railWidth);
    for (final (key, label) in _destinations) {
      expect(
        find.descendant(of: _rail, matching: find.text(label)),
        findsNothing,
      );
      expect(
        find.descendant(of: find.byKey(key), matching: find.byTooltip(label)),
        findsOneWidget,
      );
    }
    await _expectMarkersAndChip(tester);
    _expectDestinationTargets(tester);
    await _expectFocusRingInsideRail(tester);
    semantics.dispose();
  });

  testWidgets('at 1440 px the content starts 80 px further left and the run '
      'monitor body gains that width', (tester) async {
    await _pumpDemoAt(tester, 1440);

    final sidebar = tester.getRect(find.byKey(WorkbenchShell.sidebarSlotKey));
    final host = tester.getRect(find.byKey(WorkbenchShell.pageHostSlotKey));
    expect(_baseRailWidth - sidebar.left, greaterThanOrEqualTo(80));
    expect(sidebar.width, _sidebarWidth);
    expect(host.right, 1440);

    final runRow = find.descendant(
      of: find.byKey(WorkbenchShell.sidebarSlotKey),
      matching: find.text('decision-form'),
    );
    await pumpUntil(
      tester,
      () => runRow.evaluate().isNotEmpty,
      description: 'the sidebar run row',
      timeout: _timeout,
    );
    await tester.tap(runRow.first);
    await pumpUntil(
      tester,
      () => find.byType(MonitorCockpitBody).evaluate().isNotEmpty,
      description: 'the run monitor',
      timeout: _timeout,
    );
    await tester.pump(const Duration(seconds: 1));

    final body = tester.getRect(find.byType(MonitorCockpitBody));
    expect(body.left, closeTo(host.left, 0.5));
    expect(body.width, closeTo(host.width, 0.5));
    // What the body had on the base branch, plus at least 80 px.
    const baseBodyWidth =
        1440 - _baseRailWidth - _sidebarWidth - 6; // 6: the splitter
    expect(body.width - baseBodyWidth, greaterThanOrEqualTo(80));
  });
}
