import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ink/ink_geometry.dart';
import '../ink/pen_case.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'context_menu.dart';
import 'color_picker_sheet.dart';
import 'eraser_settings.dart';
import 'lasso_settings.dart';
import 'liquid_glass.dart';

/// ペンケースの1本の設定パネル(自由ノートのペン設定と同じ並び)。
///
/// 上から「リセット|ペン名|高度な設定」、プレビュー、安定性、先端、感度、
/// サイズ、濃度、線の種類、色、取り除く。種類に関係のない項目は出さない。
/// アンカーが画面の左半分なら右へ、右半分なら左へ開く向き(レールの左右どちらでも内側へ開く)。
AxisDirection popoverSideAwayFromEdge(BuildContext context, Rect anchor) =>
    anchor.center.dx < MediaQuery.sizeOf(context).width / 2
        ? AxisDirection.right
        : AxisDirection.left;

class PenSlotPanel extends StatefulWidget {
  const PenSlotPanel({super.key, required this.ctrl, required this.slotId});

  final DocumentController ctrl;
  final String slotId;

  /// レールのペン[anchor]の左([side])に開く。
  static Future<void> show(
    BuildContext context, {
    required DocumentController ctrl,
    required String slotId,
    required Rect anchor,
    AxisDirection? side,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        // 指定がなければ、画面の中央に向かって開く(レールが左なら右へ)。
        side: side ?? popoverSideAwayFromEdge(context, anchor),
        width: 300,
        builder: (_) => PenSlotPanel(ctrl: ctrl, slotId: slotId),
      );

  @override
  State<PenSlotPanel> createState() => _PenSlotPanelState();
}

class _PenSlotPanelState extends State<PenSlotPanel> {
  bool _advanced = false;

  DocumentController get ctrl => widget.ctrl;

  int get _index => ctrl.penCase.indexWhere((s) => s.id == widget.slotId);

