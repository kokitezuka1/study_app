import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/ref_book.dart';
import '../models/models.dart';

/// 参考書のページを、本のページ番号で選んで今のノートに貼る。
///
/// [documents] は参考書にできるノート(取り込んだPDFのノート)の候補、[loadImage] はページ画像の
/// 取り出し、[onPaste] は選んだページの画像を貼る処理、[onBuildTable] はページ番号を読んで
/// 対応表をつくる処理(裏で進む)。[store] は登録の保存先(テスト用に差し替えられる)。
Future<void> showRefBookSheet(
  BuildContext context, {
  required List<StudyDocument> documents,
  required Future<Uint8List?> Function(String imageKey) loadImage,
  required Future<void> Function(Uint8List bytes, String label) onPaste,
  required Future<void> Function(RefBook book, StudyDocument doc) onBuildTable,
  RefBooks? store,
  bool openSettings = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.92,
      child: RefBookSheet(
        documents: documents,
        loadImage: loadImage,
        onPaste: onPaste,
        onBuildTable: onBuildTable,
        store: store ?? RefBooks.instance,
        openSettings: openSettings,
      ),
    ),
  );
}

class RefBookSheet extends StatefulWidget {
  const RefBookSheet({
    super.key,
    required this.documents,
    required this.loadImage,
    required this.onPaste,
    required this.onBuildTable,
    required this.store,
    this.openSettings = false,
  });

  final List<StudyDocument> documents;
  final Future<Uint8List?> Function(String imageKey) loadImage;
  final Future<void> Function(Uint8List bytes, String label) onPaste;
  final Future<void> Function(RefBook book, StudyDocument doc) onBuildTable;
  final RefBooks store;
  final bool openSettings;

  @override
  State<RefBookSheet> createState() => _RefBookSheetState();
}

enum _View { paste, list, edit, table }

class _AnchorFields {
  _AnchorFields(int book, int pdf, this.side)
      : book = TextEditingController(text: '$book'),
        pdf = TextEditingController(text: '$pdf');
  final TextEditingController book;
  final TextEditingController pdf;
  int side;
  void dispose() {
    book.dispose();
    pdf.dispose();
  }
}

String _sideLabel(int side) => switch (side) {
      RefBookLocation.left => '左',
      RefBookLocation.right => '右',
      _ => '全体',
    };

class _RefBookSheetState extends State<RefBookSheet> {
  _View _view = _View.paste;
  String? _bookId;
  final _page = TextEditingController();

  /// 手で半ページずらした場所(その本のページだけ。番号や本を変えたら捨てる)。
  RefBookLocation? _override;
  bool _pasting = false;

  // 画像の取り出しの使い回し(同じ場所のあいだは取り直さない)。
  String? _previewKey;
  Future<Uint8List?>? _preview;

  // 編集中の参考書。
  String? _editId;
  final _name = TextEditingController();
  String _editNoteId = '';
  String _editNoteTitle = '';
  double _editSplit = 50;
  final List<_AnchorFields> _anchors = [];
  String? _editError;

  @override
  void initState() {
    super.initState();
    final books = widget.store.books;
    _bookId = books.any((b) => b.id == widget.store.lastUsedId)
        ? widget.store.lastUsedId
        : (books.isEmpty ? null : books.first.id);
    if (books.isEmpty) {
      _loadEdit(null);
      _view = _View.edit;
    } else if (widget.openSettings) {
      _view = _View.list;
    }
  }

  @override
  void dispose() {
    _page.dispose();
    _name.dispose();
    for (final a in _anchors) {
      a.dispose();
    }
    super.dispose();
  }

  StudyDocument? _docOf(RefBook book) {
    for (final d in widget.documents) {
      if (d.id == book.noteId) return d;
    }
    return null;
  }

  List<bool> _spreadsOf(StudyDocument doc) => [
        for (final p in doc.pages) pageIsSpread(p.imageWidth, p.imageHeight)
      ];

