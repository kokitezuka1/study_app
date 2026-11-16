import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/toc_service.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import '../state/toc_coordinator.dart';
import 'apple_design.dart';
import 'context_menu.dart';
import 'liquid_glass.dart';

/// 目次の1行(自動の章か、手で登録したしおりか)。
class TocRow {
  TocRow.entry(TocEntry this.entry, this.pageIndex, this.range)
      : bookmark = null;
  TocRow.bookmark(OutlineEntry this.bookmark, this.pageIndex)
      : entry = null,
        range = null;

  final TocEntry? entry;
  final OutlineEntry? bookmark;
  final int pageIndex;
  final TocRange? range;

  String get title => entry?.title ?? bookmark!.title;
  String get summary => entry?.summary ?? '';
  int get level => entry?.level ?? 1;
  bool get isBookmark => bookmark != null;
}

/// 自動の目次(章の一覧)と、手で登録したしおりを、ページ順に混ぜた一覧を作る。
List<TocRow> buildTocRows(StudyDocument doc) {
  final order = {for (var i = 0; i < doc.pages.length; i++) doc.pages[i].id: i};
  final rows = <TocRow>[];
  for (final e in TocNav.sorted(doc.toc, doc.pages)) {
    rows.add(TocRow.entry(e, order[e.pageId]!, TocNav.range(e, doc.toc, doc.pages)));
  }
  for (final o in doc.outline) {
    final i = order[o.pageId];
    if (i != null) rows.add(TocRow.bookmark(o, i));
  }
  // ページ順。同じページでは、章 → しおり(元の並びを保つ)。
  final indexed = [for (var i = 0; i < rows.length; i++) (i, rows[i])];
  indexed.sort((a, b) {
    final c = a.$2.pageIndex.compareTo(b.$2.pageIndex);
    if (c != 0) return c;
    final k = (a.$2.isBookmark ? 1 : 0).compareTo(b.$2.isBookmark ? 1 : 0);
    return k != 0 ? k : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 目次(Goodnotes・Appleの「目次」と同じ見せ方): 検索欄、章の一覧(節は字下げ・右にページ)、
/// いまの章を強調。タップでそのページへ。長押し/右クリックで名前を変える・消す・ここで章を分ける・下の章とまとめる。
class TocPanel extends StatefulWidget {
  const TocPanel({
    super.key,
    required this.ctrl,
    required this.onOpenPage,
    required this.onAddCurrent,
    this.coordinator,
    this.onClose,
    this.maxHeight,
  });

  final DocumentController ctrl;
  final TocCoordinator? coordinator;
  final ValueChanged<int> onOpenPage;
  final VoidCallback onAddCurrent;

  /// ページへ移ったあとに、パネルを閉じる(ポップオーバー・シートのとき)。
  final VoidCallback? onClose;
  final double? maxHeight;

  static Future<void> showPopover(
    BuildContext context, {
    required Rect anchor,
    required DocumentController ctrl,
    TocCoordinator? coordinator,
    required ValueChanged<int> onOpenPage,
    required VoidCallback onAddCurrent,
  }) =>
      showGlassPopover<void>(
        context: context,
        anchor: anchor,
        side: AxisDirection.down,
        width: 360,
        builder: (popoverContext) => TocPanel(
          ctrl: ctrl,
          coordinator: coordinator,
          onOpenPage: onOpenPage,
          onAddCurrent: onAddCurrent,
          onClose: () => Navigator.pop(popoverContext),
        ),
      );

  /// iPhone など狭い画面は、下からのシート。
  static Future<void> showSheet(
    BuildContext context, {
    required DocumentController ctrl,
    TocCoordinator? coordinator,
    required ValueChanged<int> onOpenPage,
    required VoidCallback onAddCurrent,
  }) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: TocPanel(
            ctrl: ctrl,
            coordinator: coordinator,
            onOpenPage: onOpenPage,
            onAddCurrent: onAddCurrent,
            onClose: () => Navigator.pop(sheetContext),
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.8,
          ),
        ),
      );

  /// 狭い画面(iPhone)か。
  static bool isNarrow(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 600;

  @override
  State<TocPanel> createState() => _TocPanelState();
}

class _TocPanelState extends State<TocPanel> {
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    // 目次を初めて開いたとき、自動で作る。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.coordinator?.ensureBuilt();
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  DocumentController get ctrl => widget.ctrl;

  void _open(TocRow row) {
    widget.onClose?.call();
    widget.onOpenPage(row.pageIndex);
  }

  Future<String?> _askText(String title, String initial, String action) async {
    final controller = TextEditingController(text: initial);
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '章の題'),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(action),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 500), controller.dispose);
    return text;
  }

  void _menu(TocRow row, Offset at) {
    final entry = row.entry;
    if (entry == null) {
      _bookmarkMenu(row.bookmark!, at);
      return;
    }
    final list = TocNav.sorted(ctrl.doc.toc, ctrl.doc.pages);
    final hasNext = list.indexOf(entry) < list.length - 1;
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '名前を変更',
          icon: LucideIcons.pencil300,
          onTap: () async {
            final title = await _askText('章の題を変更', entry.title, '保存');
            if (title != null) ctrl.renameToc(entry, title);
          },
        ),
        ContextMenuItem(
          label: 'ここで章を分ける',
          icon: LucideIcons.splitSquareVertical300,
          onTap: () async {
            final title = await _askText(
                '${ctrl.pageIndex + 1}ページから新しい章', '', '分ける');
            if (title != null) ctrl.splitTocHere(title);
          },
        ),
        ContextMenuItem(
          label: '下の章とまとめる',
          icon: LucideIcons.merge300,
          onTap: hasNext
              ? () {
                  final before = (title: entry.title, source: entry.source);
                  final removed = ctrl.mergeTocWithNext(entry);
                  if (removed != null && mounted) {
                    showUndoSnackBar(context, '「${removed.entry.title}」とまとめました', () {
                      ctrl.restoreToc(removed.entry, removed.index);
                      entry.source = before.source;
                      entry.title = before.title;
                    });
                  }
                }
              : null,
        ),
        ContextMenuItem(
          label: 'この章を消す',
          icon: LucideIcons.trash2300,
          destructive: true,
          dividerBefore: true,
          onTap: () {
            final index = ctrl.removeToc(entry);
            if (index >= 0 && mounted) {
              showUndoSnackBar(context, '「${entry.title}」を消しました',
                  () => ctrl.restoreToc(entry, index));
            }
          },
        ),
      ],
    );
  }

  void _bookmarkMenu(OutlineEntry o, Offset at) {
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '名前を変更',
          icon: LucideIcons.pencil300,
          onTap: () async {
            final title = await _askText('しおりの名前を変更', o.title, '保存');
            if (title != null) ctrl.renameOutline(o, title);
          },
        ),
        ContextMenuItem(
          label: '削除',
          icon: LucideIcons.trash2300,
          destructive: true,
          dividerBefore: true,
          onTap: () {
            final index = ctrl.doc.outline.indexOf(o);
            ctrl.removeOutline(o);
            if (mounted) {
              showUndoSnackBar(context, '「${o.title}」を外しました', () {
                ctrl.doc.outline
                    .insert(index.clamp(0, ctrl.doc.outline.length), o);
                ctrl.renameOutline(o, o.title);
              });
            }
          },
        ),
      ],
    );
  }

  Widget _row(BuildContext context, TocRow row, TocEntry? current) {
    final isCurrent = row.entry != null && identical(row.entry, current);
    final tint = AppleDesign.tint(context);
    final title = Text(
      row.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: row.level == 1 ? 15 : 14,
        fontWeight: isCurrent || (row.level == 1 && !row.isBookmark)
            ? FontWeight.w600
            : FontWeight.w400,
        color: isCurrent ? tint : AppleDesign.label(context),
      ),
    );
    final range = row.range?.toString() ?? 'p.${row.pageIndex + 1}';
    return ContextMenuRegion(
      onMenu: (at) => _menu(row, at),
      child: Semantics(
        selected: isCurrent,
        child: InkWell(
          key: ValueKey('toc-${row.entry?.id ?? row.bookmark!.id}'),
          onTap: () => _open(row),
          child: Container(
            color: isCurrent ? AppleDesign.tintSoft(context) : null,
            padding: EdgeInsets.fromLTRB(
                14 + (row.level == 2 ? 18 : 0), 9, 6, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (row.isBookmark)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, top: 2),
                    child: Icon(LucideIcons.bookmark300, size: 15, color: tint),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      title,
                      if (row.summary.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            row.summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppleDesign.caption(context),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 2),
                  child: Text(
                    range,
                    style: AppleDesign.caption(context).copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: '「${row.title}」の操作',
                  icon: const Icon(LucideIcons.ellipsis300),
                  onPressed: () {
                    final box = context.findRenderObject() as RenderBox?;
                    final at = box == null
                        ? Offset.zero
                        : box.localToGlobal(box.size.center(Offset.zero));
                    _menu(row, at);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _status() {
    final c = widget.coordinator;
    if (c == null) return '';
    if (c.building) return '目次を作っています…';
    final collector = c.collector;
    if (collector.running && collector.total > 0) {
      return 'ページの文字を読んでいます ${collector.done} / ${collector.total}';
    }
    if (c.lastError != null && ctrl.doc.toc.isNotEmpty) {
      return 'AIが使えなかったので、見出しだけで作りました';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([ctrl, if (widget.coordinator != null) widget.coordinator!]),
      builder: (context, _) {
        final doc = ctrl.doc;
        final query = _query.text.trim().toLowerCase();
        final all = buildTocRows(doc);
        final rows = query.isEmpty
            ? all
            : [
                for (final r in all)
                  if (r.title.toLowerCase().contains(query) ||
                      r.summary.toLowerCase().contains(query))
                    r,
              ];
        final current = ctrl.currentToc;
        final status = _status();
        final building = widget.coordinator?.building ?? false;
        final maxHeight =
            widget.maxHeight ?? MediaQuery.sizeOf(context).height * 0.7;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('目次',
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    if (widget.coordinator != null)
                      TextButton.icon(
                        onPressed: building
                            ? null
                            : () => widget.coordinator!.build(regenerate: true),
                        icon: const Icon(LucideIcons.refreshCw300, size: 16),
                        label: const Text('作り直す'),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: TextField(
                  controller: _query,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '章を検索',
                    prefixIcon: const Icon(LucideIcons.search300, size: 18),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              if (status.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                  child: Row(children: [
                    if (building || (widget.coordinator?.collector.running ?? false))
                      const Padding(
                        padding: EdgeInsets.only(right: 8),
                        child: SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 1.6)),
                      ),
                    Expanded(
                        child: Text(status, style: AppleDesign.caption(context))),
                  ]),
                ),
              Flexible(
                child: rows.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                        child: Text(
                          query.isNotEmpty
                              ? '「${_query.text.trim()}」に合う章はありません。'
                              : building
                                  ? 'ページの内容から章を作っています。'
                                  : 'まだ章がありません。ページの文字を読み終えると自動で作ります。'
                                      '大事なページはしおりとして登録できます。',
                          textAlign: TextAlign.center,
                          style: AppleDesign.caption(context),
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [for (final r in rows) _row(context, r, current)],
                      ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
                child: TextButton.icon(
                  onPressed: () {
                    widget.onClose?.call();
                    widget.onAddCurrent();
                  },
                  icon: const Icon(LucideIcons.bookmarkPlus300, size: 18),
                  label: Text('${ctrl.pageIndex + 1}ページをしおりに登録'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
