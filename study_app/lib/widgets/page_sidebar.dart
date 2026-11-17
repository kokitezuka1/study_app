import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/repository.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'liquid_glass.dart' show globalRectOf;
import 'page_content_thumbnail.dart';

/// ページのサムネイルを縦に並べる左のサイドバー(Goodnotesのページ一覧)。
/// iPad・Macではページの横に出し、iPhoneでは下からのシートに入れて使う。
/// - 開いたとき、いまのページへスクロールする
/// - 「…」・右クリックのメニュー: 前に追加・後ろに追加・複製・回転・しおり・削除
/// - 長押ししてドラッグすると並べ替え(ページの間に差し込む)
/// - 「選択」で複数のページを選んで、まとめて削除・複製
/// - しおり付きのページだけに絞れる
class PageSidebar extends StatefulWidget {
  const PageSidebar({
    super.key,
    required this.ctrl,
    required this.onOpenPage,
    required this.onInsertBlankPage,
    this.onRotatePage,
    this.onAddPage,
    this.onClose,
  });

  final DocumentController ctrl;

  /// サムネイルをタップしたとき(ページの位置)。
  final void Function(int index) onOpenPage;

  /// 白紙のページを[at]の位置に入れる。
  final Future<void> Function(int at) onInsertBlankPage;

  /// ページを時計回りに回す。nullなら「回転」は出さない。
  final Future<void> Function(int index)? onRotatePage;

  /// 一番下の「ページを追加」。押したボタンの位置を渡す。
  final void Function(Rect anchor)? onAddPage;
  final VoidCallback? onClose;

  /// 1ページぶんの高さ(サムネイルと番号)。
  static const itemExtent = 200.0;

  @override
  State<PageSidebar> createState() => _PageSidebarState();
}

class _PageSidebarState extends State<PageSidebar> {
  late final ScrollController _scroll;
  bool _selecting = false;
  bool _bookmarkedOnly = false;
  final Set<String> _selected = {};

  DocumentController get _ctrl => widget.ctrl;

