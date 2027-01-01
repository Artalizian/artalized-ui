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

import 'package:flutter/material.dart';

import '../chat/global_chat_controller.dart';
import '../models/chat_message.dart';
import '../monitor/pipeline_monitor_api_service.dart';
import '../theme/app_tokens.dart';
import '../widgets/error_notice.dart';

// Pipeline-run global chat thread panel (REQ-UI-039).
//
// Renders the full message history for the run's global thread, accepts
// free-form text input, and reflects live [chatMessagePosted] broadcasts.
// Opened from the "Pipeline run notes" row in the REQ-UI-040 thread-list
// drawer; navigates back to the caller via the default AppBar back button.
class GlobalChatScreen extends StatefulWidget {
  const GlobalChatScreen({
    super.key,
    required this.runId,
    required this.monitorService,
    this.currentUserId,
  });

  final String runId;
  final PipelineMonitorApiService monitorService;
  final String? currentUserId;

  // Widget keys for integration-test finders.
  static const loadingKey = Key('global-chat-loading');
  static const errorKey = Key('global-chat-error');
  static const emptyStateKey = Key('global-chat-empty');
  static const messageListKey = Key('global-chat-message-list');
  static const inputKey = Key('global-chat-input');
  static const sendKey = Key('global-chat-send');
  static const postErrorKey = Key('global-chat-post-error');
  static const pendingIconKey = Key('global-chat-pending');

  /// Key for the message bubble container of the message with [messageId].
  static Key bubbleKey(int messageId) => Key('global-chat-bubble-$messageId');

  @override
  State<GlobalChatScreen> createState() => GlobalChatScreenState();
}

class GlobalChatScreenState extends State<GlobalChatScreen> {
  late final GlobalChatController _controller;
  final _textController = TextEditingController();
  final _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller = GlobalChatController(
      service: widget.monitorService,
      runId: widget.runId,
      currentUserId: widget.currentUserId,
    );
    _controller.addListener(_onControllerUpdate);
    _controller.initialize();
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerUpdate);
    _controller.dispose();
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerUpdate() {
    if (!mounted) return;
    setState(() {});
    // Auto-scroll to the bottom after new messages arrive.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: AppMotion.panel,
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage() async {
    final text = _textController.text;
    if (text.trim().isEmpty) return;
    _textController.clear();
    await _controller.postMessage(text);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Threads'),
      ),
      body: Column(
        children: [
          if (_controller.postError != null)
            _PostErrorBanner(
              error: _controller.postError!,
              onDismiss: _controller.clearPostError,
            ),
          Expanded(child: _buildBody()),
          _buildInput(context),
        ],
      ),
    );
  }

  Widget _buildBody() {
    switch (_controller.loadState) {
      case GlobalChatLoadState.idle:
      case GlobalChatLoadState.loading:
        return const Center(
          child: CircularProgressIndicator(key: GlobalChatScreen.loadingKey),
        );
      case GlobalChatLoadState.error:
        return Center(
          key: GlobalChatScreen.errorKey,
          child: ErrorNotice(
            message: 'Could not load messages.',
            onRetry: _controller.initialize,
            details: _controller.loadError,
          ),
        );
      case GlobalChatLoadState.ready:
        final messages = _controller.messages;
        if (messages.isEmpty) {
          return Center(
            child: Column(
              key: GlobalChatScreen.emptyStateKey,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.forum_outlined,
                  size: 24,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'No messages yet.\nBe the first to leave a note.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          );
        }
        return ListView.builder(
          key: GlobalChatScreen.messageListKey,
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          itemCount: messages.length,
          itemBuilder: (context, index) => _MessageBubble(
            message: messages[index],
            isOwn: widget.currentUserId != null &&
                messages[index].authorUserId == widget.currentUserId,
          ),
        );
    }
  }

  Widget _buildInput(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.xs,
          AppSpacing.sm,
          AppSpacing.sm,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                key: GlobalChatScreen.inputKey,
                controller: _textController,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                decoration: const InputDecoration(
                  hintText: 'Add a note…',
                ),
                onSubmitted: (_) => _sendMessage(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            IconButton(
              key: GlobalChatScreen.sendKey,
              icon: _controller.isPosting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send, size: 20),
              onPressed: _controller.isPosting ? null : _sendMessage,
              tooltip: 'Send',
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.isOwn});

  final ChatMessage message;
  final bool isOwn;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    // REQ-UI-095 AC-002: `labelMedium`'s themed muted colour fails 4.5:1
    // against `primaryContainer` in the dark theme, so own-note foregrounds
    // are pinned to `onPrimaryContainer` explicitly, mirroring `_ReplyBlock`
    // in `node_thread_view.dart`.
    final backgroundColor =
        isOwn ? colorScheme.primaryContainer : colorScheme.surfaceContainerHigh;
    final foregroundColor =
        isOwn ? colorScheme.onPrimaryContainer : colorScheme.onSurface;
    final mutedForegroundColor =
        isOwn ? colorScheme.onPrimaryContainer : colorScheme.onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Align(
        alignment: isOwn ? Alignment.centerRight : Alignment.centerLeft,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.8),
              child: Container(
                key: GlobalChatScreen.bubbleKey(message.id),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: backgroundColor,
                  borderRadius: AppRadius.cardRadius,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          isOwn ? 'You' : message.authorDisplayName,
                          style: textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: foregroundColor,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          _formatTimestamp(message.createdAt),
                          style: textTheme.labelSmall
                              ?.copyWith(color: mutedForegroundColor),
                        ),
                        if (message.isOptimistic) ...[
                          const SizedBox(width: AppSpacing.xs),
                          Icon(
                            Icons.access_time,
                            key: GlobalChatScreen.pendingIconKey,
                            size: 16,
                            color: mutedForegroundColor,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      message.body,
                      style: textTheme.bodyMedium?.copyWith(
                        color: foregroundColor,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  String _formatTimestamp(String iso) {
    try {
      final dt = DateTime.parse(iso).toLocal();
      final now = DateTime.now();
      final diff = now.difference(dt);

      if (diff.inSeconds < 60) {
        return 'just now';
      } else if (diff.inMinutes < 60) {
        final m = diff.inMinutes;
        return '$m min ago';
      } else if (diff.inHours < 24) {
        final h = diff.inHours;
        return '$h hr ago';
      } else {
        return '${dt.day}/${dt.month}/${dt.year}';
      }
    } catch (_) {
      return iso;
    }
  }
}

class _PostErrorBanner extends StatelessWidget {
  const _PostErrorBanner({required this.error, required this.onDismiss});

  final String error;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return MaterialBanner(
      key: GlobalChatScreen.postErrorKey,
      backgroundColor: colorScheme.errorContainer,
      leading: Icon(
        Icons.error_outline,
        size: 20,
        color: colorScheme.onErrorContainer,
      ),
      content: Text(
        'Could not send the message.',
        style: TextStyle(color: colorScheme.onErrorContainer),
      ),
      actions: [
        TextButton(
          onPressed: onDismiss,
          child: const Text('Dismiss'),
        ),
      ],
    );
  }
}
