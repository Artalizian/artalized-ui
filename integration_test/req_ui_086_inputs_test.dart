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

// Integration tests for REQ-UI-086 TC-003 and TC-004:
// The docked panel's grouped inputs (binding-profile selector first, then
// required-marked inputs, then dynamic explanation rows), the required/
// optional choice-sentinel rules, launch gating, the Ctrl+Enter shortcut,
// and the footer's projected run number and run lane. One file: both test
// cases exercise the same launcher fixture, and splitting them would
// duplicate that setup.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_pipeline_editor_api_service.dart';
import 'helpers/fake_pipeline_launcher_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';

const _project = Project(
  id: 'proj-086-inputs',
  name: 'Inputs Project',
  workspacePath: '/tmp/req-ui-086-inputs',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  status: 'idle',
);

const _pipeline = Pipeline(
  id: 'pipe-inputs',
  pipelineConfig: '.artalized/pipelines/inputs.yaml',
  status: 'registered',
);

// The full representative descriptor set from the test plan: a required
// choice with no default, an optional choice WITH a declared default, a
// plain optional text field, an optional choice with NO default, a
// range-bounded number, a boolean, a required branch, and a dynamic
// descriptor -- every gating/sentinel/marker rule this file asserts needs
// its own descriptor to be reachable at all.
const _descriptors = [
  InputDescriptor(
    inputId: 'topic',
    label: 'Topic',
    type: InputType.choice,
    isRequired: true,
    choices: ['frontend', 'backend', 'documentation'],
  ),
  InputDescriptor(
    inputId: 'mode',
    label: 'Mode',
    type: InputType.choice,
    choices: ['default', '2-pass'],
    defaultValue: 'default',
  ),
  InputDescriptor(inputId: 'notes', label: 'Notes', type: InputType.text),
  InputDescriptor(
    inputId: 'flavour',
    label: 'Flavour',
    type: InputType.choice,
    choices: ['vanilla', 'chocolate'],
  ),
  InputDescriptor(
    inputId: 'max_iterations',
    label: 'Max iterations',
    type: InputType.number,
    min: 1,
    max: 100,
  ),
  InputDescriptor(
    inputId: 'dry_run',
    label: 'Dry run',
    type: InputType.boolean,
  ),
  InputDescriptor(
    inputId: 'source_branch',
    label: 'Source branch',
    type: InputType.branch,
    isRequired: true,
  ),
  InputDescriptor(
    inputId: 'review_node',
    label: 'Review node',
    type: InputType.text,
    isDynamic: true,
  ),
];

// run_lane deliberately NOT `main` -- the derivation's own fallback value --
// so a hard-coded `main` in the footer cannot pass this fixture.
const _releaseLaneYaml = '''
pipeline:
  id: p
  nodes:
    begin:
      type: start
      run_lane: release
''';

const _mainLaneYaml = '''
pipeline:
  id: p
  nodes:
    begin:
      type: start
''';

const _terminalRun4 = PipelineRun(
  id: 'run-4',
  runNumber: 4,
  branch: 'main',
  status: 'completed',
  startedAt: '2026-01-01T00:00:00Z',
  endedAt: '2026-01-01T00:05:00Z',
);
const _runningRun6 = PipelineRun(
  id: 'run-6',
  runNumber: 6,
  branch: 'main',
  status: 'running',
  startedAt: '2026-01-01T01:00:00Z',
);
// A broadcast-derived placeholder (see PipelineOverviewController's own
// _onRunStateChange doc comment): a naive `max` that counts this would peg
// the projection at 1 rather than 7.
const _placeholderRun0 = PipelineRun(
  id: 'run-placeholder',
  runNumber: 0,
  branch: '',
  status: 'queued',
  startedAt: '2026-01-01T02:00:00Z',
);

Future<PipelineOverviewController> _controllerFor(
  FakePipelineOverviewApiService api,
) async {
  final controller = PipelineOverviewController(
    projectId: _project.id,
    api: api,
  );
  await controller.initialize();
  return controller;
}

