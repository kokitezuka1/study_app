import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ink/pen_case.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'context_menu.dart';
import 'liquid_glass.dart';
import 'pen_slot_panel.dart';

/// 画面右端の縦ツールバー(自由ノートの配置)。
///
/// 上から、描画モード・図形・暗記マーカー・画像・テキスト・あとで質問・
/// 単語帳のアイコン、その下にペンケース、最下部にペンの追加。
class PenCaseRail extends StatelessWidget {
  const PenCaseRail({
    super.key,
    required this.ctrl,
    this.onOpenVocabulary,
    this.onPickImage,
  });

  final DocumentController ctrl;
  final VoidCallback? onOpenVocabulary;

  /// 「写真・図」を押した(選択中にもう一度押した)とき、ボタンの位置を渡して呼ぶ。
  /// 入れ方のメニューを開くのは画面側。
  final void Function(Rect anchor)? onPickImage;

  static const width = 62.0;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) => LiquidGlass(
        borderRadius: width / 2,
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              _toolButton(
                  context, EditorTool.shape, LucideIcons.shapes300, '図形'),
              _toolButton(context, EditorTool.sticker,
                  LucideIcons.stickyNote300, '暗記マーカー'),
              _imageButton(context),
              _toolButton(
                  context, EditorTool.text, LucideIcons.type300, 'テキスト'),
              _toolButton(context, EditorTool.question,
                  LucideIcons.circleHelp300, 'あとで質問'),
              _RailIcon(
                icon: LucideIcons.bookOpen300,
                tooltip: '単語帳',
                onTap: onOpenVocabulary,
              ),
              const SizedBox(height: 6),
              Flexible(child: _penList(context)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolButton(
    BuildContext context,
    EditorTool tool,
    IconData icon,
    String tooltip,
  ) =>
      _RailIcon(
        icon: icon,
        tooltip: tooltip,
        selected: ctrl.tool == tool,
        onTap: () => ctrl.setTool(tool),
        // 長押し・右クリック: 選ばれていなくても、そのツールを選んで設定を出す。
        onSettings: () => ctrl.setTool(tool),
      );

  Widget _imageButton(BuildContext context) => Builder(
        builder: (buttonContext) => _RailIcon(
          icon: LucideIcons.imagePlus300,
          tooltip: '写真・図',
          selected: ctrl.tool == EditorTool.image,
          onTap: () {
            ctrl.setTool(EditorTool.image);
            onPickImage?.call(globalRectOf(buttonContext));
          },
        ),
      );

  Widget _penList(BuildContext context) => _PenList(ctrl: ctrl);
}

/// バーに並べるペンケースの枠(ペン1・ペン2・消しゴム・投げ縄)。
/// 3本目以降のペンと蛍光ペンは、ペンケースに残したままバーには出さない
/// (ペンは2本に固定。追加・並べ替え・削除はしない)。
/// 長押し・右クリックで設定を開く。
class _PenList extends StatelessWidget {
  const _PenList({required this.ctrl});

  final DocumentController ctrl;

  void _openSettings(BuildContext itemContext, PenSlot slot) {
    final index = ctrl.penCase.indexWhere((s) => s.id == slot.id);
    if (index < 0) return;
    if (ctrl.activeSlotIndex != index) ctrl.selectPenSlot(index);
    PenSlotPanel.show(
      itemContext,
      ctrl: ctrl,
      slotId: slot.id,
      anchor: globalRectOf(itemContext),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = ctrl.activeSlotIndex;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final index in ctrl.barSlotIndices)
            Builder(
              builder: (itemContext) {
                final slot = ctrl.penCase[index];
                return SecondaryClickRegion(
                  key: ValueKey(slot.id),
                  onMenu: (_) => _openSettings(itemContext, slot),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onLongPress: () => _openSettings(itemContext, slot),
                    child: _PenSlotTile(
                      mirrored: ctrl.railOnLeft,
                      slot: slot,
                      selected: active == index,
                      onTap: () {
                        if (active == index) {
                          _openSettings(itemContext, slot);
                        } else {
                          ctrl.selectPenSlot(index);
                        }
                      },
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// ペンの種類ごとのアイコン(追加メニュー用)。
IconData penTypeIcon(PenType type) => switch (type) {
      PenType.flow => LucideIcons.penTool300,
      PenType.art => LucideIcons.brush300,
      PenType.pen => LucideIcons.pen300,
      PenType.ball => LucideIcons.penLine300,
      PenType.line => LucideIcons.pencilRuler300,
      PenType.pencil => LucideIcons.pencil300,
      PenType.highlighter => LucideIcons.highlighter300,
      PenType.eraser => LucideIcons.eraser300,
      PenType.lasso => LucideIcons.lasso300,
      PenType.laser => LucideIcons.zap300,
    };

class _RailIcon extends StatelessWidget {
  const _RailIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.selected = false,
    this.onSettings,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  /// 長押し・右クリックで呼ぶ(そのツールを選んで設定を開く)。
  final VoidCallback? onSettings;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final accent = AppleDesign.tint(context);
    final color = selected ? accent : AppleDesign.label(context);
    return Tooltip(
      message: tooltip,
      child: Pressable(
        onTap: onTap,
        onContextMenu: onSettings == null ? null : (_) => onSettings!(),
        hoverScale: 1.06,
        pressScale: 0.94,
        child: SizedBox(
          width: 50,
          height: 46,
          child: Center(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: Motion.fast,
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? accent.withValues(alpha: 0.16)
                        : Colors.transparent,
                  ),
                  child: Icon(icon, size: 22, color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// ペンケースの1本。選ぶと左へ少し飛び出す。
class _PenSlotTile extends StatelessWidget {
  const _PenSlotTile({
    this.mirrored = false,
    required this.slot,
    required this.selected,
    required this.onTap,
  });

  final PenSlot slot;
  final bool selected;
  final VoidCallback onTap;

  /// レールが左のとき、ペンの絵を左右反転して右向きにし、選ぶと右へ出る。
  final bool mirrored;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '${slot.type.label}${selected ? '(選択中・タップで設定)' : ''}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: AnimatedSlide(
            duration: Motion.fast,
            curve: Motion.enter,
            offset: Offset((selected ? -0.22 : 0.08) * (mirrored ? -1 : 1), 0),
            child: Transform.flip(
              flipX: mirrored,
              child: CustomPaint(
                painter: PenGlyphPainter(slot),
                size: const Size(PenCaseRail.width, 44),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 左を向いたペンの絵。種類ごとにペン先の形を変え、色は軸の帯とペン先に出す。
class PenGlyphPainter extends CustomPainter {
  PenGlyphPainter(this.slot);

  final PenSlot slot;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final ink = Color(slot.color == 0xFFFFFFFF ? 0xFFE8E8E8 : slot.color);
    const bodyStart = 22.0;
    final bodyRect = RRect.fromRectAndCorners(
      Rect.fromLTRB(bodyStart, cy - 7, size.width + 8, cy + 7),
      topLeft: const Radius.circular(3),
      bottomLeft: const Radius.circular(3),
    );
    canvas.drawRRect(
      bodyRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF4A4A4E), Color(0xFF1C1C1E)],
        ).createShader(bodyRect.outerRect),
    );
    if (slot.type.hasColor) {
      canvas.drawRect(
        Rect.fromLTWH(bodyStart + 18, cy - 7, 4, 14),
        Paint()..color = ink,
      );
    }

    final metal = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFF2F2F2), Color(0xFF9E9EA3)],
      ).createShader(Rect.fromLTWH(0, cy - 7, bodyStart, 14));

    switch (slot.type) {
      case PenType.flow:
      case PenType.pen:
      case PenType.art:
        final nib = Path()
          ..moveTo(bodyStart, cy - 6)
          ..lineTo(bodyStart, cy + 6)
          ..lineTo(7, cy + 1.6)
          ..lineTo(2, cy)
          ..lineTo(7, cy - 1.6)
          ..close();
        canvas.drawPath(nib, metal);
        canvas.drawLine(
            Offset(bodyStart - 2, cy),
            Offset(8, cy),
            Paint()
              ..color = const Color(0xFF6E6E73)
              ..strokeWidth = 0.8);
        canvas.drawCircle(Offset(3.5, cy), 1.8, Paint()..color = ink);
      case PenType.ball:
      case PenType.line:
        final cone = Path()
          ..moveTo(bodyStart, cy - 6)
          ..lineTo(bodyStart, cy + 6)
          ..lineTo(7, cy + 1.4)
          ..lineTo(7, cy - 1.4)
          ..close();
        canvas.drawPath(cone, metal);
        final tip = Path()
          ..moveTo(7.5, cy - 1.6)
          ..lineTo(7.5, cy + 1.6)
          ..lineTo(2, cy)
          ..close();
        canvas.drawPath(tip, Paint()..color = ink);
      case PenType.pencil:
        final wood = Path()
          ..moveTo(bodyStart, cy - 6)
          ..lineTo(bodyStart, cy + 6)
          ..lineTo(8, cy + 2)
          ..lineTo(8, cy - 2)
          ..close();
        canvas.drawPath(wood, Paint()..color = const Color(0xFFE6C79C));
        final lead = Path()
          ..moveTo(8.5, cy - 2.2)
          ..lineTo(8.5, cy + 2.2)
          ..lineTo(2, cy)
          ..close();
        canvas.drawPath(lead, Paint()..color = ink);
      case PenType.highlighter:
        final chisel = Path()
          ..moveTo(bodyStart, cy - 6)
          ..lineTo(bodyStart, cy + 6)
          ..lineTo(5, cy + 5)
          ..lineTo(2, cy - 5)
          ..close();
        canvas.drawPath(chisel, Paint()..color = ink);
      case PenType.eraser:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(2, cy - 7, bodyStart + 2, cy + 7),
            const Radius.circular(3),
          ),
          Paint()..color = const Color(0xFFF28B82),
        );
      case PenType.lasso:
        final loop = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4;
        canvas.drawPath(
          Path()..addOval(Rect.fromCircle(center: Offset(11, cy), radius: 6)),
          loop,
        );
        canvas.drawLine(Offset(bodyStart, cy), Offset(17, cy), loop);
      case PenType.laser:
        canvas.drawCircle(
          Offset(8, cy),
          6,
          Paint()
            ..color = ink.withValues(alpha: 0.55)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
        );
        canvas.drawCircle(Offset(8, cy), 2.6, Paint()..color = ink);
        final cone = Path()
          ..moveTo(bodyStart, cy - 6)
          ..lineTo(bodyStart, cy + 6)
          ..lineTo(12, cy + 2)
          ..lineTo(12, cy - 2)
          ..close();
        canvas.drawPath(cone, metal);
    }
  }

  @override
  bool shouldRepaint(PenGlyphPainter old) =>
      old.slot.type != slot.type || old.slot.color != slot.color;
}
