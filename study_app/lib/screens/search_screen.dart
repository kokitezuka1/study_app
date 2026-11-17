import 'package:flutter/material.dart';
import '../widgets/content_width.dart';
import 'package:provider/provider.dart';

import '../data/claude_service.dart';
import '../data/handwriting_recognition_service.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../state/library_provider.dart';
import 'document_screen.dart';

/// 全ノート横断のキーワード検索画面。
/// 検索自体はローカル(抽出済みテキスト+タイトル/教科)で行い、
/// 未取り込みページのテキスト抽出だけ自宅サーバーのClaudeを使う。
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

/// 検索結果1件分(ヒットしたページ)。
/// 認識・抽出した文字を、ノートの最新の内容に書き込んで保存する。
/// 認識には時間がかかるので、手元に持っている古いノートをそのまま保存すると、
/// その間にノート側で書いた分を消してしまう。保存の直前に読み直し、
/// 文字の欄だけを書き換える。
Future<void> saveIndexedText(
  StudyRepository repo,
  String documentId, {
  Map<String, String> handwritten = const {},
  Map<String, String> extracted = const {},
}) async {
  final latest = repo.documentById(documentId);
  if (latest == null) return;
  var changed = false;
  for (final page in latest.pages) {
    final h = handwritten[page.id];
    if (h != null) {
      page.handwrittenText = h;
      changed = true;
    }
    final e = extracted[page.id];
    if (e != null) {
      page.extractedText = e;
      changed = true;
    }
  }
  if (changed) await repo.save(latest);
}

/// 文字を読み取る対象のページか。白紙・罫線などのテンプレートのページやフリーボードは、
/// 読み取る文字が無いので「未取り込み」に数えない。
bool needsTextImport(StudyPage page) =>
    page.extractedText == null &&
    page.backgroundTemplateStyle == null &&
    !page.infiniteBoard;

/// ライブラリの検索欄用: 題名・教科・フォルダ・本文(画像の文字・手書き・テキストボックス)の
/// どれかに [lowerQuery](小文字にしたもの)が入っているノートか。
bool noteMatchesQuery(StudyDocument doc, String lowerQuery) {
  if (doc.title.toLowerCase().contains(lowerQuery) ||
      doc.subject.toLowerCase().contains(lowerQuery) ||
      doc.group.toLowerCase().contains(lowerQuery)) {
    return true;
  }
  for (final page in doc.pages) {
    if ((page.extractedText?.toLowerCase().contains(lowerQuery) ?? false) ||
        (page.handwrittenText?.toLowerCase().contains(lowerQuery) ?? false)) {
      return true;
    }
    for (final note in page.textNotes) {
      if (note.text.toLowerCase().contains(lowerQuery)) return true;
    }
  }
  return false;
}

/// 大文字小文字を区別せず [query] を探す(文字数が変わる小文字化をしないので、位置がずれない)。
RegExp _queryPattern(String query) =>
    RegExp(RegExp.escape(query), caseSensitive: false, unicode: true);

class _SearchHit {
  _SearchHit({
    required this.doc,
    required this.pageIndex,
    required this.snippet,
    required this.titleHit,
  });

  final StudyDocument doc;
  final int pageIndex;

  /// ヒット箇所の前後を切り出したテキスト。タイトル/教科ヒット時はnull。
  final String? snippet;

  /// タイトル・教科でのヒットか(スニペットなしで表示する)。
  final bool titleHit;
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _query = TextEditingController();
  bool _indexing = false;
  int _indexDone = 0;
  int _indexTotal = 0;
  String? _indexError;
  bool _handwritingIndexing = false;
  int _handwritingDone = 0;
  int _handwritingTotal = 0;
  String? _handwritingError;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// 未取り込み(extractedTextがnull)のページ数。
  int _pendingCount(List<StudyDocument> docs) {
    var n = 0;
    for (final d in docs) {
      n += d.pages.where(needsTextImport).length;
    }
    return n;
  }

  int _pendingHandwritingCount(List<StudyDocument> docs) {
    var count = 0;
    for (final doc in docs) {
      count += doc.pages
          .where((page) =>
              page.strokes.any((stroke) => !stroke.isMarker) &&
              page.handwrittenText == null)
          .length;
    }
    return count;
  }

