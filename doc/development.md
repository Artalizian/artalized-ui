# Developing the client

Notes for people who change the client. How to build it is in the [README](../README.md#build-it), how to
test it in [test.md](test.md), and how to submit a change in [CONTRIBUTING.md](../CONTRIBUTING.md).

- **Checks**: `scripts/check.sh` runs `dart analyze`, `flutter test`, the tool tests and the
  integration suite against the installed platform package; `scripts/install-hooks.sh` installs an
  opt-in pre-push hook that runs it ([test.md](test.md)). GitHub runs it on every pull request, with
  one of the integration tests.
- **Platform pin**: [platform-pin.json](../platform-pin.json) declares the public API major the client
  speaks and the published `artalized` package version its integration tests install
  ([test.md](test.md#platform-pin)).
- **House style**: `house-style/tokens.json` holds every visual value and generates the Dart theme and
  a CSS file; see [house-style.md](house-style.md).
- **Releases**: `scripts/release.sh vX.Y.Z` builds the Linux package (other platforms with `--platforms`) on
  the owner's machine ([client-release.md](client-release.md)).
- **Demo data**: `lib/main_demo.dart` runs the client against its in-process fake services
  (`lib/src/demo/`). To connect the client to the platform's demo server instead, start that from a
  platform checkout (`demo/launch.sh --no-flutter`) and run the client normally. Check for updates
  plays its outcomes in the demo: on the laptop a newer client, then a server upgrade that names
  active runs, fails once and succeeds the second time; on the team server the steps for a server that
  is too old to answer.

## Emoji rendering

The app's primary font family is IBM Plex Sans (JetBrains Mono for
identifiers/paths — see `AppTypeScale` in `lib/src/theme/app_tokens.dart`,
REQ-UI-081). Alongside that primary family, the app bundles the monochrome
Noto Emoji font (`assets/fonts/`, SIL OFL — license alongside the asset) and
registers it as the theme-wide `fontFamilyFallback` on every text style
(`buildAppTheme` in `lib/src/theme/app_theme.dart`). Without it, emoji in
agent output render as tofu squares on hosts that have no system emoji font
— the default state on WSL and minimal Linux installs. The monochrome
variant is used deliberately: color emoji formats (CBDT/COLR) render
inconsistently on the Flutter Linux desktop engine.

The bundled file is a subset of upstream `NotoEmoji-Regular.ttf`: it keeps
only codepoints U+0080 and above (produced with fonttools' `pyftsubset
--unicodes="U+0080-10FFFF" --layout-features='*' --name-IDs='*'
--name-legacy --glyph-names`). Upstream Noto Emoji also maps the ASCII
keycap base characters — space, `#`, `*`, and digits 0-9 — and Flutter
consults a style's `fontFamilyFallback` list for any glyph the primary
family (IBM Plex Sans / JetBrains Mono) does not itself supply, so an
un-subset emoji font would still hijack those ASCII glyphs from underneath
the primary family, mangling numbers and spacing. Stripping Basic Latin from
the font guarantees ASCII always resolves from the primary family instead.
Keycap emoji sequences (e.g. `1` + U+FE0F + U+20E3) degrade gracefully: the
digit renders from the primary family and only the combining enclosing
keycap comes from the emoji font. When updating the font, re-run the subset
command above and keep the OFL license file alongside it.

Emoji therefore render in monochrome. The system-level alternative is
installing an emoji font on the host (Debian/Ubuntu: `sudo apt install
fonts-noto-color-emoji`), which serves every application; inside this app the
explicitly listed bundled fallback still wins, so dropping the bundled font
from `buildAppTheme` would be required to prefer the system font.

## Pipeline editor: YAML round-trip is lossy by design

The pipeline editor parses a pipeline YAML into `EditorPipelineState` /
`EditorNode` and re-serializes it on save (`parsePipelineYaml` /
`serializePipelineYaml` in `lib/src/editor/pipeline_yaml_parser.dart`, plus
`EditorNode.fromYamlEntry` / `toYamlMap` in `lib/src/models/editor_pipeline.dart`).
The round-trip is hand-written field by field — there is no schema-driven
passthrough.

Consequence: **any pipeline-level or node-level field that is not explicitly
parsed and re-emitted is silently dropped on save.** Because the server's save
endpoint writes the serialized YAML straight to the deployed workspace copy,
this corrupts the on-disk pipeline (the git source under
`packs/*/pipelines/` stays clean; only the workspace copy is damaged —
restore with the platform checkout's `./demo/init.sh --clean`).

When the engine or `pipeline.schema.json` adds or renames a field:

- Add it to **both** the parser and the serializer, and cover it with a
  round-trip test in `test/pipeline_yaml_parser_test.dart`.
- For a renamed token, also accept the old name as a legacy alias on parse
  while emitting only the canonical name (e.g. `workflow` -> `agent` node type,
  `skill` -> `contract` agent reference).

To audit every pipeline against the engine's startup validation, run
`validate_pipeline_startup(workspace_root, path)` (from the platform's `pipeline` venv)
over the deployed workspace copies.

## Pipeline editor: reference-accepting fields

**Rule:** any new pipeline editor input field whose value is interpolated by the engine's
`resolve_expression` must be wrapped in `ReferenceAutocompleteField`
(`lib/src/editor/reference_autocomplete_field.dart`). It is the single shared component behind
every `${nodes.<id>.<channel>}` / `${pipeline.<name>}` reference-accepting field in the editor —
no field declares its own `RawAutocomplete` for this purpose.

**Deciding membership:** the test is the field's YAML surface, not its appearance — does the
value this field writes get passed through the engine's `resolve_expression`
(`artalized_pipeline/engine.py` in the platform)? If yes, it is a member and must be wrapped; if the value
is consumed verbatim (a path, a name, a literal compared for equality), it is not, however much it
might look like a reference field. This is the exact test the REQ-UI-067 field audit applied, and it stays correct after the list below goes stale.

**The two insertion modes** (`ReferenceInsertionMode`, `reference_suggestions.dart`):

| Mode | Use when | Replaces | Writes |
| --- | --- | --- | --- |
| `wholeField` | the field's entire value *is* one reference | the field's entire content | the field's own native reference form (see the Input field's `bareForm` unwrap below) |
| `inlineToken` | a reference is one token embedded in free-text prose | only the partial `${...}` token under the caret | the full `${nodes.<id>.<channel>}` / `${pipeline.<name>}` token |

Picking the wrong mode on a free-text field (e.g. `wholeField` on a multi-paragraph prompt)
destroys everything else in the field the moment a user selects a suggestion — `inlineToken` is
the mode almost every field uses; `wholeField` is reserved for a field whose whole value is a
single reference.

**Wiring snippet:**

```dart
ReferenceAutocompleteField(
  controller: _myFieldCtrl,
  focusNode: _myFieldFocusNode,
  suggestions: widget.referenceSuggestions,
  mode: ReferenceInsertionMode.inlineToken,
  // A pick sets the controller's value programmatically, which does not
  // itself invoke the field's own `onChanged` -- this hook is where a
  // picked suggestion gets persisted to the node.
  onReferenceInserted: (_) => _emitUpdate('my-field'),
  fieldBuilder: (context, controller, focusNode) => TextField(
    controller: controller,
    focusNode: focusNode,
    onChanged: (_) => _emitUpdate('my-field'),
  ),
)
```

The suggestion list itself (`suggestions:` above) comes from `buildReferenceSuggestions`
(`lib/src/editor/reference_suggestions.dart`) — call it once per build at the screen level
(`pipeline_editor_screen.dart`, where the controller's live node/edge/variable graph lives) with
the currently-edited node's id, and hand the result down to the panel as a plain list. It excludes
the edited node and its current descendants (referencing a descendant would close a cycle
`validate_pipeline_startup` rejects) and includes every declared pipeline variable and input.

**Currently wired fields** (`lib/src/editor/node_property_panel.dart`):

- Input (`_inputField`) — `wholeField`. The sole `wholeField` member: the field's entire value is
  one upstream reference. A node suggestion inserts the field's native `<node-id>.<channel>` bare
  form rather than the wrapped `${nodes....}` literal, because the Input field wraps on
  serialization itself — inserting the wrapped form would double-wrap on save.
- Prompt (`_promptField`, inline-prompt agent mode) — `inlineToken`.
- Additional Context (`_additionalContextField`, agent workflow-mode + logic nodes) —
  `inlineToken`.
- Additional Context expand modal (`_AdditionalContextModal`) — `inlineToken`. A second editing
  surface for the same value, with its own controller; it must get the same suggestion list as the
  panel's own field, not be forgotten as an afterthought.

**Known non-members that look like members** — the two a future contributor is most likely to
wire by mistake:

- Conditional execution's **Value** field (`_whenValueInput`): the `when:` grammar is
  `config.<key> [<op> <literal>]` only, evaluated by `evaluate_when_expression` against
  `.artalized/config.json` at startup — it never passes through `resolve_expression`. A `${...}`
  token typed here is a literal string compared for equality, not a reference.
- Outputs section's **Default** field (`outputs_section.dart`): a fallback output *channel name*,
  not an expression — script node outputs are consumed verbatim by the engine, never resolved.
