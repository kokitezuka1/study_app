import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/notebook_template.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';
import 'context_menu.dart';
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
class AddPagePopover extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final templates = <(String, NotebookPageTemplate)>[
      if (current != null) ('現在のテンプレート', current!),
      for (final style in NotebookPageStyle.values)
        if (current == null || style != current!.style)
          (style.label, NotebookPageTemplate(style: style)),
    ];
    return Padding(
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
    );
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

/// アウトライン(目次)。登録したページへすぐ移動できる。
class OutlinePopover extends StatelessWidget {
  const OutlinePopover({
    super.key,
    required this.ctrl,
    required this.onOpenPage,
    required this.onAddCurrent,
  });

  final DocumentController ctrl;
  final ValueChanged<int> onOpenPage;
  final VoidCallback onAddCurrent;

  static Future<void> show(
    BuildContext context, {
    required Rect anchor,
    required DocumentController ctrl,
    required ValueChanged<int> onOpenPage,
    required VoidCallback onAddCurrent,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 340,
        builder: (_) => OutlinePopover(
          ctrl: ctrl,
          onOpenPage: onOpenPage,
          onAddCurrent: onAddCurrent,
        ),
      );

  /// 見出しの長押し/右クリックのメニュー(名前変更・削除)。削除は元に戻せる。
  void _menu(BuildContext context, OutlineEntry o, Offset at) {
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '名前を変更',
          icon: LucideIcons.pencil300,
          onTap: () => _rename(context, o),
        ),
        ContextMenuItem(
          label: '削除',
          icon: LucideIcons.trash2300,
          destructive: true,
          dividerBefore: true,
          onTap: () {
            final index = ctrl.doc.outline.indexOf(o);
            ctrl.removeOutline(o);
            showUndoSnackBar(context, '「${o.title}」を外しました', () {
              ctrl.doc.outline
                  .insert(index.clamp(0, ctrl.doc.outline.length), o);
              ctrl.renameOutline(o, o.title);
            });
          },
        ),
      ],
    );
  }

  Future<void> _rename(BuildContext context, OutlineEntry entry) async {
    final controller = TextEditingController(text: entry.title);
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('見出しを変更'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, null),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (title != null) ctrl.renameOutline(entry, title);
    Future.delayed(const Duration(milliseconds: 500), controller.dispose);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        final pageIndex = {
          for (var i = 0; i < ctrl.doc.pages.length; i++)
            ctrl.doc.pages[i].id: i,
        };
        final entries = [
          for (final o in ctrl.doc.outline)
            if (pageIndex.containsKey(o.pageId)) o,
        ];
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 16, 14, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('アウトライン',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              if (entries.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                  child: Text('大事なページを見出し付きで登録すると、ここからすぐ開けます。',
                      textAlign: TextAlign.center,
                      style: AppleDesign.caption(context)),
                )
              else
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                  ),
                  child: SingleChildScrollView(
                    child: GlassGroup(children: [
                      for (final o in entries)
                        Row(
                          children: [
                            Expanded(
                              child: ContextMenuRegion(
                                onMenu: (at) => _menu(context, o, at),
                                child: GlassRow(
                                  icon: LucideIcons.bookmark300,
                                  label: o.title,
                                  value: '${pageIndex[o.pageId]! + 1}ページ',
                                  onTap: () {
                                    Navigator.pop(context);
                                    onOpenPage(pageIndex[o.pageId]!);
                                  },
                                ),
                              ),
                            ),
                            GlassToolbarButton(
                              icon: LucideIcons.ellipsis300,
                              tooltip: '「${o.title}」の操作',
                              onTap: (anchor) =>
                                  _menu(context, o, anchor.center),
                            ),
                          ],
                        ),
                    ]),
                  ),
                ),
              GlassGroup(children: [
                GlassRow(
                  icon: LucideIcons.bookmarkPlus300,
                  label: 'アウトラインにページを追加',
                  subtitle: '${ctrl.pageIndex + 1}ページを登録します',
                  onTap: () {
                    Navigator.pop(context);
                    onAddCurrent();
                  },
                ),
              ]),
            ],
          ),
        );
      },
    );
  }
}
