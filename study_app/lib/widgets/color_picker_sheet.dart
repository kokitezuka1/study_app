import 'package:flutter/material.dart';

import 'apple_design.dart';
import 'liquid_glass.dart';

/// 色相・彩度・明るさで色を作るピッカー。選んだ色(ARGB)を返す。
Future<int?> showColorPicker(BuildContext context, {required int initial}) {
  return showDialog<int>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.18),
    builder: (context) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: LiquidGlass(
          borderRadius: AppleDesign.radius3xl,
          child: Material(
            type: MaterialType.transparency,
            child: _ColorPicker(initial: initial),
          ),
        ),
      ),
    ),
  );
}

class _ColorPicker extends StatefulWidget {
  const _ColorPicker({required this.initial});

  final int initial;

  @override
  State<_ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<_ColorPicker> {
  late HSVColor _hsv = HSVColor.fromColor(Color(widget.initial));
  late final TextEditingController _hex =
      TextEditingController(text: _hexOf(_hsv.toColor()));

  static String _hexOf(Color c) =>
      c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase();

  void _set(HSVColor hsv) {
    setState(() => _hsv = hsv);
    _hex.text = _hexOf(hsv.toColor());
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = _hsv.toColor();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('色を作る', style: theme.textTheme.titleMedium),
              const Spacer(),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.black26, width: 0.6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _GradientSlider(
            label: '色相',
            value: _hsv.hue / 360,
            colors: [
              for (var h = 0; h <= 360; h += 60)
                HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor(),
            ],
            onChanged: (v) => _set(_hsv.withHue(v * 360)),
          ),
          _GradientSlider(
            label: '鮮やかさ',
            value: _hsv.saturation,
            colors: [
              _hsv.withSaturation(0).toColor(),
              _hsv.withSaturation(1).toColor(),
            ],
            onChanged: (v) => _set(_hsv.withSaturation(v)),
          ),
          _GradientSlider(
            label: '明るさ',
            value: _hsv.value,
            colors: [Colors.black, _hsv.withValue(1).toColor()],
            onChanged: (v) => _set(_hsv.withValue(v)),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _hex,
            decoration: const InputDecoration(
              prefixText: '#',
              labelText: 'カラーコード',
              isDense: true,
            ),
            onSubmitted: (text) {
              final parsed = int.tryParse(text.trim(), radix: 16);
              if (parsed != null && text.trim().length == 6) {
                _set(HSVColor.fromColor(Color(0xFF000000 | parsed)));
              }
            },
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('キャンセル'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => Navigator.pop(context, color.toARGB32()),
                child: const Text('追加'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// グラデーションのトラックを持つスライダー。
class _GradientSlider extends StatelessWidget {
  const _GradientSlider({
    required this.label,
    required this.value,
    required this.colors,
    required this.onChanged,
  });

  final String label;
  final double value;
  final List<Color> colors;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 4),
          LayoutBuilder(builder: (context, constraints) {
            void update(double dx) =>
                onChanged((dx / constraints.maxWidth).clamp(0.0, 1.0));
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => update(d.localPosition.dx),
              onHorizontalDragUpdate: (d) => update(d.localPosition.dx),
              child: SizedBox(
                height: 28,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    Container(
                      height: 16,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        gradient: LinearGradient(colors: colors),
                      ),
                    ),
                    Positioned(
                      left: (value * constraints.maxWidth - 12)
                          .clamp(0.0, constraints.maxWidth - 24),
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white,
                          boxShadow: const [
                            BoxShadow(color: Colors.black26, blurRadius: 4),
                          ],
                          border: Border.all(color: Colors.black12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}
