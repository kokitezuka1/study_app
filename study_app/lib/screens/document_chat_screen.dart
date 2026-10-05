import 'package:flutter/material.dart';

import '../models/models.dart';
import '../widgets/apple_design.dart';

/// プリントの内容についてAIに質問できるチャット画面(出典付き)。
/// Claude呼び出しは[onAsk]、保存は[onMessage]/[onClear]で呼び出し側に委ねている。
class DocumentChatScreen extends StatefulWidget {
  const DocumentChatScreen({
    super.key,
    required this.initialHistory,
    required this.onAsk,
    required this.onMessage,
    required this.onClear,
  });

  final List<ChatMessage> initialHistory;
  /// [onPartial] には、書かれていく途中の回答(それまでの全文)を渡す。
  final Future<String?> Function(List<ChatMessage> history, String question,
      void Function(String partial) onPartial) onAsk;
  final void Function(ChatMessage message) onMessage;
  final VoidCallback onClear;

  @override
  State<DocumentChatScreen> createState() => _DocumentChatScreenState();
}

class _DocumentChatScreenState extends State<DocumentChatScreen> {
  late List<ChatMessage> _messages;
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _sending = false;
  String? _error;

  /// 書かれていく途中の回答。
  String _partial = '';

  @override
  void initState() {
    super.initState();
    _messages = List.of(widget.initialHistory);
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: Motion.medium,
        curve: Motion.enter,
      );
    });
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) return;

    final historyBeforeThisTurn = List<ChatMessage>.of(_messages);
    final userMsg =
        ChatMessage(role: 'user', text: text, createdAt: DateTime.now());
    setState(() {
      _messages.add(userMsg);
      _sending = true;
      _partial = '';
      _error = null;
      _controller.clear();
    });
    _scrollToBottom();
    widget.onMessage(userMsg);

    try {
      final answer =
          await widget.onAsk(historyBeforeThisTurn, text, (partial) {
        if (!mounted) return;
        final atBottom = !_scrollController.hasClients ||
            _scrollController.position.extentAfter < 60;
        setState(() => _partial = partial);
        if (atBottom) _scrollToBottom();
      });
      if (!mounted) return;
      if (answer == null || answer.trim().isEmpty) {
        setState(() {
          _sending = false;
          _partial = '';
          _error = '回答を取得できませんでした';
        });
        return;
      }
      final modelMsg = ChatMessage(
          role: 'model', text: answer.trim(), createdAt: DateTime.now());
      setState(() {
        _messages.add(modelMsg);
        _sending = false;
        _partial = '';
      });
      widget.onMessage(modelMsg);
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _partial = '';
        _error = '送信に失敗しました: $e';
      });
    }
  }

  Future<void> _confirmClear() async {
    if (_messages.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('新しい会話を始める'),
        content: const Text('これまでの会話履歴は削除されます。よろしいですか?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('キャンセル')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('始める')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _messages.clear();
      _error = null;
    });
    widget.onClear();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('プリントに質問する'),
        actions: [
          IconButton(
            tooltip: '新しい会話',
            icon: const Icon(Icons.refresh),
            onPressed: _messages.isEmpty ? null : _confirmClear,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'このプリントの内容について質問できます。\n答えは根拠にしたページ番号つきで返ってきます。',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: Theme.of(context).colorScheme.outline),
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(16),
                    itemCount: _messages.length + (_partial.isEmpty ? 0 : 1),
                    itemBuilder: (context, i) => i < _messages.length
                        ? _ChatBubble(message: _messages[i])
                        : _ChatBubble(
                            message: ChatMessage(
                                role: 'model',
                                text: _partial,
                                createdAt: DateTime.now())),
                  ),
          ),
          if (_sending && _partial.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        hintText: '質問を入力',
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.role == 'user';
    final bg = isUser
        ? theme.colorScheme.primary
        : theme.colorScheme.surfaceContainerHighest;
    final fg =
        isUser ? theme.colorScheme.onPrimary : theme.colorScheme.onSurface;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints:
            BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(message.text, style: TextStyle(color: fg)),
      ),
    );
  }
}
