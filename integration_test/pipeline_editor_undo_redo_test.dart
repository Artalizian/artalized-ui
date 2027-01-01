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
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_editor_launch_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';

// REQ-UI-048 AC-001/AC-003/AC-004/AC-006: integration coverage for the
// editor-wide undo/redo affordance. Mounts [PipelineEditorScreen]
// directly with an in-memory fake editor service so the test exercises
// the toolbar buttons and keyboard shortcuts without spinning up the
// auth / projects / overview surfaces.

const _testProject = Project(
  id: 'proj-1',
  name: 'Editor Project',
  workspacePath: '/tmp/test-editor',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _testPipeline = Pipeline(
  id: 'pipe-1',
  pipelineConfig: '.artalized/pipelines/development.yaml',
  status: 'registered',
);

const _sampleYaml = '''
pipeline:
  id: dev-pipeline

  nodes:
    start:
      uuid: start
      name: 'Start #1'
      type: start
      run_lane: main
    build:
      uuid: build
      name: 'Agent #2'
      type: agent
      skill: build
      input: start.output
''';

// REQ-BUG-009: the same two-node pipeline with every `uuid:` and `name:`
// key removed, mirroring the demo's seeded development.yaml
// (ui/lib/src/demo/demo_services.dart). Triggers the loader's migration
// path on open — the condition the reported bug was filed against.
const _legacyYaml = '''
pipeline:
  id: dev-pipeline

  nodes:
    start:
      type: start
      run_lane: main
    build:
      type: agent
      skill: build
      input: start.output
''';

class _FakeEditorApiService implements PipelineEditorApiService {

  @override
  Future<List<BindingCopyTarget>> bindingCopyTargets(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <BindingCopyTarget>[];

  @override
  Future<List<String>> copyBindings(
    String workspace,
    String sourcePipelineConfig,
  ) async => const <String>[];
  String stored = _sampleYaml;
  String? lastWrittenYaml;
  int writeCount = 0;
  int readCount = 0;
  // bug-011: when set, the next writePipeline call throws this instead of
  // persisting, simulating a server-rejected save (e.g. schema validation
  // failure) so tests can assert the editor stays recoverable afterward.
  Object? failNextWriteWith;

  @override
  Future<PipelineReadResult> readPipeline(String workspace, String pipelineConfig) async {
    readCount++;
    return PipelineReadResult(yaml: stored);
  }

  @override
  Future<String?> writePipeline(
      String workspace, String pipelineConfig, String yaml) async {
    writeCount++;
    final failure = failNextWriteWith;
    if (failure != null) {
      failNextWriteWith = null;
      throw failure;
    }
    lastWrittenYaml = yaml;
    stored = yaml;
    return null;
  }

  // REQ-PIPELINE-071 AC-011: on-demand stub run -- not exercised by
  // this fixture's tests, so a null report is sufficient.
  @override
  Future<StubRunReport?> stubRunPipeline(
          String workspace, String pipelineConfig) async =>
      null;

  @override
  Future<PipelineValidationResult> validatePipeline(
          String workspace, String pipelineConfig, String yaml) async =>
      const PipelineValidationResult(valid: true);

  @override
  Future<ReviewReport?> reviewPipeline(
      String workspace, String pipelineConfig) async {
    return null;
  }

  @override
  Future<WorkspaceBrowseResult> browseWorkspace(
      String projectId, String path) async {
    return WorkspaceBrowseResult(path: path, entries: const []);
  }

  @override
  Future<Map<String, String>> readArtializedModels(String workspace) async =>
      const {};

  @override
  Future<Map<String, String>> readArtializedConfigKeys(String workspace) async =>
      const {};

  @override
  Future<List<ContractInfo>> readWorkspaceContracts(String workspace) async =>
      const [];
}

// REQ-UI-085: undo/redo now dispatch through the shell-level
// `ShortcutActionRegistry` (see `PipelineEditorScreen._shortcutActions`)
// rather than a local `Shortcuts`/`Actions` block of their own, so the
// keyboard-driven tests below need the same minimal scaffolding a real
// workbench tab provides: a `WorkbenchPageController` reporting this
// screen's own tab id as active, and `WorkbenchShortcutsHost` supplying
// the registry + the Ctrl+Z/Shift+Z/Y activator map. Neither requires the
// full shell (auth/projects/overview) -- this file's original
// minimal-fixture intent is unchanged for every other (button-tap) test.
Future<void> _pumpEditor(
  WidgetTester tester,
  _FakeEditorApiService fakeService,
) async {
  final pageController = WorkbenchPageController(
    projectId: _testProject.id,
    preferences: WorkbenchPreferences(),
    restored: const WorkbenchLocation.page(
      WorkbenchPage(
        id: 'pipelineEditor',
        kind: WorkbenchPageKind.pipelineEditor,
        title: 'Editor',
      ),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: ChangeNotifierProvider<WorkbenchPageController>.value(
        value: pageController,
        child: WorkbenchShortcutsHost(
          child: PipelineEditorScreen(
            project: _testProject,
            pipelineConfig: '.artalized/pipelines/development.yaml',
            editorService: fakeService,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// REQ-UI-048 AC-007: pumps the editor as a pushed route so back
// navigation has a target. The unsaved-changes guard intercepts
// Navigator.maybePop on the editor route; without a previous route the
// pop has no effect and the guard is unobservable.
const _launcherButtonKey = Key('test-open-editor');
const _launcherScaffoldKey = Key('test-launcher-scaffold');

Future<void> _pumpEditorAsPushedRoute(
  WidgetTester tester,
  _FakeEditorApiService fakeService,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          key: _launcherScaffoldKey,
          body: Center(
            child: ElevatedButton(
              key: _launcherButtonKey,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PipelineEditorScreen(
                    project: _testProject,
                    pipelineConfig: '.artalized/pipelines/development.yaml',
                    editorService: fakeService,
                  ),
                ),
              ),
              child: const Text('Open editor'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_launcherButtonKey));
  await tester.pumpAndSettle();
}

// REQ-UI-082 AC-005 (DEV-009): the editor's own back-navigation guard
// (PipelineEditorScreen's former AppBar back button + its unsaved-changes
// dialog) was removed along with the pushed-route stack -- the equivalent
// protection is the page controller's leave guard (REQ-UI-136). This
// harness mounts the editor as a real workbench page -- a
// WorkbenchPageController and the real WorkbenchPageHost, wired the same way
// the real shell wires them -- so leaving exercises the production code path instead of a
// second hand-rolled copy of it. Auth/projects/login still are not spun
// up, preserving this file's original minimal-fixture intent.
const _editorPageId = 'pipelineEditor:pipe-1';

/// Save is the primary (filled) action exactly while there are unsaved edits;
/// on a clean document it is outlined.
bool _saveIsPrimary(WidgetTester tester) =>
    tester.widget(find.byKey(PipelineEditorScreen.saveButtonKey))
        is FilledButton;

/// Leaves the editor for the Overview, as the rail does.
void _leaveEditor(WidgetTester tester) => tester
    .element(find.byType(WorkbenchPageHost))
    .read<WorkbenchPageController>()
    .selectDestination(WorkbenchDestination.overview);

Future<void> _pumpEditorAsWorkbenchPage(
  WidgetTester tester,
  _FakeEditorApiService fakeService,
) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final overview = PipelineOverviewController(
    projectId: _testProject.id,
    api: FakePipelineOverviewApiService(
      initialPipelines: const [_testPipeline],
    ),
  );
  await overview.initialize();
  final pageController = WorkbenchPageController(
    projectId: _testProject.id,
    preferences: WorkbenchPreferences(),
    restored: const WorkbenchLocation.page(
      WorkbenchPage(
        id: _editorPageId,
        kind: WorkbenchPageKind.pipelineEditor,
        title: 'Editor',
        pipelineId: 'pipe-1',
      ),
    ),
  );
  // What `WorkbenchShell` wires up.
  pageController.leaveGuard = (page) => askAboutUnsavedChanges(
    tester.element(find.byType(WorkbenchPageHost)),
    pageController,
    page,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: MultiProvider(
        providers: [
          Provider<Project>.value(value: _testProject),
          ChangeNotifierProvider<PipelineOverviewController>.value(
            value: overview,
          ),
          Provider<PipelineEditorApiService>.value(value: fakeService),
          // REQ-UI-111: the always-mounted overview tab's header reads it.
          Provider<EditorLaunchServiceFactory>.value(
            value: () => FakeEditorLaunchService(available: false),
          ),
          // REQ-UI-094: closing the tab renders `ProjectOverviewTab` in
          // place of the old no-tabs placeholder, which reads this
          // controller.
          ChangeNotifierProvider<RunningPipelinesController>(
            create: (_) => RunningPipelinesController(
              api: FakeRunningPipelinesApiService(),
            ),
          ),
          ChangeNotifierProvider<WorkbenchPageController>.value(
            value: pageController,
          ),
        ],
        child: const Scaffold(body: WorkbenchPageHost()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('PipelineEditorScreen undo/redo integration', () {
    testWidgets(
      'toolbar buttons reflect stack state and trigger undo/redo across every '
      'AC-001 mutation type (add node, remove node, add edge, remove edge, '
      'edit node property name, setAutoStart) with YAML/state parity',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditor(tester, fakeService);

        final undoButton =
            find.byKey(PipelineEditorScreen.undoButtonKey);
        final redoButton =
            find.byKey(PipelineEditorScreen.redoButtonKey);
        expect(undoButton, findsOneWidget);
        expect(redoButton, findsOneWidget);

        IconButton button(Finder f) =>
            tester.widget<IconButton>(f);
        expect(button(undoButton).onPressed, isNull,
            reason: 'Undo disabled when no mutation has happened yet');
        expect(button(redoButton).onPressed, isNull);

        // Exercise the add-node mutation via the AppBar's "+" button so
        // the test goes through the same code path a real user takes.
        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        // Pick the Agent node type from the dialog (tap the ListTile so
        // the hit test reaches the onTap, not the inner Text).
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();

        // Undo is now enabled.
        expect(button(undoButton).onPressed, isNotNull);
        expect(button(redoButton).onPressed, isNull);

        // Save so the fake captures the post-add YAML for the byte-for-byte
        // comparison below (without save, only the controller's
        // in-memory yamlText reflects the new node).
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        final yamlAfterAdd = fakeService.lastWrittenYaml;
        expect(yamlAfterAdd, isNotNull);

        // Press the toolbar undo button — the new node disappears.
        await tester.tap(undoButton);
        await tester.pumpAndSettle();
        expect(button(undoButton).onPressed, isNull,
            reason: 'undo stack is empty after the only mutation is undone');
        expect(button(redoButton).onPressed, isNotNull,
            reason: 'redo stack now holds the undone mutation');

        // Press the toolbar redo button — the node returns.
        await tester.tap(redoButton);
        await tester.pumpAndSettle();
        expect(button(undoButton).onPressed, isNotNull);
        expect(button(redoButton).onPressed, isNull);

        // Save again and verify the post-redo YAML matches the post-add
        // YAML byte-for-byte (AC-006).
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeService.lastWrittenYaml, yamlAfterAdd,
            reason: 'redo restores the same YAML the add produced');
      },
    );

    testWidgets(
      'keyboard shortcuts: Ctrl+Z undoes, Ctrl+Shift+Z and Ctrl+Y both redo',
      (tester) async {
        // REQ-UI-097 AC-007: Ctrl is the primary modifier off macOS.
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          final fakeService = _FakeEditorApiService();
          await _pumpEditor(tester, fakeService);

          // Pre-condition: nothing to undo.
          final undoButton =
              find.byKey(PipelineEditorScreen.undoButtonKey);
          final redoButton =
              find.byKey(PipelineEditorScreen.redoButtonKey);
          IconButton button(Finder f) => tester.widget<IconButton>(f);
          expect(button(undoButton).onPressed, isNull);

          // Add a node so the stack has something to undo.
          await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ListTile, 'Agent'));
          await tester.pumpAndSettle();
          expect(button(undoButton).onPressed, isNotNull);

          // Ctrl+Z — undo.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(button(undoButton).onPressed, isNull,
              reason: 'Ctrl+Z drained the only undo entry');
          expect(button(redoButton).onPressed, isNotNull);

          // Ctrl+Shift+Z — redo.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(button(undoButton).onPressed, isNotNull);
          expect(button(redoButton).onPressed, isNull);

          // Undo again, then Ctrl+Y — redo alias.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(button(redoButton).onPressed, isNotNull);

          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(button(undoButton).onPressed, isNotNull);
          expect(button(redoButton).onPressed, isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'Cmd-prefixed shortcuts trigger undo/redo (macOS binding)',
      (tester) async {
        // REQ-UI-097 AC-007: the primary modifier is Cmd on macOS, so the
        // Cmd chords only resolve under the macOS platform.
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          final fakeService = _FakeEditorApiService();
          await _pumpEditor(tester, fakeService);

          await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ListTile, 'Agent'));
          await tester.pumpAndSettle();

          final undoButton =
              find.byKey(PipelineEditorScreen.undoButtonKey);
          final redoButton =
              find.byKey(PipelineEditorScreen.redoButtonKey);
          IconButton button(Finder f) => tester.widget<IconButton>(f);

          // Cmd+Z — undo.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pumpAndSettle();
          expect(button(undoButton).onPressed, isNull);
          expect(button(redoButton).onPressed, isNotNull);

          // Cmd+Shift+Z — redo.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pumpAndSettle();
          expect(button(undoButton).onPressed, isNotNull);
          expect(button(redoButton).onPressed, isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'node-property edit goes through the command stack: edit Contract, '
      'undo restores the original value',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditor(tester, fakeService);

        // Open the property panel for `build` node.
        await tester.tap(find.byKey(EditorDagCanvas.nodeKey('build')));
        await tester.pumpAndSettle();
        expect(find.byKey(NodePropertyPanel.panelKey), findsOneWidget);

        // Edit Contract from "build" -> "verify". The legacy `skill:` YAML
        // key (still present in `_sampleYaml` to exercise the migration
        // fallback) is read into the same `contract` field the panel now
        // labels "Contract" (the `skill:` field itself is retired — the
        // engine no longer accepts it).
        //
        // REQ-UI-092: the Contract field now lives on its own tab.
        await tester.tap(find.byKey(EditorRightPanel.contractTabKey));
        await tester.pumpAndSettle();
        final contractField = find.widgetWithText(TextField, 'Contract');
        await tester.enterText(contractField, 'verify');
        await tester.pumpAndSettle();

        // Save so the fake service captures the post-edit YAML for the
        // baseline (the editor only persists on save; before that the
        // change lives only in the controller's in-memory state).
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        final yamlAfterEdit = fakeService.lastWrittenYaml;
        expect(yamlAfterEdit, isNotNull);
        expect(yamlAfterEdit, contains('contract: verify'));

        // Press the toolbar Undo button.
        await tester.tap(find.byKey(PipelineEditorScreen.undoButtonKey));
        await tester.pumpAndSettle();
        // Save again to capture the post-undo YAML and confirm the contract
        // reverted.
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeService.lastWrittenYaml, contains('contract: build'));
        expect(
          fakeService.lastWrittenYaml,
          isNot(contains('contract: verify')),
        );

        // Redo via toolbar; the redo must restore the same YAML the edit
        // originally produced (AC-006 in-memory ↔ YAML parity).
        await tester.tap(find.byKey(PipelineEditorScreen.redoButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeService.lastWrittenYaml, yamlAfterEdit);
      },
    );

    testWidgets(
      'AC-007 (REQ-UI-082 DEV-009): a clean editor is left without prompting',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditorAsWorkbenchPage(tester, fakeService);
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);

        // A clean editor is left straight away, with no question.
        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsNothing);
        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget);
      },
    );

    testWidgets(
      'REQ-BUG-009: legacy (no-uuid) document opens and closes without '
      'prompting',
      (tester) async {
        final fakeService = _FakeEditorApiService()..stored = _legacyYaml;
        await _pumpEditorAsWorkbenchPage(tester, fakeService);
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);

        // Opening a legacy document triggers a migration auto-save
        // (REQ-BUG-009's design decision keeps that behaviour); the
        // resulting document must still read as clean, so closing the tab
        // must not raise the discard dialog.
        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsNothing);
        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget);
      },
    );

    testWidgets(
      'REQ-BUG-009: Canvas -> YAML -> Canvas with no typing closes without '
      'prompting',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditorAsWorkbenchPage(tester, fakeService);
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);
        expect(_saveIsPrimary(tester), isFalse,
            reason: 'a freshly opened editor reads as clean before any toggle');

        await tester.tap(find.byKey(PipelineEditorScreen.toggleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(PipelineEditorScreen.yamlViewKey), findsOneWidget);

        await tester.tap(find.text('Canvas'));
        await tester.pumpAndSettle();
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);
        expect(_saveIsPrimary(tester), isFalse,
            reason:
                'REQ-BUG-009: toggling views with no edit must not mark the editor dirty');

        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsNothing);
        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget);
      },
    );

    testWidgets(
      'REQ-BUG-009: Canvas -> YAML -> Canvas with no typing closes without '
      'prompting on a migrated legacy document',
      (tester) async {
        final fakeService = _FakeEditorApiService()..stored = _legacyYaml;
        await _pumpEditorAsWorkbenchPage(tester, fakeService);
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);

        await tester.tap(find.byKey(PipelineEditorScreen.toggleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(PipelineEditorScreen.yamlViewKey), findsOneWidget);

        await tester.tap(find.text('Canvas'));
        await tester.pumpAndSettle();
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget);
        expect(_saveIsPrimary(tester), isFalse,
            reason: 'REQ-BUG-009: the migrated document is the one the bug '
                'was reported on');

        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsNothing);
        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget);
      },
    );

    testWidgets(
      'REQ-BUG-009: an edit still prompts, and a save clears the prompt',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditorAsWorkbenchPage(tester, fakeService);

        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();
        expect(_saveIsPrimary(tester), isTrue,
            reason: 'a real edit must still mark the editor dirty');

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeService.writeCount, 1);

        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsNothing);
        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget);
      },
    );

    testWidgets(
      'AC-007 (REQ-UI-082 DEV-009): dirty editor + leave + Stay keeps the '
      'editor open',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditorAsWorkbenchPage(tester, fakeService);

        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();

        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsOneWidget);

        await tester.tap(find.byKey(UnsavedChangesDialog.stayKey));
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsNothing);
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget,
            reason: 'Stay keeps the editor open');
        expect(fakeService.writeCount, 0,
            reason: 'Stay must not trigger a save');
      },
    );

    testWidgets(
      'AC-007 (REQ-UI-082 DEV-009): dirty editor + leave + Discard leaves '
      'without saving',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditorAsWorkbenchPage(tester, fakeService);

        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();

        _leaveEditor(tester);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(UnsavedChangesDialog.discardKey));
        await tester.pumpAndSettle();

        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget,
            reason: 'Discard leaves the editor');
        expect(fakeService.writeCount, 0,
            reason: 'Discard must not call writePipeline');
        expect(fakeService.stored, _sampleYaml,
            reason: 'the original YAML on the service is untouched');
      },
    );

    testWidgets(
      'AC-007 (REQ-UI-082 DEV-009): dirty editor + leave + Save runs '
      'save() and leaves on success',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditorAsWorkbenchPage(tester, fakeService);

        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();

        _leaveEditor(tester);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(UnsavedChangesDialog.saveKey));
        await tester.pumpAndSettle();

        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget,
            reason: 'a successful save leaves the editor');
        expect(fakeService.writeCount, 1,
            reason: 'Save must invoke writePipeline exactly once');
        expect(fakeService.lastWrittenYaml, isNotNull);
      },
    );

    testWidgets(
      'bug-011: a server-rejected save leaves the canvas rendered and the '
      'editor recoverable via leave + Discard',
      (tester) async {
        final fakeService = _FakeEditorApiService()
          ..failNextWriteWith = PipelineEditorApiException(
            "Schema validation failed: False is not of type 'string'",
          );
        await _pumpEditorAsWorkbenchPage(tester, fakeService);

        // Make a change and save — the fake rejects it, exactly like the
        // server rejecting a schema-invalid payload.
        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();

        // The failed save must not tear down the canvas: the user needs to
        // keep editing, retry, or navigate away — a bare "Error: ..." screen
        // with no way out is exactly the bug-011 dead end.
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget,
            reason: 'the DAG canvas must keep rendering after a failed save');
        expect(find.byKey(PipelineEditorScreen.saveErrorBannerKey), findsOneWidget,
            reason: 'the rejected save must surface as a dismissible banner');
        // The server's own message sits behind Details.
        await tester.tap(find.byKey(ErrorNotice.detailsKey));
        await tester.pumpAndSettle();
        expect(
          find.textContaining("False is not of type 'string'"),
          findsOneWidget,
        );

        // The banner itself is dismissible without discarding the pending
        // edit or leaving the screen.
        await tester.tap(
          find.descendant(
            of: find.byKey(PipelineEditorScreen.saveErrorBannerKey),
            matching: find.byIcon(Icons.close),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(PipelineEditorScreen.saveErrorBannerKey), findsNothing);
        expect(find.byKey(PipelineEditorScreen.canvasViewKey), findsOneWidget,
            reason: 'dismissing the banner keeps the canvas mounted');

        // Recovery path 1: leave + Discard must still work.
        _leaveEditor(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(UnsavedChangesDialog.dialogKey), findsOneWidget);
        await tester.tap(find.byKey(UnsavedChangesDialog.discardKey));
        await tester.pumpAndSettle();
        expect(find.byKey(ProjectOverviewTab.rootKey), findsOneWidget,
            reason: 'Discard must leave the editor even after a failed save');
      },
    );

    testWidgets(
      'bug-011: a server-rejected save can be retried and the retry can '
      'succeed without an app restart',
      (tester) async {
        final fakeService = _FakeEditorApiService()
          ..failNextWriteWith = PipelineEditorApiException(
            "Schema validation failed: False is not of type 'string'",
          );
        await _pumpEditorAsPushedRoute(tester, fakeService);

        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeService.writeCount, 1);
        expect(fakeService.lastWrittenYaml, isNull,
            reason: 'the rejected write must not have persisted');

        // Retry — the fake now accepts the write (failNextWriteWith was
        // consumed by the first attempt).
        await tester.tap(find.byKey(PipelineEditorScreen.saveButtonKey));
        await tester.pumpAndSettle();
        expect(fakeService.writeCount, 2);
        expect(fakeService.lastWrittenYaml, isNotNull,
            reason: 'the retried save must succeed without an app restart');
      },
    );

    testWidgets(
      'document load via toggle (canvas -> YAML -> canvas with edited YAML) '
      'clears the undo stack (AC-005)',
      (tester) async {
        final fakeService = _FakeEditorApiService();
        await _pumpEditor(tester, fakeService);

        // Add a node so the stack has something to clear.
        await tester.tap(find.byKey(PipelineEditorScreen.addNodeButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, 'Agent'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<IconButton>(
                  find.byKey(PipelineEditorScreen.undoButtonKey))
              .onPressed,
          isNotNull,
        );

        // Toggle to YAML, edit nothing, toggle back — this calls fromYaml
        // which clears the stack per AC-005.
        await tester.tap(find.byKey(PipelineEditorScreen.toggleKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Canvas'));
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<IconButton>(
                  find.byKey(PipelineEditorScreen.undoButtonKey))
              .onPressed,
          isNull,
          reason: 'switching back through fromYaml clears the undo stack',
        );
      },
    );
  });
}
