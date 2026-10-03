import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repository.dart';
import '../models/models.dart';
import '../widgets/page_content_thumbnail.dart';

/// 全ページをグリッドで見渡せる一覧画面(Google Slidesの全体表示に相当)。
/// サムネイルをタップするとそのページのインデックスを返して閉じる。
/// サムネイルを長押しドラッグして別のページに重ねると順番を入れ替えられる。
class PageOverviewScreen extends StatefulWidget {
  const PageOverviewScreen({
    super.key,
    required this.doc,
    required this.currentIndex,
    this.onReorder,
  });

  final StudyDocument doc;
  final int currentIndex;

  /// ページ並べ替え時に呼ばれる(from→toへ移動)。nullなら並べ替え不可。
  final void Function(int from, int to)? onReorder;

  @override
  State<PageOverviewScreen> createState() => _PageOverviewScreenState();
}

class _PageOverviewScreenState extends State<PageOverviewScreen> {
  late int _currentIndex = widget.currentIndex;

  void _reorder(int from, int to) {
    final currentId = widget.doc.pages[_currentIndex].id;
    widget.onReorder?.call(from, to);
    setState(() {
      _currentIndex = widget.doc.pages.indexWhere((p) => p.id == currentId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    return Scaffold(
      appBar: AppBar(
        title: Text('${doc.title} - ページ一覧'),
        bottom: widget.onReorder == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(24),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '長押しドラッグで並べ替え',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 200,
            mainAxisSpacing: 16,
            crossAxisSpacing: 16,
            childAspectRatio: 0.72,
          ),
          itemCount: doc.pages.length,
          itemBuilder: (context, i) {
            final page = doc.pages[i];
            final tile = _pageTile(context, page, i);
            if (widget.onReorder == null) return tile;
            return DragTarget<int>(
              onWillAcceptWithDetails: (d) => d.data != i,
              onAcceptWithDetails: (d) => _reorder(d.data, i),
              builder: (context, candidates, _) {
                final highlighted = candidates.isNotEmpty;
                return LongPressDraggable<int>(
                  data: i,
                  feedback: Material(
                    color: Colors.transparent,
                    child: Opacity(
                      opacity: 0.85,
                      child: SizedBox(
                        width: 140,
                        height: 194,
                        child: _pageTile(context, page, i),
                      ),
                    ),
                  ),
                  childWhenDragging: Opacity(opacity: 0.3, child: tile),
                  child: highlighted
                      ? Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            color: Theme.of(context)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.5),
                          ),
                          child: tile,
                        )
                      : tile,
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _pageTile(BuildContext context, StudyPage page, int i) {
    final selected = i == _currentIndex;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => Navigator.pop(context, i),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Colors.black26,
            width: selected ? 3 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(7),
                ),
                child: PageContentThumbnail(
                  key: ValueKey(page.id),
                  repository: context.read<StudyRepository>(),
                  page: page,
                  revision: widget.doc.updatedAt.microsecondsSinceEpoch,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                '${i + 1}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