Widget _harness({
  required PipelineOverviewController controller,
  required FakePipelineEditorApiService editor,
  required FakePipelineLauncherApiService launcher,
  required Pipeline pipeline,
}) {
  return MultiProvider(
    providers: [
      Provider<PipelineEditorApiService>.value(value: editor),
      Provider<PipelineLauncherApiService>.value(value: launcher),
      Provider<LaunchedRunsRegistry>.value(value: LaunchedRunsRegistry()),
    ],
    child: ChangeNotifierProvider<PipelineOverviewController>.value(
      value: controller,
      child: MaterialApp(
        home: Scaffold(body: _PanelHost(project: _project, pipeline: pipeline)),
      ),
    ),
  );
}

// Mirrors `ProjectOverviewTab`'s own docked-panel lifecycle: a
// stand-in "table" stays mounted regardless, and the panel itself is
// removed from the tree once `onClose` fires -- exactly the contract
// `ProjectOverviewTab._closeLaunchPanel` implements, without pulling in
// the whole table/tab-controller wiring TC-001/TC-002 already cover.
class _PanelHost extends StatefulWidget {
  const _PanelHost({required this.project, required this.pipeline});

  final Project project;
  final Pipeline pipeline;

  @override
  State<_PanelHost> createState() => _PanelHostState();
}

class _PanelHostState extends State<_PanelHost> {
  bool _open = true;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Expanded(child: Center(child: Text('table-stand-in'))),
        if (_open)
          LaunchPanel(
            project: widget.project,
            pipeline: widget.pipeline,
            onClose: () => setState(() => _open = false),
          ),
      ],
    );
  }
}

String? _labelOf(WidgetTester tester, Key key) {
  final widget = tester.widget(find.byKey(key));
  if (widget is TextField) return widget.decoration?.labelText;
  if (widget is DropdownButtonFormField<String>) {
    return widget.decoration.labelText;
  }
  return null;
}

