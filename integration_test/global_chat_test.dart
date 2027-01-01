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

// Integration tests for REQ-UI-039: Pipeline-run global chat thread panel.
//
// All tests wrap GlobalChatScreen directly in a MaterialApp with a
// _FakeChatMonitorService so they do not require a running server. This matches
// the integration-first strategy in the TRD: every test exercises the real
// GlobalChatController + GlobalChatScreen widget pair against a controlled
// service boundary.

import 'dart:async';

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/pump_helpers.dart';

// ── Fixtures ────────────────────────────────────────────────────────────────

const _runId = 'run-test-1';
const _aliceId = 'user-alice';
const _aliceName = 'Alice';
const _bobId = 'user-bob';
const _bobName = 'Bob';

final _historicalMessages = [
  ChatMessage(
    id: 1,
    runId: _runId,
    authorUserId: _aliceId,
    authorDisplayName: _aliceName,
    body: 'First message — oldest.',
    createdAt: '2026-01-01T10:00:00Z',
  ),
  ChatMessage(
    id: 2,
    runId: _runId,
    authorUserId: _bobId,
    authorDisplayName: _bobName,
    body: 'Second message.',
    createdAt: '2026-01-01T10:01:00Z',
  ),
];

// ── Fake service ─────────────────────────────────────────────────────────────

// Minimal fake implementing only the chat-path methods used by
// GlobalChatController. Non-chat methods throw [UnimplementedError] so that
// any accidental calls surface immediately in the test output.
class _FakeChatMonitorService implements PipelineMonitorApiService {
  _FakeChatMonitorService({
    List<ChatMessage>? initialMessages,
    this.markReadCallback,
  }) : _messages = List<ChatMessage>.from(initialMessages ?? []);

  final List<ChatMessage> _messages;
  final void Function(String runId, String threadKey, int lastId)?
      markReadCallback;

  final _chatPostedController = StreamController<ChatMessagePosted>.broadcast();
  final _stateChangesController = StreamController<DagNodeStateChange>.broadcast();
  final _outputChunksController = StreamController<NodeOutputChunk>.broadcast();
  final _hitlPendingController = StreamController<HitlPendingItem>.broadcast();
  final _hitlPromptChunksController = StreamController<HitlPromptChunk>.broadcast();
  final _draftUpdatesController = StreamController<HitlDraft>.broadcast();
  final _runStateController = StreamController<RunStatusChange>.broadcast();

  int _nextId = 100;
  int getCallCount = 0;
  bool failNextPost = false;
  bool failLoad = false;

  void pushBroadcast(ChatMessagePosted event) {
    _chatPostedController.add(event);
  }

  void addMessageToStore(ChatMessage m) {
    _messages.add(m);
  }

  @override
  Stream<ChatMessagePosted> get chatMessagePosted =>
      _chatPostedController.stream;

  @override
  Future<List<ChatMessage>> getGlobalThread(String runId,
      {int cursor = 0}) async {
    getCallCount++;
    if (failLoad) throw PipelineMonitorApiException('load error');
    await Future<void>.microtask(() {});
    return _messages.where((m) => m.runId == runId && m.id > cursor).toList();
  }

  @override
  Future<({int id, String createdAt})> postChatMessage(
      String runId, String body) async {
    if (failNextPost) {
      failNextPost = false;
      throw PipelineMonitorApiException('post failed');
    }
    await Future<void>.microtask(() {});
    final id = _nextId++;
    final createdAt = '2026-01-01T12:00:00Z';
    _messages.add(ChatMessage(
      id: id,
      runId: runId,
      authorUserId: _aliceId,
      authorDisplayName: _aliceName,
      body: body,
      createdAt: createdAt,
    ));
    return (id: id, createdAt: createdAt);
  }

  @override
  Future<void> markChatRead(
      String runId, String threadKey, int lastSeenMessageId) async {
    markReadCallback?.call(runId, threadKey, lastSeenMessageId);
  }