  void _update(PenSlot slot) => ctrl.updatePenSlot(_index, slot);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) {
        final index = _index;
        if (index < 0) return const SizedBox.shrink();
        final slot = ctrl.penCase[index];
        final type = slot.type;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(context, slot),
              if (_advanced) _advancedSection(context, slot),
              if (type.hasSensitivity) ...[
                const SizedBox(height: 12),
                _PenPreview(slot: slot),
              ],
              if (type.hasStability)
                _SliderRow(
                  label: '安定性',
                  help: '手ぶれを補正して線を滑らかにします。'
                      '大きいほど、字の揺れや曲線のガタつきが整います。',
                  valueText: '${slot.stability}',
                  value: slot.stability.toDouble(),
                  max: 10,
                  divisions: 10,
                  onChanged: (v) =>
                      _update(slot.copyWith(stability: v.round())),
                ),
              if (type.hasTip)
                _SliderRow(
                  label: '先端',
                  valueText: '${(slot.tip * 100).round()}%',
                  value: slot.tip,
                  onChanged: (v) => _update(slot.copyWith(tip: v)),
                ),
              if (type.hasSensitivity)
                _SliderRow(
                  label: '感度',
                  valueText: '${(slot.sensitivity * 100).round()}%',
                  value: slot.sensitivity,
                  onChanged: (v) => _update(slot.copyWith(sensitivity: v)),
                ),
              if (type.hasSize) _sizeRow(slot),
              if (type == PenType.highlighter)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('直線で引く'),
                  subtitle: const Text('描き終えた線を、始点と終点を結ぶ直線にします'),
                  value: slot.straightLine,
                  onChanged: (v) => _update(slot.copyWith(straightLine: v)),
                ),
              if (type.isInk)
                _SliderRow(
                  label: '濃度',
                  valueText: '${(slot.opacity * 100).round()}%',
                  value: slot.opacity,
                  min: 0.1,
                  onChanged: (v) => _update(slot.copyWith(opacity: v)),
                ),
              if (type.hasPattern) ...[
                const SizedBox(height: 14),
                _patternRow(context, slot),
              ],
              if (type == PenType.eraser) ...[
                const SizedBox(height: 14),
                _eraserMode(context),
              ],
              if (type == PenType.lasso)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: LassoSettings(ctrl: ctrl, showTitle: false),
                ),
              if (type.hasColor) ...[
                const Divider(height: 28),
                _colorSection(context, slot),
              ],
              const SizedBox(height: 8),
              Center(
                child: TextButton.icon(
                  onPressed: ctrl.penCase.length > 1
                      ? () {
                          Navigator.of(context).pop();
                          ctrl.removePenSlot(index);
                        }
                      : null,
                  icon: const Icon(LucideIcons.trash2300, size: 18),
                  label: const Text('取り除く'),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFFF453A),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context, PenSlot slot) {
    final theme = Theme.of(context);
    Widget pill(String text, VoidCallback onTap, {bool selected = false}) =>
        Pressable(
          onTap: onTap,
          hoverScale: 1.03,
          pressScale: 0.97,
          child: AnimatedContainer(
            duration: Motion.medium,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: ShapeDecoration(
              color: selected
                  ? AppleDesign.tint(context).withValues(alpha: 0.16)
                  : AppleDesign.label(context).withValues(alpha: 0.06),
              shape: StadiumBorder(
                side: BorderSide(color: AppleDesign.hairline(context)),
              ),
            ),
            child: Text(
              text,
              style: TextStyle(
                color: AppleDesign.tint(context),
                fontSize: 13,
                fontWeight: FontWeight.w500,
                letterSpacing: AppleDesign.tracking(13),
              ),
            ),
          ),
        );
    return Row(
      children: [
        pill('リセット', () {
          _update(PenSlot.defaults(slot.type, id: slot.id, color: slot.color));
        }),
        Expanded(
          child: Text(
            slot.type.label,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
        ),
        pill('高度な設定', () => setState(() => _advanced = !_advanced),
            selected: _advanced),
      ],
    );
  }

  /// 高度な設定: ペンの種類の変更と、書き込み時の補正。
  Widget _advancedSection(BuildContext context, PenSlot slot) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('ペンの種類', style: theme.textTheme.labelMedium),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final type in PenType.selectable)
                ChoiceChip(
                  label: Text(type.label),
                  selected: slot.type == type,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    final next =
                        PenSlot.defaults(type, id: slot.id, color: slot.color);
                    _update(next);
                    // 種類が変わると対応するツールも変わるので選び直す。
                    ctrl.selectPenSlot(_index);
                  },
                ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('描いて止めると図形に補正'),
            value: ctrl.shapeCorrectionEnabled,
            onChanged: (_) => ctrl.toggleShapeCorrection(),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('丸で囲んで選ぶ'),
            subtitle: const Text('丸を書いたあと、その線を長押しすると中を投げ縄で選びます'),
            value: ctrl.circleToLasso,
            onChanged: (v) => ctrl.setWritingFlag('circleToLasso', v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('こすって消去'),
            subtitle: const Text('塗りつぶすように往復して書くと、その下の線を消します'),
            value: ctrl.scribbleToErase,
            onChanged: ctrl.setScribbleToErase,
          ),
          const Divider(height: 16),
        ],
      ),
    );
  }

  Widget _sizeRow(PenSlot slot) {
    final theme = Theme.of(context);
    void setSize(double v) => _update(slot.copyWith(
          size: ((v * 10).round() / 10)
              .clamp(PenSlot.minSize, PenSlot.maxSize)
              .toDouble(),
        ));
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('サイズ', style: theme.textTheme.bodyLarge)),
              _RoundIconButton(
                icon: LucideIcons.minus300,
                onTap: () => setSize(slot.size - 0.1),
              ),
              SizedBox(
                width: 46,
                child: Text(
                  slot.size.toStringAsFixed(1),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
              ),
              _RoundIconButton(
                icon: LucideIcons.plus300,
                onTap: () => setSize(slot.size + 0.1),
              ),
            ],
          ),
          _GlassSlider(
            value: slot.size,
            min: PenSlot.minSize,
            max: PenSlot.maxSize,
            onChanged: setSize,
          ),
        ],
      ),
    );
  }

  Widget _patternRow(BuildContext context, PenSlot slot) {
    final theme = Theme.of(context);
    return Row(
      children: [
        for (final pattern in InkPattern.values) ...[
          if (pattern != InkPattern.solid) const SizedBox(width: 8),
          Expanded(
            child: Pressable(
              onTap: () => _update(slot.copyWith(pattern: pattern)),
              hoverScale: 1.03,
              pressScale: 0.97,
              child: AnimatedContainer(
                duration: Motion.medium,
                height: 36,
                decoration: ShapeDecoration(
                  color: AppleDesign.label(context).withValues(alpha: 0.06),
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: slot.pattern == pattern
                          ? AppleDesign.tint(context)
                          : AppleDesign.hairline(context),
                      width: slot.pattern == pattern ? 1.6 : 1,
                    ),
                  ),
                ),
                child: CustomPaint(
                  painter: _PatternIconPainter(
                    pattern: pattern,
                    color: slot.pattern == pattern
                        ? AppleDesign.tint(context)
                        : theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _eraserMode(BuildContext context) => EraserSettings(ctrl: ctrl);

  /// 自分で作った色の長押し/右クリックのメニュー。すぐ消さず、「色を編集」か「削除」を選ぶ。
  void _customColorMenu(
      BuildContext context, PenSlot slot, int color, Offset at) {
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '色を編集',
          icon: LucideIcons.pipette300,
          onTap: () async {
            final edited = await showColorPicker(context, initial: color);
            if (edited == null || edited == color) return;
            ctrl.removeCustomColor(color);
            ctrl.addCustomColor(edited);
            if (slot.color == color) _update(slot.copyWith(color: edited));
          },
        ),
        ContextMenuItem(
          label: '削除',
          icon: LucideIcons.trash2300,
          destructive: true,
          dividerBefore: true,
          onTap: () {
            ctrl.removeCustomColor(color);
            showUndoSnackBar(
                context, '色を削除しました', () => ctrl.addCustomColor(color));
          },
        ),
      ],
    );
  }

  Widget _colorSection(BuildContext context, PenSlot slot) {
    final theme = Theme.of(context);
    final colors = [...penCasePalette, ...ctrl.customColors];
    Future<void> pick() async {
      final color = await showColorPicker(context, initial: slot.color);
      if (color == null) return;
      ctrl.addCustomColor(color);
      _update(slot.copyWith(color: color));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('色', style: theme.textTheme.bodyLarge)),
            IconButton(
              tooltip: '色を作る',
              visualDensity: VisualDensity.compact,
              onPressed: pick,
              icon: const _ColorWheelIcon(),
            ),
          ],
        ),
        const SizedBox(height: 6),
        LayoutBuilder(builder: (context, constraints) {
          const perRow = 6;
          final cell = constraints.maxWidth / perRow;
          return Wrap(
            children: [
              for (final color in colors)
                SizedBox(
                  width: cell,
                  height: cell,
                  child: _ColorDot(
                    color: color,
                    selected: slot.color == color,
                    onTap: () => _update(slot.copyWith(color: color)),
                    onMenu: ctrl.customColors.contains(color)
                        ? (at) => _customColorMenu(context, slot, color, at)
                        : null,
                  ),
                ),
              SizedBox(
                width: cell,
                height: cell,
                child: Center(
                  child: _RoundIconButton(
                    icon: LucideIcons.plus300,
                    size: cell * 0.72,
                    onTap: pick,
                  ),
                ),
              ),
            ],
          );
        }),
      ],
    );
  }
}

