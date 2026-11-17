import 'dart:async';

import 'package:flutter/material.dart';

import '../data/app_boxes.dart';
import '../ink/pen_case.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'color_picker_sheet.dart';
import 'liquid_glass.dart';

/// 選んでいるペンの色・太さの「よく使う」プリセットの保存(ペンの種類ごと)。
class PenPresets {
  PenPresets._();

  static const _key = 'penPresets';
  static const colorCount = 4;
  static const widthCount = 3;

  static List<int> defaultColors(PenType type) => switch (type) {
        PenType.highlighter => const [
            0xFFFFEB3B,
            0xFFFF80AB,
            0xFF9CCC65,
            0xFF4FC3F7,
          ],
        PenType.laser => const [0xFFFF3B30, 0xFF34C759, 0xFF1A73E8, 0xFFFFEB3B],
        PenType.pencil => const [
            0xFF5F6368,
            0xFF202124,
            0xFF1A73E8,
            0xFFE53935
          ],
        _ => const [0xFF202124, 0xFF1A73E8, 0xFFE53935, 0xFF2E7D32],
      };

  static List<double> defaultWidths(PenType type) => switch (type) {
        PenType.highlighter => const [5.0, 8.0, 14.0],
        PenType.eraser => const [4.0, 7.0, 14.0],
        PenType.laser => const [2.0, 3.0, 6.0],
        PenType.art => const [1.2, 2.2, 4.0],
        PenType.pencil => const [0.8, 1.6, 3.0],
        _ => const [0.8, 1.4, 2.6],
      };

  static Map<String, dynamic> _all() {
    final raw = AppBoxes.maybe('settings')?.get(_key);
    return raw is Map ? Map<String, dynamic>.from(raw) : {};
  }

  static List<int> colors(PenType type) {
    final saved = _all()[type.name];
    final list = saved is Map ? saved['colors'] : null;
    if (list is List && list.length == colorCount) {
      return [for (final c in list) (c as num).toInt()];
    }
    return [...defaultColors(type)];
  }

  static List<double> widths(PenType type) {
    final saved = _all()[type.name];
    final list = saved is Map ? saved['widths'] : null;
    if (list is List && list.length == widthCount) {
      return [for (final w in list) (w as num).toDouble()];
    }
    return [...defaultWidths(type)];
  }

  static void _save(PenType type, List<int> colors, List<double> widths) {
    final all = _all();
    all[type.name] = {'colors': colors, 'widths': widths};
    unawaited(AppBoxes.maybe('settings')?.put(_key, all));
  }

  static void setColor(PenType type, int index, int color) {
    final c = colors(type);
    c[index] = color;
    _save(type, c, widths(type));
  }

  static void setWidth(PenType type, int index, double width) {
    final w = widths(type);
    w[index] = width;
    _save(type, colors(type), w);
  }
}

/// 選んでいるペンの色3〜4色・太さ3つを、レールのすぐ横に常に出す(Goodnotesと同じ。1タップで切り替え)。
/// 選んでいる色(太さ)をもう一度タップする・長押しすると、その枠を編集できる。
class PenPresetStrip extends StatefulWidget {
  const PenPresetStrip(
      {super.key, required this.ctrl, this.railOnLeft = false});

  final DocumentController ctrl;
  final bool railOnLeft;

  @override
  State<PenPresetStrip> createState() => _PenPresetStripState();
}

class _PenPresetStripState extends State<PenPresetStrip> {
  DocumentController get ctrl => widget.ctrl;

  void _apply(PenSlot slot) {
    final i = ctrl.activeSlotIndex;
    if (i != null) ctrl.updatePenSlot(i, slot);
  }

  Future<void> _editColor(PenSlot slot, int index) async {
    final picked = await showColorPicker(context,
        initial: PenPresets.colors(slot.type)[index]);
    if (picked == null || !mounted) return;
    PenPresets.setColor(slot.type, index, picked);
    _apply(slot.copyWith(color: picked));
    setState(() {});
  }

  Future<void> _editWidth(PenSlot slot, int index, Rect anchor) async {
    var value = slot.size;
    await showGlassPopover<void>(
      context: context,
      anchor: anchor,
      side: widget.railOnLeft ? AxisDirection.right : AxisDirection.left,
      width: 240,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('太さ ${value.toStringAsFixed(1)}',
                  style: AppleDesign.caption(context)),
              Slider(
                key: const ValueKey('preset-width-slider'),
                value: value.clamp(PenSlot.minSize, PenSlot.maxSize),
                min: PenSlot.minSize,
                max: PenSlot.maxSize,
                onChanged: (v) {
                  final rounded = (v * 10).round() / 10;
                  setLocal(() => value = rounded);
                  PenPresets.setWidth(slot.type, index, rounded);
                  _apply(slot.copyWith(size: rounded));
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) {
        final slot = ctrl.activeSlot;
        if (slot == null || slot.type == PenType.lasso) {
          return const SizedBox.shrink();
        }
        final colors = PenPresets.colors(slot.type);
        final widths = PenPresets.widths(slot.type);
        return LiquidGlass(
          borderRadius: 24,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
            child: Column(
              key: const ValueKey('pen-preset-strip'),
              mainAxisSize: MainAxisSize.min,
              children: [
                if (slot.type.hasColor)
                  for (final (i, color) in colors.indexed)
                    _ColorPreset(
                      key: ValueKey('preset-color-$i'),
                      color: color,
                      selected: slot.color == color,
                      onTap: () => slot.color == color
                          ? _editColor(slot, i)
                          : _apply(slot.copyWith(color: color)),
                      onLongPress: () => _editColor(slot, i),
                    ),
                if (slot.type.hasColor && slot.type.hasSize)
                  Container(
                    width: 20,
                    height: 1,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    color: AppleDesign.hairline(context),
                  ),
                if (slot.type.hasSize)
                  for (final (i, w) in widths.indexed)
                    _WidthPreset(
                      key: ValueKey('preset-width-$i'),
                      width: w,
                      color: slot.type.hasColor
                          ? Color(slot.color)
                          : AppleDesign.label(context),
                      selected: (slot.size - w).abs() < 0.05,
                      onTap: (anchor) => (slot.size - w).abs() < 0.05
                          ? _editWidth(slot, i, anchor)
                          : _apply(slot.copyWith(size: w)),
                      onLongPress: (anchor) => _editWidth(slot, i, anchor),
                    ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ColorPreset extends StatelessWidget {
  const _ColorPreset({
    super.key,
    required this.color,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final int color;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: Motion.medium,
              width: selected ? 28 : 22,
              height: selected ? 28 : 22,
              decoration: BoxDecoration(
                color: Color(color),
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected
                      ? AppleDesign.tint(context)
                      : AppleDesign.hairline(context),
                  width: selected ? 2.5 : 1,
                ),
              ),
            ),
          ),
        ),
      );
}

class _WidthPreset extends StatelessWidget {
  const _WidthPreset({
    super.key,
    required this.width,
    required this.color,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final double width;
  final Color color;
  final bool selected;
  final void Function(Rect anchor) onTap;
  final void Function(Rect anchor) onLongPress;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(globalRectOf(context)),
        onLongPress: () => onLongPress(globalRectOf(context)),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: selected ? 26 : 22,
              height: width.clamp(2.0, 16.0) + 2,
              decoration: BoxDecoration(
                color: color == Colors.white ? Colors.grey : color,
                borderRadius: BorderRadius.circular(8),
                border: selected
                    ? Border.all(color: AppleDesign.tint(context), width: 2)
                    : null,
              ),
            ),
          ),
        ),
      );
}
