import 'package:flutter/material.dart';

import '../ink/ink_geometry.dart';
import '../ink/pen_style.dart';
import '../state/document_controller.dart';

/// ペン系ツールの詳細設定(GoodNotesのペン設定に相当)。
class PenStyleSettings extends StatelessWidget {
  const PenStyleSettings({super.key, required this.ctrl});

  final DocumentController ctrl;

  static Future<void> show(BuildContext context, DocumentController ctrl) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: AnimatedBuilder(
            animation: ctrl.shell,
            builder: (context, _) => PenStyleSettings(ctrl: ctrl),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tool = ctrl.tool;
    if (!isDrawingTool(tool)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final style = ctrl.penStyleFor(tool);
    void update(PenStyle next) => ctrl.setPenStyle(tool, next);
    final isHighlighter = tool == EditorTool.marker;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('ペン設定', style: theme.textTheme.titleMedium),
        if (!isHighlighter) ...[
          const SizedBox(height: 12),
          SegmentedButton<PenKind>(
            segments: const [
              ButtonSegment(value: PenKind.fountain, label: Text('万年筆')),
              ButtonSegment(value: PenKind.ball, label: Text('ボールペン')),
              ButtonSegment(value: PenKind.brush, label: Text('筆ペン')),
              ButtonSegment(value: PenKind.pencil, label: Text('鉛筆')),
            ],
            selected: {style.kind},
            showSelectedIcon: false,
            onSelectionChanged: (value) {
              // 種類を変えたら、その種類の標準値から調整し直す。
              final defaults = PenStyle.defaults(value.first);
              update(defaults.copyWith(
                stabilization: style.stabilization,
                pattern: style.pattern,
                holdToShape: style.holdToShape,
              ));
            },
          ),
        ],
        _slider(
          theme,
          label: '安定化(手ぶれ補正)',
          help: '強くすると線が滑らかになり、字の揺れが目立たなくなります',
          value: style.stabilization,
          onChanged: (v) => update(style.copyWith(stabilization: v)),
        ),
        if (style.kind != PenKind.ball && !isHighlighter)
          _slider(
            theme,
            label: '筆圧感度',
            help: '強く押したときに太くなる度合い',
            value: style.sensitivity,
            onChanged: (v) => update(style.copyWith(sensitivity: v)),
          ),
        if (style.kind == PenKind.fountain ||
            style.kind == PenKind.brush ||
            style.kind == PenKind.pencil)
          _slider(
            theme,
            label: 'ペン先の鋭さ',
            help: '書き始めと書き終わりが細くなる度合い(丸い ↔ 鋭い)',
            value: style.sharpness,
            onChanged: (v) => update(style.copyWith(sharpness: v)),
          ),
        _slider(
          theme,
          label: '不透明度',
          value: style.opacity,
          min: 0.1,
          onChanged: (v) => update(style.copyWith(opacity: v)),
        ),
        const SizedBox(height: 12),
        Text('線の種類', style: theme.textTheme.labelLarge),
        const SizedBox(height: 6),
        SegmentedButton<InkPattern>(
          segments: const [
            ButtonSegment(value: InkPattern.solid, label: Text('実線')),
            ButtonSegment(value: InkPattern.dashed, label: Text('破線')),
            ButtonSegment(value: InkPattern.dotted, label: Text('点線')),
          ],
          selected: {style.pattern},
          showSelectedIcon: false,
          onSelectionChanged: (value) =>
              update(style.copyWith(pattern: value.first)),
        ),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('描いて止めると図形に補正'),
          subtitle: const Text('直線・円・四角を描き終わりで少し止めると整えます'),
          value: style.holdToShape,
          onChanged: (v) => update(style.copyWith(holdToShape: v)),
        ),
        if (style.kind == PenKind.highlighter)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('直線で引く'),
            subtitle: const Text('描き終えた線を、始点と終点を結ぶ直線にします'),
            value: style.straightLine,
            onChanged: (v) => update(style.copyWith(straightLine: v)),
          ),
      ],
    );
  }

  Widget _slider(
    ThemeData theme, {
    required String label,
    String? help,
    required double value,
    double min = 0,
    required ValueChanged<double> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: theme.textTheme.labelLarge)),
              Text('${(value * 100).round()}%',
                  style: theme.textTheme.labelMedium),
            ],
          ),
          if (help != null)
            Text(help,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          Slider(
            value: value.clamp(min, 1.0).toDouble(),
            min: min,
            max: 1,
            divisions: 20,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
