import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/page_text_layout.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/document_controller.dart';
import 'apple_design.dart';

/// 検索結果の1ページ分。
class _PageHit {
  _PageHit(this.pageIndex, this.snippet, this.count);

  final int pageIndex;
  final String snippet;
  final int count;
}

/// ノート内検索のサイドバー(自由ノートの右側の検索パネル)。
/// 印刷された文字・手書き・テキストボックスをまとめて検索する。
class NoteSearchPanel extends StatefulWidget {
  const NoteSearchPanel({
    super.key,
    required this.ctrl,
    required this.onClose,
    required this.onOpenPage,
  });

  final DocumentController ctrl;
  final VoidCallback onClose;
  final void Function(int pageIndex) onOpenPage;

  @override
  State<NoteSearchPanel> createState() => _NoteSearchPanelState();
}

class _NoteSearchPanelState extends State<NoteSearchPanel> {
  late final _query = TextEditingController(text: widget.ctrl.searchQuery);
  bool _currentPageOnly = false;
  int _indexed = 0;
  int _indexTotal = 0;
  bool _disposed = false;

  /// 何件目の一致を見ているか(0始まり。まだ選んでいなければ-1)。
  int _current = -1;

  DocumentController get ctrl => widget.ctrl;

  /// 次(前)の一致へ進み、そのページを開く。端まで来たら反対側へ回る。
  void _step(List<_PageHit> hits, int delta) {
    final total = hits.fold<int>(0, (sum, h) => sum + h.count);
    if (total == 0) return;
    var next = _current < 0 ? (delta > 0 ? 0 : total - 1) : _current + delta;
    next = (next % total + total) % total;
    setState(() => _current = next);
    var rest = next;
    for (final hit in hits) {
      if (rest < hit.count) {
        widget.onOpenPage(hit.pageIndex);
        return;
      }
      rest -= hit.count;
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_indexPages());
  }

  @override
  void dispose() {
    _disposed = true;
    _query.dispose();
    super.dispose();
  }

  /// まだ文字を読み取っていないページを、端末内で順に読み取る(iPad・iPhone)。
  Future<void> _indexPages() async {
    final service = PageTextLayoutService.instance;
    final repo = context.read<StudyRepository>();
    // 自動の文字起こしで保存された配置があれば、それを使う(端末で読み直さない)。
    final pending = <StudyPage>[];
    for (final page in ctrl.doc.pages) {
      if (service.cached(page) != null) continue;
      if (PageTextLayoutService.hasStoredLayout(page) &&
          await service.storedLayoutFor(page, repo.ensureBlobBytes) != null) {
        continue;
      }
      pending.add(page);
    }
    if (_disposed || !PageTextLayoutService.isAvailablePlatform) return;
    if (pending.isEmpty) return;
    setState(() => _indexTotal = pending.length);
    for (final page in pending) {
      if (_disposed) return;
      try {
        final image = await repo.uiImage(page.imageKey);
        try {
          await service.layoutFor(page, image);
        } finally {
          image.dispose();
        }
      } catch (error) {
        debugPrint('Search indexing failed: $error');
      }
      if (_disposed) return;
      setState(() => _indexed++);
    }
  }

  static String _pageText(StudyPage page) => [
        PageTextLayoutService.instance.cached(page)?.fullText ?? '',
        page.extractedText ?? '',
        page.handwrittenText ?? '',
        for (final note in page.textNotes) note.text,
      ].where((t) => t.trim().isNotEmpty).join('\n');

  List<_PageHit> _search(String query) {
    final target = normalizeForSearch(query);
    if (target.isEmpty) return const [];
    final hits = <_PageHit>[];
    final pages = ctrl.doc.pages;
    for (var i = 0; i < pages.length; i++) {
      if (_currentPageOnly && i != ctrl.pageIndex) continue;
      final text = _pageText(pages[i]);
      if (text.isEmpty) continue;
      // 正規化した文字列で探し、元の文字列の近くを切り出して見せる。
      final normalized = normalizeForSearch(text);
      var count = 0;
      var first = -1;
      var from = 0;
      while (true) {
        final at = normalized.indexOf(target, from);
        if (at < 0) break;
        if (first < 0) first = at;
        count++;
        from = at + target.length;
      }
      if (count == 0) continue;
      final compact = text.replaceAll(RegExp(r'\s+'), ' ');
      final ratio = first / normalized.length;
      final center = (compact.length * ratio).round();
      final start = (center - 18).clamp(0, compact.length);
      final end = (center + 30).clamp(0, compact.length);
      hits.add(_PageHit(
        i,
        '${start > 0 ? '…' : ''}${compact.substring(start, end)}'
        '${end < compact.length ? '…' : ''}',
        count,
      ));
    }
    return hits;
  }

