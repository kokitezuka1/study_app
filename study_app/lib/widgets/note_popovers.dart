import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/notebook_template.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'glass_controls.dart';
import 'liquid_glass.dart';

/// 「ページを追加」で選んだもの。
sealed class AddPageChoice {
  const AddPageChoice();
}

class AddTemplatePage extends AddPageChoice {
  const AddTemplatePage(this.template);
  final NotebookPageTemplate template;
}

class AddPageMoreTemplates extends AddPageChoice {
  const AddPageMoreTemplates();
}

class AddPageImport extends AddPageChoice {
  const AddPageImport();
}

class AddPageImage extends AddPageChoice {
  const AddPageImage();
}

class AddPageScan extends AddPageChoice {
  const AddPageScan();
}

class AddPageCamera extends AddPageChoice {
  const AddPageCamera();
}

/// 上部ツールバーの「ページを追加」(自由ノートと同じく、上にテンプレートの
/// 見本を横に並べ、下にその他の取り込み方法)。
class AddPagePopover extends StatefulWidget {
  const AddPagePopover({
    super.key,
    required this.current,
    required this.scannerAvailable,
  });

  /// 表示中のページのテンプレート(取り込んだプリントならnull)。
  final NotebookPageTemplate? current;
  final bool scannerAvailable;

  static Future<AddPageChoice?> show(
    BuildContext context, {
    required Rect anchor,
    required NotebookPageTemplate? current,
    required bool scannerAvailable,
  }) =>
      showGlassPopover<AddPageChoice>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 380,
        builder: (_) => AddPagePopover(
          current: current,
          scannerAvailable: scannerAvailable,
        ),
      );

  @override
  State<AddPagePopover> createState() => _AddPagePopoverState();
}

class _AddPagePopoverState extends State<AddPagePopover> {
  NotebookPageTemplate? get current => widget.current;
  bool get scannerAvailable => widget.scannerAvailable;
  AddPageOptions get options => AddPageOptions.last;

  Widget _optionRow(String label, Widget control) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: Text(label, style: AppleDesign.caption(context)),
            ),
            Expanded(child: control),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final templates = <(String, NotebookPageTemplate)>[
      if (current != null) ('現在のテンプレート', current!),
      for (final style in NotebookPageStyle.values)
        if (current == null || style != current!.style)
          (style.label, NotebookPageTemplate(style: style)),
    ];
    return SingleChildScrollView(
        child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'ページを追加',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 176,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: templates.length,
              separatorBuilder: (_, __) => const SizedBox(width: 14),
              itemBuilder: (context, index) {
                final (label, template) = templates[index];
                return Pressable(
                  onTap: () =>
                      Navigator.pop(context, AddTemplatePage(template)),
                  child: Column(
                    children: [
                      Container(
                        width: 104,
                        height: 140,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: Colors.black.withValues(alpha: 0.08),
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: CustomPaint(
                            painter: _TemplateThumbPainter(template.style),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(label, style: AppleDesign.caption(context)),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          _optionRow(
            '位置',
            GlassSegmented<AddPagePosition>(
              segments: [for (final p in AddPagePosition.values) (p, p.label)],
              selected: options.position,
              onChanged: (v) => setState(() => options.position = v),
            ),
          ),
          _optionRow(
            '用紙',
            GlassSegmented<NotebookPaper>(
              segments: [for (final p in NotebookPaper.values) (p, p.label)],
              selected: options.paper,
              onChanged: (v) => setState(() => options.paper = v),
            ),
          ),
          _optionRow(
            '向き',
            GlassSegmented<bool>(
              segments: const [(false, '縦'), (true, '横')],
              selected: options.landscape,
              onChanged: (v) => setState(() => options.landscape = v),
            ),
          ),
          _optionRow(
            '大きさ',
            GlassSegmented<NotebookPaperSize>(
              segments: [
                for (final p in NotebookPaperSize.values)
                  (p, p == NotebookPaperSize.same ? '同じ' : p.label)
              ],
              selected: options.size,
              onChanged: (v) => setState(() => options.size = v),
            ),
          ),
          GlassGroup(children: [
            GlassRow(
              icon: LucideIcons.layoutTemplate300,
              label: 'その他のテンプレート',
              subtitle: '線や点の間隔も選べます',
              onTap: () => Navigator.pop(context, const AddPageMoreTemplates()),
            ),
            GlassRow(
              icon: LucideIcons.download300,
              label: 'インポート',
              subtitle: 'PDF・写真・ファイル',
              onTap: () => Navigator.pop(context, const AddPageImport()),
            ),
            GlassRow(
              icon: LucideIcons.image300,
              label: '画像',
              onTap: () => Navigator.pop(context, const AddPageImage()),
            ),
            if (scannerAvailable) ...[
              GlassRow(
                icon: LucideIcons.scanText300,
                label: '文書スキャン',
                onTap: () => Navigator.pop(context, const AddPageScan()),
              ),
              GlassRow(
                icon: LucideIcons.camera300,
                label: '写真を撮る',
                onTap: () => Navigator.pop(context, const AddPageCamera()),
              ),
            ],
          ]),
        ],
      ),
    ));
  }
}

class _TemplateThumbPainter extends CustomPainter {
  const _TemplateThumbPainter(this.style);

  final NotebookPageStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = const Color(0xFFB8C4D6)
      ..strokeWidth = 0.8;
    const step = 9.0;
    switch (style) {
      case NotebookPageStyle.blank:
        break;
      case NotebookPageStyle.horizontalLines:
        for (var y = step * 1.5; y < size.height; y += step) {
          canvas.drawLine(Offset(6, y), Offset(size.width - 6, y), line);
        }
      case NotebookPageStyle.verticalLines:
        for (var x = step * 1.5; x < size.width; x += step) {
          canvas.drawLine(Offset(x, 6), Offset(x, size.height - 6), line);
        }
      case NotebookPageStyle.grid:
        for (var y = step; y < size.height; y += step) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
        }
        for (var x = step; x < size.width; x += step) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), line);
        }
      case NotebookPageStyle.dotGrid:
        final dot = Paint()..color = const Color(0xFF9AA8BD);
        for (var y = step; y < size.height; y += step) {
          for (var x = step; x < size.width; x += step) {
            canvas.drawCircle(Offset(x, y), 0.8, dot);
          }
        }
    }
  }

  @override
  bool shouldRepaint(_TemplateThumbPainter old) => old.style != style;
}

