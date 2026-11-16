import 'package:flutter/material.dart';

import '../state/document_controller.dart';

/// 消しゴムの設定(Goodnotes): 種類(精密・標準・ストローク)、消去フィルタ、
/// 自動で選択解除、ページを消去。
class EraserSettings extends StatelessWidget {
  const EraserSettings({super.key, required this.ctrl});

  final DocumentController ctrl;

  static String typeLabel(EraserType type) => switch (type) {
        EraserType.precise => '精密',
        EraserType.standard => '標準',
        EraserType.stroke => 'ストローク',
      };

  static String typeHelp(EraserType type) => switch (type) {
        EraserType.precise => '消しゴムの円の中だけを、縁でぴったり切って消します',
        EraserType.standard => '消しゴムに触れた部分を取り除きます',
        EraserType.stroke => '触れた線をまるごと消します',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SegmentedButton<EraserType>(
            key: const ValueKey('eraser-type'),
            segments: [
              for (final type in EraserType.values)
                ButtonSegment(value: type, label: Text(typeLabel(type))),
            ],
            selected: {ctrl.eraserType},
            showSelectedIcon: false,
            onSelectionChanged: (v) => ctrl.setEraserType(v.first),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Text(typeHelp(ctrl.eraserType),
                style: theme.textTheme.bodySmall),
          ),
          const SizedBox(height: 6),
          Text('消去フィルタ', style: theme.textTheme.labelLarge),
          Wrap(
            spacing: 6,
            children: [
              for (final kind in EraseKind.values)
                FilterChip(
                  key: ValueKey('erase-filter-${kind.name}'),
                  label: Text(kind.label),
                  selected: ctrl.eraseFilterAllows(kind),
                  onSelected: (v) => ctrl.setEraseFilter(kind, v),
                ),
            ],
          ),
          SwitchListTile(
            key: const ValueKey('eraser-auto-deselect'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('自動で選択解除'),
            subtitle: const Text('消し終えたら前のツールに戻ります'),
            value: ctrl.eraserAutoDeselect,
            onChanged: ctrl.setEraserAutoDeselect,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('clear-page'),
              onPressed: () => ctrl.clearPageInk(ctrl.currentPage),
              icon: const Icon(Icons.layers_clear_outlined, size: 18),
              label: const Text('ページを消去'),
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
