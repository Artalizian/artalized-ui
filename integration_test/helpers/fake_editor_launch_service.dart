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

import 'dart:async';

import 'package:artalized_ui/artalized_ui.dart';

/// Configurable [EditorLaunchService] test double for REQ-UI-062: settable
/// availability, a worktree list (or an enumeration failure to throw
/// instead), the configured editor command (or `null` to model an
/// unconfigured `editor` key), and whether [launchEditor] succeeds or
/// throws -- plus a record of every launch actually attempted, mirroring
/// the neighbouring `FakePacksApiService`'s call-log style.
class FakeEditorLaunchService implements EditorLaunchService {
  FakeEditorLaunchService({
    this.available = true,
    this.worktrees = const [],
    this.enumerationError,
    this.editorCommand,
    this.launchError,
    this.launchGate,
  });

  /// Value returned by [isAvailable], independent of the requested
  /// workspace path.
  bool available;

  /// Worktrees returned by [listWorktrees] when [enumerationError] is unset.
  List<Worktree> worktrees;

  /// When set, [listWorktrees] throws this instead of returning
  /// [worktrees].
  WorktreeEnumerationException? enumerationError;

  /// Value returned by [readConfiguredEditor]; `null` models "no `editor`
  /// key configured".
  String? editorCommand;

  /// When set, [launchEditor] throws this instead of recording a launch.
  EditorLaunchException? launchError;

  /// When set, [launchEditor] resolves (or throws [launchError]) only once
  /// this completes, modelling a slow spawn or an early-exit check that
  /// outlives the picker dialog's close transition.
  Completer<void>? launchGate;

  /// Every launch actually attempted, in call order.
  final List<({String command, String path})> launches = [];

  @override
  Future<bool> isAvailable(String workspacePath) async => available;

  @override
  Future<List<Worktree>> listWorktrees(String workspacePath) async {
    final error = enumerationError;
    if (error != null) {
      throw error;
    }
    return List.of(worktrees);
  }

  @override
  Future<String?> readConfiguredEditor(String workspacePath) async =>
      editorCommand;

  @override
  Future<void> launchEditor({
    required String editorCommand,
    required String worktreePath,
  }) async {
    await launchGate?.future;
    final error = launchError;
    if (error != null) {
      throw error;
    }
    launches.add((command: editorCommand, path: worktreePath));
  }
}