  @override
  Widget build(BuildContext context) {
    final hits = _search(_query.text);
    final indexing = _indexTotal > 0 && _indexed < _indexTotal;
    final total = hits.fold<int>(0, (sum, h) => sum + h.count);
    return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyG, meta: true): () =>
              _step(hits, 1),
          const SingleActivator(LogicalKeyboardKey.keyG,
              meta: true, shift: true): () => _step(hits, -1),
          const SingleActivator(LogicalKeyboardKey.keyG, control: true): () =>
              _step(hits, 1),
          const SingleActivator(LogicalKeyboardKey.keyG,
              control: true, shift: true): () => _step(hits, -1),
        },
        child: Material(
          color: AppleDesign.background(context),
          child: SafeArea(
            left: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _query,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          onChanged: (value) {
                            ctrl.setSearchQuery(value);
                            setState(() => _current = -1);
                          },
                          onSubmitted: (_) => _step(hits, 1),
                          decoration: InputDecoration(
                            hintText: '検索',
                            prefixIcon:
                                const Icon(LucideIcons.search300, size: 20),
                            isDense: true,
                            filled: true,
                            fillColor: AppleDesign.label(context)
                                .withValues(alpha: 0.06),
                            border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(AppleDesign.radiusMd),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          ctrl.setSearchQuery('');
                          widget.onClose();
                        },
                        child: const Text('キャンセル'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PopupMenuButton<bool>(
                      initialValue: _currentPageOnly,
                      onSelected: (value) =>
                          setState(() => _currentPageOnly = value),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: false, child: Text('すべてのページ')),
                        PopupMenuItem(value: true, child: Text('このページ')),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _currentPageOnly ? 'このページ' : 'すべてのページ',
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w600),
                            ),
                            const Icon(Icons.expand_more_rounded, size: 20),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (total > 0)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 8, 4),
                    child: Row(
                      children: [
                        Text(
                          _current < 0 ? '$total件' : '${_current + 1}/$total',
                          key: const ValueKey('search-counter'),
                          style: AppleDesign.caption(context),
                        ),
                        const Spacer(),
                        IconButton(
                          key: const ValueKey('search-prev'),
                          tooltip: '前の一致 (⇧⌘G)',
                          constraints:
                              const BoxConstraints(minWidth: 44, minHeight: 44),
                          icon: const Icon(LucideIcons.chevronUp300),
                          onPressed: () => _step(hits, -1),
                        ),
                        IconButton(
                          key: const ValueKey('search-next'),
                          tooltip: '次の一致 (⌘G)',
                          constraints:
                              const BoxConstraints(minWidth: 44, minHeight: 44),
                          icon: const Icon(LucideIcons.chevronDown300),
                          onPressed: () => _step(hits, 1),
                        ),
                      ],
                    ),
                  ),
                if (indexing)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LinearProgressIndicator(
                          value: _indexed / _indexTotal,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        const SizedBox(height: 4),
                        Text('文字を読み取っています $_indexed / $_indexTotal',
                            style: AppleDesign.caption(context)
                                .copyWith(fontSize: 12)),
                      ],
                    ),
                  ),
                Expanded(
                  child: _query.text.trim().isEmpty
                      ? _emptyState(context)
                      : hits.isEmpty
                          ? Center(
                              child: Text('見つかりませんでした',
                                  style: AppleDesign.caption(context)),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(10, 4, 10, 16),
                              itemCount: hits.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (context, index) =>
                                  _hitTile(context, hits[index]),
                            ),
                ),
              ],
            ),
          ),
        ));
  }

  Widget _emptyState(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.fileSearch300,
                  size: 56, color: AppleDesign.secondaryLabel(context)),
              const SizedBox(height: 14),
              Text(
                'テキストと手書き内容の検索に対応',
                textAlign: TextAlign.center,
                style: AppleDesign.caption(context),
              ),
            ],
          ),
        ),
      );

  Widget _hitTile(BuildContext context, _PageHit hit) {
    final selected = hit.pageIndex == ctrl.pageIndex;
    return Pressable(
      onTap: () => widget.onOpenPage(hit.pageIndex),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: selected
              ? AppleDesign.tint(context).withValues(alpha: 0.12)
              : AppleDesign.label(context).withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(AppleDesign.radiusMd),
          border: Border.all(color: AppleDesign.hairline(context)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '${hit.pageIndex + 1}ページ',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                Text('${hit.count}件', style: AppleDesign.caption(context)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              hit.snippet,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppleDesign.caption(context),
            ),
          ],
        ),
      ),
    );
  }
}
