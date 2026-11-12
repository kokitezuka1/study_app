import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../widgets/apple_design.dart';
import '../widgets/context_menu.dart';
import '../widgets/secretary_dock.dart';

/// 変更案の1件(一覧の1行)。チェックを外すと適用されない。
class ChatChange {
  ChatChange({required this.title, this.details = const []});

  final String title;

  /// タップで開いて見られる中身(カードや問題の一覧など)。
  final List<String> details;
  bool selected = true;
}

/// 変更を入れた結果。[undoNote] と [undoCreated] は、その変更が無ければ null。
class ChatApplyReport {
  ChatApplyReport({required this.message, this.undoNote, this.undoCreated});

  final String message;

  /// ノートの中の変更を元に戻す。その後に編集したなどで戻せなければ false。
  final bool Function()? undoNote;

  /// 作ったカード・問題を消す。
  final Future<void> Function()? undoCreated;
}

/// AIが考えたノートの変更案(説明・変更の一覧・適用する処理)。
class ChatEditResult {
  ChatEditResult(
      {required this.reply, required this.changes, required this.apply});

  final String reply;
  final List<ChatChange> changes;

  /// 選んだ変更([changes] の位置)だけを入れる。
  final Future<ChatApplyReport> Function(Set<int> picked) apply;
  bool applied = false;
  ChatApplyReport? report;
  bool noteUndone = false;
  bool createdUndone = false;

  /// 開いている中身(一覧の位置)。
  final Set<int> expanded = {};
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

/// 質問モードのAIが「これはノートの編集の依頼」と返す合図。
const String _editMarker = '[[EDIT]]';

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

