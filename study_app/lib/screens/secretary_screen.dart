import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/app_boxes.dart';
import '../data/home_sync_api.dart';
import '../data/secretary_service.dart';
import '../widgets/apple_design.dart';
import '../widgets/context_menu.dart';
import '../widgets/secretary_dock.dart';

/// 秘書: 声かけ・承認待ち・会話(メッセージアプリ風)。
///
/// 上に今日の声かけと承認待ち、下に会話。入力欄は下に固定。
/// 開いている間は10秒ごとに秘書の返事を読み直す(閉じると止める)。
class SecretaryScreen extends StatefulWidget {
  const SecretaryScreen({super.key, this.api});

  /// 家のサーバーへの接続(なければ端末にある分だけ出す)。
  final HomeSyncApi? api;

  @override
  State<SecretaryScreen> createState() => _SecretaryScreenState();
}

class _SecretaryScreenState extends State<SecretaryScreen> {
  SecretaryService get _service => SecretaryService.instance;

  final _controller = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  int _days = 1;
  bool _notesOpen = true;

  /// 0: 会話、1: 秘書がやったこと。
  int _tab = 0;
  String _lastId = '';
  bool _stickToBottom = true;

  @override
  void initState() {
    super.initState();
    if (widget.api != null) _service.bindApi(widget.api);
    // 秘書の画面そのものでは、右下の秘書ボタンは出さない。
    SecretaryDock.instance.suppress(this);
    _service.addListener(_onChanged);
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      _stickToBottom = _scroll.position.maxScrollExtent - _scroll.offset < 80;
    });
    _service.startWatching(daysBack: _days);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _service.markNotesSeen(),
    );
  }

  @override
  void dispose() {
    SecretaryDock.instance.unsuppress(this);
    _service.removeListener(_onChanged);
    _service.stopWatching();
    _controller.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    // 見ている間に届いた声かけも、見たことにする。
    if (_service.unreadNotes.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _service.markNotesSeen();
      });
    }
  }

  String get _device {
    switch (defaultTargetPlatform) {
      case TargetPlatform.macOS:
        return 'mac';
      case TargetPlatform.iOS:
        return MediaQuery.sizeOf(context).shortestSide >= 600
            ? 'ipad'
            : 'iphone';
      default:
        return MediaQuery.sizeOf(context).shortestSide >= 600
            ? 'ipad'
            : 'iphone';
    }
  }

  Future<void> _send() async {
    final text = _controller.text;
    if (text.trim().isEmpty) return;
    _controller.clear();
    _stickToBottom = true;
    setState(() {});
    await _service.send(text, device: _device);
  }

  /// iPad・Mac の物理キーボード: Enter で送り、Shift+Enter で改行(日本語の変換中は送らない)。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    if (_controller.value.composing.isValid &&
        !_controller.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) unawaited(_send());
    return KeyEventResult.handled;
  }

  void _scrollToEnd({bool animate = true}) {
    if (!_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (animate) {
      _scroll.animateTo(
        end,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } else {
      _scroll.jumpTo(end);
    }
  }

  /// 自分の発言をもう一度送る(長押しメニュー)。
  Future<void> _resend(SecretaryMessage m) async {
    _stickToBottom = true;
    await _service.send(m.text, device: _device);
  }

  void _loadEarlier() {
    if (_days >= SecretaryService.maxDays) return;
    setState(() => _days++);
    _service.setWatchDays(_days);
  }

  Future<void> _openApprovals() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _ApprovalsSheet(service: _service),
      );

  Future<void> _openNtfy() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _NtfySheet(service: _service),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('秘書'),
        actions: [
          IconButton(
            tooltip: '読み直す',
            icon: const Icon(CupertinoIcons.refresh),
            onPressed: () => _service.refresh(daysBack: _days),
          ),
          PopupMenuButton<String>(
            tooltip: 'メニュー',
            icon: const Icon(CupertinoIcons.ellipsis_circle),
            onSelected: (v) {
              if (v == 'ntfy') _openNtfy();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'ntfy', child: Text('通知を受け取る(ntfy)')),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: AnimatedBuilder(
        animation: _service,
        builder: (context, _) {
          final all = _service.conversation(daysBack: _days);
          final lastId = all.isEmpty ? '' : all.last.id;
          if (lastId != _lastId) {
            final first = _lastId.isEmpty;
            _lastId = lastId;
            if (_stickToBottom || first) {
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _scrollToEnd(animate: !first),
              );
            }
          }
          // 上の知らせ(状態・報告・声かけ・承認)は、画面の半分までに収め、
          // 多いときはその中でスクロールする(会話と入力欄を押し出さない)。
          // キーボードが出ている間は、さらに狭くして会話を残す。
          final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
          return Column(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height *
                      (keyboard ? 0.22 : 0.4),
                ),
                child: SingleChildScrollView(
                  key: const ValueKey('secretary-top-scroll'),
                  child: Column(
                    children: [
                      _banners(context),
                      SecretaryReportCard(service: _service),
                      _topPanel(context),
                    ],
                  ),
                ),
              ),
              _tabSwitch(context),
              if (_tab == 0) ...[
                Expanded(child: _conversation(context, all)),
                _inputBar(context, theme),
              ] else
                Expanded(child: _DidList(service: _service)),
            ],
          );
        },
      ),
    );
  }

  // ---- 上: 状態の知らせ、声かけ、承認待ち ----

  Widget _banners(BuildContext context) {
    final theme = Theme.of(context);
    final status = _service.status;
    final messages = <Widget>[];
    if (_service.stalled) {
      final mins =
          status == null ? 0 : _service.clock().difference(status.at).inMinutes;
      messages.add(
        _Banner(
          key: const ValueKey('secretary-stalled'),
          color: AppleDesign.red,
          icon: CupertinoIcons.exclamationmark_triangle_fill,
          text: status != null && !status.alive
              ? '秘書が止まっています'
              : '秘書が止まっています(最後の確認 $mins分前)',
        ),
      );
    }
    if (_service.lastError != null) {
      messages.add(
        _Banner(
          key: const ValueKey('secretary-offline'),
          color: theme.colorScheme.onSurfaceVariant,
          icon: CupertinoIcons.wifi_slash,
          text: 'サーバーに届いていません。送った分は端末にためて、つながったら送ります',
        ),
      );
    }
    if (messages.isEmpty) return const SizedBox.shrink();
    return Column(children: messages);
  }

  Widget _tabSwitch(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: SizedBox(
        width: double.infinity,
        child: CupertinoSlidingSegmentedControl<int>(
          key: const ValueKey('secretary-tabs'),
          groupValue: _tab,
          onValueChanged: (v) => setState(() => _tab = v ?? 0),
          children: const {
            0: Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('会話'),
            ),
            1: Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('秘書がやったこと'),
            ),
          },
        ),
      ),
    );
  }

  Widget _topPanel(BuildContext context) {
    final theme = Theme.of(context);
    final notes = _service.notesToday();
    final logins = _service.pendingLogins();
    final approvals = [
      for (final a in _service.pendingApprovals())
        if (!a.isConnectorLogin) a,
    ];
    if (notes.isEmpty && approvals.isEmpty && logins.isEmpty) {
      return const SizedBox.shrink();
    }
    final maxHeight = MediaQuery.sizeOf(context).height * 0.34;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final l in logins)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SecretaryLoginCard(service: _service, approval: l),
            ),
          if (approvals.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AppSurface(
                key: const ValueKey('secretary-approvals-card'),
                onTap: _openApprovals,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      CupertinoIcons.checkmark_seal_fill,
                      size: 20,
                      color: AppleDesign.orange,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '承認待ち ${approvals.length}件',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(
                      CupertinoIcons.chevron_right,
                      size: 14,
                      color: AppleDesign.tertiaryLabel(context),
                    ),
                  ],
                ),
              ),
            ),
          if (notes.isNotEmpty) ...[
            Pressable(
              onTap: () => setState(() => _notesOpen = !_notesOpen),
              pressScale: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '今日の声かけ ${notes.length}件',
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: AppleDesign.secondaryLabel(context),
                        ),
                      ),
                    ),
                    Icon(
                      _notesOpen
                          ? CupertinoIcons.chevron_up
                          : CupertinoIcons.chevron_down,
                      size: 12,
                      color: AppleDesign.tertiaryLabel(context),
                    ),
                  ],
                ),
              ),
            ),
            if (_notesOpen)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: ListView.separated(
                  key: const ValueKey('secretary-notes'),
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: notes.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (_, i) =>
                      _NoteTile(note: notes[i], service: _service),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ---- 下: 会話 ----

  Widget _conversation(BuildContext context, List<SecretaryMessage> all) {
    final theme = Theme.of(context);
    final children = <Widget>[];
    if (_days < SecretaryService.maxDays) {
      children.add(
        Center(
          child: TextButton(
            key: const ValueKey('secretary-earlier'),
            onPressed: _loadEarlier,
            child: const Text('前の日を読み込む'),
          ),
        ),
      );
    }
    if (all.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            '秘書に話しかけてみましょう。\n勉強のこと・予定のこと、なんでも。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: AppleDesign.secondaryLabel(context),
            ),
          ),
        ),
      );
    }
    String? lastDay;
    for (var i = 0; i < all.length; i++) {
      final m = all[i];
      final local = m.at.toLocal();
      final day = '${local.year}-${local.month}-${local.day}';
      if (day != lastDay) {
        lastDay = day;
        children.add(_DateSeparator(date: local));
      }
      final isUser = m.isUser;
      final delivery = isUser ? _service.deliveryOf(m, all: all) : null;
      children.add(
        _Bubble(
          key: ValueKey('msg-${m.id}'),
          message: m,
          claudeCode: _service.viaClaudeCode(m, all),
          onMenu: (at) => showMessageContextMenu(
            context,
            globalPosition: at,
            text: m.text,
            onResend: isUser ? () => unawaited(_resend(m)) : null,
          ),
        ),
      );
      if (delivery != null && delivery != SecretaryDelivery.replied) {
        children.add(_DeliveryLine(delivery: delivery));
      }
    }
    return ListView.builder(
      key: const ValueKey('secretary-conversation'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      itemCount: children.length,
      itemBuilder: (context, i) => children[i],
    );
  }

  Widget _inputBar(BuildContext context, ThemeData theme) {
    final canSend = _controller.text.trim().isNotEmpty;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Container(
                decoration: ShapeDecoration(
                  color: AppleDesign.surface(context),
                  shape: AppleDesign.shape(
                    20,
                    side: BorderSide(
                      color: AppleDesign.hairlineStrong(context),
                    ),
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Focus(
                  onKeyEvent: _onKey,
                  child: TextField(
                    key: const ValueKey('secretary-input'),
                    controller: _controller,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 5,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      hintText: '秘書にメッセージ',
                      contentPadding: EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Pressable(
                onTap: canSend ? _send : null,
                child: AnimatedContainer(
                  key: const ValueKey('secretary-send'),
                  duration: const Duration(milliseconds: 150),
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: canSend
                        ? AppleDesign.tint(context)
                        : AppleDesign.fill(context, 1.5),
                  ),
                  child: Icon(
                    CupertinoIcons.arrow_up,
                    size: 18,
                    color: canSend
                        ? Colors.white
                        : AppleDesign.tertiaryLabel(context),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.color,
    required this.icon,
    required this.text,
  });

  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: color.withValues(alpha: 0.14),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: color, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// 声かけの色: 褒め=緑系、警告=橙、危険=赤、ふつう=灰。
Color secretaryLevelColor(BuildContext context, String level) {
  switch (level) {
    case 'praise':
      return AppleDesign.isDark(context)
          ? const Color(0xFF6FBF8E)
          : const Color(0xFF3E8E64);
    case 'warn':
      return AppleDesign.orange;
    case 'alert':
      return AppleDesign.red;
    default:
      return AppleDesign.gray;
  }
}

class _NoteTile extends StatelessWidget {
  const _NoteTile({required this.note, required this.service});

  final SecretaryNote note;
  final SecretaryService service;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = secretaryLevelColor(context, note.level);
    final at = note.at.toLocal();
    return AppSurface(
      key: ValueKey('note-${note.id}'),
      padding: EdgeInsets.zero,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              key: ValueKey('note-color-${note.level}'),
              width: 5,
              color: color,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            note.title.isEmpty ? note.body : note.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          '${at.hour.toString().padLeft(2, '0')}:'
                          '${at.minute.toString().padLeft(2, '0')}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: AppleDesign.tertiaryLabel(context),
                          ),
                        ),
                      ],
                    ),
                    if (note.title.isNotEmpty && note.body.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        note.body,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppleDesign.secondaryLabel(context),
                        ),
                      ),
                    ],
                    if (note.canUndo)
                      Align(
                        alignment: Alignment.centerRight,
                        child: SecretaryUndoControl(
                          key: ValueKey('note-undo-${note.undoId}'),
                          service: service,
                          undoId: note.undoId,
                          title: note.title.isEmpty ? note.body : note.title,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DateSeparator extends StatelessWidget {
  const _DateSeparator({required this.date});

  final DateTime date;

  @override
  Widget build(BuildContext context) {
    const weekdays = ['月', '火', '水', '木', '金', '土', '日'];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Text(
          '${date.month}月${date.day}日(${weekdays[date.weekday - 1]})',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: AppleDesign.tertiaryLabel(context),
              ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.claudeCode,
    required this.onMenu,
  });

  final SecretaryMessage message;
  final bool claudeCode;
  final void Function(Offset globalPosition) onMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.isUser;
    final small = claudeCode;
    final bg = isUser
        ? AppleDesign.tint(context)
        : small
            ? AppleDesign.fill(context, 0.6)
            : AppleDesign.fill(context, 1.6);
    final fg = isUser ? Colors.white : AppleDesign.label(context);
    final at = message.at.toLocal();
    final time = '${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}';
    final maxWidth = MediaQuery.sizeOf(context).width * (small ? 0.7 : 0.78);
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Column(
          crossAxisAlignment:
              isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (message.isVoice)
              Padding(
                padding: const EdgeInsets.only(left: 6, right: 6, bottom: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.mic_fill,
                      size: 10,
                      color: AppleDesign.tertiaryLabel(context),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '音声',
                      key: ValueKey('voice-mark-${message.id}'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: AppleDesign.tertiaryLabel(context),
                      ),
                    ),
                  ],
                ),
              ),
            if (claudeCode)
              Padding(
                padding: const EdgeInsets.only(left: 6, bottom: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.chevron_left_slash_chevron_right,
                      size: 10,
                      color: AppleDesign.tertiaryLabel(context),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      'Claude Code',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: AppleDesign.tertiaryLabel(context),
                      ),
                    ),
                  ],
                ),
              ),
            ContextMenuRegion(
              onMenu: onMenu,
              child: Container(
                constraints: BoxConstraints(maxWidth: maxWidth),
                padding: EdgeInsets.symmetric(
                  horizontal: small ? 11 : 14,
                  vertical: small ? 6 : 9,
                ),
                decoration: ShapeDecoration(
                  color: bg,
                  shape: AppleDesign.shape(small ? 14 : 18),
                ),
                child: Text(
                  message.text,
                  style: (small
                          ? theme.textTheme.bodySmall
                          : theme.textTheme.bodyMedium)
                      ?.copyWith(color: fg, height: 1.35),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 6, right: 6),
              child: Text(
                time,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10,
                  color: AppleDesign.tertiaryLabel(context),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeliveryLine extends StatelessWidget {
  const _DeliveryLine({required this.delivery});

  final SecretaryDelivery delivery;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (text, color, busy) = switch (delivery) {
      SecretaryDelivery.unsent => (
          'まだ届いていません(つながったら送ります)',
          AppleDesign.secondaryLabel(context),
          false,
        ),
      SecretaryDelivery.thinking => (
          '送信済み・考え中…',
          AppleDesign.secondaryLabel(context),
          true,
        ),
      SecretaryDelivery.noReply => (
          '秘書が返事をしていません(サーバーで止まっているかも)',
          AppleDesign.red,
          false,
        ),
      SecretaryDelivery.replied => ('', Colors.transparent, false),
    };
    return Padding(
      padding: const EdgeInsets.only(right: 6, bottom: 4),
      child: Align(
        alignment: Alignment.centerRight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              const SizedBox.square(
                dimension: 10,
                child: CupertinoActivityIndicator(radius: 5),
              ),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                text,
                key: ValueKey('delivery-${delivery.name}'),
                textAlign: TextAlign.end,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 承認待ちの一覧。OK / やめる は、確認のあとで付ける。
class _ApprovalsSheet extends StatelessWidget {
  const _ApprovalsSheet({required this.service});

  final SecretaryService service;

  Future<void> _confirm(
    BuildContext context,
    SecretaryApproval a,
    bool ok,
  ) async {
    final yes = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(ok ? 'OKにしますか?' : 'やめますか?'),
        content: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(ok ? '「${a.title}」を、秘書が実行します。' : '「${a.title}」は実行しません。'),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('キャンセル'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: !ok,
            isDefaultAction: ok,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ok ? 'OK' : 'やめる'),
          ),
        ],
      ),
    );
    if (yes == true) await service.decide(a.id, ok: ok);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final items = service.pendingApprovals();
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8,
            ),
            child: ListView(
              key: const ValueKey('secretary-approvals'),
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              children: [
                Text(
                  '承認待ち ${items.length}件',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      '承認待ちはありません',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: AppleDesign.secondaryLabel(context),
                      ),
                    ),
                  ),
                for (final a in items)
                  Padding(
                    key: ValueKey('approval-${a.id}'),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppSurface(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (a.kind.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: TagPill(a.kind),
                            ),
                          Text(
                            a.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (a.detail.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              a.detail,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: AppleDesign.secondaryLabel(context),
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.tonal(
                                  key: ValueKey('approval-no-${a.id}'),
                                  onPressed: () => _confirm(context, a, false),
                                  child: const Text('やめる'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: FilledButton(
                                  key: ValueKey('approval-ok-${a.id}'),
                                  onPressed: () => _confirm(context, a, true),
                                  child: const Text('OK'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 通知の受け取り方(ntfy アプリで購読する)。トピック名は画面に出さない。
class _NtfySheet extends StatefulWidget {
  const _NtfySheet({required this.service});

  final SecretaryService service;

  @override
  State<_NtfySheet> createState() => _NtfySheetState();
}

class _NtfySheetState extends State<_NtfySheet> {
  late final Future<SecretaryNtfy?> _ntfy = widget.service.loadNtfy();

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
  }

  Future<void> _subscribe(SecretaryNtfy ntfy) async {
    var opened = false;
    try {
      opened = await secretaryLaunch(ntfy.appUri);
    } catch (_) {}
    if (opened) return;
    // ntfy アプリが入っていないとき: App Store のページへ。
    try {
      opened = await secretaryLaunch(ntfyAppStoreUri);
    } catch (_) {}
    if (!opened) _say('ntfy を開けませんでした');
  }

  Future<void> _copy(SecretaryNtfy ntfy) async {
    await Clipboard.setData(ClipboardData(text: ntfy.subscribeUrl));
    _say('購読先をコピーしました');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: FutureBuilder<SecretaryNtfy?>(
          future: _ntfy,
          builder: (context, snap) {
            final Widget body;
            if (snap.connectionState != ConnectionState.done) {
              body = const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CupertinoActivityIndicator()),
              );
            } else if (snap.data == null) {
              body = Text(
                '秘書の通知の準備がまだです',
                key: const ValueKey('ntfy-not-ready'),
                style: theme.textTheme.bodyMedium,
              );
            } else {
              final ntfy = snap.data!;
              body = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'iPhone に ntfy アプリを入れて、下のボタンで購読します',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => _subscribe(ntfy),
                    child: const Text('ntfy で購読する'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: () => _copy(ntfy),
                    child: const Text('購読先をコピー'),
                  ),
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('通知を受け取る(ntfy)', style: theme.textTheme.titleMedium),
                const SizedBox(height: 12),
                body,
              ],
            );
          },
        ),
      ),
    );
  }
}

// ---- 秘書がやったこと・元に戻す ----

/// 「〜を元に戻しますか?」の確認のあと、戻す依頼を出す。
Future<void> confirmUndo(
  BuildContext context,
  SecretaryService service,
  String undoId,
  String title,
) async {
  final yes = await showCupertinoDialog<bool>(
    context: context,
    builder: (ctx) => CupertinoAlertDialog(
      title: Text('「$title」を元に戻しますか?'),
      content: const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text('秘書がやる前の状態に戻します。'),
      ),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('キャンセル'),
        ),
        CupertinoDialogAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('元に戻す'),
        ),
      ],
    ),
  );
  if (yes == true) await service.undo(undoId);
}

/// やったことの種類のアイコン。
IconData secretaryUndoIcon(String kind) {
  switch (kind) {
    case 'calendar_add':
      return CupertinoIcons.calendar_badge_plus;
    case 'calendar_edit':
      return CupertinoIcons.calendar;
    case 'calendar_remove':
      return CupertinoIcons.calendar_badge_minus;
    case 'agenda_rework':
      return CupertinoIcons.list_bullet;
    case 'card_add':
      return CupertinoIcons.rectangle_stack;
    case 'workboard_tidy':
      return CupertinoIcons.square_grid_2x2;
    case 'code_fix':
      return CupertinoIcons.chevron_left_slash_chevron_right;
    default:
      return CupertinoIcons.sparkles;
  }
}

/// 「元に戻す」ボタン、または今の状態(戻しています… / 戻しました / 戻せませんでした)。
class SecretaryUndoControl extends StatelessWidget {
  const SecretaryUndoControl({
    super.key,
    required this.service,
    required this.undoId,
    required this.title,
  });

  final SecretaryService service;
  final String undoId;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = service.undoState(undoId);
    final item = service.undoItem(undoId);
    Widget label(String text, Color color, {Key? key, bool busy = false}) =>
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              const SizedBox.square(
                dimension: 11,
                child: CupertinoActivityIndicator(radius: 5.5),
              ),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                text,
                key: key,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
    switch (state) {
      case SecretaryUndoState.available:
      case SecretaryUndoState.unknown:
        return TextButton(
          key: ValueKey('undo-button-$undoId'),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () => confirmUndo(context, service, undoId, title),
          child: const Text('元に戻す'),
        );
      case SecretaryUndoState.undoing:
        return label(
          '戻しています…',
          AppleDesign.secondaryLabel(context),
          key: ValueKey('undo-busy-$undoId'),
          busy: true,
        );
      case SecretaryUndoState.undone:
        return label(
          '戻しました',
          AppleDesign.secondaryLabel(context),
          key: ValueKey('undo-done-$undoId'),
        );
      case SecretaryUndoState.reverted:
        return label(
          '自動で戻されました',
          AppleDesign.secondaryLabel(context),
          key: ValueKey('undo-reverted-$undoId'),
        );
      case SecretaryUndoState.failed:
        final why = item?.note ?? '';
        return label(
          why.isEmpty ? '戻せませんでした' : '戻せませんでした($why)',
          AppleDesign.red,
          key: ValueKey('undo-failed-$undoId'),
        );
      case SecretaryUndoState.other:
        return const SizedBox.shrink();
    }
  }
}

String _hm(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:'
      '${l.minute.toString().padLeft(2, '0')}';
}

/// 「秘書がやったこと」の一覧(新しい順・日付ごと)。
class _DidList extends StatelessWidget {
  const _DidList({required this.service});

  final SecretaryService service;

  static String _dayLabel(SecretaryUndoItem u) {
    final day = u.day.isNotEmpty ? u.day : SecretaryService.jstDate(u.at);
    final parts = day.split('-');
    if (parts.length != 3) return day;
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (m == null || d == null) return day;
    return '$m月$d日';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = service.undoItems();
    if (items.isEmpty) {
      return Center(
        child: Padding(
          key: const ValueKey('did-empty'),
          padding: const EdgeInsets.all(32),
          child: Text(
            '秘書がやったことは、まだありません。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: AppleDesign.secondaryLabel(context),
            ),
          ),
        ),
      );
    }
    final children = <Widget>[];
    String? lastDay;
    for (final u in items) {
      final label = _dayLabel(u);
      if (label != lastDay) {
        lastDay = label;
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: AppleDesign.secondaryLabel(context),
              ),
            ),
          ),
        );
      }
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: AppSurface(
            key: ValueKey('did-${u.id}'),
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    secretaryUndoIcon(u.kind),
                    size: 20,
                    color: AppleDesign.tint(context),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        u.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (u.how.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            u.how,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: AppleDesign.secondaryLabel(context),
                            ),
                          ),
                        ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SecretaryUndoControl(
                          service: service,
                          undoId: u.id,
                          title: u.title,
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 4, top: 2),
                  child: Text(
                    _hm(u.at),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppleDesign.tertiaryLabel(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return ListView(
      key: const ValueKey('secretary-did'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
      children: children,
    );
  }
}

/// 「claude.ai からログインしようとしています。あなたですか?」。
/// 5分以内に OK が要るので、確認なしでその場で押せる。
class SecretaryLoginCard extends StatelessWidget {
  const SecretaryLoginCard({
    super.key,
    required this.service,
    required this.approval,
  });

  final SecretaryService service;
  final SecretaryApproval approval;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final id = approval.id;
    return Container(
      key: ValueKey('login-card-$id'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppleDesign.red.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppleDesign.red.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                CupertinoIcons.lock_shield_fill,
                size: 20,
                color: AppleDesign.red,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'claude.ai からログインしようとしています。あなたですか?',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '5分以内に答えてください。心当たりがなければ「やめる」。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppleDesign.secondaryLabel(context),
            ),
          ),
          if (approval.confirmCode.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'ブラウザに出ているコードと同じか確かめてください:',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              approval.confirmCode,
              key: ValueKey('login-code-$id'),
              style: theme.textTheme.displaySmall?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: 6,
                color: AppleDesign.red,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  key: ValueKey('login-no-$id'),
                  onPressed: () => service.decide(id, ok: false),
                  child: const Text('やめる'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: ValueKey('login-ok-$id'),
                  onPressed: () => service.decide(id, ok: true),
                  child: const Text('OK'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 報告の level の点の色(ok=緑, warn=橙, bad=赤。ダークでも見やすい)。
Color reportLevelColor(BuildContext context, String level) {
  final dark = AppleDesign.isDark(context);
  switch (level) {
    case 'ok':
      return dark ? const Color(0xFF6FBF8E) : const Color(0xFF3E8E64);
    case 'warn':
      return dark ? const Color(0xFFE0AA6C) : AppleDesign.orange;
    case 'bad':
      return dark ? const Color(0xFFE5737E) : AppleDesign.red;
    default:
      return AppleDesign.gray;
  }
}

/// 「秘書の報告」カード(会話の上)。各節は1行目の要約だけ、タップで全行。
/// 報告が無ければ何も出さない。畳んだかどうかは設定に覚える。
class SecretaryReportCard extends StatefulWidget {
  const SecretaryReportCard({super.key, required this.service});

  final SecretaryService service;

  static const _prefKey = 'secretaryReportOpen';

  @override
  State<SecretaryReportCard> createState() => _SecretaryReportCardState();
}

class _SecretaryReportCardState extends State<SecretaryReportCard> {
  late bool _open = _load();
  int _which = 0; // 0: いちばん新しい報告、1 以降: earlier
  final _expanded = <String>{};

  static bool _load() {
    try {
      final v = AppBoxes.maybe('settings')?.get(SecretaryReportCard._prefKey);
      return v is bool ? v : true;
    } catch (_) {
      return true;
    }
  }

  void _toggle() {
    setState(() => _open = !_open);
    try {
      unawaited(
        AppBoxes.maybe('settings')?.put(SecretaryReportCard._prefKey, _open) ??
            Future<void>.value(),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.service,
      builder: (context, _) {
        final latest = widget.service.report();
        if (latest == null) return const SizedBox.shrink();
        final all = [latest, ...latest.earlier];
        final report = all[_which.clamp(0, all.length - 1)];
        final theme = Theme.of(context);
        final maxHeight = MediaQuery.sizeOf(context).height * 0.4;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: AppSurface(
            key: const ValueKey('secretary-report-card'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Pressable(
                  key: const ValueKey('secretary-report-toggle'),
                  onTap: _toggle,
                  pressScale: 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Icon(
                          CupertinoIcons.doc_text,
                          size: 16,
                          color: AppleDesign.tint(context),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '秘書の報告 ${report.heading}',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (!_open)
                          for (final s in report.badSections.take(1))
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: _Dot(
                                  color: reportLevelColor(context, s.level)),
                            ),
                        Icon(
                          _open
                              ? CupertinoIcons.chevron_up
                              : CupertinoIcons.chevron_down,
                          size: 13,
                          color: AppleDesign.tertiaryLabel(context),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_open) ...[
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          for (var i = 0; i < report.sections.length; i++)
                            _ReportRow(
                              key: ValueKey('report-section-$_which-$i'),
                              section: report.sections[i],
                              expanded: _expanded.contains('$_which-$i'),
                              onTap: () => setState(() {
                                final k = '$_which-$i';
                                if (!_expanded.remove(k)) _expanded.add(k);
                              }),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (all.length > 1)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const ValueKey('secretary-report-earlier'),
                        onPressed: () => setState(() {
                          _which = (_which + 1) % all.length;
                          _expanded.clear();
                        }),
                        child: Text(
                          _which + 1 < all.length
                              ? '${all[_which + 1].kindLabel}の報告も見る'
                              : '最新の報告に戻る',
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
}

class _ReportRow extends StatelessWidget {
  const _ReportRow({
    super.key,
    required this.section,
    required this.expanded,
    required this.onTap,
  });

  final ReportSection section;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canExpand = section.lines.length > 1;
    return Pressable(
      onTap: canExpand ? onTap : null,
      pressScale: 1,
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
                color: AppleDesign.label(context).withValues(alpha: 0.08)),
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 5, right: 10),
              child: _Dot(color: reportLevelColor(context, section.level)),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    section.title,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (expanded)
                    for (final l in section.lines)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(l, style: theme.textTheme.bodySmall),
                      )
                  else if (section.summary.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        section.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppleDesign.secondaryLabel(context),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (canExpand)
              Padding(
                padding: const EdgeInsets.only(left: 6, top: 3),
                child: Icon(
                  expanded
                      ? CupertinoIcons.chevron_up
                      : CupertinoIcons.chevron_down,
                  size: 12,
                  color: AppleDesign.tertiaryLabel(context),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