/// 上部ツールバーの「レイヤー」。ページの各層の表示とロックを切り替える。
class LayersPopover extends StatelessWidget {
  const LayersPopover({super.key, required this.ctrl});

  final DocumentController ctrl;

  static Future<void> show(
    BuildContext context, {
    required Rect anchor,
    required DocumentController ctrl,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 360,
        builder: (_) => LayersPopover(ctrl: ctrl),
      );

  static const _layers = [
    (PageLayer.studyMarks, LucideIcons.stickyNote300, '付箋・暗記マーカー・質問'),
    (PageLayer.text, LucideIcons.type300, 'テキスト'),
    (PageLayer.handwriting, LucideIcons.penLine300, '手書き・図形'),
    (PageLayer.images, LucideIcons.image300, '配置した画像'),
    (PageLayer.background, LucideIcons.fileImage300, '元のページ'),
  ];

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        final page = ctrl.currentPage;
        final settings = page.layerSettings;
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 16, 14, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'レイヤー',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                '上にあるレイヤーほど手前に表示されます',
                textAlign: TextAlign.center,
                style: AppleDesign.caption(context).copyWith(fontSize: 12),
              ),
              const SizedBox(height: 12),
              GlassGroup(children: [
                for (final (layer, icon, label) in _layers)
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Row(
                      children: [
                        Icon(icon, size: 22, color: AppleDesign.label(context)),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 15,
                              color: settings.isVisible(layer)
                                  ? AppleDesign.label(context)
                                  : AppleDesign.secondaryLabel(context),
                            ),
                          ),
                        ),
                        if (layer != PageLayer.background)
                          GlassToolbarButton(
                            icon: settings.isLocked(layer)
                                ? LucideIcons.lock300
                                : LucideIcons.lockOpen300,
                            tooltip: settings.isLocked(layer)
                                ? '$labelのロックを解除'
                                : '$labelをロック',
                            selected: settings.isLocked(layer),
                            onTap: (_) => ctrl.setLayerLocked(
                                page, layer, !settings.isLocked(layer)),
                          ),
                        GlassToolbarButton(
                          icon: settings.isVisible(layer)
                              ? LucideIcons.eye300
                              : LucideIcons.eyeOff300,
                          tooltip: settings.isVisible(layer)
                              ? '$labelを隠す'
                              : '$labelを表示',
                          onTap: (_) => ctrl.setLayerVisibility(
                              page, layer, !settings.isVisible(layer)),
                        ),
                      ],
                    ),
                  ),
              ]),
            ],
          ),
        );
      },
    );
  }
}