  /// 自分の発言をもう一度送る(長押しメニュー)。
  void _resend(String text) {
    if (_sending) return;
    _controller.text = text;
    _send();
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
        // 「[[EDIT]]」(編集の依頼の合図)は見せない。
        if (partial.trimLeft().startsWith('[[')) return;
        setState(() => _partial = partial);
        if (atBottom) _scrollToBottom();
      });
      if (!mounted) return;
      if (answer != null && answer.trim().startsWith(_editMarker)) {
        // 質問のつもりで頼まれたノートの編集。AIの返事は残さず、編集として続ける。
        if (widget.onEdit == null) {
          final msg = ChatMessage(
              role: 'model',
              text: 'このノートはここからは編集できません。ノートを開いた画面のAIチャットから頼んでください。',
              createdAt: DateTime.now());
          setState(() {
            _messages.add(msg);
            _sending = false;
            _partial = '';
          });
          widget.onMessage(msg);
          _scrollToBottom();
          return;
        }
        setState(() {
          _editMode = true;
          _partial = '';
        });
        return await _runEdit(text, historyBeforeThisTurn,
            note: 'ノートの編集として受け付けました');
      }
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
    return _runEdit(text, historyBeforeThisTurn);
  }

  /// 編集の本体(ユーザーの発言はもう画面に出してある)。[note] は答えの先頭に添える一言。
  Future<void> _runEdit(String text, List<ChatMessage> historyBeforeThisTurn,
      {String? note}) async {
    try {
      final result = await widget.onEdit!(historyBeforeThisTurn, text);
      if (!mounted) return;
      final summary = [
        if (note != null) note,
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
    final picked = {
      for (final (i, c) in result.changes.indexed)
        if (c.selected) i,
    };
    if (picked.isEmpty) return;
    setState(() => result.applied = true);
    try {
      final report = await result.apply(picked);
      if (!mounted) return;
      setState(() => result.report = report);
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(report.message)));
    } catch (e) {
      if (!mounted) return;
      setState(() => result.applied = false);
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('適用できませんでした: $e')));
    }
  }

  void _undoNote(ChatEditResult result) {
    final undo = result.report?.undoNote;
    if (undo == null) return;
    final ok = undo();
    setState(() => result.noteUndone = ok);
    if (!ok) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
          content: Text('そのあとにノートを編集したので、まとめては戻せません(ノートの「元に戻す」を使ってください)')));
    }
  }

  Future<void> _undoCreated(ChatEditResult result) async {
    final undo = result.report?.undoCreated;
    if (undo == null) return;
    try {
      await undo();
      if (!mounted) return;
      setState(() => result.createdUndone = true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('取り消せませんでした: $e')));
    }
  }

  Widget _changeRow(BuildContext context, ChatEditResult result, int i) {
    final theme = Theme.of(context);
    final change = result.changes[i];
    final open = result.expanded.contains(i);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 32,
              height: 32,
              child: Checkbox(
                key: ValueKey('chat-change-$i'),
                visualDensity: VisualDensity.compact,
                value: change.selected,
                onChanged: result.applied
                    ? null
                    : (v) => setState(() => change.selected = v ?? false),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(change.title, style: theme.textTheme.bodySmall),
              ),
            ),
            if (change.details.isNotEmpty)
              SizedBox(
                width: 32,
                height: 32,
                child: IconButton(
                  key: ValueKey('chat-change-expand-$i'),
                  padding: EdgeInsets.zero,
                  tooltip: open ? '閉じる' : '中身を見る',
                  icon: Icon(open ? Icons.expand_less : Icons.expand_more,
                      size: 20),
                  onPressed: () => setState(() => open
                      ? result.expanded.remove(i)
                      : result.expanded.add(i)),
                ),
              ),
          ],
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 0, 8, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final d in change.details)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: Text('・$d',
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _editCard(BuildContext context, ChatEditResult result) {
    final theme = Theme.of(context);
    final report = result.report;
    final pickedCount = result.changes.where((c) => c.selected).length;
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
          Text('変更案(入れたいものにチェック)', style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          for (var i = 0; i < result.changes.length; i++)
            _changeRow(context, result, i),
          const SizedBox(height: 4),
          if (!result.applied)
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonal(
                key: const ValueKey('chat-edit-apply'),
                onPressed: pickedCount == 0 ? null : () => _apply(result),
                child: Text(pickedCount == result.changes.length
                    ? '適用'
                    : '選んだ$pickedCount件を適用'),
              ),
            )
          else if (report != null)
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                Text('適用しました',
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: theme.colorScheme.outline)),
                if (report.undoNote != null)
                  result.noteUndone
                      ? Text('(ノートを戻しました)',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: theme.colorScheme.outline))
                      : TextButton(
                          key: const ValueKey('chat-edit-undo'),
                          onPressed: () => _undoNote(result),
                          child: const Text('元に戻す'),
                        ),
                if (report.undoCreated != null)
                  result.createdUndone
                      ? Text('(カード・問題を取り消しました)',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: theme.colorScheme.outline))
                      : TextButton(
                          key: const ValueKey('chat-edit-cancel-created'),
                          onPressed: () => _undoCreated(result),
                          child: const Text('取り消す'),
                        ),
              ],
            )
          else
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))),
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
                          ? 'ノートの書き換え・ページの追加/削除/並べ替え・カードや問題の追加を頼めます。\n'
                              '例:「このページの要点を下に書き足して」「重要語のカードを10枚作って」\n'
                              '変更は確認してから入ります。'
                          : 'このプリントの内容について質問できます。\n答えは根拠にしたページ番号つきで返ってきます。'
                              '${widget.onEdit != null ? '\n質問のほか、ノートの編集やカード・問題の追加も頼めます。' : ''}',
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
                            _ChatBubble(
                              message: _messages[i],
                              onResend: _messages[i].role == 'user' && !_sending
                                  ? () => _resend(_messages[i].text)
                                  : null,
                            ),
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
        SecretaryLift(
            child: SafeArea(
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
                      hintText: _editMode
                          ? 'ノートへの変更を頼む'
                          : (widget.onEdit != null
                              ? '質問、またはノートの編集・カードや問題の追加を頼めます'
                              : '質問を入力'),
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
        )),
      ],
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.message, this.onResend});

  final ChatMessage message;
  final VoidCallback? onResend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.role == 'user';
    final bg = isUser
        ? theme.colorScheme.primary
        : theme.colorScheme.surfaceContainerHighest;
    final fg =
        isUser ? theme.colorScheme.onPrimary : theme.colorScheme.onSurface;

    final touch = defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    // パネル(細い枠)でも読みやすいよう、画面ではなく枠の幅に合わせる。
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: ContextMenuRegion(
          onMenu: (at) => showMessageContextMenu(
            context,
            globalPosition: at,
            text: message.text,
            onResend: onResend,
          ),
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
            // タッチの端末では長押しがメニュー(「文字を選ぶ」で選べる)。
            // マウスの端末では、ドラッグで直接選べる。
            child: touch
                ? Text(message.text, style: TextStyle(color: fg))
                : SelectableText(message.text, style: TextStyle(color: fg)),
          ),
        ),
      ),
    );
  }
}
