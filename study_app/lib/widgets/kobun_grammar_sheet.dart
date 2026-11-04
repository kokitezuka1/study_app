import 'package:flutter/material.dart';

import '../data/kanbun_grammar.dart';
import '../data/kobun_grammar.dart';
import '../data/kobun_table_image.dart';

/// 古典文法の辞典を開く。探して、表をそのままノートに貼れる。
/// [onPasteTable] は表の画像を、[onPasteText] は文字(あとから直せる)を貼る。
Future<void> showKobunGrammarSheet(
  BuildContext context, {
  required Future<void> Function(KobunEntry entry, KobunImage image)
      onPasteTable,
  required void Function(KobunEntry entry) onPasteText,
}) {
  return _showSheet(
    context,
    onPasteTable: onPasteTable,
    onPasteText: onPasteText,
    categories: KobunGrammar.categories,
    search: KobunGrammar.search,
    hint: '古典文法を検索(例: む / 推量 / ぬ 識別)',
  );
}

/// 漢文の句形の辞典を開く(使い方は古典文法と同じ)。
Future<void> showKanbunGrammarSheet(
  BuildContext context, {
  required Future<void> Function(KobunEntry entry, KobunImage image)
      onPasteTable,
  required void Function(KobunEntry entry) onPasteText,
}) {
  return _showSheet(
    context,
    onPasteTable: onPasteTable,
    onPasteText: onPasteText,
    categories: KanbunGrammar.categories,
    search: KanbunGrammar.search,
    hint: '漢文の句形を検索(例: 未 / いまだ / 反語 / 使役)',
  );
}

Future<void> _showSheet(
  BuildContext context, {
  required Future<void> Function(KobunEntry entry, KobunImage image)
      onPasteTable,
  required void Function(KobunEntry entry) onPasteText,
  required List<String> categories,
  required List<KobunEntry> Function(String query, {String? category}) search,
  required String hint,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 760),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.92,
      child: _KobunGrammarSheet(
        onPasteTable: onPasteTable,
        onPasteText: onPasteText,
        categories: categories,
        search: search,
        hint: hint,
      ),
    ),
  );
}

class _KobunGrammarSheet extends StatefulWidget {
  const _KobunGrammarSheet({
    required this.onPasteTable,
    required this.onPasteText,
    required this.categories,
    required this.search,
    required this.hint,
  });

  final List<String> categories;
  final List<KobunEntry> Function(String query, {String? category}) search;
  final String hint;

  final Future<void> Function(KobunEntry entry, KobunImage image) onPasteTable;
  final void Function(KobunEntry entry) onPasteText;

  @override
  State<_KobunGrammarSheet> createState() => _KobunGrammarSheetState();
}

class _KobunGrammarSheetState extends State<_KobunGrammarSheet> {
  final _query = TextEditingController();
  String? _category;
  KobunEntry? _selected;
  Future<KobunImage>? _image;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _open(KobunEntry entry) {
    setState(() {
      _selected = entry;
      _image = renderKobunEntry(entry);
    });
  }

  @override
  Widget build(BuildContext context) {
    final entry = _selected;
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
            child: entry == null ? _list(context) : _detail(context, entry)),
      ],
    );
  }

  Widget _list(BuildContext context) {
    final results = widget.search(_query.text, category: _category);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _query,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: widget.hint,
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _query.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(_query.clear),
                    ),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              isDense: true,
            ),
          ),
        ),
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final c in [null, ...widget.categories])
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  child: ChoiceChip(
                    label: Text(c ?? 'すべて'),
                    selected: _category == c,
                    onSelected: (_) => setState(() => _category = c),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: results.isEmpty
              ? const Center(child: Text('見つかりません'))
              : ListView.separated(
                  itemCount: results.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final e = results[i];
                    return ListTile(
                      title: Text(e.title,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(e.preview,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Text(e.category,
                          style: Theme.of(context).textTheme.labelSmall),
                      onTap: () => _open(e),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _detail(BuildContext context, KobunEntry entry) {
    return Column(
      children: [
        ListTile(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: '一覧に戻る',
            onPressed: () => setState(() => _selected = null),
          ),
          title: Text(entry.title,
              style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        Expanded(
          child: FutureBuilder<KobunImage>(
            future: _image,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final image = snap.data;
              if (image == null) {
                return const Center(child: Text('表を作れませんでした'));
              }
              return SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                  child: Image.memory(image.png, fit: BoxFit.fitWidth),
                ),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.table_chart_outlined),
                    label: const Text('表を貼る'),
                    onPressed: () async {
                      final navigator = Navigator.of(context);
                      final image = await _image;
                      if (image == null) return;
                      navigator.pop();
                      await widget.onPasteTable(entry, image);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.text_fields),
                    label: const Text('文字で貼る(直せる)'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onPasteText(entry);
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