/// ラベル+値の1行と、その下のスライダー。
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.onChanged,
    this.help,
    this.min = 0,
    this.max = 1,
    this.divisions,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String? help;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(label, style: theme.textTheme.bodyLarge),
              if (help != null) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: help!,
                  triggerMode: TooltipTriggerMode.tap,
                  showDuration: const Duration(seconds: 4),
                  child: Icon(LucideIcons.circleHelp300,
                      size: 16, color: AppleDesign.tint(context)),
                ),
              ],
              const Spacer(),
              Text(valueText, style: theme.textTheme.bodyMedium),
            ],
          ),
          _GlassSlider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// 太い青のトラックに白いピル型のつまみ(自由ノート・iOS風)。
class _GlassSlider extends StatelessWidget {
  const _GlassSlider({
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SliderTheme(
      data: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: AppleDesign.tint(context),
        inactiveTrackColor: theme.colorScheme.onSurface.withValues(alpha: 0.14),
        thumbShape: const _PillThumbShape(),
        overlayShape: SliderComponentShape.noOverlay,
        tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.2),
        activeTickMarkColor: Colors.white.withValues(alpha: 0.5),
        inactiveTickMarkColor:
            theme.colorScheme.onSurface.withValues(alpha: 0.25),
      ),
      child: SizedBox(
        height: 36,
        child: Slider(
          value: value.clamp(min, max).toDouble(),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class _PillThumbShape extends SliderComponentShape {
  const _PillThumbShape();

  static const _size = Size(34, 24);

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => _size;

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final rect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: _size.width, height: _size.height),
      Radius.circular(_size.height / 2),
    );
    final canvas = context.canvas;
    canvas.drawRRect(
      rect.shift(const Offset(0, 1.5)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawRRect(rect, Paint()..color = Colors.white);
  }
}

/// 筆圧を変えながら描いたS字で、書き味を確かめるプレビュー。
class _PenPreview extends StatelessWidget {
  const _PenPreview({required this.slot});

  final PenSlot slot;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 96,
      decoration: BoxDecoration(
        color: AppleDesign.label(context).withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
        border: Border.all(color: AppleDesign.hairline(context)),
      ),
      child: CustomPaint(painter: _PreviewPainter(slot)),
    );
  }
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.slot);

