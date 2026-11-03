import 'package:flutter/material.dart';

import '../models/models.dart';
import '../widgets/apple_design.dart';

/// AIが考えたノートの変更案(説明・変更の一覧・適用する処理)。
class ChatEditResult {
  ChatEditResult(
      {required this.reply, required this.changes, required this.apply});

  final String reply;
  final List<String> changes;

  /// ノートに入れる。入れた数を返す。
  final Future<int> Function() apply;
  bool applied = false;
}

/// プリントの内容についてAIに質問できるチャット画面(出典付き)。
/// Claude呼び出しは[onAsk]、保存は[onMessage]/[onClear]で呼び出し側に委ねている。
class DocumentChatScreen extends StatefulWidget {
  const DocumentChatScreen({
    super.key,
    required this.initialHistory,
    required this.onAsk,
    required this.onMessage,
    required this.onClear,
    this.onClose,
    this.onEdit,
  });

  final List<ChatMessage> initialHistory;

  /// [onPartial] には、書かれていく途中の回答(それまでの全文)を渡す。
  final Future<String?> Function(List<ChatMessage> history, String question,
      void Function(String partial) onPartial) onAsk;
  final void Function(ChatMessage message) onMessage;
  final VoidCallback onClear;

  /// 渡すと、ノートの横に出す細い枠(パネル)として表示する(閉じるボタン付き)。
  final VoidCallback? onClose;

  /// 渡すと「編集」に切り替えられ、AIがノートを直す案を出す(本人が適用する)。
  final Future<ChatEditResult> Function(
      List<ChatMessage> history, String question)? onEdit;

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

  /// 「編集」(AIがノートを直す)にしているか。
  bool _editMode = false;

  /// 変更案のついた答え(メッセージの位置ごと。この画面を開いている間だけ)。
  final Map<int, ChatEditResult> _edits = {};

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
    if (_editMode && widget.onEdit != null) return _sendEdit(text);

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
      final answer = await widget.onAsk(historyBeforeThisTurn, text, (partial) {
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

  Future<void> _sendEdit(String text) async {
    final historyBeforeThisTurn = List<ChatMessage>.of(_messages);
    final userMsg =
        ChatMessage(role: 'user', text: '【編集】$text', createdAt: DateTime.now());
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
      final result = await widget.onEdit!(historyBeforeThisTurn, text);
      if (!mounted) return;
      final summary = [
        if (result.reply.isNotEmpty) result.reply,
        if (result.changes.isNotEmpty) '(変更案 ${result.changes.length}件)',
      ].join('\n');
      final modelMsg = ChatMessage(
          role: 'model',
          text: summary.isEmpty ? '変更はありません' : summary,
          createdAt: DateTime.now());
      setState(() {
        _messages.add(modelMsg);
        if (result.changes.isNotEmpty) _edits[_messages.length - 1] = result;
        _sending = false;
      });
      widget.onMessage(modelMsg);
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = '送信に失敗しました: $e';
      });
    }
  }

  Future<void> _apply(ChatEditResult result) async {
    if (result.applied) return;
    setState(() => result.applied = true);
    final count = await result.apply();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('$count件をノートに入れました(「元に戻す」でまとめて戻せます)')));
  }

  Widget _editCard(BuildContext context, ChatEditResult result) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: BoxDecoration(
        border: Border.all(color: AppleDesign.hairline(context)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('ノートへの変更', style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          for (final c in result.changes)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('・$c', style: theme.textTheme.bodySmall),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: result.applied
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text('適用しました',
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: theme.colorScheme.outline)),
                  )
                : FilledButton.tonal(
                    key: const ValueKey('chat-edit-apply'),
                    onPressed: () => _apply(result),
                    child: const Text('適用'),
                  ),
          ),
        ],
      ),
    );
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
    final clear = IconButton(
      tooltip: '新しい会話',
      icon: const Icon(Icons.refresh),
      onPressed: _messages.isEmpty ? null : _confirmClear,
    );
    final onClose = widget.onClose;
    if (onClose == null) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('プリントに質問する'),
          actions: [clear],
        ),
        body: _body(context),
      );
    }
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 4, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text('プリントに質問する',
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
                clear,
                IconButton(
                  key: const ValueKey('chat-panel-close'),
                  tooltip: '閉じる',
                  icon: const Icon(Icons.close),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppleDesign.hairline(context)),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: _messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _editMode
                          ? 'ノートを直す・書き足すことを頼めます。\n'
                              '例:「このページの要点を下に書き足して」「重要語に暗記マーカーを付けて」\n'
                              '変更は一覧を見てから「適用」で入ります。'
                          : 'このプリントの内容について質問できます。\n答えは根拠にしたページ番号つきで返ってきます。',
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
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _ChatBubble(message: _messages[i]),
                            if (_edits[i] case final edit?)
                              _editCard(context, edit),
                          ],
                        )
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
        if (widget.onEdit != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
            child: SegmentedButton<bool>(
              key: const ValueKey('chat-mode'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('質問')),
                ButtonSegment(value: true, label: Text('編集')),
              ],
              selected: {_editMode},
              onSelectionChanged: (v) => setState(() => _editMode = v.first),
            ),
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
                    decoration: InputDecoration(
                      border: OutlineInputBorder(),
                      hintText: _editMode ? 'ノートへの変更を頼む' : '質問を入力',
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

    // パネル(細い枠)でも読みやすいよう、画面ではなく枠の幅に合わせる。
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          constraints: BoxConstraints(
              maxWidth: constraints.maxWidth *
                  (constraints.maxWidth < 500 ? 0.88 : 0.75)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
          ),
          child: SelectableText(message.text, style: TextStyle(color: fg)),
        ),
      ),
    );
  }
}
