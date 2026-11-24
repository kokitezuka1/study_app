import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'liquid_glass.dart';

/// 「ページめくりの方法」(自由ノートと同じ、現在のノート/デフォルトの2段)。
class PageTurnSettings extends StatelessWidget {
  const PageTurnSettings({super.key, required this.ctrl});

  final DocumentController ctrl;

  static Future<void> show(
    BuildContext context, {
    required DocumentController ctrl,
    required Rect anchor,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 360,
        builder: (_) => PageTurnSettings(ctrl: ctrl),
      );

  static const _segments = [
    (PageTurnMode.horizontal, '水平'),
    (PageTurnMode.vertical, '垂直'),
    (PageTurnMode.twoPage, '2ページ'),
  ];

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl.shell,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'ページめくりの方法',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 20),
            Text('現在のノート', style: AppleDesign.caption(context)),
            const SizedBox(height: 8),
            GlassSegmented<PageTurnMode>(
              segments: _segments,
              selected: ctrl.pageTurnMode,
              onChanged: ctrl.setNotePageTurn,
            ),
            if (ctrl.pageTurnMode != PageTurnMode.vertical) ...[
              const SizedBox(height: 16),
              Text('とじ方(現在のノート)', style: AppleDesign.caption(context)),
              const SizedBox(height: 8),
              GlassSegmented<bool>(
                key: const ValueKey('binding-segment'),
                segments: const [(false, '左とじ'), (true, '右とじ')],
                selected: ctrl.rightToLeft,
                onChanged: ctrl.setRightToLeft,
              ),
              const SizedBox(height: 6),
              Text(
                '右とじは、国語の教科書など縦書きの本のように、右から左へめくります。',
                style: AppleDesign.caption(context).copyWith(fontSize: 12),
              ),
            ],
            const SizedBox(height: 22),
            Text('デフォルト', style: AppleDesign.caption(context)),
            const SizedBox(height: 8),
            GlassSegmented<PageTurnMode>(
              segments: _segments,
              selected: ctrl.defaultPageTurn,
              onChanged: ctrl.setDefaultPageTurn,
            ),
            const SizedBox(height: 10),
            Text(
              'デフォルトは、めくり方を個別に決めていないノートに使われます。',
              style: AppleDesign.caption(context).copyWith(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