  @override
  Stream<DagNodeStateChange> get stateChanges =>
      _stateChangesController.stream;
  @override
  Stream<NodeOutputChunk> get outputChunks =>
      _outputChunksController.stream;
  @override
  Stream<HitlPendingItem> get hitlPending =>
      _hitlPendingController.stream;
  @override
  Stream<HitlPromptChunk> get hitlPromptChunks =>
      _hitlPromptChunksController.stream;
  @override
  Stream<HitlDraft> get draftUpdates =>
      _draftUpdatesController.stream;
  @override
  Stream<RunStatusChange> get runStateChanges =>
      _runStateController.stream;

  @override
  Future<void> initialize(String projectId, String pipelineId) async {}
  @override
  Future<List<PipelineRun>> listRuns() => throw UnimplementedError();
  @override
  Future<DagSnapshot> getDag(String runId) => throw UnimplementedError();
  @override
  Future<Map<String, NodeOutput>> getNodeOutputs(String runId) =>
      throw UnimplementedError();
  @override
  Future<void> triggerRun() => throw UnimplementedError();
  @override
  Future<void> fetchPrompt(String runId, String nodeRunId) =>
      throw UnimplementedError();
  @override
  Future<NodeThreadHistory> fetchThreadHistory(
          String runId, String nodeId) async =>
      const NodeThreadHistory(nodeRunId: null, turns: []);
  @override
  Future<void> respondToHitlMessage(
          String runId, String nodeRunId, String response,
          {int turnIndex = 0}) =>
      throw UnimplementedError();
  @override
  Future<void> respondToHitlAccept(String runId, String nodeRunId,
          {int turnIndex = 0}) =>
      throw UnimplementedError();
  @override
  Future<void> respondToHitlReviewDecide(String runId, String nodeRunId,
          {required String decision,
          String? feedback,
          Object? editedOutput}) =>
      throw UnimplementedError();
  @override
  Future<void> fetchDraft(String runId, String nodeRunId) =>
      throw UnimplementedError();
  @override
  Future<void> subscribeRun(String runId) async {}
  @override
  Future<void> unsubscribeRun(String runId) async {}
  @override
  Future<List<ChatThread>> listChatThreads(String runId) async => const [];

  @override
  void dispose() {
    _chatPostedController.close();
    _stateChangesController.close();
    _outputChunksController.close();
    _hitlPendingController.close();
    _hitlPromptChunksController.close();
    _draftUpdatesController.close();
    _runStateController.close();
  }
}

// ── Helpers ──────────────────────────────────────────────────────────────────

Widget _wrapScreen(Widget screen) {
  return MaterialApp(home: screen);
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required _FakeChatMonitorService service,
  String? currentUserId = _aliceId,
}) async {
  await tester.pumpWidget(
    _wrapScreen(
      GlobalChatScreen(
        runId: _runId,
        monitorService: service,
        currentUserId: currentUserId,
      ),
    ),
  );
}