  final PenSlot slot;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 120;
    final samples = [
      for (var i = 0; i <= n; i++)
        InkSample(
          size.width * (0.1 + 0.8 * i / n),
          size.height * (0.5 - 0.28 * math.sin(i / n * 2 * math.pi)),
          // 書き始めは軽く、中盤で強く押し、終わりにまた軽くなる筆圧。
          0.2 + 0.7 * math.sin(i / n * math.pi),
        ),
    ];
    final style = slot.penStyle.strokeStyle(0.75).outline(
          // プレビューの見た目の太さ(サイズ1.4で約3pt)。
          (slot.size * 2.2).clamp(1.0, 22.0).toDouble(),
        );
    final path = inkPolygonsToPath(inkOutline(samples, style, finished: true));
    final color = slot.color == 0xFFFFFFFF ? 0xFFEEEEEE : slot.color;
    canvas.drawPath(
      path,
      Paint()..color = Color(color).withValues(alpha: slot.opacity),
    );
  }

  @override
  bool shouldRepaint(_PreviewPainter old) => old.slot != slot;
}

class _PatternIconPainter extends CustomPainter {
  _PatternIconPainter({required this.pattern, required this.color});

  final InkPattern pattern;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final samples = [
      for (var i = 0; i <= 40; i++)
        InkSample(
          size.width * (0.22 + 0.56 * i / 40),
          size.height * (0.5 + 0.18 * math.sin(i / 40 * 2 * math.pi + math.pi)),
          0.5,
        ),
    ];
    final outline = inkOutline(
      samples,
      InkOutlineStyle(
        width: 2.2,
        sensitivity: 0,
        pressureGain: 1,
        sharpness: 0,
        pattern: pattern,
        spacing: 0.5,
      ),
      finished: true,
    );
    canvas.drawPath(inkPolygonsToPath(outline), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PatternIconPainter old) =>
      old.pattern != pattern || old.color != color;
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.selected,
    required this.onTap,
    this.onMenu,
  });

  final int color;
  final bool selected;
  final VoidCallback onTap;

  /// 長押し・右クリックで、押した位置つきで呼ぶ(自分で作った色の「編集/削除」)。
  final void Function(Offset at)? onMenu;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: GestureDetector(
        onTap: onTap,
        onLongPressStart:
            onMenu == null ? null : (d) => onMenu!(d.globalPosition),
        onSecondaryTapUp:
            onMenu == null ? null : (d) => onMenu!(d.globalPosition),
        child: AnimatedContainer(
          duration: Motion.fast,
          width: 34,
          height: 34,
          padding: EdgeInsets.all(selected ? 3 : 0),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? Color(color) : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Color(color),
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.12),
                width: 0.6,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({required this.icon, required this.onTap, this.size});

  final IconData icon;
  final VoidCallback onTap;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final s = size ?? 28;
    return Pressable(
      onTap: onTap,
      hoverScale: 1.06,
      pressScale: 0.94,
      child: Container(
        width: s,
        height: s,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppleDesign.label(context).withValues(alpha: 0.06),
          border: Border.all(color: AppleDesign.hairline(context)),
        ),
        child: Icon(icon, size: s * 0.58, color: AppleDesign.tint(context)),
      ),
    );
  }
}

class _ColorWheelIcon extends StatelessWidget {
  const _ColorWheelIcon();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 26,
      height: 26,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: SweepGradient(colors: [
          Color(0xFFFF3B30),
          Color(0xFFFFCC00),
          Color(0xFF34C759),
          Color(0xFF00C7FF),
          Color(0xFF5856D6),
          Color(0xFFFF2D55),
          Color(0xFFFF3B30),
        ]),
      ),
      child: const Icon(Icons.add, size: 18, color: Colors.white),
    );
  }
}
