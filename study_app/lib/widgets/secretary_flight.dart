import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/home_sync_api.dart';
import '../data/secretary_service.dart';
import '../screens/secretary_screen.dart';
import 'apple_design.dart';
import 'liquid_glass.dart';
import 'pomodoro_panel.dart';
import 'secretary_dock.dart';

/// ノートの右下に浮かぶ常駐ボタンの並び。
///
/// 右端(タイマーの定位置)から、タイマー → その左に秘書 → さらに左に声かけの1行。
/// 両方出ているときも重ならず、タイマーの位置は秘書の有無で動かない。
/// キャンバスの上に重ねる Stack の兄弟として置くので、ペンの入力は奪わない。
class FlightDock extends StatelessWidget {
  const FlightDock({
    super.key,
    required this.showTimer,
    required this.showSecretary,
    this.api,
    this.secretarySlot = false,
  });

  final bool showTimer;
  final bool showSecretary;
  final HomeSyncApi? api;

  /// true なら、秘書ボタンそのものは置かず、アプリの根元の秘書ボタンが
  /// 重なるための場所だけを空ける(ノート画面用)。
  final bool secretarySlot;

  @override
  Widget build(BuildContext context) {
    if (!showTimer && !showSecretary) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (showSecretary)
          secretarySlot
              ? const SecretarySlot()
              : SecretaryFlightButton(api: api),
        if (showSecretary && showTimer) const SizedBox(width: 10),
        if (showTimer) const PomoflightButton(),
      ],
    );
  }
}

/// 画面上で、ペン(スタイラス)が下りているか。パームリジェクション用。
class _StylusWatcher {
  _StylusWatcher() {
    GestureBinding.instance.pointerRouter.addGlobalRoute(_route);
  }

  final Set<int> _down = {};

  bool get active => _down.isNotEmpty;

  void _route(PointerEvent e) {
    final stylus = e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus;
    if (!stylus) return;
    if (e is PointerDownEvent) {
      _down.add(e.pointer);
    } else if (e is PointerUpEvent || e is PointerCancelEvent) {
      _down.remove(e.pointer);
    }
  }

  void dispose() =>
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_route);
}

/// 秘書: 画面の右下に浮かぶ丸いボタン(ガラス)。
/// 未読の声かけ・承認待ちの数のバッジ、考え中の小さな動き、新しい声かけの1行つき。
class SecretaryFlightButton extends StatefulWidget {
  const SecretaryFlightButton({
    super.key,
    this.api,
    this.service,
    this.hostContext,
  });

  final HomeSyncApi? api;

  /// パネルや画面を開くナビゲーターの場所。根元のボタンは
  /// ナビゲーターの外にあるので、そこから渡す。なければボタン自身の場所。
  final BuildContext? Function()? hostContext;

  /// テスト用。通常は [SecretaryService.instance]。
  final SecretaryService? service;

  /// 新しい声かけの1行を出している時間。
  static const bannerDuration = Duration(seconds: 5);

  @override
  State<SecretaryFlightButton> createState() => _SecretaryFlightButtonState();
}