  Future<void> _runHandwritingIndexing() async {
    if (_handwritingIndexing) return;
    final docs = context.read<LibraryProvider>().documents;
    final repo = context.read<StudyRepository>();
    final service = HandwritingRecognitionService();
    final total = _pendingHandwritingCount(docs);
    if (total == 0) return;
    setState(() {
      _handwritingIndexing = true;
      _handwritingDone = 0;
      _handwritingTotal = total;
      _handwritingError = null;
    });
    try {
      for (final doc in docs) {
        final handwritten = <String, String>{};
        for (final page in doc.pages) {
          if (page.handwrittenText != null ||
              !page.strokes.any((stroke) => !stroke.isMarker)) {
            continue;
          }
          final image = await repo.uiImage(page.imageKey);
          try {
            final text = await service.recognizePage(page, image);
            if (text != null) {
              page.handwrittenText = text;
              handwritten[page.id] = text;
            }
          } finally {
            image.dispose();
          }
          if (mounted) setState(() => _handwritingDone++);
        }
        if (handwritten.isNotEmpty) {
          await saveIndexedText(repo, doc.id, handwritten: handwritten);
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _handwritingError = '手書きの認識に失敗しました: $error');
      }
    } finally {
      if (mounted) setState(() => _handwritingIndexing = false);
    }
  }

  /// 未取り込みページのテキストを1ページずつ抽出して保存する。
  /// ドキュメント単位でまとめて保存するので、途中で失敗しても
  /// 完了済みドキュメントの分は残り、再実行で続きから取り込める。
  Future<void> _runIndexing() async {
    if (_indexing) return;
    final docs = context.read<LibraryProvider>().documents;
    final repo = context.read<StudyRepository>();
    final claude = ClaudeService();
    final total = _pendingCount(docs);
    if (total == 0) return;

    setState(() {
      _indexing = true;
      _indexDone = 0;
      _indexTotal = total;
      _indexError = null;
    });

    try {
      for (final doc in docs) {
        final extracted = <String, String>{};
        for (final page in doc.pages) {
          if (!needsTextImport(page)) continue;
          final bytes = await repo.ensureImageBytes(page.imageKey);
          if (bytes == null) {
            // 画像が取得できないページはスキップ(次回また試す)。
            if (mounted) setState(() => _indexDone++);
            continue;
          }
          final text = await claude.extractPageText(bytes);
          if (text != null) {
            page.extractedText = text;
            extracted[page.id] = text;
          }
          if (mounted) setState(() => _indexDone++);
        }
        if (extracted.isNotEmpty) {
          await saveIndexedText(repo, doc.id, extracted: extracted);
        }
      }
    } catch (e) {
      if (mounted) setState(() => _indexError = 'テキストの取り込みに失敗しました: $e');
    } finally {
      if (mounted) setState(() => _indexing = false);
    }
  }

  List<_SearchHit> _search(List<StudyDocument> docs, String rawQuery) {
    final query = rawQuery.trim();
    if (query.isEmpty) return const [];
    final pattern = _queryPattern(query);
    final hits = <_SearchHit>[];
    for (final doc in docs) {
      if (pattern.hasMatch(doc.title) || pattern.hasMatch(doc.subject)) {
        hits.add(
            _SearchHit(doc: doc, pageIndex: 0, snippet: null, titleHit: true));
      }
      for (var i = 0; i < doc.pages.length; i++) {
        final page = doc.pages[i];
        // 画像の文字・手書き・打ち込んだテキストボックスの文字。
        final text = [
          page.extractedText,
          page.handwrittenText,
          for (final note in page.textNotes) note.text,
        ].whereType<String>().where((value) => value.isNotEmpty).join('\n');
        if (text.isEmpty) continue;
        final match = pattern.firstMatch(text);
        if (match == null) continue;
        hits.add(_SearchHit(
          doc: doc,
          pageIndex: i,
          snippet: _makeSnippet(text, match.start, match.end - match.start),
          titleHit: false,
        ));
      }
    }
    return hits;
  }