  // ---------------------------------------------------------------- 貼る

  Future<Uint8List?> _cropped(
      StudyDocument doc, RefBookLocation loc, double split) async {
    final bytes = await widget.loadImage(doc.pages[loc.pdfPage - 1].imageKey);
    if (bytes == null) return null;
    return cropRefBookHalf(bytes, side: loc.side, split: split);
  }

  Widget _buildingNotice(RefBook book) {
    final p = widget.store.progress[book.id];
    if (p == null) return const SizedBox.shrink();
    final text = p.failed
        ? '対応表をつくれませんでした。設定から作り直せます'
        : p.paused
            ? '対応表づくりを止めています(電源につなぐか、設定から作り直してください)'
            : 'ページ番号を読んで対応表をつくっています… ${p.done}/${p.total}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );
  }

  Widget _pasteView(BuildContext context) {
    final books = widget.store.books;
    final book = widget.store.byId(_bookId) ?? books.first;
    final doc = _docOf(book);
    final number = int.tryParse(_page.text);
    final scheme = Theme.of(context).colorScheme;

    final spreads = doc == null ? const <bool>[] : _spreadsOf(doc);
    RefBookLocation? auto;
    String? problem;
    if (doc == null) {
      problem = '「${book.name}」のもとのノートが見つかりません。参考書の設定で選び直してください';
    } else if (number != null && number >= 1) {
      auto = book.locate(number, spreads);
      if (auto == null) {
        if (book.isGap(number, spreads)) {
          problem = '本の$numberページは、PDFにありません(抜けているページのようです)';
        } else if (!book.hasTable && book.anchors.isEmpty) {
          problem = widget.store.progress.containsKey(book.id)
              ? '対応表をつくっている途中です。終わるまでお待ちください'
              : '対応表がまだありません。右上の設定でつくってください';
        } else {
          problem = '本の$numberページは、取り込んだPDFにありません';
        }
      }
    }
    final loc = _override ?? auto;

    Widget preview;
    if (doc != null && loc != null) {
      final key = '${doc.pages[loc.pdfPage - 1].imageKey}|${loc.side}|${book.splitPercent}';
      if (_previewKey != key) {
        _previewKey = key;
        _preview = _cropped(doc, loc, book.split);
      }
      preview = FutureBuilder<Uint8List?>(
        future: _preview,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final bytes = snap.data;
          if (bytes == null) {
            return const Center(child: Text('このページの画像を読み込めませんでした'));
          }
          return Image.memory(bytes,
              fit: BoxFit.contain, cacheWidth: 900, gaplessPlayback: true);
        },
      );
    } else {
      preview = Center(
        child: Text(
          problem ?? 'ページ番号を入れると、ここに確認が出ます',
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }

    final prevLoc = loc == null || doc == null
        ? null
        : book.shifted(loc, -1, spreads);
    final nextLoc = loc == null || doc == null
        ? null
        : book.shifted(loc, 1, spreads);
    final changed = _override != null && _override != auto;

    return Column(
      children: [
        ListTile(
          title: const Text('参考書のページを貼る',
              style: TextStyle(fontWeight: FontWeight.w700)),
          trailing: IconButton(
            key: const ValueKey('ref-book-settings'),
            tooltip: '参考書の設定',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => setState(() => _view = _View.list),
          ),
        ),
        if (books.length > 1)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final b in books)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(b.name),
                      selected: b.id == book.id,
                      onSelected: (_) => setState(() {
                        _bookId = b.id;
                        _override = null;
                      }),
                    ),
                  ),
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(book.name,
                  style: Theme.of(context).textTheme.titleSmall),
            ),
          ),
        _buildingNotice(book),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            key: const ValueKey('ref-book-page'),
            controller: _page,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() => _override = null),
            decoration: InputDecoration(
              labelText: '本のページ番号',
              suffixText: 'ページ',
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              isDense: true,
            ),
          ),
        ),
        if (doc != null && loc != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('ref-book-prev'),
                  tooltip: '半ページ前にずらす',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: prevLoc == null
                      ? null
                      : () => setState(() => _override = prevLoc),
                ),
                Expanded(
                  child: Text(
                    '本の$numberページ → PDFの${loc.pdfPage}ページ目'
                    '${loc.side == 0 ? '' : 'の${_sideLabel(loc.side)}'}'
                    '${changed ? '(ずらし中)' : ''}',
                    textAlign: TextAlign.center,
                    key: const ValueKey('ref-book-mapping'),
                  ),
                ),
                IconButton(
                  key: const ValueKey('ref-book-next'),
                  tooltip: '半ページ後ろにずらす',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: nextLoc == null
                      ? null
                      : () => setState(() => _override = nextLoc),
                ),
              ],
            ),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Padding(padding: const EdgeInsets.all(8), child: preview),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              if (changed && number != null)
                Expanded(
                  child: TextButton(
                    key: const ValueKey('ref-book-fix'),
                    onPressed: () {
                      widget.store.upsert(book.copyWith(
                          entries: book.withManual(number, loc!)));
                      setState(() => _override = null);
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        SnackBar(
                            content: Text('本の$numberページの場所を覚えました')),
                      );
                    },
                    child: const Text('この本のページの場所を直す'),
                  ),
                )
              else
                const Spacer(),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('ref-book-paste'),
                onPressed: doc == null || loc == null || _pasting
                    ? null
                    : () => _paste(book, doc, number!, loc),
                child: const Text('貼る'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _paste(
      RefBook book, StudyDocument doc, int number, RefBookLocation loc) async {
    setState(() => _pasting = true);
    try {
      final bytes = await _cropped(doc, loc, book.split);
      if (bytes == null) {
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(content: Text('このページの画像を読み込めませんでした')));
        }
        return;
      }
      widget.store.lastUsedId = book.id;
      await widget.onPaste(bytes, '${book.name} p.$number');
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _pasting = false);
    }
  }

  // ---------------------------------------------------------------- 設定の一覧

  Widget _listView(BuildContext context) {
    final books = widget.store.books;
    return Column(
      children: [
        ListTile(
          leading: IconButton(
            tooltip: '戻る',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() => _view = _View.paste),
          ),
          title: const Text('参考書の設定',
              style: TextStyle(fontWeight: FontWeight.w700)),
        ),
        Expanded(
          child: ListView(
            children: [
              for (final b in books)
                ListTile(
                  title: Text(b.name),
                  subtitle: Text(_docOf(b)?.title ?? 'ノートが見つかりません'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => setState(() {
                    _loadEdit(b);
                    _view = _View.edit;
                  }),
                ),
              ListTile(
                key: const ValueKey('ref-book-add'),
                leading: const Icon(Icons.add),
                title: const Text('参考書を登録'),
                onTap: () => setState(() {
                  _loadEdit(null);
                  _view = _View.edit;
                }),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- 設定の編集

  /// 編集欄に [book] の内容を入れる(状態の更新は呼び出し側)。
  void _loadEdit(RefBook? book) {
    for (final a in _anchors) {
      a.dispose();
    }
    _anchors.clear();
    _editId = book?.id;
    _editNoteId = book?.noteId ?? '';
    _editNoteTitle = book == null
        ? ''
        : widget.documents
                .where((d) => d.id == book.noteId)
                .map((d) => d.title)
                .firstOrNull ??
            '';
    _name.text = book?.name ?? '';
    _editSplit = book?.splitPercent ?? 50;
    for (final a in book?.anchors ?? const <RefBookAnchor>[]) {
      _anchors.add(_AnchorFields(a.bookPage, a.pdfPage, a.side));
    }
    _editError = null;
  }

  Future<void> _pickNote() async {
    final picked = await showDialog<StudyDocument>(
      context: context,
      builder: (_) => _NotePicker(documents: widget.documents),
    );
    if (picked == null) return;
    setState(() {
      // 名前が空か、前のノートの名前のままなら、選んだノートの名前にする。
      if (_name.text.trim().isEmpty || _name.text == _editNoteTitle) {
        _name.text = picked.title;
      }
      _editNoteId = picked.id;
      _editNoteTitle = picked.title;
    });
  }

  /// 編集中の内容を保存する。ノートを選び直した・新しい本なら、対応表をつくり直す。
  RefBook? _saveEdit() {
    if (_editNoteId.isEmpty) {
      setState(() => _editError = '参考書にするノートを選んでください');
      return null;
    }
    final anchors = <RefBookAnchor>[];
    for (final a in _anchors) {
      final b = int.tryParse(a.book.text.trim());
      final p = int.tryParse(a.pdf.text.trim());
      if (b == null || p == null || b < 1 || p < 1) {
        setState(() => _editError = 'ページ番号は1以上の数字で入れてください');
        return null;
      }
      anchors.add(RefBookAnchor(b, p, a.side));
    }
    final old = widget.store.byId(_editId);
    final sameNote = old != null && old.noteId == _editNoteId;
    final name = _name.text.trim().isEmpty ? _editNoteTitle : _name.text.trim();
    final book = RefBook(
      id: _editId ?? RefBooks.newId(),
      name: name,
      noteId: _editNoteId,
      splitPercent: _editSplit,
      rtl: sameNote ? old.rtl : false,
      entries: sameNote ? old.entries : const [],
      anchors: anchors,
    );
    widget.store.upsert(book);
    _editId = book.id;
    _bookId = book.id;
    return book;
  }

  void _buildTableFor(RefBook book) {
    final doc = _docOf(book);
    if (doc != null) unawaited(widget.onBuildTable(book, doc));
  }

  Widget _editView(BuildContext context) {
    final hasBooks = widget.store.books.isNotEmpty;
    final saved = widget.store.byId(_editId);
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final progress = saved == null ? null : widget.store.progress[saved.id];
        return Column(
          children: [
            ListTile(
              leading: hasBooks
                  ? IconButton(
                      tooltip: '戻る',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => setState(() => _view = _View.list),
                    )
                  : null,
              title: Text(_editId == null ? '参考書を登録' : '参考書を編集',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              trailing: saved == null
                  ? null
                  : TextButton(
                      onPressed: () {
                        widget.store.remove(saved.id);
                        setState(() {
                          _bookId = widget.store.books.firstOrNull?.id;
                          if (widget.store.books.isEmpty) {
                            _loadEdit(null);
                            _view = _View.edit;
                          } else {
                            _view = _View.list;
                          }
                        });
                      },
                      child: Text('削除',
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  if (!hasBooks)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                          'アプリに取り込んだ参考書のPDFのノートを選びます。ページ番号を読んで、本のページとPDFのページの対応表を自動でつくります(見開きのスキャンにも対応)。'),
                    ),
                  ListTile(
                    key: const ValueKey('ref-book-pick-note'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.menu_book_outlined),
                    title: Text(
                        _editNoteId.isEmpty ? 'ノートを選ぶ' : _editNoteTitle),
                    subtitle: const Text('参考書にするPDFのノート'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _pickNote,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('ref-book-name'),
                    controller: _name,
                    decoration: InputDecoration(
                      labelText: '名前(例: 古文単語帳)',
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12)),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('見開きの中央の位置: ${_editSplit.round()}%',
                      style: Theme.of(context).textTheme.titleSmall),
                  Text('見開きのスキャンを、左右に分ける位置です。合わない本だけ動かします。',
                      style: Theme.of(context).textTheme.bodySmall),
                  Slider(
                    key: const ValueKey('ref-book-split'),
                    value: _editSplit,
                    min: 30,
                    max: 70,
                    divisions: 40,
                    label: '${_editSplit.round()}%',
                    onChanged: (v) => setState(() => _editSplit = v),
                  ),
                  const SizedBox(height: 8),
                  Text('予備の対応(読み取りがうまくいかない本用)',
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                      '例: 本の12ページが、PDFの14ページ目の左。そこから半ページずつ数えます。',
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  for (var i = 0; i < _anchors.length; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        children: [
                          const Text('本の'),
                          _numberField(
                              _anchors[i].book, 'ref-book-anchor-book-$i'),
                          const Text('ページ = PDFの'),
                          _numberField(
                              _anchors[i].pdf, 'ref-book-anchor-pdf-$i'),
                          const Text('ページ目'),
                          DropdownButton<int>(
                            value: _anchors[i].side,
                            items: [
                              for (final s in const [0, 1, 2])
                                DropdownMenuItem(
                                    value: s, child: Text(_sideLabel(s))),
                            ],
                            onChanged: (v) =>
                                setState(() => _anchors[i].side = v ?? 0),
                          ),
                          IconButton(
                            tooltip: 'この対応を消す',
                            icon: const Icon(Icons.remove_circle_outline),
                            onPressed: () => setState(() {
                              _anchors.removeAt(i).dispose();
                            }),
                          ),
                        ],
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () =>
                          setState(() => _anchors.add(_AnchorFields(1, 1, 0))),
                      icon: const Icon(Icons.add),
                      label: const Text('対応を足す'),
                    ),
                  ),
                  if (saved != null) ...[
                    const Divider(),
                    Text(
                        saved.hasTable
                            ? '対応表: ${saved.entries.length}行'
                            : '対応表: まだありません',
                        style: Theme.of(context).textTheme.titleSmall),
                    if (progress != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(progress.failed
                            ? 'つくれませんでした。もう一度お試しください'
                            : progress.paused
                                ? '電池の節約中のため止めています'
                                : 'ページ番号を読んでいます… ${progress.done}/${progress.total}'),
                      ),
                    Row(
                      children: [
                        TextButton(
                          key: const ValueKey('ref-book-rebuild'),
                          onPressed: progress != null && !progress.failed &&
                                  !progress.paused
                              ? null
                              : () {
                                  final b = _saveEdit();
                                  if (b != null) _buildTableFor(b);
                                },
                          child: Text(saved.hasTable ? '対応表を作り直す' : '対応表をつくる'),
                        ),
                        TextButton(
                          key: const ValueKey('ref-book-show-table'),
                          onPressed: saved.entries.isEmpty
                              ? null
                              : () => setState(() => _view = _View.table),
                          child: const Text('対応表を見る・直す'),
                        ),
                      ],
                    ),
                  ],
                  if (_editError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_editError!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  key: const ValueKey('ref-book-save'),
                  onPressed: () {
                    final wasNew = widget.store.byId(_editId) == null;
                    final oldNote = widget.store.byId(_editId)?.noteId;
                    final b = _saveEdit();
                    if (b == null) return;
                    if (wasNew || oldNote != b.noteId) _buildTableFor(b);
                    setState(() {
                      _override = null;
                      _view = _View.paste;
                    });
                  },
                  child: const Text('保存'),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _numberField(TextEditingController c, String key) => SizedBox(
        width: 64,
        child: TextField(
          key: ValueKey(key),
          controller: c,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      );

  // ---------------------------------------------------------------- 対応表の一覧

  Future<void> _editEntry(RefBook book, RefBookEntry e) async {
    final doc = _docOf(book);
    final pdf = TextEditingController(text: '${e.pdfPage}');
    var side = e.side;
    final result = await showDialog<RefBookLocation>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: Text('本の${e.bookPage}ページの場所'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('ref-book-entry-pdf'),
                controller: pdf,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                    labelText: 'PDFのページ(1〜${doc?.pages.length ?? '?'})',
                    isDense: true),
              ),
              const SizedBox(height: 12),
              SegmentedButton<int>(
                segments: [
                  for (final s in const [0, 1, 2])
                    ButtonSegment(value: s, label: Text(_sideLabel(s))),
                ],
                selected: {side},
                onSelectionChanged: (v) => setLocal(() => side = v.first),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('キャンセル')),
            FilledButton(
              onPressed: () {
                final n = int.tryParse(pdf.text.trim());
                if (n == null ||
                    n < 1 ||
                    (doc != null && n > doc.pages.length)) {
                  return;
                }
                Navigator.pop(context, RefBookLocation(n, side));
              },
              child: const Text('直す'),
            ),
          ],
        ),
      ),
    );
    pdf.dispose();
    if (result == null) return;
    final latest = widget.store.byId(book.id) ?? book;
    widget.store.upsert(
        latest.copyWith(entries: latest.withManual(e.bookPage, result)));
    if (mounted) setState(() {});
  }

  Widget _tableView(BuildContext context) {
    final book = widget.store.byId(_editId);
    if (book == null) return const SizedBox.shrink();
    // 手で直した行を優先して、本のページごとに1行にする。
    final byPage = <int, RefBookEntry>{};
    for (final e in book.entries) {
      final cur = byPage[e.bookPage];
      if (cur == null || (!cur.manual && e.manual)) byPage[e.bookPage] = e;
    }
    final rows = byPage.values.toList()
      ..sort((a, b) => a.bookPage.compareTo(b.bookPage));
    return Column(
      children: [
        ListTile(
          leading: IconButton(
            tooltip: '戻る',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() => _view = _View.edit),
          ),
          title: const Text('対応表',
              style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('タップで場所を直せます(手で直した行が優先されます)'),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: rows.length,
            itemBuilder: (_, i) {
              final e = rows[i];
              return ListTile(
                dense: true,
                title: Text(
                    '本 p.${e.bookPage}  →  PDF ${e.pdfPage}ページ目 ${_sideLabel(e.side)}'),
                trailing: e.manual
                    ? const Text('手で直した')
                    : e.estimated
                        ? const Text('推定')
                        : null,
                onTap: () => _editEntry(book, e),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const SizedBox(height: 8),
        Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.outlineVariant,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Expanded(
          child: switch (_view) {
            _View.paste => ListenableBuilder(
                listenable: widget.store,
                builder: (context, _) => _pasteView(context)),
            _View.list => _listView(context),
            _View.edit => _editView(context),
            _View.table => _tableView(context),
          },
        ),
      ],
    );
  }
}

/// 参考書にするノートを選ぶ(名前で絞り込める)。
class _NotePicker extends StatefulWidget {
  const _NotePicker({required this.documents});
  final List<StudyDocument> documents;

  @override
  State<_NotePicker> createState() => _NotePickerState();
}

class _NotePickerState extends State<_NotePicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final d in widget.documents)
        if (d.pages.isNotEmpty &&
            (_query.isEmpty ||
                d.title.contains(_query) ||
                d.group.contains(_query)))
          d
    ];
    return AlertDialog(
      title: const Text('参考書にするノート'),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              onChanged: (v) => setState(() => _query = v.trim()),
              decoration: InputDecoration(
                hintText: 'ノートを検索',
                prefixIcon: const Icon(Icons.search),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: shown.isEmpty
                  ? const Center(child: Text('見つかりません'))
                  : ListView.separated(
                      itemCount: shown.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) => ListTile(
                        title: Text(shown[i].title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            '${shown[i].group.isEmpty ? '' : '${shown[i].group}  ·  '}${shown[i].pages.length}ページ',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        onTap: () => Navigator.of(context).pop(shown[i]),
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('キャンセル')),
      ],
    );
  }
}