Future<void> _dismissMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
  });

  testWidgets(
    'TC-003: binding-profile selector precedes the grouped inputs; required '
    'markers appear only on required inputs; choice sentinel rules hold; a '
    'dynamic descriptor renders as an explanation row with no field -- '
    'AC-003',
    (tester) async {
      final launcher = FakePipelineLauncherApiService(
        scan: _descriptors,
        bindingProfiles: const ['mock', 'default'],
        branches: const ['main'],
      );
      final editor = FakePipelineEditorApiService(
        yamlByPipelineConfig: {_pipeline.pipelineConfig: _releaseLaneYaml},
      );
      final controller = await _controllerFor(
        FakePipelineOverviewApiService(initialPipelines: const [_pipeline]),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          controller: controller,
          editor: editor,
          launcher: launcher,
          pipeline: _pipeline,
        ),
      );
      await tester.pumpAndSettle();

      // The binding-profile selector precedes the inputs group.
      final selectorTop = tester
          .getTopLeft(
            find.byKey(PipelineLauncherScreen.bindingProfileSelectorKey),
          )
          .dy;
      final firstInputTop = tester
          .getTopLeft(find.byKey(PipelineLauncherScreen.fieldKey('topic')))
          .dy;
      expect(selectorTop, lessThan(firstInputTop));

      // `flavour` (optional, no declared default) has no persisted value, so
      // Flutter matches its `null` current value to the sentinel's own
      // `DropdownMenuItem(value: null, ...)` and displays "— skip —" as its
      // CLOSED field's current text -- that is itself proof of "an optional
      // choice with no default still offers skip", and it also means a
      // form-wide `— skip —` search always has this one baseline hit before
      // any menu is opened. The assertions below diff against that baseline
      // rather than asserting a raw absence, so they measure what each
      // OPENED menu itself contributes, not the whole form's state.
      final skipBaseline = find.text('— skip —').evaluate().length;
      expect(
        skipBaseline,
        1,
        reason:
            "flavour's own closed display is the only pre-existing "
            '"— skip —" text; a different baseline means a fixture changed '
            'without this test being updated',
      );

      // Required choice with no declared default: closed field shows a
      // placeholder; opening it lists exactly the declared values and no
      // skip sentinel.
      expect(find.text('Select a Topic'), findsOneWidget);
      await tester.tap(find.byKey(PipelineLauncherScreen.fieldKey('topic')));
      await tester.pumpAndSettle();
      expect(
        find.text('— skip —').evaluate().length,
        skipBaseline,
        reason: 'a required choice with no default must not add a skip item',
      );
      expect(find.text('frontend'), findsWidgets);
      expect(find.text('backend'), findsWidgets);
      expect(find.text('documentation'), findsWidgets);
      await _dismissMenu(tester);

      // Optional choice with NO declared default: skip sentinel still
      // offered in the opened menu too (bug-003 behaviour, guarded here
      // against regression).
      await tester.tap(find.byKey(PipelineLauncherScreen.fieldKey('flavour')));
      await tester.pumpAndSettle();
      expect(find.text('— skip —'), findsWidgets);
      await _dismissMenu(tester);

      // Optional choice WITH a declared default: no skip sentinel, and it
      // opens preselected rather than empty.
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byKey(PipelineLauncherScreen.fieldKey('mode')),
            )
            .initialValue,
        'default',
      );
      await tester.tap(find.byKey(PipelineLauncherScreen.fieldKey('mode')));
      await tester.pumpAndSettle();
      expect(
        find.text('— skip —').evaluate().length,
        skipBaseline,
        reason:
            'an optional choice WITH a default must not add a skip item '
            'either',
      );
      await _dismissMenu(tester);

      // Required-marker labels: only the required inputs carry it.
      expect(_labelOf(tester, PipelineLauncherScreen.fieldKey('topic')), 'Topic *');
      expect(
        _labelOf(tester, PipelineLauncherScreen.fieldKey('source_branch')),
        'Source branch *',
      );
      expect(_labelOf(tester, PipelineLauncherScreen.fieldKey('notes')), 'Notes');
      expect(_labelOf(tester, PipelineLauncherScreen.fieldKey('mode')), 'Mode');
      expect(
        _labelOf(tester, PipelineLauncherScreen.fieldKey('max_iterations')),
        'Max iterations',
      );
      expect(
        (tester
                .widget<CheckboxListTile>(
                  find.byKey(PipelineLauncherScreen.fieldKey('dry_run')),
                )
                .title! as Text)
            .data,
        'Dry run',
      );

      // Dynamic descriptor: an explanation row, no editable field beneath.
      // The form's `ListView` is Sliver-backed even with a fixed children
      // list, so a row this far down the (8-descriptor-plus-selector) form
      // is not necessarily built yet -- scroll it into view first.
      final dynamicRow = find.byKey(
        PipelineLauncherScreen.dynamicRowKey('review_node'),
      );
      // The topology preview above the form (inside the same `LaunchPanel`)
      // has its own `Scrollable`, so a bare `find.byType(Scrollable)` is
      // ambiguous -- anchor on a `Scrollable` known to be the form's own.
      final formScrollable = find
          .ancestor(
            of: find.byKey(PipelineLauncherScreen.fieldKey('notes')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        dynamicRow,
        200,
        scrollable: formScrollable,
      );
      await tester.pumpAndSettle();
      expect(dynamicRow, findsOneWidget);
      expect(
        find.descendant(
          of: dynamicRow,
          matching: find.text('(dynamic — set at runtime)'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(PipelineLauncherScreen.fieldKey('review_node')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'TC-004: launch stays disabled until every required input is filled, '
    'Ctrl+Enter mirrors the button and does nothing while disabled, and the '
    'footer states the projected run number and the parsed run lane -- '
    'AC-004',
    (tester) async {
      final launcher = FakePipelineLauncherApiService(
        scan: _descriptors,
        bindingProfiles: const ['mock', 'default'],
        branches: const ['main', 'feature/foo'],
      );
      final editor = FakePipelineEditorApiService(
        yamlByPipelineConfig: {_pipeline.pipelineConfig: _releaseLaneYaml},
      );
      final controller = await _controllerFor(
        FakePipelineOverviewApiService(
          initialPipelines: const [_pipeline],
          initialTerminal: [
            RunningRunSummary(pipelineId: _pipeline.id, run: _terminalRun4),
          ],
          initialRunning: [
            RunningRunSummary(pipelineId: _pipeline.id, run: _runningRun6),
            RunningRunSummary(pipelineId: _pipeline.id, run: _placeholderRun0),
          ],
        ),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          controller: controller,
          editor: editor,
          launcher: launcher,
          pipeline: _pipeline,
        ),
      );
      await tester.pumpAndSettle();

      // Focus a descendant so the embedded CallbackShortcuts chord has
      // something to bubble up from -- `notes` is optional and left empty
      // throughout, so focusing it never perturbs gating.
      await tester.tap(find.byKey(PipelineLauncherScreen.fieldKey('notes')));
      await tester.pump();

      expect(
        tester
            .widget<FilledButton>(
              find.byKey(PipelineLauncherScreen.submitButtonKey),
            )
            .onPressed,
        isNull,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();
      expect(
        launcher.triggerCalls,
        isEmpty,
        reason: 'Ctrl+Enter must do nothing while the button is disabled',
      );

      // Fill the required choice; the required branch is still empty, so
      // the button stays disabled.
      await tester.tap(find.byKey(PipelineLauncherScreen.fieldKey('topic')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('frontend').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(PipelineLauncherScreen.submitButtonKey),
            )
            .onPressed,
        isNull,
      );

      // Fill the required branch field -> every required input now holds a
      // value, so the button is enabled.
      await tester.enterText(
        find.byKey(PipelineLauncherScreen.fieldKey('source_branch')),
        'feature/foo',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(PipelineLauncherScreen.submitButtonKey),
            )
            .onPressed,
        isNotNull,
      );

      // Footer: highest known non-placeholder run number (6) + 1, on the
      // start node's declared (non-main) run lane.
      expect(
        tester.widget<Text>(find.byKey(LaunchPanel.footerKey)).data,
        'Will start run #7 on lane release',
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();

      expect(launcher.triggerCalls, hasLength(1));
      expect(launcher.triggerCalls.single.inputs['topic'], 'frontend');
      expect(
        launcher.triggerCalls.single.inputs['source_branch'],
        'feature/foo',
      );

      // The panel closes; the stand-in "table" beside it stays on stage.
      expect(find.byKey(LaunchPanel.panelKey), findsNothing);
      expect(find.text('table-stand-in'), findsOneWidget);
    },
  );

  testWidgets(
    'TC-004b: tapping the Run button records the identical call the '
    'Ctrl+Enter shortcut would -- AC-004',
    (tester) async {
      final launcher = FakePipelineLauncherApiService(
        scan: _descriptors,
        bindingProfiles: const ['mock', 'default'],
        branches: const ['main', 'feature/foo'],
      );
      final editor = FakePipelineEditorApiService(
        yamlByPipelineConfig: {_pipeline.pipelineConfig: _releaseLaneYaml},
      );
      final controller = await _controllerFor(
        FakePipelineOverviewApiService(initialPipelines: const [_pipeline]),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          controller: controller,
          editor: editor,
          launcher: launcher,
          pipeline: _pipeline,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(PipelineLauncherScreen.fieldKey('topic')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('frontend').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(PipelineLauncherScreen.fieldKey('source_branch')),
        'feature/foo',
      );
      await tester.pumpAndSettle();
      // `enterText` leaves the field focused, which can leave a text
      // selection toolbar overlay on stage; dismiss it so it cannot
      // intercept the tap below (mirrors `_dismissMenu`'s dropdown case).
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(PipelineLauncherScreen.submitButtonKey));
      await tester.pumpAndSettle();

      expect(launcher.triggerCalls, hasLength(1));
      expect(launcher.triggerCalls.single.inputs['topic'], 'frontend');
      expect(
        launcher.triggerCalls.single.inputs['source_branch'],
        'feature/foo',
      );
    },
  );

  testWidgets(
    'TC-004c: footer falls back to lane main when the start node declares '
    'none, and to run number 1 when the pipeline has no known runs -- '
    'AC-004',
    (tester) async {
      final launcher = FakePipelineLauncherApiService(
        scan: _descriptors,
        bindingProfiles: const ['mock', 'default'],
      );
      final editor = FakePipelineEditorApiService(
        yamlByPipelineConfig: {_pipeline.pipelineConfig: _mainLaneYaml},
      );
      final controller = await _controllerFor(
        FakePipelineOverviewApiService(initialPipelines: const [_pipeline]),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          controller: controller,
          editor: editor,
          launcher: launcher,
          pipeline: _pipeline,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(LaunchPanel.footerKey)).data,
        'Will start run #1 on lane main',
      );
    },
  );
}
