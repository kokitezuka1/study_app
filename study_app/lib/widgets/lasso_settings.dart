import 'package:flutter/material.dart';

import '../state/document_controller.dart';
import 'liquid_glass.dart';

/// 投げ縄の設定: 形(自由線/四角)と、選ぶもの(手書き・画像・テキスト)。
/// 投げ縄をもう一度押したときのポップオーバー・シート・ペン設定パネルで同じ中身を使う。
class LassoSettings extends StatelessWidget {
  const LassoSettings({super.key, required this.ctrl, this.showTitle = true});

  final DocumentController ctrl;
  final bool showTitle;

  /// 横に広い画面では [anchor] の横にポップオーバーで、狭い画面(iPhone)では下からのシートで開く。
  static Future<void> show(
    BuildContext context, {
    required DocumentController ctrl,
    Rect? anchor,
  }) {
    if (anchor != null && MediaQuery.sizeOf(context).width >= 600) {
      return showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.up,
        width: 300,
        builder: (_) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: LassoSettings(ctrl: ctrl),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: LassoSettings(ctrl: ctrl),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showTitle) ...[
            Text('投げ縄', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
          ],
          Text('形', style: theme.textTheme.labelLarge),
          const SizedBox(height: 6),
          SegmentedButton<bool>(
            key: const ValueKey('lasso-shape'),
            segments: const [
              ButtonSegment(value: false, label: Text('自由線')),
              ButtonSegment(value: true, label: Text('四角')),
            ],
            selected: {ctrl.lassoRect},
            showSelectedIcon: false,
            onSelectionChanged: (v) =>
                ctrl.setWritingFlag('lassoRect', v.first),
          ),
          const SizedBox(height: 14),
          Text('選ぶもの', style: theme.textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              FilterChip(
                key: const ValueKey('lasso-pick-strokes'),
                label: const Text('手書き'),
                selected: ctrl.lassoPicksStrokes,
                onSelected: (v) => ctrl.setLassoPick('lassoStrokes', v),
              ),
              FilterChip(
                key: const ValueKey('lasso-pick-images'),
                label: const Text('画像'),
                selected: ctrl.lassoPicksImages,
                onSelected: (v) => ctrl.setLassoPick('lassoImages', v),
              ),
              FilterChip(
                key: const ValueKey('lasso-pick-texts'),
                label: const Text('テキスト'),
                selected: ctrl.lassoPicksTexts,
                onSelected: (v) => ctrl.setLassoPick('lassoTexts', v),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
