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

// REQ-UI-062: "Open a project worktree in the configured editor
// (host-local)". Every assertion here drives ProjectOverviewTab through
// the injected EditorLaunchService fake -- the same harness shape
// integration_test/pipeline_overview_test.dart already uses (a bare
// MultiProvider of fake service factories around ProjectOverviewTab
// directly, no login/navigation flow needed for TC-001..004). TC-005
// exercises the offline demo app instead, mirroring
// integration_test/req_ui_034_demo_test.dart.

import 'dart:async';

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';

import 'helpers/fake_editor_launch_service.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';

// The linked worktree's path deliberately equals this project's
// workspacePath -- the case AC-002 requires: `main` (record position) and
// `current` (path equality) must land on different rows.
const _testProject = Project(
  id: 'proj-1',
  name: 'Test Project',
  workspacePath: '/repo/.worktrees/REQ-UI-062',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _worktreeFixture = [
  Worktree(path: '/repo', branch: 'master', isMain: true),
  Worktree(path: '/repo/.worktrees/REQ-UI-062', branch: 'REQ-UI-062'),
  Worktree(path: '/repo/.worktrees/spike', isDetached: true),
  Worktree(path: '/repo-bare', isBare: true),
];

Widget _harness({
  required FakeEditorLaunchService editorService,
  Project project = _testProject,
  FakePipelineOverviewApiService? overviewApi,
}) {
  final api = overviewApi ?? FakePipelineOverviewApiService();
  return MultiProvider(
    providers: [
      Provider<PipelineOverviewApiServiceFactory>.value(value: () => api),
      // REQ-UI-111: ProjectOverviewTab reads the shell's controller.
      ChangeNotifierProvider<PipelineOverviewController>(
        create: (_) =>
            PipelineOverviewController(projectId: project.id, api: api)
              ..initialize(),
      ),
      Provider<IncidentsApiServiceFactory>.value(
        value: () => FakeIncidentsApiService(),
      ),
      Provider<PipelineApiService>.value(value: FakePipelineApiService()),
      Provider<EditorLaunchServiceFactory>.value(value: () => editorService),
    ],
    child: MaterialApp(home: ProjectOverviewTab(project: project)),
  );
}

/// Opens the overflow menu and taps "Open in editor". The item's `onTap`
/// defers to the next event-loop turn before showing the dialog (see
/// `_OpenInEditorMenuButtonState`'s doc comment), so this always settles
/// after the tap rather than pumping a single frame.
Future<void> _openPicker(WidgetTester tester) async {
  await tester.tap(find.byKey(ProjectOverviewTab.openInEditorMenuKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ProjectOverviewTab.openInEditorItemKey));
  await tester.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('AC-001: overflow menu visibility and host-local gate', () {
    testWidgets(
      'the menu is absent while isAvailable is pending and appears once '
      'it resolves true',
      (tester) async {
        final editorService = FakeEditorLaunchService(available: true);
        await tester.pumpWidget(_harness(editorService: editorService));

        // Single frame, no settle: isAvailable's future has not resolved yet
        // -- the menu must not flicker in before then.
        expect(
          find.byKey(ProjectOverviewTab.openInEditorMenuKey),
          findsNothing,
        );

        await tester.pumpAndSettle();
        expect(
          find.byKey(ProjectOverviewTab.openInEditorMenuKey),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(ProjectOverviewTab.openInEditorMenuKey),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(ProjectOverviewTab.openInEditorItemKey),
          findsOneWidget,
        );
      },
    );

    testWidgets('the menu is absent when isAvailable resolves false, and the '
        'pre-existing header controls remain', (tester) async {
      final editorService = FakeEditorLaunchService(available: false);
      await tester.pumpWidget(_harness(editorService: editorService));
      await tester.pumpAndSettle();

      expect(
        find.byKey(ProjectOverviewTab.openInEditorMenuKey),
        findsNothing,
      );
      expect(find.byKey(ProjectOverviewTab.sortToggleKey), findsOneWidget);
      expect(
        find.byKey(ProjectOverviewTab.showNonInvocableToggleKey),
        findsOneWidget,
      );
    });
  });

  group('AC-002: worktree picker enumeration and labelling', () {
    testWidgets(
      'every worktree renders its path and branch/detached/bare label, '
      'and main/current are applied to independent rows',
      (tester) async {
        final editorService = FakeEditorLaunchService(
          available: true,
          worktrees: _worktreeFixture,
          editorCommand: 'code',
        );
        await tester.pumpWidget(_harness(editorService: editorService));
        await tester.pumpAndSettle();
        await _openPicker(tester);

        // Every text assertion below is scoped to inside the dialog: the
        // screen's in-body header row already renders the project's
        // workspacePath (via WorkspacePathText) as a plain Text with the
        // same string as one of the fixture's worktree paths, so an unscoped
        // find.text would over-match against that header.
        final dialog = find.byKey(OpenInEditorDialog.dialogKey);
        for (final worktree in _worktreeFixture) {
          final tile = find.byKey(
            OpenInEditorDialog.worktreeTileKeyFor(worktree.path),
          );
          expect(tile, findsOneWidget);
          expect(
            find.descendant(of: tile, matching: find.text(worktree.path)),
            findsOneWidget,
          );
        }

        expect(
          find.descendant(of: dialog, matching: find.text('master')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.text('REQ-UI-062')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.text('(detached)')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.text('(bare)')),
          findsOneWidget,
        );

        // The `main` chip is on the first (position-based) record only, and
        // `current` is on the path-matching record only -- the two labels
        // must be independently asserted on separate rows, not both true of
        // one row (the defect the breakdown corrected).
        expect(
          find.descendant(
            of: find.byKey(OpenInEditorDialog.worktreeTileKeyFor('/repo')),
            matching: find.text('main'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(OpenInEditorDialog.worktreeTileKeyFor('/repo')),
            matching: find.text('current'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(
              OpenInEditorDialog.worktreeTileKeyFor(
                '/repo/.worktrees/REQ-UI-062',
              ),
            ),
            matching: find.text('current'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(
              OpenInEditorDialog.worktreeTileKeyFor(
                '/repo/.worktrees/REQ-UI-062',
              ),
            ),
            matching: find.text('main'),
          ),
          findsNothing,
        );
      },
    );
  });

  group('AC-003: editor launch from the selected worktree', () {
    testWidgets('tapping a row closes the picker and launches the configured '
        'editor with the worktree path as the final argument', (tester) async {
      final editorService = FakeEditorLaunchService(
        available: true,
        worktrees: _worktreeFixture,
        editorCommand: 'code',
      );
      await tester.pumpWidget(_harness(editorService: editorService));
      await tester.pumpAndSettle();
      await _openPicker(tester);

      await tester.tap(
        find.byKey(
          OpenInEditorDialog.worktreeTileKeyFor('/repo/.worktrees/spike'),
        ),
      );
      await tester.pumpAndSettle();

      // The picker closed -- entirely client-side, no server request is
      // involved in this path at all (the fake service has no wire to
      // record against).
      expect(find.byKey(OpenInEditorDialog.dialogKey), findsNothing);
      expect(editorService.launches, hasLength(1));
      expect(editorService.launches.single.command, 'code');
      expect(editorService.launches.single.path, '/repo/.worktrees/spike');
    });
  });

  group('A project cannot start a program of its own unseen', () {
    for (final confirm in [true, false]) {
      testWidgets(
        'a program given by its path is ${confirm ? 'run after' : 'not run without'} '
        'a confirmation',
        (tester) async {
          final editorService = FakeEditorLaunchService(
            available: true,
            worktrees: _worktreeFixture,
            editorCommand: '/repo/tools/editor.sh',
          );
          await tester.pumpWidget(_harness(editorService: editorService));
          await tester.pumpAndSettle();
          await _openPicker(tester);

          await tester.tap(
            find.byKey(
              OpenInEditorDialog.worktreeTileKeyFor('/repo/.worktrees/spike'),
            ),
          );
          await tester.pumpAndSettle();
          expect(editorService.launches, isEmpty);

          await tester.tap(
            confirm
                ? find.byKey(OpenInEditorDialog.confirmProgramKey)
                : find.text('Cancel').last,
          );
          await tester.pumpAndSettle();
          expect(editorService.launches, hasLength(confirm ? 1 : 0));
        },
      );
    }
  });

  group('AC-004: missing config, launch failure, and enumeration failure', () {
    testWidgets(
      'Case A -- no editor key configured shows the inline hint, keeps '
      'the rows visible, and blocks the launch',
      (tester) async {
        final editorService = FakeEditorLaunchService(
          available: true,
          worktrees: _worktreeFixture,
        );
        await tester.pumpWidget(_harness(editorService: editorService));
        await tester.pumpAndSettle();
        await _openPicker(tester);

        expect(find.byKey(OpenInEditorDialog.noEditorHintKey), findsOneWidget);
        final hintText = tester
            .widget<Text>(find.byKey(OpenInEditorDialog.noEditorHintKey))
            .data!;
        expect(hintText, contains('editor'));
        expect(hintText, contains('.artalized/config.json'));

        // The hint supplements the list -- it does not replace it.
        expect(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor('/repo')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor('/repo')),
        );
        await tester.pumpAndSettle();
        expect(editorService.launches, isEmpty);
      },
    );

    testWidgets(
      'Case B -- a launch failure surfaces the exception message in a '
      'SnackBar after the picker closes',
      (tester) async {
        final editorService = FakeEditorLaunchService(
          available: true,
          worktrees: _worktreeFixture,
          editorCommand: 'nonexistent-editor',
          launchError: EditorLaunchException(
            "Failed to launch 'nonexistent-editor': No such file or directory",
          ),
        );
        await tester.pumpWidget(_harness(editorService: editorService));
        await tester.pumpAndSettle();
        await _openPicker(tester);

        await tester.tap(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor('/repo')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(OpenInEditorDialog.dialogKey), findsNothing);
        expect(find.textContaining('nonexistent-editor'), findsOneWidget);
      },
    );

    testWidgets(
      'Case B variant -- a launch failure resolving after the picker has '
      'fully closed and disposed still surfaces its SnackBar',
      (tester) async {
        // Opened only after the picker is gone, so the dialog's State is
        // disposed before the failure resolves, however slow the machine.
        final launchGate = Completer<void>();
        final editorService = FakeEditorLaunchService(
          available: true,
          worktrees: _worktreeFixture,
          editorCommand: 'slow-failing-editor',
          launchError: EditorLaunchException(
            "'slow-failing-editor' exited with code 3.",
          ),
          launchGate: launchGate,
        );
        await tester.pumpWidget(_harness(editorService: editorService));
        await tester.pumpAndSettle();
        await _openPicker(tester);

        await tester.tap(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor('/repo')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(OpenInEditorDialog.dialogKey), findsNothing);
        expect(find.byType(SnackBar), findsNothing);

        launchGate.complete();
        await tester.pumpAndSettle();
        expect(
          find.textContaining("'slow-failing-editor' exited with code 3."),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Case C -- an enumeration failure replaces the list with its exact '
      'reason text, with no rows and no empty-state shown beside it',
      (tester) async {
        final editorService = FakeEditorLaunchService(
          available: true,
          enumerationError: WorktreeEnumerationException(
            'fatal: not a git repository (or any of the parent directories): '
            '.git',
          ),
        );
        await tester.pumpWidget(_harness(editorService: editorService));
        await tester.pumpAndSettle();
        await _openPicker(tester);

        expect(find.byKey(OpenInEditorDialog.errorKey), findsOneWidget);
        expect(
          find.text(
            'fatal: not a git repository (or any of the parent directories): '
            '.git',
          ),
          findsOneWidget,
        );
        // The reason replaces the list -- no ListView renders inside the
        // dialog's content (the overview screen behind it has its own
        // ListViews, so the search is scoped to the dialog).
        expect(
          find.descendant(
            of: find.byKey(OpenInEditorDialog.dialogKey),
            matching: find.byType(ListView),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Case C variant -- a distinct enumeration failure renders its own '
      'message rather than collapsing into a generic one',
      (tester) async {
        final editorService = FakeEditorLaunchService(
          available: true,
          enumerationError: WorktreeEnumerationException(
            'git is not available on PATH.',
          ),
        );
        await tester.pumpWidget(_harness(editorService: editorService));
        await tester.pumpAndSettle();
        await _openPicker(tester);

        expect(find.text('git is not available on PATH.'), findsOneWidget);
      },
    );
  });

  group('AC-005: demo-mode stubbing', () {
    testWidgets(
      'the offline demo build renders the menu and the fixture rows, and '
      'selecting one closes the picker without error',
      (tester) async {
        await tester.pumpWidget(buildDemoApp());
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(LoginScreen.loginButtonKey));
        // REQ-UI-094: the demo resumes straight into Demo Project's
        // workbench shell; open its Pipelines destination to reach the
        // pipeline overview.
        await pumpUntil(
          tester,
          () => find.byKey(WorkbenchRail.overviewKey).evaluate().isNotEmpty,
          description: 'resumed demo project shell after demo login',
        );
        await openRailDestination(tester, WorkbenchRail.overviewKey);
        await pumpUntil(
          tester,
          () => find
              .byKey(ProjectOverviewTab.openInEditorMenuKey)
              .evaluate()
              .isNotEmpty,
          description: 'overflow menu available in demo mode',
        );

        await _openPicker(tester);

        // DemoEditorLaunchService's fixture: a main worktree and the demo
        // project's own linked worktree land on different rows (see
        // DemoEditorLaunchService's doc comment), plus one detached entry.
        const mainPath = '/home/demo/artalized';
        const currentPath = '/home/demo/artalized/.worktrees/feature';
        const detachedPath = '/home/demo/artalized/.worktrees/spike';

        expect(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor(mainPath)),
          findsOneWidget,
        );
        expect(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor(currentPath)),
          findsOneWidget,
        );
        expect(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor(detachedPath)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(OpenInEditorDialog.worktreeTileKeyFor(mainPath)),
            matching: find.text('main'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(OpenInEditorDialog.worktreeTileKeyFor(currentPath)),
            matching: find.text('current'),
          ),
          findsOneWidget,
        );

        // Selecting a row exercises DemoEditorLaunchService.launchEditor,
        // which records the call and never throws -- observable here as a
        // clean dialog dismissal with no error SnackBar. The recorded-launch
        // list itself is asserted by test/demo_editor_launch_service_test.dart,
        // since buildDemoApp() exposes no handle on its service instance.
        await tester.tap(
          find.byKey(OpenInEditorDialog.worktreeTileKeyFor(detachedPath)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(OpenInEditorDialog.dialogKey), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