class _SecretaryFlightButtonState extends State<SecretaryFlightButton>
    with SingleTickerProviderStateMixin {
  SecretaryService get _service => widget.service ?? SecretaryService.instance;

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  final _stylus = _StylusWatcher();
  Set<String> _knownNotes = {};
  String? _banner;
  Timer? _bannerTimer;
  Timer? _loginTimer;
  bool _panelOpen = false;

  @override
  void initState() {
    super.initState();
    // 開いた時点にある声かけは「新しい」ではない。
    _knownNotes = {for (final n in _service.notesToday()) n.id};
    _service.addListener(_onChanged);
  }

  @override
  void dispose() {
    _service.removeListener(_onChanged);
    _bannerTimer?.cancel();
    _loginTimer?.cancel();
    _pulse.dispose();
    _stylus.dispose();
    super.dispose();
  }

  /// 最後に送った自分の発言が、返事待ちか。
  bool get _thinking {
    final all = _service.conversation();
    if (all.isEmpty || !all.last.isUser) return false;
    return _service.deliveryOf(all.last, all: all) ==
        SecretaryDelivery.thinking;
  }

  /// ログインの承認が切れる時刻に、表示を消すために描き直す。
  void _scheduleLoginExpiry() {
    _loginTimer?.cancel();
    final logins = _service.pendingLogins();
    if (logins.isEmpty) return;
    final left = SecretaryApproval.loginWindow -
        _service.clock().difference(logins.first.at);
    _loginTimer = Timer(left + const Duration(seconds: 1), () {
      if (mounted) setState(_scheduleLoginExpiry);
    });
  }

  void _onChanged() {
    if (!mounted) return;
    _scheduleLoginExpiry();
    final fresh = [
      for (final n in _service.notesToday())
        if (!_knownNotes.contains(n.id)) n,
    ];
    if (fresh.isNotEmpty) {
      _knownNotes.addAll(fresh.map((n) => n.id));
      // パネルを開いている間は、パネルに出るので1行は出さない。
      if (!_panelOpen) {
        final n = fresh.first; // notesToday は新しい順
        _banner = n.title.isEmpty ? n.body : n.title;
        _bannerTimer?.cancel();
        _bannerTimer = Timer(SecretaryFlightButton.bannerDuration, () {
          if (mounted) setState(() => _banner = null);
        });
      }
    }
    if (_thinking) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else if (_pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
    setState(() {});
  }

  Future<void> _open(BuildContext buttonContext) async {
    // ペンで書いている最中(手のひらが当たった等)は開かない。
    if (_stylus.active || _panelOpen) return;
    final host = widget.hostContext?.call() ?? buttonContext;
    final anchor = globalRectOf(buttonContext);
    setState(() {
      _panelOpen = true;
      _banner = null;
    });
    _bannerTimer?.cancel();
    await SecretaryPanel.show(
      host,
      anchor: anchor,
      api: widget.api,
      service: _service,
    );
    if (mounted) setState(() => _panelOpen = false);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _service,
      builder: (context, _) {
        final badge = _service.badgeCount;
        final login = _service.pendingLogins().isNotEmpty;
        final banner = login ? 'ログインの承認待ち' : _banner;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOut,
              child: banner == null
                  ? const SizedBox.shrink(key: ValueKey('secretary-banner-off'))
                  : Padding(
                      key: ValueKey(
                        login ? 'secretary-login-banner' : 'secretary-banner',
                      ),
                      padding: const EdgeInsets.only(right: 10),
                      child: IgnorePointer(
                        child: LiquidGlass(
                          borderRadius: 18,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 260),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              child: Text(
                                banner,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: AppleDesign.label(context),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            Tooltip(
              message: '秘書',
              child: Builder(
                builder: (buttonContext) => Pressable(
                  onTap: () => _open(buttonContext),
                  hoverScale: 1.05,
                  pressScale: 0.94,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      LiquidGlass(
                        borderRadius: 28,
                        child: SizedBox(
                          width: 56,
                          height: 56,
                          child: AnimatedBuilder(
                            animation: _pulse,
                            builder: (context, child) => Opacity(
                              key: const ValueKey('secretary-icon'),
                              opacity: 1 - 0.45 * _pulse.value,
                              child: child,
                            ),
                            child: Icon(
                              LucideIcons.messageCircle300,
                              size: 24,
                              color: AppleDesign.label(context),
                            ),
                          ),
                        ),
                      ),
                      if (badge > 0)
                        Positioned(
                          top: -2,
                          right: -2,
                          child: Container(
                            key: const ValueKey('secretary-badge'),
                            constraints: const BoxConstraints(
                              minWidth: 20,
                              minHeight: 20,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppleDesign.red,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              badge > 99 ? '99+' : '$badge',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 右下から出る小さな秘書のパネル: 最新の声かけ・会話の直近・入力欄。
/// 開いている間だけ、秘書の返事を10秒ごとに読み直す。
class SecretaryPanel extends StatefulWidget {
  const SecretaryPanel({super.key, this.api, this.service, this.onOpenAll});

  final HomeSyncApi? api;
  final SecretaryService? service;

  /// 「全部を開く」。
  final VoidCallback? onOpenAll;

  static Future<void> show(
    BuildContext context, {
    required Rect anchor,
    HomeSyncApi? api,
    SecretaryService? service,
  }) {
    var openAll = false;
    return showGlassPopover<void>(
      context: context,
      anchor: anchor,
      side: AxisDirection.up,
      width: 340,
      fitAnchor: true,
      builder: (popoverContext) => SecretaryPanel(
        api: api,
        service: service,
        onOpenAll: () {
          openAll = true;
          Navigator.of(popoverContext).pop();
        },
      ),
    ).then((_) async {
      if (!openAll || !context.mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SecretaryScreen(api: api)),
      );
    });
  }

  @override
  State<SecretaryPanel> createState() => _SecretaryPanelState();
}

class _SecretaryPanelState extends State<SecretaryPanel> {
  SecretaryService get _service => widget.service ?? SecretaryService.instance;

  final _controller = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.api != null) _service.bindApi(widget.api);
    // 開いている間だけ10秒ごとに読み直す。
    _service.startWatching();
    // 見えている声かけは、見たことにする(印を消す)。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _service.markNotesSeen();
    });
    _service.addListener(_markSeen);
  }

  @override
  void dispose() {
    _service.removeListener(_markSeen);
    _service.stopWatching();
    _controller.dispose();
    super.dispose();
  }

  void _markSeen() {
    if (_service.unreadNotes.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _service.markNotesSeen();
    });
  }

  String get _device {
    if (defaultTargetPlatform == TargetPlatform.macOS) return 'mac';
    return MediaQuery.sizeOf(context).shortestSide >= 600 ? 'ipad' : 'iphone';
  }

  Future<void> _send() async {
    final text = _controller.text;
    if (text.trim().isEmpty) return;
    _controller.clear();
    await _service.send(text, device: _device);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: _service,
      builder: (context, _) {
        final notes = _service.notesToday().take(3).toList();
        final all = _service.conversation();
        final recent = all.length > 4 ? all.sublist(all.length - 4) : all;
        final logins = _service.pendingLogins();
        final approvals = [
          for (final a in _service.pendingApprovals())
            if (!a.isConnectorLogin) a,
        ].length;
        final reportBad = _service.report()?.badSections ?? const [];
        final did = _service.undoItems();
        final lastDid = did.isEmpty ? null : did.first;
        final last = all.isEmpty ? null : all.last;
        final thinking = last != null &&
            last.isUser &&
            _service.deliveryOf(last, all: all) == SecretaryDelivery.thinking;
        // 画面が狭く中身が多いときは、上の部分(報告・やったこと・会話)だけがスクロールし、
        // 入力欄と「全部を開く」は下に残る。
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  key: const ValueKey('secretary-panel-scroll'),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child:
                                Text('秘書', style: theme.textTheme.titleMedium),
                          ),
                          if (thinking)
                            Row(
                              key: const ValueKey('secretary-thinking'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox.square(
                                  dimension: 12,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 1.5),
                                ),
                                const SizedBox(width: 6),
                                Text('考え中…',
                                    style: AppleDesign.caption(context)),
                              ],
                            ),
                        ],
                      ),
                      for (final l in logins) ...[
                        const SizedBox(height: 8),
                        SecretaryLoginCard(service: _service, approval: l),
                      ],
                      if (approvals > 0) ...[
                        const SizedBox(height: 6),
                        Text(
                          '承認待ち $approvals 件(「全部を開く」で確認)',
                          key: const ValueKey('secretary-approvals'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: AppleDesign.red,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      if (reportBad.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        GestureDetector(
                          key: const ValueKey('panel-report-alert'),
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onOpenAll,
                          child: Text(
                            '報告: ${reportBad.map((s) => s.title).join('・')} に問題',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: AppleDesign.red,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      if (lastDid != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          key: const ValueKey('panel-did'),
                          padding: const EdgeInsets.fromLTRB(10, 8, 6, 6),
                          decoration: BoxDecoration(
                            color: AppleDesign.label(context)
                                .withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    secretaryUndoIcon(lastDid.kind),
                                    size: 15,
                                    color: AppleDesign.tint(context),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      'やったこと: ${lastDid.title}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: SecretaryUndoControl(
                                  key: ValueKey('panel-undo-${lastDid.id}'),
                                  service: _service,
                                  undoId: lastDid.id,
                                  title: lastDid.title,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (notes.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        for (final n in notes)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Container(
                              key: ValueKey('panel-note-${n.id}'),
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                              decoration: BoxDecoration(
                                color: secretaryLevelColor(
                                  context,
                                  n.level,
                                ).withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    n.title.isEmpty ? n.body : n.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (n.title.isNotEmpty && n.body.isNotEmpty)
                                    Text(
                                      n.body,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color:
                                            AppleDesign.secondaryLabel(context),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                      ],
                      if (recent.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        for (final m in recent)
                          Align(
                            alignment: m.isUser
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                              key: ValueKey('panel-msg-${m.id}'),
                              margin: const EdgeInsets.only(bottom: 5),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 7,
                              ),
                              constraints: const BoxConstraints(maxWidth: 260),
                              decoration: BoxDecoration(
                                color: m.isUser
                                    ? AppleDesign.accent.withValues(alpha: 0.85)
                                    : AppleDesign.label(context)
                                        .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                m.isVoice ? '音声 ・ ${m.text}' : m.text,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: m.isUser
                                      ? Colors.white
                                      : AppleDesign.label(context),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('secretary-input'),
                controller: _controller,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: '秘書に話しかける',
                  isDense: true,
                  filled: true,
                  fillColor: AppleDesign.label(context).withValues(alpha: 0.06),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(18),
                    borderSide: BorderSide.none,
                  ),
                  suffixIcon: IconButton(
                    key: const ValueKey('secretary-send'),
                    icon: const Icon(LucideIcons.arrowUp300, size: 18),
                    tooltip: '送る',
                    onPressed: _send,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const ValueKey('secretary-open-all'),
                  onPressed: widget.onOpenAll,
                  child: const Text('全部を開く'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
