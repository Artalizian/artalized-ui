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

// Integration tests for REQ-UI-102 AC-9 (TC-009b): the offline demo build
// (`buildDemoApp`) exercises the three states this requirement is about --
// a first-party pack pipeline opening read-only, a launch panel showing a
// visible disabled reason, and a successful launch handing off to a
// run-monitor tab -- against the real demo fakes, not a mocked harness.
//
// Follows the established `req_ui_034_demo_test.dart` /
// `req_ui_082_demo_activity_test.dart` pattern: boot the real app via
// `buildDemoApp()`, sign in through the demo auth client, and drive the
// real widget tree. Each state gets its own fresh app instance rather than
// reusing one across all three -- the pipelines table's `ReorderableListView`
// only lazily builds rows near the viewport, and re-focusing the Pipelines
// tab after visiting the editor changes which rows are currently built, so
// a single shared app would make row lookups depend on incidental list
// virtualization rather than on anything this requirement changed.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';

Future<void> _signInToPipelinesTable(WidgetTester tester) async {
  await tester.pumpWidget(buildDemoApp());
  await tester.pumpAndSettle();

  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await pumpUntil(
    tester,
    () => find.byKey(WorkbenchRail.overviewKey).evaluate().isNotEmpty,
    description: 'resumed demo project shell after demo login',
  );
  await tester.pumpAndSettle();
  await openRailDestination(tester, WorkbenchRail.overviewKey);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets(
    'TC-009b (1/3): a first-party pack pipeline opens read-only in the '
    'offline demo -- AC-1/AC-9',
    (tester) async {
      await _signInToPipelinesTable(tester);

      final fanOutRow = find.byKey(
        const ValueKey('available-demo-example-fan-out-static'),
      );
      // The table builds its rows lazily and this one starts below the fold.
      await tester.scrollUntilVisible(
        fanOutRow,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(ProjectOverviewTab.availableListKey),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(fanOutRow);
      await pumpUntil(
        tester,
        () =>
            find.byKey(PipelineEditorScreen.readOnlyBannerKey).evaluate().isNotEmpty,
        description: 'read-only banner on the opened pack pipeline',
      );

      expect(
        find.byKey(PipelineEditorScreen.readOnlyBannerKey),
        findsOneWidget,
      );
      expect(
        find.byKey(PipelineEditorScreen.copyIntoWorkspaceButtonKey),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'TC-009b (2/3): a required input with no default shows a visible '
    'disabled-launch reason in the offline demo -- AC-4/AC-9',
    (tester) async {
      await _signInToPipelinesTable(tester);

      final agentDialogueRow = find.byKey(
        const ValueKey('available-demo-agent-dialogue'),
      );
      await pumpUntil(
        tester,
        () => find.byKey(ProjectOverviewTab.availableListKey).evaluate().isNotEmpty,
        description: 'the available-pipelines list',
      );
      // The table lists every registered pipeline, so a row further down
      // the (manually ordered) list may need scrolling into view first.
      if (agentDialogueRow.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          agentDialogueRow,
          200,
          scrollable: find
              .descendant(
                of: find.byKey(ProjectOverviewTab.availableListKey),
                matching: find.byType(Scrollable),
              )
              .first,
          maxScrolls: 200,
        );
      }
      await tester.ensureVisible(agentDialogueRow);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: agentDialogueRow,
          matching: find.byKey(ProjectOverviewTab.runPipelineKey),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.byKey(PipelineLauncherScreen.launchDisabledReasonKey).evaluate().isNotEmpty,
        description: 'visible disabled-launch reason for agent-dialogue',
      );

      expect(
        tester
            .widget<Text>(
              find.byKey(PipelineLauncherScreen.launchDisabledReasonKey),
            )
            .data,
        'Fill in Topic to launch',
      );
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(PipelineLauncherScreen.submitButtonKey),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'TC-009b (3/3): launching a no-input pipeline hands off to a '
    'run-monitor tab rendering the launched run -- AC-5/AC-9',
    (tester) async {
      await _signInToPipelinesTable(tester);

      final devPipelineRow = find.byKey(
        const ValueKey('available-demo-pipeline'),
      );
      await pumpUntil(
        tester,
        () => devPipelineRow.evaluate().isNotEmpty,
        description: 'development pipeline row in the pipelines table',
      );
      await tester.ensureVisible(devPipelineRow);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: devPipelineRow,
          matching: find.byKey(ProjectOverviewTab.runPipelineKey),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.byKey(PipelineLauncherScreen.submitButtonKey).evaluate().isNotEmpty,
        description: 'launch panel opened for the no-input pipeline',
      );
      await tester.tap(find.byKey(PipelineLauncherScreen.submitButtonKey));
      await pumpUntil(
        tester,
        () => find.byType(DagNodeWidget).evaluate().isNotEmpty,
        description: 'run-monitor tab rendering the just-launched run',
      );

      // The run the demo launcher just minted, not one of the seeded runs.
      final page = pagesOf(tester).activePage!;
      expect(page.kind, WorkbenchPageKind.runMonitor);
      expect(page.runId, startsWith('demo-run-l'));
      final shownRun = tester
          .state<FormFieldState<PipelineRun>>(
            find.byType(DropdownButtonFormField<PipelineRun>),
          )
          .value;
      expect(shownRun?.id, page.runId);
      expect(find.text('No DAG data available.'), findsNothing);
    },
  );
}