  @override
  void initState() {
    super.initState();
    // 開いたとき、いまのページが見える位置から始める。
    final offset =
        (_ctrl.pageIndex * PageSidebar.itemExtent - PageSidebar.itemExtent)
            .clamp(0.0, double.infinity);
    _scroll = ScrollController(initialScrollOffset: offset);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toast(String message, {VoidCallback? undo}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.clearSnackBars();
    messenger?.showSnackBar(SnackBar(
      content: Text(message),
      action: undo == null
          ? null
          : SnackBarAction(label: '元に戻す', onPressed: undo),
    ));
  }

  void _delete(StudyPage page) {
    if (_ctrl.removePageUndoable(page)) {
      _toast('ページを削除しました', undo: _ctrl.undo);
    }
  }

  Future<void> _deleteSelected() async {
    final pages = [
      for (final p in _ctrl.doc.pages)
        if (_selected.contains(p.id)) p
    ];
    var removed = 0;
    for (final p in pages) {
      if (_ctrl.removePageUndoable(p)) removed++;
    }
    setState(() {
      _selected.clear();
      _selecting = false;
    });
    if (removed > 0) {
      _toast('$removedページを削除しました', undo: () {
        for (var i = 0; i < removed; i++) {
          _ctrl.undo();
        }
      });
    }
  }

  Future<void> _duplicateSelected() async {
    final indexes = [
      for (var i = 0; i < _ctrl.doc.pages.length; i++)
        if (_selected.contains(_ctrl.doc.pages[i].id)) i
    ];
    // 後ろから複製すると、前の位置がずれない。
    for (final i in indexes.reversed) {
      await _ctrl.duplicatePageAt(i, select: false);
    }
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  Future<void> _menu(StudyPage page, int index, Offset at) async {
    final pages = _ctrl.doc.pages.length;
    final bookmarked = _ctrl.isBookmarked(page);
    // 読み取り専用では、ページを増やす・変える・消す操作は出さない(しおりだけ)。
    final editable = !_ctrl.readOnly;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (editable) ...[
          const PopupMenuItem(value: 'before', child: Text('前にページを追加')),
          const PopupMenuItem(value: 'after', child: Text('後ろにページを追加')),
          const PopupMenuItem(value: 'duplicate', child: Text('複製')),
          if (widget.onRotatePage != null)
            const PopupMenuItem(value: 'rotate', child: Text('回転')),
        ],
        PopupMenuItem(
            value: 'bookmark', child: Text(bookmarked ? 'しおりを外す' : 'しおりを付ける')),
        if (editable) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'delete',
            enabled: pages > 1,
            child: Text('削除',
                style: TextStyle(
                    color: pages > 1
                        ? Theme.of(context).colorScheme.error
                        : null)),
          ),
        ],
      ],
    );
    if (choice == null || !mounted) return;
    if (_ctrl.readOnly && choice != 'bookmark') return;
    switch (choice) {
      case 'before':
        await widget.onInsertBlankPage(index);
      case 'after':
        await widget.onInsertBlankPage(index + 1);
      case 'duplicate':
        await _ctrl.duplicatePageAt(index, select: false);
      case 'rotate':
        await widget.onRotatePage?.call(index);
      case 'bookmark':
        _ctrl.toggleBookmark(page);
      case 'delete':
        _delete(page);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      // ページの並び・今のページ・しおりが変わったときだけ作り直す(1画ごとの通知では
      // 作り直さない)。サムネイルは、そのページの中身が変わったときだけ描き直す。
      child: ListenableBuilder(
        listenable: _ctrl.shell,
        builder: (context, _) {
          final pages = _ctrl.doc.pages;
          final shown = [
            for (var i = 0; i < pages.length; i++)
              if (!_bookmarkedOnly || _ctrl.isBookmarked(pages[i])) i
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('ページ', style: theme.textTheme.titleMedium),
                    ),
                    IconButton(
                      key: const ValueKey('sidebar-bookmark-filter'),
                      tooltip: 'しおり付きのページだけ',
                      isSelected: _bookmarkedOnly,
                      icon: const Icon(LucideIcons.bookmark300, size: 20),
                      selectedIcon:
                          const Icon(LucideIcons.bookmark300, size: 20),
                      onPressed: () =>
                          setState(() => _bookmarkedOnly = !_bookmarkedOnly),
                    ),
                    TextButton(
                      key: const ValueKey('sidebar-select-toggle'),
                      onPressed: () => setState(() {
                        _selecting = !_selecting;
                        _selected.clear();
                      }),
                      child: Text(_selecting ? '完了' : '選択'),
                    ),
                    if (widget.onClose != null)
                      IconButton(
                        tooltip: '閉じる',
                        icon: const Icon(LucideIcons.x300, size: 20),
                        onPressed: widget.onClose,
                      ),
                  ],
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Text('しおり付きのページはありません',
                            style: theme.textTheme.bodySmall),
                      )
                    : _list(context, pages, shown),
              ),
              if (_selecting)
                _selectionBar(context)
              else if (widget.onAddPage != null && !_ctrl.readOnly)
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Builder(
                    builder: (buttonContext) => FilledButton.tonalIcon(
                      key: const ValueKey('sidebar-add-page'),
                      icon: const Icon(LucideIcons.plus300, size: 18),
                      label: const Text('ページを追加'),
                      onPressed: () =>
                          widget.onAddPage!(globalRectOf(buttonContext)),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _list(BuildContext context, List<StudyPage> pages, List<int> shown) {
    Widget tile(int i) => _tile(context, pages[i], i);
    // 絞り込み中・選択中は並べ替えない(順番が分かりにくくなるので)。
    if (_bookmarkedOnly || _selecting || _ctrl.readOnly) {
      return ListView.builder(
        controller: _scroll,
        itemExtent: PageSidebar.itemExtent,
        itemCount: shown.length,
        itemBuilder: (context, k) => tile(shown[k]),
      );
    }
    return ReorderableListView.builder(
      scrollController: _scroll,
      buildDefaultDragHandles: false,
      itemExtent: PageSidebar.itemExtent,
      itemCount: pages.length,
      // ページの間に差し込む(入れ替えではない)。
      onReorderItem: (oldIndex, newIndex) =>
          _ctrl.movePage(oldIndex, newIndex, undoable: true),
      itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
        key: ValueKey(pages[i].id),
        index: i,
        child: tile(i),
      ),
    );
  }

  Widget _selectionBar(BuildContext context) {
    final count = _selected.length;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 6,
        children: [
          TextButton(
            key: const ValueKey('sidebar-select-all'),
            onPressed: () => setState(() {
              if (_selected.length == _ctrl.doc.pages.length) {
                _selected.clear();
              } else {
                _selected.addAll(_ctrl.doc.pages.map((p) => p.id));
              }
            }),
            child: const Text('すべて'),
          ),
          TextButton(
            key: const ValueKey('sidebar-duplicate-selected'),
            onPressed: count == 0 || _ctrl.readOnly ? null : _duplicateSelected,
            child: Text('複製($count)'),
          ),
          TextButton(
            key: const ValueKey('sidebar-delete-selected'),
            onPressed: count == 0 || _ctrl.readOnly ? null : _deleteSelected,
            style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error),
            child: Text('削除($count)'),
          ),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, StudyPage page, int index) {
    final theme = Theme.of(context);
    final current = index == _ctrl.pageIndex;
    final picked = _selected.contains(page.id);
    final aspect = (page.imageWidth / page.imageHeight).clamp(0.5, 1.8);
    return Padding(
      key: ValueKey('sidebar-page-${page.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_selecting) {
            setState(() {
              if (!_selected.add(page.id)) _selected.remove(page.id);
            });
          } else {
            widget.onOpenPage(index);
          }
        },
        onSecondaryTapDown: (d) => _menu(page, index, d.globalPosition),
        child: Column(
          children: [
            Expanded(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Center(
                    child: AspectRatio(
                      aspectRatio: aspect.toDouble(),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: current
                                ? theme.colorScheme.primary
                                : Colors.black26,
                            width: current ? 3 : 1,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(5),
                          child: ListenableBuilder(
                            listenable: _ctrl.pageContent(page.id),
                            builder: (context, _) => PageContentThumbnail(
                              key: ValueKey(page.id),
                              repository: context.read<StudyRepository>(),
                              page: page,
                              revision: Object.hash(
                                  _ctrl.pageRevision(page.id),
                                  page.strokes.length,
                                  _ctrl.doc.updatedAt.microsecondsSinceEpoch),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_selecting)
                    Positioned(
                      left: 0,
                      top: 4,
                      child: Icon(
                        picked
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        key: ValueKey('sidebar-check-${page.id}'),
                        color: picked
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outline,
                      ),
                    ),
                  if (_ctrl.isBookmarked(page))
                    Positioned(
                      right: 0,
                      top: 0,
                      child: Icon(Icons.bookmark,
                          size: 20, color: theme.colorScheme.primary),
                    ),
                  if (!_selecting)
                    Positioned(
                      right: -6,
                      bottom: -6,
                      child: Builder(
                        builder: (buttonContext) => IconButton(
                          key: ValueKey('sidebar-more-${page.id}'),
                          tooltip: 'ページの操作',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(LucideIcons.ellipsis300, size: 18),
                          onPressed: () {
                            final r = globalRectOf(buttonContext);
                            _menu(page, index, r.bottomLeft);
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('${index + 1}', style: theme.textTheme.bodySmall),
            ),
          ],
        ),
      ),
    );
  }
}
