import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ink/pen_case.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'pen_case_rail.dart';

/// Apple Pencilを握ったときに出る、弧の形のツールパレット(自由ノート風)。
///
/// 左端に「元に戻す・やり直す」、まん中にペンケースのペン(左右にスクロール)、
/// 右端に「暗記マーカー」と「その他」を並べる。内側の細い弧は、選んでいる
/// ペンの色をワンタップで変える色の列。
class PencilArcPalette extends StatefulWidget {
  const PencilArcPalette({
    super.key,
    required this.ctrl,
    required this.onClose,
    required this.onMore,
    required this.onPenSettings,
  });

  final DocumentController ctrl;
  final VoidCallback onClose;

  /// 選んでいるペンをもう一度押したとき: サイドのペンケースと同じ設定を開く。
  final void Function(String slotId, Rect anchor) onPenSettings;

  /// 「…」: そのほかのツール。押した位置を渡す。
  final void Function(Rect anchor) onMore;

  /// ペンを選んだあと、上がるのを見せてから閉じるまでの時間。
  static const closeDelay = Duration(milliseconds: 1300);

  /// 円弧の中心から帯の中心までの半径と、帯の太さ。
  static const radius = 185.0;

  /// なぞってスクロールが始まるまでの動きの幅(pt)。Pencilのタップで先がぶれても
  /// ボタンが押せるよう、ふつう(約18pt)より広くする。
  static const dragSlop = 56.0;
  static const band = 54.0;

  /// 内側の色の列の半径と太さ。
  static const colorRadius = 136.0;
  static const colorBand = 34.0;

  /// 帯の両端の角度(度、数学の向き: 右が0°、上が90°)。
  static const startDeg = 167.0;
  static const endDeg = 63.0;

  /// パレット全体の大きさと、その中での円弧の中心。
  static const size = Size(324, 210);
  static const center = Offset(213, 218);

  static Offset pointAt(double deg, [double r = radius]) {
    final t = deg * math.pi / 180;
    return center + Offset(math.cos(t), -math.sin(t)) * r;
  }

  @override
  State<PencilArcPalette> createState() => _PencilArcPaletteState();
}

class _PencilArcPaletteState extends State<PencilArcPalette> {
  static const _step = 11.0;
  static const _scrollFrom = 139.0;
  static const _scrollTo = 88.0;

  /// ペンの列のスクロール量(度)。
  double _scroll = 0;

  /// 色の列(内側の弧)の並びとスクロール量(度)。
  static const _colorStep = 11.5;
  static const _colorFrom = 160.0;
  static const _colorTo = 68.0;
  double _colorScroll = 0;

  /// いまのドラッグが色の列を動かしているか(内側から始めたドラッグ)。
  bool _draggingColors = false;

  DocumentController get ctrl => widget.ctrl;

  Timer? _closeTimer;

