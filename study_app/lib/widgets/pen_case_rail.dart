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
/// 単語帳・図形補正のアイコン、その下にペンケース、最下部にペンの追加。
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
              _drawModeButton(context),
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
              _RailIcon(
                icon: LucideIcons.wandSparkles300,
                tooltip: ctrl.shapeCorrectionEnabled
                    ? '図形補正: ON(描いて止めると整える)'
                    : '図形補正: OFF',
                selected: ctrl.shapeCorrectionEnabled,
                badge: ctrl.shapeCorrectionEnabled ? 'ON' : null,
                onTap: ctrl.toggleShapeCorrection,
              ),
              const SizedBox(height: 6),
              Flexible(child: _penList(context)),
              _RailIcon(
                icon: LucideIcons.circlePlus300,
                tooltip: 'ペンを追加',
                onTap: () => _showAddMenu(context),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// 描画モードの切り替え。オフにすると指でページを動かせる表示モード。
  Widget _drawModeButton(BuildContext context) {
    final drawing = ctrl.tool != EditorTool.view;
    return _RailIcon(
      icon: LucideIcons.pencil300,
      tooltip: drawing ? '描画モード(タップで表示モード)' : '表示モード(タップで描画モード)',
      selected: drawing,
      filled: drawing,
      onTap: () {
        if (drawing) {
          ctrl.setTool(EditorTool.view);
        } else {
          final active = ctrl.activeSlotIndex;
          final firstInk = ctrl.penCase.indexWhere((s) => s.type.isInk);
          ctrl.selectPenSlot(active ?? (firstInk < 0 ? 0 : firstInk));
        }
      },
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

  Future<void> _showAddMenu(BuildContext context) async {
    final anchor = globalRectOf(context);
    final selected = ctrl.activeSlot;
    final result = await showGlassPopover<Object>(
      context: context,
      anchor: Rect.fromLTWH(anchor.left, anchor.bottom - 40, anchor.width, 40),
      width: 280,
      builder: (context) => _PenTypeMenu(selected: selected),
    );
    if (result is PenType) {
      ctrl.addPenSlot(result);
    } else if (result == _PenTypeMenu.duplicate && selected != null) {
      duplicatePenSlot(ctrl, selected);
    }
  }
}

/// ペンを複製して末尾に足す(追加メニューの「選択中のペン」と、長押しメニューの「複製」)。
void duplicatePenSlot(DocumentController ctrl, PenSlot slot) {
  ctrl.addPenSlot(slot.type);
  final index = ctrl.penCase.length - 1;
  ctrl.updatePenSlot(
    index,
    PenSlot.fromJson({...slot.toJson(), 'id': ctrl.penCase[index].id}),
  );
}

/// ペンケースの縦のペン一覧。ドラッグで並べ替え、長押し(動かさずに離す)・右クリックでメニュー。
class _PenList extends StatefulWidget {
  const _PenList({required this.ctrl});

  final DocumentController ctrl;

  @override
  State<_PenList> createState() => _PenListState();
}

class _PenListState extends State<_PenList> {
  Offset _down = Offset.zero;
  bool _moved = false;

  DocumentController get ctrl => widget.ctrl;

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

  void _showMenu(BuildContext itemContext, PenSlot slot, Offset at) {
    showItemContextMenu(
      itemContext,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '設定を開く',
          icon: LucideIcons.slidersHorizontal300,
          onTap: () => _openSettings(itemContext, slot),
        ),
        ContextMenuItem(
          label: '複製',
          icon: LucideIcons.copy300,
          onTap: () => duplicatePenSlot(ctrl, slot),
        ),
        if (ctrl.penCase.length > 1)
          ContextMenuItem(
            label: '削除',
            icon: LucideIcons.trash2300,
            destructive: true,
            dividerBefore: true,
            onTap: () {
              final index = ctrl.penCase.indexWhere((s) => s.id == slot.id);
              if (index < 0) return;
              ctrl.removePenSlot(index);
              showUndoSnackBar(itemContext, '${slot.type.label}を削除しました', () {
                // 同じ ID・同じ設定で、元の位置へ戻す。
                ctrl.addPenSlot(slot.type);
                final last = ctrl.penCase.length - 1;
                ctrl.updatePenSlot(last, slot);
                ctrl.movePenSlot(last, index);
              });
            },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = ctrl.activeSlotIndex;
    return ReorderableListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 4),
      buildDefaultDragHandles: false,
      itemCount: ctrl.penCase.length,
      onReorderStart: (_) => _moved = false,
      onReorderItem: (from, to) {
        _moved = true;
        ctrl.movePenSlot(from, to);
      },
      onReorderEnd: (index) {
        // 長押しして動かさずに離したときはメニュー(iOS 16 以降と同じ)。
        Future.microtask(() {
          if (!context.mounted) return;
          if (_moved) return;
          if (index < 0 || index >= ctrl.penCase.length) return;
          final slot = ctrl.penCase[index];
          _showMenu(context, slot, _down);
        });
      },
      proxyDecorator: (child, _, __) =>
          Material(type: MaterialType.transparency, child: child),
      itemBuilder: (context, index) {
        final slot = ctrl.penCase[index];
        return ReorderableDelayedDragStartListener(
          key: ValueKey(slot.id),
          index: index,
          child: Builder(
            builder: (itemContext) => Listener(
              onPointerDown: (e) => _down = e.position,
              child: SecondaryClickRegion(
                onMenu: (at) => _showMenu(itemContext, slot, at),
                child: _PenSlotTile(
                  slot: slot,
                  selected: active == index,
                  onTap: () {
                    if (active == index) {
                      PenSlotPanel.show(
                        itemContext,
                        ctrl: ctrl,
                        slotId: slot.id,
                        anchor: globalRectOf(itemContext),
                      );
                    } else {
                      ctrl.selectPenSlot(index);
                    }
                  },
                ),
              ),
            ),
          ),
        );
      },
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

/// 「タイプ」の一覧と「その他: 選択中のペン」(複製)の追加メニュー。
class _PenTypeMenu extends StatelessWidget {
  const _PenTypeMenu({required this.selected});

  final PenSlot? selected;
  static const duplicate = 'duplicate';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget item(IconData icon, String label, Object value) => Pressable(
          onTap: () => Navigator.pop(context, value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
            child: Row(
              children: [
                Icon(icon, size: 22, color: AppleDesign.label(context)),
                const SizedBox(width: 14),
                Text(label, style: theme.textTheme.bodyLarge),
              ],
            ),
          ),
        );
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
            child: Text('タイプ', style: caption),
          ),
          for (final type in PenType.selectable)
            item(penTypeIcon(type), type.label, type),
          const Divider(height: 20, indent: 18, endIndent: 18),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
            child: Text('その他', style: caption),
          ),
          if (selected != null)
            Pressable(
              onTap: () => Navigator.pop(context, duplicate),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                child: Text('選択中のペン', style: theme.textTheme.bodyLarge),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
              child: Text(
                '選択中のペン',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.disabledColor,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RailIcon extends StatelessWidget {
  const _RailIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.selected = false,
    this.filled = false,
    this.badge,
    this.onSettings,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  /// 長押し・右クリックで呼ぶ(そのツールを選んで設定を開く)。
  final VoidCallback? onSettings;
  final bool selected;

  /// 選択中に青い丸で塗る(描画モードのボタン)。
  final bool filled;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final accent = AppleDesign.tint(context);
    final color = selected
        ? (filled ? Colors.white : accent)
        : AppleDesign.label(context);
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
                        ? (filled ? accent : accent.withValues(alpha: 0.16))
                        : Colors.transparent,
                  ),
                  child: Icon(icon, size: 22, color: color),
                ),
                if (badge != null)
                  Positioned(
                    right: 0,
                    bottom: 2,
                    child: Text(
                      badge!,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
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
    required this.slot,
    required this.selected,
    required this.onTap,
  });

  final PenSlot slot;
  final bool selected;
  final VoidCallback onTap;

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
            offset: Offset(selected ? -0.22 : 0.08, 0),
            child: CustomPaint(
              painter: PenGlyphPainter(slot),
              size: const Size(PenCaseRail.width, 44),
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