  /// ヒット位置の前後を切り出す(改行はスペースに潰す)。
  String _makeSnippet(String text, int pos, int matchLen) {
    const before = 20;
    const after = 40;
    final start = (pos - before).clamp(0, text.length);
    final end = (pos + matchLen + after).clamp(0, text.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < text.length ? '…' : '';
    final body = text.substring(start, end).replaceAll(RegExp(r'\s+'), ' ');
    return '$prefix$body$suffix';
  }

  Future<void> _openHit(_SearchHit hit) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            DocumentScreen(doc: hit.doc, initialPageIndex: hit.pageIndex),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final docs = context.watch<LibraryProvider>().documents;
    final pending = _pendingCount(docs);
    final pendingHandwriting = _pendingHandwritingCount(docs);
    final hits = _search(docs, _query.text);

    return Scaffold(
      appBar: AppBar(title: const Text('ノートを検索')),
      body: ContentWidth(
          child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              controller: _query,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'キーワードを入力(例: 二次関数)',
                border: const OutlineInputBorder(),
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _query.clear();
                          setState(() {});
                        },
                      ),
              ),
            ),
          ),
          if (_indexing)
            ListTile(
              leading: const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              title: Text('テキストを取り込み中 ($_indexDone/$_indexTotal)'),
              subtitle: const Text('AIがページの文字を読み取っています'),
            )
          else if (pending > 0)
            MaterialBanner(
              content: Text('未取り込みのページが $pending ページあります。'
                  '取り込むと本文からも検索できます(AIを$pending回呼び出します)。'),
              leading: const Icon(Icons.text_snippet_outlined),
              actions: [
                TextButton(
                  onPressed: _runIndexing,
                  child: const Text('テキストを取り込む'),
                ),
              ],
            ),
          if (_indexError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(_indexError!,
                  style: TextStyle(color: theme.colorScheme.error)),
            ),
          if (HandwritingRecognitionService.isAvailablePlatform)
            if (_handwritingIndexing)
              ListTile(
                leading: const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                title: Text('手書きを認識中 ($_handwritingDone/$_handwritingTotal)'),
                subtitle: const Text('Appleの文字認識を端末内で実行しています'),
              )
            else if (pendingHandwriting > 0)
              MaterialBanner(
                content: Text(
                  '検索へ追加できる手書きが $pendingHandwriting ページあります。',
                ),
                leading: const Icon(Icons.draw_outlined),
                actions: [
                  TextButton(
                    onPressed: _runHandwritingIndexing,
                    child: const Text('手書きを取り込む'),
                  ),
                ],
              ),
          if (_handwritingError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                _handwritingError!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          Expanded(
            child: _query.text.trim().isEmpty
                ? _hintView(theme)
                : hits.isEmpty
                    ? Center(
                        child: Text('「${_query.text.trim()}」は見つかりませんでした',
                            style: theme.textTheme.bodyMedium
                                ?.copyWith(color: theme.colorScheme.outline)),
                      )
                    : ListView.builder(
                        itemCount: hits.length,
                        itemBuilder: (context, i) => _hitTile(theme, hits[i]),
                      ),
          ),
        ],
      )),
    );
  }

  Widget _hintView(ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'ノートのタイトル・教科・本文・テキストボックス・認識済みの手書きから検索できます。',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.outline),
        ),
      ),
    );
  }

  Widget _hitTile(ThemeData theme, _SearchHit hit) {
    return ListTile(
      leading: Icon(
          hit.titleHit ? Icons.description_outlined : Icons.find_in_page,
          color: theme.colorScheme.primary),
      title: Text(
        hit.titleHit
            ? hit.doc.title
            : '${hit.doc.title} — ${hit.pageIndex + 1}ページ目',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: hit.snippet == null
          ? (hit.doc.subject.isEmpty ? null : Text(hit.doc.subject))
          : _highlightedSnippet(theme, hit.snippet!),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _openHit(hit),
    );
  }

  /// スニペット内の検索語を太字+プライマリ色で強調する。
  Widget _highlightedSnippet(ThemeData theme, String snippet) {
    final query = _query.text.trim();
    final spans = <TextSpan>[];
    var i = 0;
    if (query.isEmpty) {
      spans.add(TextSpan(text: snippet));
    } else {
      for (final m in _queryPattern(query).allMatches(snippet)) {
        if (m.end == m.start) continue;
        if (m.start > i) {
          spans.add(TextSpan(text: snippet.substring(i, m.start)));
        }
        spans.add(TextSpan(
          text: snippet.substring(m.start, m.end),
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: theme.colorScheme.primary,
          ),
        ));
        i = m.end;
      }
      if (i < snippet.length) spans.add(TextSpan(text: snippet.substring(i)));
    }
    return Text.rich(
      TextSpan(style: theme.textTheme.bodySmall, children: spans),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}