  void _scheduleClose() {
    _closeTimer?.cancel();
    _closeTimer = Timer(PencilArcPalette.closeDelay, widget.onClose);
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  double get _maxScroll => math.max(
      0, (ctrl.barSlotIndices.length - 1) * _step - (_scrollFrom - _scrollTo));

  /// 色を変えられるペンを選んでいるときだけ、色の列を出す。
  PenSlot? get _colorSlot {
    final slot = ctrl.activeSlot;
    return slot != null && slot.type.hasColor ? slot : null;
  }

  List<int> get _colors => [
        for (final c in penCasePalette)
          if (c != 0xFFFFFFFF) c,
        ...ctrl.customColors,
      ];

  double get _maxColorScroll =>
      math.max(0, (_colors.length - 1) * _colorStep - (_colorFrom - _colorTo));

  @override
  void initState() {
    super.initState();
    // 選んでいるペンが見える位置から始める。
    final active =
        math.max(0, ctrl.barSlotIndices.indexOf(ctrl.activeSlotIndex ?? -1));
    final visible = (_scrollFrom - _scrollTo) / _step;
    _scroll = ((active - visible / 2) * _step).clamp(0.0, _maxScroll);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) => SizedBox.fromSize(
        size: PencilArcPalette.size,
        // Pencilでタップしたときに先が少し横に動いただけでスクロールにならないよう、
        // このメニューの中だけ、なぞりと見なすまでの幅を広げる(ふつうは約18pt)。
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            gestureSettings: const DeviceGestureSettings(
                touchSlop: PencilArcPalette.dragSlop),
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (d) {
              // スクロールしている間は閉じない。
              if (_closeTimer?.isActive ?? false) _scheduleClose();
              final r = (d.localPosition - PencilArcPalette.center).distance;
              _draggingColors = _colorSlot != null &&
                  r <
                      (PencilArcPalette.radius + PencilArcPalette.colorRadius) /
                          2;
            },
            onHorizontalDragUpdate: (d) => setState(() {
              if (_draggingColors) {
                _colorScroll = (_colorScroll -
                        d.delta.dx /
                            PencilArcPalette.colorRadius *
                            180 /
                            math.pi)
                    .clamp(0.0, _maxColorScroll);
              } else {
                _scroll = (_scroll -
                        d.delta.dx / PencilArcPalette.radius * 180 / math.pi)
                    .clamp(0.0, _maxScroll);
              }
            }),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(child: _background(context)),
                if (_colorSlot != null) ..._colorRow(context, _colorSlot!),
                _iconAt(context, 159.5, LucideIcons.undo2300, '元に戻す',
                    ctrl.canUndo ? ctrl.undo : null),
                _iconAt(context, 148.5, LucideIcons.redo2300, 'やり直す',
                    ctrl.canRedo ? ctrl.redo : null),
                // ペンは帯の形で切り抜き、はみ出さないようにする。
                Positioned.fill(
                  child: ClipPath(
                    clipper: _PathClipper(_bandPath()),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        for (var i = 0; i < ctrl.barSlotIndices.length; i++)
                          ..._penAt(i),
                      ],
                    ),
                  ),
                ),
                _iconAt(
                  context,
                  78,
                  LucideIcons.stickyNote300,
                  '暗記マーカー',
                  () {
                    ctrl.setTool(EditorTool.sticker);
                    widget.onClose();
                  },
                  selected: ctrl.tool == EditorTool.sticker,
                ),
                _moreButton(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _background(BuildContext context) {
    final path = _colorSlot == null
        ? _bandPath()
        : Path.combine(PathOperation.union, _bandPath(), _colorBandPath());
    final dark = AppleDesign.isDark(context);
    return Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(painter: _BandShadowPainter(path)),
        ),
        Positioned.fill(
          child: ClipPath(
            clipper: _PathClipper(path),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(
                  sigmaX: AppleDesign.blurXl, sigmaY: AppleDesign.blurXl),
              child: CustomPaint(
                painter: _BandPainter(
                  path,
                  fill: dark
                      ? AppleDesign.zinc900.withValues(alpha: 0.82)
                      : Colors.white.withValues(alpha: 0.78),
                  border: AppleDesign.hairline(context),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Path _bandPath() => _arcBand(
      PencilArcPalette.radius,
      PencilArcPalette.band / 2,
      PencilArcPalette.startDeg,
      PencilArcPalette.endDeg);

  Path _colorBandPath() => _arcBand(PencilArcPalette.colorRadius,
      PencilArcPalette.colorBand / 2, _colorFrom + 4, _colorTo - 4);

  /// 半径r・太さ2wで、startDegからendDegまでの両端の丸い弧の帯。
  static Path _arcBand(double r, double w, double startDeg, double endDeg) {
    const c = PencilArcPalette.center;
    double rad(double deg) => -deg * math.pi / 180;
    final a1 = rad(startDeg);
    final a2 = rad(endDeg);
    final sweep = a2 - a1;
    final p1 = PencilArcPalette.pointAt(startDeg, r);
    final p2 = PencilArcPalette.pointAt(endDeg, r);
    return Path()
      ..moveTo(c.dx + math.cos(a1) * (r + w), c.dy + math.sin(a1) * (r + w))
      ..arcTo(Rect.fromCircle(center: c, radius: r + w), a1, sweep, false)
      ..arcTo(Rect.fromCircle(center: p2, radius: w), a2, math.pi, false)
      ..arcTo(Rect.fromCircle(center: c, radius: r - w), a2, -sweep, false)
      ..arcTo(
          Rect.fromCircle(center: p1, radius: w), a1 + math.pi, math.pi, false)
      ..close();
  }

  Widget _iconAt(
    BuildContext context,
    double deg,
    IconData icon,
    String tooltip,
    VoidCallback? onTap, {
    bool selected = false,
  }) {
    final p = PencilArcPalette.pointAt(deg);
    final tint = AppleDesign.tint(context);
    return Positioned(
      left: p.dx - 19,
      top: p.dy - 19,
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Pressable(
            onTap: onTap,
            pressScale: 0.9,
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? tint.withValues(alpha: 0.18) : null,
              ),
              child: Icon(icon,
                  size: 20,
                  color: selected ? tint : AppleDesign.label(context)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _moreButton(BuildContext context) {
    final p = PencilArcPalette.pointAt(68);
    return Positioned(
      left: p.dx - 19,
      top: p.dy - 19,
      child: Builder(
        builder: (buttonContext) => Tooltip(
          message: 'その他',
          child: Pressable(
            onTap: () => widget.onMore(_rectOf(buttonContext)),
            pressScale: 0.9,
            child: SizedBox(
              width: 38,
              height: 38,
              child: Icon(LucideIcons.ellipsis300,
                  size: 20, color: AppleDesign.label(context)),
            ),
          ),
        ),
      ),
    );
  }

  /// パレット全体の位置(画面座標)。設定パネルの出る位置に使う。
  Rect _paletteRect() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return Rect.zero;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// 内側の弧に並べる色。押すと選んでいるペンの色を変えて閉じる。
  List<Widget> _colorRow(BuildContext context, PenSlot slot) {
    final colors = _colors;
    final index = ctrl.activeSlotIndex;
    return [
      for (var i = 0; i < colors.length; i++)
        if (_colorDot(context, slot, colors[i], i, index) case final w?) w,
    ];
  }

  Widget? _colorDot(
      BuildContext context, PenSlot slot, int color, int i, int? slotIndex) {
    final deg = _colorFrom - i * _colorStep + _colorScroll;
    if (deg > _colorFrom + 3 || deg < _colorTo - 3) return null;
    // 端を越えてスクロールしたぶんだけ薄くする。
    final edge = math.min(deg - (_colorTo - 3), (_colorFrom + 3) - deg);
    final opacity = (edge / 3).clamp(0.0, 1.0);
    final p = PencilArcPalette.pointAt(deg, PencilArcPalette.colorRadius);
    final selected = slot.color == color;
    const d = 24.0;
    return Positioned(
      left: p.dx - d / 2 - 4,
      top: p.dy - d / 2 - 4,
      child: Opacity(
        opacity: opacity,
        child: Semantics(
          button: true,
          selected: selected,
          label: '色 #${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
          child: GestureDetector(
            key: ValueKey('arc-color-$color'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (slotIndex != null) {
                ctrl.updatePenSlot(slotIndex, slot.copyWith(color: color));
              }
              widget.onClose();
            },
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: d,
                height: d,
                padding: EdgeInsets.all(selected ? 2.5 : 0),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? AppleDesign.label(context)
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(color),
                    border: Border.all(
                        color: Colors.black.withValues(alpha: 0.15),
                        width: 0.6),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Rect _rectOf(BuildContext context) {
    final box = context.findRenderObject() as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  List<Widget> _penAt(int index) {
    final deg = _scrollFrom - index * _step + _scroll;
    if (deg > _scrollFrom + 3 || deg < _scrollTo - 3) return const [];
    final slotIndex = ctrl.barSlotIndices[index];
    final slot = ctrl.penCase[slotIndex];
    final selected = ctrl.activeSlotIndex == slotIndex;
    // 帯の端に近づくほど薄くする。
    final edge = math.min(deg - (_scrollTo - 3), (_scrollFrom + 3) - deg);
    final opacity = (edge / 3).clamp(0.0, 1.0);
    const glyph = Size(40, 19);
    final angle = math.pi - deg * math.pi / 180;
    // 選んだペンは、外側へすっと上がる(少し行き過ぎて戻る)。
    return [
      TweenAnimationBuilder<double>(
        key: ValueKey('arc-pen-${slot.id}'),
        tween: Tween(end: selected ? 1 : 0),
        duration: const Duration(milliseconds: 320),
        curve: Motion.settle,
        builder: (context, t, child) {
          final p = PencilArcPalette.pointAt(
              deg, PencilArcPalette.radius - 1 + 11 * t);
          return Positioned(
            left: p.dx - glyph.width / 2,
            top: p.dy - glyph.height / 2,
            child: Transform.scale(scale: 1 + 0.08 * t, child: child),
          );
        },
        child: Opacity(
          opacity: opacity,
          child: Semantics(
            button: true,
            selected: selected,
            label: slot.type.label,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                // サイドのペンケースと同じく、選んでいるペンをもう一度押すと設定。
                if (selected) {
                  _closeTimer?.cancel();
                  // 詳細設定はメニュー全体の横に出す(メニューに重ならないように)。
                  widget.onPenSettings(slot.id, _paletteRect());
                } else {
                  HapticFeedback.selectionClick();
                  ctrl.selectPenSlot(slotIndex);
                  // 上がるのを見せてから閉じる(その間にもう一度押すと設定)。
                  _scheduleClose();
                }
              },
              child: Transform.rotate(
                angle: angle,
                child: SizedBox.fromSize(
                  size: glyph,
                  // レールと同じ比率のペンを、帯の太さに収まるよう縮めて描く。
                  child: OverflowBox(
                    maxWidth: 56,
                    maxHeight: 28,
                    child: Transform.scale(
                      scale: glyph.width / 56,
                      child: CustomPaint(
                        size: const Size(56, 28),
                        painter: PenGlyphPainter(slot),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }
}

class _PathClipper extends CustomClipper<Path> {
  const _PathClipper(this.path);
  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(_PathClipper old) => false;
}

class _BandPainter extends CustomPainter {
  const _BandPainter(this.path, {required this.fill, required this.border});

  final Path path;
  final Color fill;
  final Color border;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(
      path,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_BandPainter old) =>
      old.fill != fill || old.border != border;
}

/// 帯の下の柔らかい影(shadow-xl相当)。
class _BandShadowPainter extends CustomPainter {
  const _BandShadowPainter(this.path);
  final Path path;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      path.shift(const Offset(0, 10)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
  }

  @override
  bool shouldRepaint(_BandShadowPainter old) => false;
}

/// 「…」から開く、そのほかのツール。
const pencilPaletteMoreTools = [
  (EditorTool.shape, LucideIcons.shapes300, '図形'),
  (EditorTool.text, LucideIcons.type300, 'テキスト'),
  (EditorTool.image, LucideIcons.imagePlus300, '写真・図'),
  (EditorTool.question, LucideIcons.circleHelp300, 'あとで質問'),
];

/// ペンケースのペン以外を選ぶ小さなメニュー。
class PencilMoreMenu extends StatelessWidget {
  const PencilMoreMenu(
      {super.key, required this.ctrl, required this.onPenSettings});

  final DocumentController ctrl;
  final VoidCallback? onPenSettings;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (tool, icon, label) in pencilPaletteMoreTools)
            ListTile(
              dense: true,
              leading: Icon(icon, size: 20),
              title: Text(label),
              selected: ctrl.tool == tool,
              onTap: () {
                ctrl.setTool(tool);
                Navigator.pop(context);
              },
            ),
          if (onPenSettings != null)
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.slidersHorizontal300, size: 20),
              title: const Text('選んでいるペンの設定'),
              onTap: () {
                Navigator.pop(context);
                onPenSettings!();
              },
            ),
        ],
      ),
    );
  }
}