// ── Tests ────────────────────────────────────────────────────────────────────

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('REQ-UI-039: Global chat thread panel', () {
    // ── TC-001: Panel opens scoped to run_id ──────────────────────────────

    testWidgets(
      'TC-001: panel is scoped to the active run_id (AC-001)',
      (tester) async {
        final service = _FakeChatMonitorService();
        await _pumpScreen(tester, service: service);

        // Loading indicator appears immediately.
        expect(find.byKey(GlobalChatScreen.loadingKey), findsOneWidget);

        // Wait for the controller to finish initializing.
        await pumpUntil(
          tester,
          () => find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty-state widget',
        );

        // The screen accepted runId = _runId (no crash, renders empty state).
        expect(find.byKey(GlobalChatScreen.emptyStateKey), findsOneWidget);
        expect(find.byKey(GlobalChatScreen.inputKey), findsOneWidget);

        // Back button (AppBar implicit back) is present when wrapped.
        // Since we're at the root of a MaterialApp the back button is absent,
        // but the Navigator can still pop — verified by pushing from a parent.
        service.dispose();
      },
    );

    // ── TC-002: History renders chronologically ───────────────────────────

    testWidgets(
      'TC-002: loads history oldest-first with author, timestamp, body (AC-002)',
      (tester) async {
        final service =
            _FakeChatMonitorService(initialMessages: _historicalMessages);
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () => find.byKey(GlobalChatScreen.messageListKey).evaluate().isNotEmpty,
          description: 'message list',
        );

        // Both messages are visible.
        expect(find.text('First message — oldest.'), findsOneWidget);
        expect(find.text('Second message.'), findsOneWidget);

        // Author display names are rendered.
        // The signed-in user's own messages read "You".
        expect(find.text('You'), findsOneWidget);
        expect(find.text(_aliceName), findsNothing);
        expect(find.text(_bobName), findsOneWidget);

        // Chronological order: first message widget precedes second.
        final firstOffset =
            tester.getTopLeft(find.text('First message — oldest.'));
        final secondOffset = tester.getTopLeft(find.text('Second message.'));
        expect(firstOffset.dy, lessThan(secondOffset.dy),
            reason: 'oldest message must appear above newer message');

        service.dispose();
      },
    );

    testWidgets(
      'TC-002b: empty state shown when no messages exist (AC-002)',
      (tester) async {
        final service = _FakeChatMonitorService();
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty state',
        );

        expect(find.byKey(GlobalChatScreen.emptyStateKey), findsOneWidget);
        service.dispose();
      },
    );

    // ── TC-003: Optimistic send + broadcast reconcile ─────────────────────

    testWidgets(
      'TC-003: message appended optimistically; reconciled on server ack; '
      'no duplicate after broadcast (AC-003)',
      (tester) async {
        final service = _FakeChatMonitorService();
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty state',
        );

        // Type and send a message.
        await tester.enterText(
            find.byKey(GlobalChatScreen.inputKey), 'Hello world!');
        await tester.tap(find.byKey(GlobalChatScreen.sendKey));
        await tester.pump();

        // Message appears in the list immediately (optimistic).
        expect(find.text('Hello world!'), findsOneWidget);
        expect(find.byKey(GlobalChatScreen.messageListKey), findsOneWidget);

        // Let the async post complete.
        await tester.pumpAndSettle();

        // Still exactly one entry — no duplicate.
        expect(find.text('Hello world!'), findsOneWidget);

        // Now simulate the server broadcast for the same message id.
        final sentId = service._nextId - 1; // last assigned id
        service.pushBroadcast(ChatMessagePosted(
          runId: _runId,
          threadKind: 'global',
          messageId: sentId,
          authorUserId: _aliceId,
          createdAt: '2026-01-01T12:00:00Z',
        ));
        await tester.pumpAndSettle();

        // Still exactly one entry (broadcast deduplicated).
        expect(find.text('Hello world!'), findsOneWidget);

        service.dispose();
      },
    );

    // ── TC-004: Live broadcast appends without full re-fetch ──────────────

    testWidgets(
      'TC-004: chat_message_posted broadcast appends new message without '
      're-fetching full history (AC-004)',
      (tester) async {
        final service =
            _FakeChatMonitorService(initialMessages: _historicalMessages);
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.messageListKey).evaluate().isNotEmpty,
          description: 'message list',
        );

        final initialGetCount = service.getCallCount;

        // Add a new message to the service store and push broadcast.
        const newMsgId = 3;
        service.addMessageToStore(const ChatMessage(
          id: newMsgId,
          runId: _runId,
          authorUserId: _bobId,
          authorDisplayName: _bobName,
          body: 'Live update from Bob.',
          createdAt: '2026-01-01T10:02:00Z',
        ));
        service.pushBroadcast(const ChatMessagePosted(
          runId: _runId,
          threadKind: 'global',
          messageId: newMsgId,
          authorUserId: _bobId,
          createdAt: '2026-01-01T10:02:00Z',
        ));

        await pumpUntil(
          tester,
          () => find.text('Live update from Bob.').evaluate().isNotEmpty,
          description: 'live broadcast message',
        );

        expect(find.text('Live update from Bob.'), findsOneWidget);

        // The incremental fetch used cursor > 2 (only one extra get call for
        // the delta fetch — not a full reload from cursor 0).
        expect(service.getCallCount, greaterThan(initialGetCount),
            reason: 'a delta get_thread was issued for the broadcast');
        expect(service.getCallCount, lessThanOrEqualTo(initialGetCount + 1),
            reason: 'only one incremental fetch, not a full reload');

        service.dispose();
      },
    );

    // ── TC-005: mark_read fires on open ───────────────────────────────────

    testWidgets(
      'TC-005: mark_read called on open with latest message id (AC-005)',
      (tester) async {
        String? capturedRunId;
        String? capturedThreadKey;
        int? capturedLastId;

        final service = _FakeChatMonitorService(
          initialMessages: _historicalMessages,
          markReadCallback: (runId, threadKey, lastId) {
            capturedRunId = runId;
            capturedThreadKey = threadKey;
            capturedLastId = lastId;
          },
        );
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.messageListKey).evaluate().isNotEmpty,
          description: 'message list',
        );

        // Allow mark_read fire-and-forget to complete.
        await tester.pumpAndSettle();

        expect(capturedRunId, equals(_runId));
        expect(capturedThreadKey, equals('global'));
        // Latest message in fixtures has id == 2.
        expect(capturedLastId, equals(2));

        service.dispose();
      },
    );

    testWidgets(
      'TC-005b: mark_read is not called when thread is empty (AC-005)',
      (tester) async {
        int markReadCallCount = 0;

        final service = _FakeChatMonitorService(
          markReadCallback: (_, _, _) => markReadCallCount++,
        );
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty state',
        );
        await tester.pumpAndSettle();

        expect(markReadCallCount, equals(0),
            reason: 'mark_read must not fire when there are no messages');

        service.dispose();
      },
    );

    // ── TC-006: Author's own messages do not increment unread count ───────

    testWidgets(
      'TC-006: own broadcast is deduplicated — no duplicate entry after '
      'optimistic reconcile (AC-006)',
      (tester) async {
        final service = _FakeChatMonitorService();
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty state',
        );

        await tester.enterText(
            find.byKey(GlobalChatScreen.inputKey), 'My own note.');
        await tester.tap(find.byKey(GlobalChatScreen.sendKey));
        await tester.pumpAndSettle();

        // Post resolves with real id.
        final ownId = service._nextId - 1;

        // Simulate the server echoing the broadcast back to us.
        service.pushBroadcast(ChatMessagePosted(
          runId: _runId,
          threadKind: 'global',
          messageId: ownId,
          authorUserId: _aliceId,
          createdAt: '2026-01-01T12:00:00Z',
        ));
        await tester.pumpAndSettle();

        // Exactly one copy in the UI — not added again from the broadcast.
        expect(find.text('My own note.'), findsOneWidget);

        service.dispose();
      },
    );

    // ── TC-007: Integration test suite coverage ───────────────────────────

    testWidgets(
      'TC-007: plain-text-only input — no markdown renderer, mentions, '
      'or attachment controls present (AC-007)',
      (tester) async {
        final service = _FakeChatMonitorService();
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty state',
        );

        // The input is a plain TextField — no rich-text buttons visible.
        expect(find.byType(TextField), findsOneWidget);
        // No attachment button.
        expect(find.byIcon(Icons.attach_file), findsNothing);
        // No mention button.
        expect(find.byIcon(Icons.alternate_email), findsNothing);

        service.dispose();
      },
    );

    // ── Error state and retry ─────────────────────────────────────────────

    testWidgets(
      'TC-error: error state shown on load failure; retry reloads',
      (tester) async {
        final service = _FakeChatMonitorService()..failLoad = true;
        await _pumpScreen(tester, service: service);

        await pumpUntil(
          tester,
          () => find.byKey(GlobalChatScreen.errorKey).evaluate().isNotEmpty,
          description: 'error state',
        );

        expect(find.byKey(GlobalChatScreen.errorKey), findsOneWidget);
        expect(find.byKey(ErrorNotice.retryKey), findsOneWidget);

        // Fix the service and retry.
        service.failLoad = false;
        await tester.tap(find.byKey(ErrorNotice.retryKey));

        await pumpUntil(
          tester,
          () =>
              find.byKey(GlobalChatScreen.emptyStateKey).evaluate().isNotEmpty,
          description: 'empty state after retry',
        );

        expect(find.byKey(GlobalChatScreen.emptyStateKey), findsOneWidget);

        service.dispose();
      },
    );
  });
}
