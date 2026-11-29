import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'package:hive_flutter/hive_flutter.dart';

import '../data/flashcards.dart';
import '../data/fsrs.dart';
import '../data/handwriting_recognition_service.dart';
import '../data/pencil_input_service.dart';
import '../widgets/answer_pad.dart';
import '../widgets/apple_design.dart';
import '../widgets/context_menu.dart';
import '../widgets/secretary_dock.dart';
import '../data/app_boxes.dart';

/// 教材から作ったフラッシュカードの一覧(教科ごと)。
class FlashcardsScreen extends StatefulWidget {
  const FlashcardsScreen({super.key});

  @override
  State<FlashcardsScreen> createState() => _FlashcardsScreenState();
}

class _FlashcardsScreenState extends State<FlashcardsScreen> {
  final _store = FlashcardStore.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_store.refresh());
  }

  Future<void> _startDue() async {
    await _store.catchUp();
    if (!mounted) return;
    final cards = <(String, Flashcard)>[
      for (final d in _store.decks)
        for (final c in _store.select(CardRange(deck: d.id, by: 'due')))
          (d.id, c),
    ];
    if (cards.isEmpty) return _message('今日の復習はありません');
    await openFlashcardSession(context, title: '今日の復習', cards: cards);
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final theme = Theme.of(context);
        final decks = _store.decks;
        final stats = {for (final d in decks) d.id: _store.statsOf(d.id)};
        final dueTotal = stats.values.fold(0, (s, v) => s + v.due);
        final total = decks.fold(0, (s, d) => s + d.count);
        final learned = stats.values.fold(0, (s, v) => s + v.learned);
        final bySubject = <String, List<DeckInfo>>{};
        for (final d in decks) {
          (bySubject[d.subject.isEmpty ? 'その他' : d.subject] ??= []).add(d);
        }
        var index = 0;
        return Scaffold(
          appBar: AppBar(
            title: const Text('カード'),
            actions: [
              AnimatedSwitcher(
                duration: Motion.fast,
                child: _store.loading
                    ? const Padding(
                        key: ValueKey('loading'),
                        padding: EdgeInsets.all(14),
                        child: SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : CardSyncButton(store: _store),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: decks.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const IconTile(CupertinoIcons.rectangle_stack_fill,
                            color: AppleDesign.indigo, size: 56),
                        const SizedBox(height: 16),
                        Text(_store.loading ? '読み込んでいます…' : 'まだカードがありません',
                            style: theme.textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text('家のサーバーが、Vault の教材から少しずつ作ります。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                  children: [
                    Entrance(
                      id: 'cards-hero',
                      child: _DueHero(
                        due: dueTotal,
                        learned: learned,
                        total: total,
                        onStart: dueTotal == 0 ? null : _startDue,
                      ),
                    ),
                    for (final e in bySubject.entries) ...[
                      SectionLabel(e.key),
                      Entrance(
                        id: 'cards-${e.key}',
                        index: ++index,
                        child: AppSurface(
                          child: Column(
                            children: [
                              for (var i = 0; i < e.value.length; i++) ...[
                                if (i > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 62),
                                    child: Divider(
                                        height: 0.5,
                                        color: AppleDesign.hairline(context)),
                                  ),
                                _deckTile(
                                    context, e.value[i], stats[e.value[i].id]!),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
        );
      },
    );
  }

  Widget _deckTile(BuildContext context, DeckInfo d,
      ({int learned, int due, int weak, int fresh}) s) {
    final theme = Theme.of(context);
    final ratio = d.count == 0 ? 0.0 : s.learned / d.count;
    return ContextMenuRegion(
      onMenu: (at) => _showDeckMenu(d, s, at),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('deck-${d.id}'),
          onTap: () => _openDeck(d),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
            child: Row(
              children: [
                IconTile(deckIcon(d), size: 32),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(d.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall),
                      const SizedBox(height: 2),
                      Text('${d.styleLabel} ・ ${d.count}枚',
                          style: theme.textTheme.bodySmall),
                      const SizedBox(height: 7),
                      ThinProgress(
                          value: ratio,
                          height: 3,
                          color: ratio >= 1 ? AppleDesign.green : null),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (s.due > 0)
                  _countPill(theme, '${s.due}', AppleDesign.tint(context))
                else if (s.fresh > 0)
                  _countPill(theme, '新 ${s.fresh}', AppleDesign.gray,
                      filled: false),
                const SizedBox(width: 6),
                Icon(CupertinoIcons.chevron_right,
                    size: 15, color: AppleDesign.tertiaryLabel(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openDeck(DeckInfo d) => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => DeckScreen(deckId: d.id)),
      );

  Future<void> _startRange(DeckInfo d, String by, String title) async {
    final cards = _store.select(CardRange(deck: d.id, by: by));
    if (cards.isEmpty) return _message('出すカードがありません');
    await openFlashcardSession(context,
        title: '${d.title} $title', cards: [for (final c in cards) (d.id, c)]);
  }

  /// 束の長押し/右クリックのメニュー(束の画面にある始め方を、開かずに選べる)。
  void _showDeckMenu(
      DeckInfo d, ({int learned, int due, int weak, int fresh}) s, Offset at) {
    showItemContextMenu(
      context,
      globalPosition: at,
      items: [
        ContextMenuItem(
          label: '開く',
          icon: CupertinoIcons.rectangle_stack,
          onTap: () => _openDeck(d),
        ),
        if (s.due > 0)
          ContextMenuItem(
            label: '今日の復習 ${s.due}枚',
            icon: CupertinoIcons.arrow_2_circlepath,
            onTap: () => _startRange(d, 'due', '今日の復習'),
          ),
        if (s.fresh > 0)
          ContextMenuItem(
            label: '新しいカード',
            icon: CupertinoIcons.plus_rectangle_on_rectangle,
            onTap: () => _startRange(d, 'new', '新しいカード'),
          ),
        if (s.weak > 0)
          ContextMenuItem(
            label: '苦手なカード ${s.weak}枚',
            icon: CupertinoIcons.exclamationmark_circle,
            onTap: () => _startRange(d, 'weak', '苦手なカード'),
          ),
      ],
    );
  }
}

/// 束の形に合ったアイコン。
IconData deckIcon(DeckInfo d) {
  if (d.mistakes) return CupertinoIcons.xmark_seal_fill;
  return switch (d.style) {
    'grammar' => CupertinoIcons.textformat_abc,
    'words' => CupertinoIcons.textformat_alt,
    'term' => CupertinoIcons.book_fill,
    'cloze' => CupertinoIcons.text_cursor,
    'kanji' => CupertinoIcons.pencil_outline,
    'kobun' => CupertinoIcons.doc_richtext,
    'pronunciation' => CupertinoIcons.speaker_2_fill,
    _ => CupertinoIcons.rectangle_stack_fill,
  };
}

Widget _countPill(ThemeData theme, String text, Color color,
        {bool filled = true}) =>
    Container(
      constraints: const BoxConstraints(minWidth: 26),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: filled ? color : color.withValues(alpha: 0.12),
        shape: const StadiumBorder(),
      ),
      child: Text(text,
          textAlign: TextAlign.center,
          style: theme.textTheme.labelMedium?.copyWith(
              color: filled ? Colors.white : color,
              fontWeight: FontWeight.w700)),
    );

/// カード一覧のいちばん上: 今日の復習の枚数と、全体の覚えた割合。
class _DueHero extends StatelessWidget {
  const _DueHero({
    required this.due,
    required this.learned,
    required this.total,
    required this.onStart,
  });

  final int due;
  final int learned;
  final int total;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppSurface(
      padding: const EdgeInsets.fromLTRB(18, 14, 16, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('今日の復習',
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: AppleDesign.secondaryLabel(context))),
                const SizedBox(height: 2),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    AnimatedCount(due,
                        style: theme.textTheme.headlineLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ])),
                    const SizedBox(width: 3),
                    Text('枚', style: theme.textTheme.bodySmall),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: 260,
                  child: ThinProgress(
                      value: total == 0 ? 0 : learned / total, height: 3),
                ),
                const SizedBox(height: 6),
                Text('覚えた $learned / $total 枚',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: AppleDesign.tertiaryLabel(context))),
              ],
            ),
          ),
          if (onStart != null)
            FilledButton(onPressed: onStart, child: const Text('始める'))
          else
            Text('今日はすべて完了',
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: AppleDesign.secondaryLabel(context))),
        ],
      ),
    );
  }
}

/// 1つの束: 今日の復習・新しいカード・苦手・範囲を選んで始める。
class DeckScreen extends StatefulWidget {
  const DeckScreen({super.key, required this.deckId});

  final String deckId;

  @override
  State<DeckScreen> createState() => _DeckScreenState();
}

class _DeckScreenState extends State<DeckScreen> {
  final _store = FlashcardStore.instance;

  @override
  void initState() {
    super.initState();
    if (_store.missingParts(widget.deckId)) unawaited(_store.refresh());
  }

  Future<void> _start(CardRange range, String title,
      {bool shuffle = false}) async {
    // ほかの端末で答えた分を受け取ってから選ぶ。
    await _store.catchUp();
    if (!mounted) return;
    var cards = _store.select(range);
    // 番号・ページ・部分で始めたときは、一度正解して次の復習日が先のカードを飛ばす。
    if (const {'no', 'page', 'part'}.contains(range.by)) {
      final left = await unfinishedOrAsk(context, range.deck, cards);
      if (left == null || !mounted) return;
      cards = left;
    }
    if (shuffle) cards.shuffle();
    await _startCards(cards, title);
  }

  Future<void> _startCards(List<Flashcard> cards, String title) async {
    if (cards.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('出すカードがありません')));
      return;
    }
    await openFlashcardSession(context,
        title: title, cards: [for (final c in cards) (widget.deckId, c)]);
  }

  Future<void> _pickNumbers(DeckInfo info) => _pickRange(info, 'no');

  Future<void> _pickPages(DeckInfo info) => _pickRange(info, 'page');

  /// 番号(by=no)かページ(by=page)の範囲を入れて始める。
  Future<void> _pickRange(DeckInfo info, String by) async {
    final from = TextEditingController();
    final to = TextEditingController();
    int? a;
    int? b;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) {
          String? error;
          return StatefulBuilder(builder: (context, setLocal) {
            void submit() {
              final x = int.tryParse(from.text.trim());
              if (x == null) {
                setLocal(() => error = '「から」に数字を入れてください');
                return;
              }
              a = x;
              b = int.tryParse(to.text.trim()) ?? x;
              Navigator.pop(context, true);
            }

            return AlertDialog(
              title: Text(by == 'page' ? 'ページで選ぶ' : '問題番号で選ぶ'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: from,
                          autofocus: true,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(hintText: 'から'),
                        ),
                      ),
                      const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Text('〜')),
                      Expanded(
                        child: TextField(
                          controller: to,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(hintText: 'まで'),
                          onSubmitted: (_) => submit(),
                        ),
                      ),
                    ],
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
                ],
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('やめる')),
                FilledButton(onPressed: submit, child: const Text('始める')),
              ],
            );
          });
        },
      );
      final x = a, y = b;
      if (ok != true || x == null || y == null || !mounted) return;
      final range = CardRange(
          deck: info.id, by: by, from: x < y ? x : y, to: x < y ? y : x);
      await _start(range, range.describe(info));
    } finally {
      from.dispose();
      to.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final theme = Theme.of(context);
        final info = _store.deck(widget.deckId);
        if (info == null) {
          return Scaffold(
              appBar: AppBar(),
              body: const Center(child: Text('このカードはもうありません')));
        }
        final s = _store.statsOf(info.id);
        final ready = !_store.missingParts(info.id);
        return Scaffold(
          appBar: AppBar(),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
            children: [
              Row(
                children: [
                  IconTile(deckIcon(info), size: 44),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(info.title, style: theme.textTheme.headlineSmall),
                        const SizedBox(height: 2),
                        Text(
                            [
                              if (info.subject.isNotEmpty) info.subject,
                              info.styleLabel,
                              '${info.count}枚',
                            ].join(' ・ '),
                            style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                ],
              ),
              AnimatedSize(
                duration: Motion.medium,
                child: ready
                    ? const SizedBox(height: 18, width: double.infinity)
                    : const Padding(
                        padding: EdgeInsets.symmetric(vertical: 14),
                        child: LinearProgressIndicator(),
                      ),
              ),
              AppSurface(
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _metric(context, '覚えた', s.learned)),
                      VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: AppleDesign.hairline(context)),
                      Expanded(child: _metric(context, 'まだ', s.fresh)),
                      VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: AppleDesign.hairline(context)),
                      Expanded(child: _metric(context, '苦手', s.weak)),
                    ],
                  ),
                ),
              ),
              if (info.book) ...[
                const SizedBox(height: 14),
                _testRangeCard(context, info),
              ],
              const SizedBox(height: 14),
              _primaryAction(
                context,
                icon: CupertinoIcons.arrow_2_circlepath,
                label: s.due == 0 ? '今日の復習はありません' : '今日の復習 ${s.due}枚',
                onTap: s.due == 0
                    ? null
                    : () => _start(CardRange(deck: info.id, by: 'due'),
                        '${info.title} 今日の復習'),
              ),
              const SizedBox(height: 10),
              AppSurface(
                child: Column(
                  children: [
                    _actionRow(
                      context,
                      CupertinoIcons.plus_rectangle_on_rectangle,
                      AppleDesign.accent,
                      '新しいカード',
                      s.fresh == 0 ? 'ありません' : '30枚まで',
                      s.fresh == 0
                          ? null
                          : () => _start(CardRange(deck: info.id, by: 'new'),
                              '${info.title} 新しいカード'),
                    ),
                    _divider(context),
                    _actionRow(
                      context,
                      CupertinoIcons.exclamationmark_triangle_fill,
                      AppleDesign.orange,
                      '苦手',
                      '${s.weak}枚',
                      s.weak == 0
                          ? null
                          : () => _start(CardRange(deck: info.id, by: 'weak'),
                              '${info.title} 苦手'),
                    ),
                    _divider(context),
                    _actionRow(
                      context,
                      CupertinoIcons.shuffle,
                      AppleDesign.purple,
                      '全部シャッフル',
                      '${info.count}枚',
                      () => _start(
                          CardRange(deck: info.id), '${info.title} シャッフル',
                          shuffle: true),
                    ),
                    if (info.book) ...[
                      _divider(context),
                      _actionRow(
                        context,
                        CupertinoIcons.number,
                        AppleDesign.teal,
                        '番号で選ぶ',
                        '小テストの範囲など',
                        () => _pickNumbers(info),
                      ),
                      _divider(context),
                      _actionRow(
                        context,
                        CupertinoIcons.book,
                        AppleDesign.teal,
                        'ページで選ぶ',
                        '本のページ',
                        () => _pickPages(info),
                      ),
                    ],
                  ],
                ),
              ),
              SectionLabel(info.parts.any((p) => p.by == 'no')
                  ? '番号で選ぶ'
                  : info.book
                      ? 'ページで選ぶ'
                      : '部分で選ぶ'),
              AppSurface(
                child: Column(
                  children: [
                    for (var i = 0; i < info.parts.length; i++) ...[
                      if (i > 0) _divider(context, indent: 16),
                      _partRow(context, info, info.parts[i]),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 次のテストの範囲。おすすめ(新しいカード・予定づくり)はこの範囲から出す。
  Widget _testRangeCard(BuildContext context, DeckInfo info) {
    final theme = Theme.of(context);
    final test = _store.testRangeOf(info.id);
    if (test == null) {
      return AppSurface(
        child: _actionRow(
          context,
          CupertinoIcons.flag,
          AppleDesign.accent,
          '次のテストの範囲を入れる',
          'おすすめが範囲に合う',
          () => _editTestRange(info),
        ),
      );
    }
    final stats = _store.testRangeStats(test);
    final left = _store.testRangeLeft(test);
    final date = test.date;
    final when = date == null
        ? ''
        : '${date.month}/${date.day}(${'月火水木金土日'[date.weekday - 1]})';
    final title = [
      when,
      if (test.label.isNotEmpty) test.label else '次のテスト',
      if (test.source == 'calendar') '(カレンダーから)',
    ].where((e) => e.isNotEmpty).join(' ');
    final ratio = stats.total == 0 ? 0.0 : stats.learned / stats.total;
    return AppSurface(
      key: const ValueKey('test-range-card'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(CupertinoIcons.flag_fill,
                    size: 16, color: AppleDesign.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title,
                      style: theme.textTheme.titleSmall,
                      overflow: TextOverflow.ellipsis),
                ),
                TextButton(
                  key: const ValueKey('test-range-edit'),
                  onPressed: () => _editTestRange(info),
                  child: const Text('変更'),
                ),
              ],
            ),
            Text(
                '${test.rangeLabel} ・ 覚えた ${stats.learned}/${stats.total}枚'
                '${stats.fresh > 0 ? ' ・ まだ ${stats.fresh}枚' : ''}',
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 5,
                backgroundColor: AppleDesign.hairline(context),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                // 一度正解して次の復習日が先のカードは除いてめくる。
                FilledButton.tonal(
                  key: const ValueKey('test-range-left'),
                  onPressed: left == 0
                      ? null
                      : () async {
                          await _store.catchUp();
                          if (!mounted) return;
                          await _startCards(
                              _store.unfinished(
                                  info.id, _store.testRangeCards(test)),
                              '${info.title} ${test.rangeLabel}');
                        },
                  child: Text(left == 0 ? '範囲は済み' : '範囲をめくる $left枚'),
                ),
                if (left < stats.total)
                  OutlinedButton(
                    key: const ValueKey('test-range-all'),
                    onPressed: () => _startCards(_store.testRangeCards(test),
                        '${info.title} ${test.rangeLabel}(全部)'),
                    child: Text('全部めくる ${stats.total}枚'),
                  ),
                if (stats.fresh > 0)
                  OutlinedButton(
                    onPressed: () => _start(CardRange(deck: info.id, by: 'new'),
                        '${info.title} 範囲の新しいカード'),
                    child: Text('まだのカード ${math.min(stats.fresh, 30)}枚'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editTestRange(DeckInfo info) async {
    final current = _store.testRangeOf(info.id);
    final result = await showDialog<(TestRange?,)>(
      context: context,
      builder: (context) => _TestRangeDialog(info: info, current: current),
    );
    if (result == null || !mounted) return;
    await _store.setTestRange(info.id, result.$1);
  }

  Widget _divider(BuildContext context, {double indent = 58}) => Padding(
        padding: EdgeInsets.only(left: indent),
        child: Divider(height: 0.5, color: AppleDesign.hairline(context)),
      );

  Widget _metric(BuildContext context, String label, int value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: AppleDesign.secondaryLabel(context))),
          const SizedBox(height: 4),
          AnimatedCount(value,
              style: theme.textTheme.headlineMedium?.copyWith(
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
  }

  Widget _primaryAction(BuildContext context,
      {required IconData icon,
      required String label,
      required VoidCallback? onTap}) {
    if (onTap == null) {
      // やることがないときは、押せるボタンに見せず、控えめなガラスの面にする。
      return AppSurface(
        radius: 16,
        child: SizedBox(
          height: 54,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(CupertinoIcons.checkmark_circle,
                  size: 17, color: AppleDesign.secondaryLabel(context)),
              const SizedBox(width: 8),
              Text(label,
                  style: Theme.of(context)
                      .textTheme
                      .labelLarge
                      ?.copyWith(color: AppleDesign.secondaryLabel(context))),
            ],
          ),
        ),
      );
    }
    return SizedBox(
      height: 54,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(shape: AppleDesign.shape(16)),
        onPressed: onTap,
        icon: Icon(icon, size: 20),
        label: Text(label),
      ),
    );
  }

  Widget _actionRow(BuildContext context, IconData icon, Color color,
      String title, String detail, VoidCallback? onTap) {
    final theme = Theme.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.45 : 1,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
            child: Row(
              children: [
                IconTile(icon, size: 28),
                const SizedBox(width: 14),
                Expanded(child: Text(title, style: theme.textTheme.bodyLarge)),
                Text(detail, style: theme.textTheme.bodySmall),
                const SizedBox(width: 6),
                Icon(CupertinoIcons.chevron_right,
                    size: 14, color: AppleDesign.tertiaryLabel(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _partRow(BuildContext context, DeckInfo info, DeckPart p) {
    final theme = Theme.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () {
          final range = CardRange(
              deck: info.id,
              by: p.by == 'no' ? 'no' : (info.book ? 'page' : 'part'),
              from: p.from,
              to: p.to);
          _start(range, range.describe(info));
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 11, 14, 11),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.label,
                        style: theme.textTheme.bodyLarge?.copyWith(
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ])),
                    if (p.sections.isNotEmpty)
                      Text(p.sections.take(4).join('、'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              Text('${p.count}枚', style: theme.textTheme.bodySmall),
              const SizedBox(width: 6),
              Icon(CupertinoIcons.chevron_right,
                  size: 14, color: AppleDesign.tertiaryLabel(context)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 束の一覧の右上: 同期の状態を出し、押すと送受信して読み直す。
class CardSyncButton extends StatelessWidget {
  const CardSyncButton({super.key, required this.store});

  final FlashcardStore store;

  @override
  Widget build(BuildContext context) {
    final at = store.lastSyncAt;
    final error = store.syncError;
    String two(int v) => v.toString().padLeft(2, '0');
    final when = at == null ? 'まだ' : '${two(at.hour)}:${two(at.minute)}';
    final (icon, color, tip) = error != null
        ? (
            CupertinoIcons.exclamationmark_triangle,
            AppleDesign.orange,
            '家のサーバーにつながりません(押すと再試行)'
          )
        : store.hasUnsent
            ? (
                CupertinoIcons.cloud_upload,
                AppleDesign.tint(context),
                '送信待ちの答えがあります(押すと今すぐ送る)'
              )
            : (CupertinoIcons.arrow_clockwise, null, '同期済み $when ・ 押すと今すぐ同期');
    return IconButton(
      key: const ValueKey('refresh'),
      tooltip: tip,
      icon: Icon(icon, color: color),
      onPressed: () async {
        await store.syncNow();
        if (!context.mounted) return;
        final failed = store.syncError != null;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(failed ? '同期できませんでした' : 'カードを同期しました'),
          duration: const Duration(seconds: 2),
        ));
      },
    );
  }
}

/// 範囲のカードから、一度正解して次の復習日が先のものを除く。全部済んでいれば
/// めくり直すか聞き、やめたら null。
Future<List<Flashcard>?> unfinishedOrAsk(
    BuildContext context, String deck, List<Flashcard> all) async {
  final cards = FlashcardStore.instance.unfinished(deck, all);
  if (cards.isNotEmpty || all.isEmpty) return cards;
  final again = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('この範囲は済んでいます'),
      content: Text('${all.length}枚とも正解済みで、次の復習日はまだ先です。'
          'もう一度全部めくりますか？'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('やめる')),
        FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('全部めくる')),
      ],
    ),
  );
  return again == true ? all : null;
}

/// カードをめくる画面を開く。全部答え終えたら true を返す。
Future<bool> openFlashcardSession(BuildContext context,
    {required String title, required List<(String, Flashcard)> cards}) async {
  final done = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
        builder: (_) => FlashcardSessionScreen(title: title, cards: cards)),
  );
  return done == true;
}

/// カードを1枚ずつめくる。問題を見て思い出してから答えを出し、手ごたえを4段階で答える。
/// 「もう一度」のカードは、少しあとにもう一度出す。
class FlashcardSessionScreen extends StatefulWidget {
  const FlashcardSessionScreen(
      {super.key, required this.title, required this.cards});

  final String title;

  /// (デッキ, カード)。
  final List<(String, Flashcard)> cards;

  @override
  State<FlashcardSessionScreen> createState() => _FlashcardSessionScreenState();
}

class _FlashcardSessionScreenState extends State<FlashcardSessionScreen> {
  final _store = FlashcardStore.instance;
  final _focus = FocusNode();
  late final List<(String, Flashcard)> _queue = List.of(widget.cards);
  final Map<ReviewGrade, int> _counts = {};
  final Set<String> _missed = {};
  int _index = 0;
  bool _revealed = false;

  /// 実際にやった時間。答えと答えの間が60秒を超えたぶん(放置・中断)は数えない。
  int _activeMs = 0;
  int _lastAt = DateTime.now().millisecondsSinceEpoch;

  /// 評価の履歴(⌘Z・取り消しボタンで1つずつ戻す)。評価の直前の状態を丸ごと持つ。
  final List<_Rating> _history = [];

  /// 「もう一度」を押したカード。今のカードを全部めくり終えてから、まとめてやり直す。
  final List<(String, Flashcard)> _waiting = [];

  /// やり直しの回が始まった位置と枚数(最初の回のあいだは _roundSize = 0)。
  int _roundStart = 0;
  int _roundSize = 0;

  /// 前回途中で閉じた続きから始めたか(1枚目を答えるまで「続きから」と出す)。
  bool _resumed = false;

  /// 答えを手書きしてから見るか(設定に覚えておく)。
  bool _write = false;
  final _pad = AnswerPadController();
  final _recognizer = HandwritingRecognitionService();
  String? _recognized;
  bool? _verdict;
  bool _reading = false;

  /// いまカードを見せているか。
  bool get _onCard => _index < _queue.length;

  /// 全部終わったか(「もう一度」のやり直しも無い)。
  bool get _finished => !_onCard && _waiting.isEmpty;

  /// 今の回をめくり終えたら、「もう一度」のカードを次の回としてまとめて出す。
  void _startRedoRound() {
    if (_onCard || _waiting.isEmpty) return;
    _roundStart = _queue.length;
    _roundSize = _waiting.length;
    _queue.addAll(_waiting);
    _waiting.clear();
  }

  static const _writeKey = 'flashcardWrite';

  static Box<dynamic>? get _settings => AppBoxes.maybe('settings');

  PencilInputService? get _pencil {
    try {
      return context.read<PencilInputService>();
    } catch (_) {
      return null;
    }
  }

  void _toggleWrite() {
    setState(() => _write = !_write);
    unawaited(_settings?.put(_writeKey, _write));
  }

  @override
  void initState() {
    super.initState();
    final saved = _settings?.get(_writeKey);
    // はじめは、Apple Pencil を使っている端末なら手書きで答える。
    _write = saved is bool ? saved : (_pencil?.pencilDetected ?? false);
    _usesPencil = _pencil?.pencilDetected ?? false;
    _pencilSub = _pencil?.interactions.listen(_onPencil);
    _resumed = _restore();
  }

  /// Apple Pencil を使っている端末か(ペン本体での操作の案内を出す)。
  bool _usesPencil = false;
  StreamSubscription<PencilInteractionEvent>? _pencilSub;

  /// Apple Pencil 本体での操作。握る=答えを見る → 見たあとにもう一度握る=間違い(もう一度)。
  /// ダブルタップ=正解(答えを見る前でも、右スワイプと同じく正解にする)。
  @visibleForTesting
  void handlePencil(PencilInteractionEvent event) => _onPencil(event);

  void _onPencil(PencilInteractionEvent event) {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    // 設定アプリで「何もしない」「ショートカット」にしてあるときは従う。
    if (event.preferredAction == 'ignore' ||
        event.preferredAction == 'runSystemShortcut') {
      return;
    }
    if (!_onCard) return;
    _usesPencil = true;
    switch (event.gesture) {
      case PencilGesture.squeeze:
        if (_revealed) {
          _grade(ReviewGrade.again);
        } else {
          _reveal();
        }
      case PencilGesture.doubleTap:
        _swipeGrade(ReviewGrade.good);
    }
  }

  /// 途中で閉じたときの続き(同じ題名の束を開き直したら、そこから始める)。
  String get _resumeKey => 'cardSession:${widget.title}';
  static String _keyOf((String, Flashcard) c) => '${c.$1}|${c.$2.id}';

  /// まだめくっていないカードの順番と、やり直し待ちの間違えたカードを覚える。
  void _saveResume() {
    if (_finished) {
      if (_settings?.get(_resumeKey) != null) {
        unawaited(_settings?.delete(_resumeKey));
        _store.shareSession(widget.title, null);
      }
      return;
    }
    final value = {
      'left': [for (final c in _queue.skip(_index)) _keyOf(c)],
      'redo': [for (final c in _waiting) _keyOf(c)],
      'missed': _missed.toList(),
      'at': DateTime.now().millisecondsSinceEpoch,
    };
    unawaited(_settings?.put(_resumeKey, value));
    _sessionDirty = true;
    _shareTimer?.cancel();
    _shareTimer = Timer(const Duration(seconds: 5), _share);
  }

  /// 続きをほかの端末へ送る(答えるたびではなく、少しまとめて)。
  bool _sessionDirty = false;
  Timer? _shareTimer;
  void _share() {
    _shareTimer?.cancel();
    _shareTimer = null;
    if (!_sessionDirty || _finished) return;
    _sessionDirty = false;
    final value = _settings?.get(_resumeKey);
    if (value is Map) {
      _store.shareSession(widget.title, Map<String, dynamic>.from(value));
    }
  }

  /// 前回途中で閉じていれば、その続きの順番に並べ直す。並べ直したら true。
  bool _restore() {
    final saved = _settings?.get(_resumeKey);
    if (saved is! Map) return false;
    final at = saved['at'] as int? ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - at >
        const Duration(days: 7).inMilliseconds) {
      unawaited(_settings?.delete(_resumeKey));
      return false;
    }
    final left = [for (final k in saved['left'] as List? ?? const []) '$k'];
    final redo = {for (final k in saved['redo'] as List? ?? const []) '$k'};
    final byKey = {for (final c in widget.cards) _keyOf(c): c};
    final order = {for (final (i, k) in left.indexed) k: i};
    final known = {...left, ...redo};
    final main = [
      ...[for (final k in left) byKey[k]].whereType<(String, Flashcard)>(),
      for (final c in widget.cards)
        if (!known.contains(_keyOf(c))) c,
    ];
    final waiting = [
      for (final c in widget.cards)
        if (redo.contains(_keyOf(c)) && !order.containsKey(_keyOf(c))) c,
    ];
    if (main.isEmpty && waiting.isEmpty) return false;
    _queue
      ..clear()
      ..addAll(main);
    _waiting.addAll(waiting);
    _missed
        .addAll([for (final id in saved['missed'] as List? ?? const []) '$id']);
    _startRedoRound();
    return true;
  }

  @override
  void dispose() {
    _pencilSub?.cancel();
    _saveResume();
    _share();
    _focus.dispose();
    _pad.dispose();
    unawaited(_store.flush());
    super.dispose();
  }

  void _reveal() {
    if (!_onCard || _revealed) return;
    setState(() => _revealed = true);
    if (_write && !_pad.isEmpty) unawaited(_readHandwriting(_queue[_index].$2));
  }

  /// 書いた答えを端末の中で読み、正解と合っていそうかを出す(iPad・iPhoneのみ)。
  Future<void> _readHandwriting(Flashcard card) async {
    if (!HandwritingRecognitionService.isAvailablePlatform) return;
    final index = _index;
    setState(() => _reading = true);
    String? text;
    try {
      final image = await _pad.toImage();
      final data = await image?.toByteData(format: ui.ImageByteFormat.png);
      image?.dispose();
      if (data != null) {
        text = await _recognizer.recognizePng(data.buffer.asUint8List());
      }
    } catch (_) {}
    if (!mounted || index != _index) return;
    setState(() {
      _reading = false;
      _recognized = text?.replaceAll('\n', ' ').trim();
      _verdict =
          text == null ? null : judgeHandwrittenAnswer(text, card.answer);
    });
  }

  /// 直前の評価を取り消す。覚え具合(忘却曲線の記録)も、出す順番も評価の前に戻す。
  void _undo() {
    if (_history.isEmpty) return;
    final r = _history.removeLast();
    _store.restoreProgress(r.deck, r.cardId, r.before);
    setState(() {
      _queue
        ..clear()
        ..addAll(r.queue);
      _waiting
        ..clear()
        ..addAll(r.waiting);
      _counts
        ..clear()
        ..addAll(r.counts);
      _missed
        ..clear()
        ..addAll(r.missed);
      _index = r.index;
      _roundStart = r.roundStart;
      _roundSize = r.roundSize;
      _revealed = r.revealed;
      _recognized = null;
      _verdict = null;
      _reading = false;
    });
    _pad.clear();
    _saveResume();
  }

  /// 横にスワイプしたとき(左=もう一度、右=できた)。答えを見る前でも評価できる。
  void _swipeGrade(ReviewGrade grade) => _grade(grade, force: true);

  void _grade(ReviewGrade grade, {bool force = false}) {
    if (!_onCard || (!_revealed && !force)) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final spent = (nowMs - _lastAt).clamp(0, 60000);
    _activeMs += spent;
    _lastAt = nowMs;
    final (deck, card) = _queue[_index];
    _store.addStudyTime(deck, spent);
    _history.add(_Rating(
      deck: deck,
      cardId: card.id,
      before: _store.stateOf(deck, card.id),
      index: _index,
      roundStart: _roundStart,
      roundSize: _roundSize,
      revealed: _revealed,
      queue: List.of(_queue),
      waiting: List.of(_waiting),
      counts: Map.of(_counts),
      missed: Set.of(_missed),
    ));
    _store.answer(deck, card.id, grade);
    setState(() {
      _counts[grade] = (_counts[grade] ?? 0) + 1;
      if (grade == ReviewGrade.again) {
        _missed.add(card.id);
        // 進行中の回には混ぜず、全部めくり終えてからまとめてやり直す。
        _waiting.add((deck, card));
      }
      _index++;
      _startRedoRound();
      _revealed = false;
      _recognized = null;
      _verdict = null;
      _reading = false;
    });
    _pad.clear();
    _saveResume();
    if (!_onCard) unawaited(_store.flush());
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyZ &&
        (HardwareKeyboard.instance.isMetaPressed ||
            HardwareKeyboard.instance.isControlPressed)) {
      _undo();
      return KeyEventResult.handled;
    }
    // 左右キーはスワイプと同じ(←もう一度、→できた)。
    if (key == LogicalKeyboardKey.arrowLeft && _onCard) {
      _swipeGrade(ReviewGrade.again);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight && _onCard) {
      _swipeGrade(ReviewGrade.good);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.enter) {
      if (!_revealed) {
        _reveal();
      } else {
        _grade(ReviewGrade.good);
      }
      return KeyEventResult.handled;
    }
    final keys = {
      LogicalKeyboardKey.digit1: ReviewGrade.again,
      LogicalKeyboardKey.digit2: ReviewGrade.hard,
      LogicalKeyboardKey.digit3: ReviewGrade.good,
      LogicalKeyboardKey.digit4: ReviewGrade.easy,
    };
    final grade = keys[key];
    if (grade != null && _revealed) {
      _grade(grade);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unique = widget.cards.length;
    final answered = _finished ? unique : _uniqueDone();
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        appBar: AppBar(
          centerTitle: true,
          toolbarHeight: 52,
          titleTextStyle: theme.textTheme.titleMedium,
          title: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                _finished
                    ? '完了'
                    : _roundSize > 0
                        ? '間違えたカード ${_index - _roundStart + 1} / $_roundSize'
                        : '${_resumed && _index == 0 ? '続きから ・ ' : ''}'
                            '${(answered + 1).clamp(1, unique)} / $unique',
                style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ],
          ),
          actions: [
            IconButton(
              key: const ValueKey('undo-grade'),
              tooltip: '直前の評価を取り消す',
              icon: const Icon(CupertinoIcons.arrow_uturn_left),
              onPressed: _history.isEmpty ? null : _undo,
            ),
            IconButton(
              key: const ValueKey('toggle-write'),
              tooltip: _write ? '書いて答える: オン' : '書いて答える: オフ',
              isSelected: _write,
              icon: const Icon(CupertinoIcons.hand_draw),
              selectedIcon: const Icon(CupertinoIcons.hand_draw_fill),
              onPressed: _toggleWrite,
            ),
            const SizedBox(width: 4),
          ],
          leading: IconButton(
            tooltip: '閉じる',
            icon: const Icon(CupertinoIcons.xmark),
            onPressed: () => Navigator.pop(context, _finished),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(10),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: ThinProgress(
                  value: unique == 0 ? 1 : answered / unique, height: 4),
            ),
          ),
        ),
        body: SafeArea(
          child: AnimatedSwitcher(
            duration: Motion.of(context, Motion.slow),
            switchInCurve: Motion.enter,
            switchOutCurve: Motion.exit,
            child: _finished
                ? KeyedSubtree(
                    key: const ValueKey('summary'), child: _summary(theme))
                : KeyedSubtree(
                    key: const ValueKey('cards'), child: _cardView(theme)),
          ),
        ),
      ),
    );
  }

  /// 1回目に答え終えたカードの数(もう一度の出し直しは数えない)。
  int _uniqueDone() {
    final seen = <String>{};
    for (var i = 0; i < _index; i++) {
      seen.add(_queue[i].$2.id);
    }
    return seen.length;
  }

  /// 選択問題の正解の番号(0から)。答えが「③ go」のような形のとき。
  static int? _correctChoice(Flashcard card) {
    if (card.choices.isEmpty) return null;
    final a = card.answer.trim();
    if (a.isEmpty) return null;
    final c = a.runes.first;
    if (c >= 0x2460 && c <= 0x2473) return c - 0x2460;
    final m = RegExp(r'^(\d+)[\s.．)）]').firstMatch(a);
    if (m != null) return int.parse(m.group(1)!) - 1;
    final i = card.choices.indexWhere((x) => x.trim() == a);
    return i < 0 ? null : i;
  }

  Widget _cardView(ThemeData theme) {
    final (deck, card) = _queue[_index];
    final progress = _store.stateOf(deck, card.id);
    final shortFront = card.front.length <= 24 && card.choices.isEmpty;
    final correct = _correctChoice(card);
    final info = _store.deck(deck);
    return Column(
      children: [
        Expanded(
          child: AnimatedSwitcher(
            duration: Motion.of(context, Motion.slow),
            switchInCurve: Motion.enter,
            switchOutCurve: Motion.exit,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.center,
              children: [...previous, if (current != null) current],
            ),
            transitionBuilder: (child, animation) {
              final incoming = child.key == ValueKey('slot-$_index');
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween(
                    begin: Offset(incoming ? 0.12 : -0.12, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: ScaleTransition(
                    scale: Tween(begin: 0.96, end: 1.0).animate(animation),
                    child: child,
                  ),
                ),
              );
            },
            child: KeyedSubtree(
              key: ValueKey('slot-$_index'),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _reveal,
                      child: _SwipeCard(
                        onSwipe: (right) => _swipeGrade(
                            right ? ReviewGrade.good : ReviewGrade.again),
                        child: _CardStack(
                          behind: (_queue.length - _index - 1).clamp(0, 2),
                          child: AppSurface(
                            key: ValueKey('card-${card.id}-$_index'),
                            radius: AppleDesign.radiusLg,
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(26, 22, 26, 26),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      if (widget.cards
                                                  .map((c) => c.$1)
                                                  .toSet()
                                                  .length >
                                              1 &&
                                          info != null)
                                        TagPill(info.title,
                                            color: AppleDesign.subjectColor(
                                                info.subject)),
                                      if (card.section.isNotEmpty)
                                        TagPill(card.section,
                                            color: AppleDesign.gray),
                                      if (card.number != null)
                                        TagPill('No.${card.no}',
                                            color: AppleDesign.gray),
                                      if (card.page > 0)
                                        TagPill('p.${card.page}',
                                            color: AppleDesign.gray),
                                      if (progress.isNew)
                                        TagPill('新しいカード',
                                            color: AppleDesign.tint(context)),
                                    ],
                                  ),
                                  const SizedBox(height: 18),
                                  SizedBox(
                                    width: double.infinity,
                                    child: SelectableText(
                                      card.front,
                                      textAlign: shortFront
                                          ? TextAlign.center
                                          : TextAlign.start,
                                      style: (shortFront
                                              ? theme.textTheme.headlineMedium
                                              : theme.textTheme.titleLarge
                                                  ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w500))
                                          ?.copyWith(height: 1.55),
                                    ),
                                  ),
                                  if (card.choices.isNotEmpty) ...[
                                    const SizedBox(height: 18),
                                    for (var i = 0;
                                        i < card.choices.length;
                                        i++)
                                      _choiceRow(theme, i, card.choices[i],
                                          highlight: _revealed && correct == i,
                                          dim: _revealed &&
                                              correct != null &&
                                              correct != i),
                                  ],
                                  AnimatedSize(
                                    duration: Motion.of(context, Motion.medium),
                                    curve: Motion.standard,
                                    alignment: Alignment.topCenter,
                                    child: AnimatedSwitcher(
                                      duration:
                                          Motion.of(context, Motion.medium),
                                      switchInCurve: Motion.enter,
                                      transitionBuilder: (c, a) =>
                                          FadeTransition(
                                        opacity: a,
                                        child: SlideTransition(
                                          position: Tween(
                                                  begin: const Offset(0, 0.08),
                                                  end: Offset.zero)
                                              .animate(a),
                                          child: c,
                                        ),
                                      ),
                                      child: _revealed
                                          ? KeyedSubtree(
                                              key: const ValueKey('answer'),
                                              child: _answer(theme, card))
                                          : Padding(
                                              key: const ValueKey('hint'),
                                              padding: const EdgeInsets.only(
                                                  top: 26),
                                              child: Center(
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                        _write
                                                            ? CupertinoIcons
                                                                .pencil
                                                            : CupertinoIcons
                                                                .hand_point_right,
                                                        size: 14,
                                                        color: AppleDesign
                                                            .tertiaryLabel(
                                                                context)),
                                                    const SizedBox(width: 6),
                                                    Flexible(
                                                      child: Text(
                                                          (_write
                                                                  ? '下に答えを書いてから、タップして答えを見る'
                                                                  : '思い出したら、タップして答えを見る') +
                                                              (_usesPencil
                                                                  ? '\nペンを握る=答え → もう一度握る=間違い・ダブルタップ=正解'
                                                                  : ''),
                                                          textAlign:
                                                              TextAlign.center,
                                                          style: theme.textTheme
                                                              .bodySmall
                                                              ?.copyWith(
                                                                  color: AppleDesign
                                                                      .tertiaryLabel(
                                                                          context))),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_write)
          LayoutBuilder(
            builder: (context, _) {
              final height =
                  (MediaQuery.sizeOf(context).height * 0.3).clamp(150.0, 300.0);
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: 720, maxHeight: height),
                  child: SizedBox(
                    height: height,
                    child: AnswerPad(
                      controller: _pad,
                      pencilOnly: _pencil?.palmRejectionActive ?? false,
                      footer: _revealed ? _readingResult(theme) : null,
                    ),
                  ),
                ),
              );
            },
          ),
        SecretaryLift(
            child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: AnimatedSwitcher(
              duration: Motion.of(context, Motion.medium),
              switchInCurve: Motion.enter,
              switchOutCurve: Motion.exit,
              transitionBuilder: (c, a) => FadeTransition(opacity: a, child: c),
              child: _revealed
                  ? KeyedSubtree(
                      key: ValueKey('grades-$_index'),
                      child: _gradeButtons(
                          theme, previewCard(progress, DateTime.now())),
                    )
                  : SizedBox(
                      key: ValueKey('reveal-$_index'),
                      width: double.infinity,
                      height: 54,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                            shape: AppleDesign.shape(16)),
                        onPressed: _reveal,
                        child: const Text('答えを見る'),
                      ),
                    ),
            ),
          ),
        )),
      ],
    );
  }

  Widget _choiceRow(ThemeData theme, int i, String text,
      {required bool highlight, required bool dim}) {
    final green = AppleDesign.green;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.medium),
        curve: Motion.standard,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: highlight
              ? green.withValues(
                  alpha: AppleDesign.isDark(context) ? 0.22 : 0.12)
              : AppleDesign.fill(context, 0.55),
          shape: AppleDesign.shape(12,
              side: highlight
                  ? BorderSide(color: green, width: 1.5)
                  : BorderSide.none),
        ),
        child: AnimatedOpacity(
          duration: Motion.of(context, Motion.medium),
          opacity: dim ? 0.45 : 1,
          child: Row(
            children: [
              AnimatedContainer(
                duration: Motion.of(context, Motion.medium),
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: highlight ? green : Colors.transparent,
                  border: Border.all(
                      color: highlight
                          ? green
                          : AppleDesign.tertiaryLabel(context),
                      width: 1.5),
                ),
                child: Text('${i + 1}',
                    style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: highlight ? Colors.white : null)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(text, style: theme.textTheme.bodyLarge),
              ),
              if (highlight)
                Icon(CupertinoIcons.checkmark_circle_fill,
                    size: 20, color: green),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _readingResult(ThemeData theme) {
    if (_reading) {
      return Text('読み取っています…',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant));
    }
    final text = _recognized;
    if (text == null) return null;
    final (label, color) = switch (_verdict) {
      true => ('合っていそう', AppleDesign.green),
      false => ('違うかも', AppleDesign.red),
      null => ('読み取れませんでした', theme.colorScheme.onSurfaceVariant),
    };
    return Row(
      children: [
        Icon(
            _verdict == true
                ? CupertinoIcons.checkmark_circle_fill
                : _verdict == false
                    ? CupertinoIcons.xmark_circle_fill
                    : CupertinoIcons.question_circle,
            size: 18,
            color: color),
        const SizedBox(width: 6),
        Text(label, style: theme.textTheme.labelLarge?.copyWith(color: color)),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text.isEmpty ? '' : '読み取り: $text',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
      ],
    );
  }

  /// 語源の箱(point の箱と同じ見た目)。parts、note、「同じ語源」の順。
  Widget _etymBox(ThemeData theme, CardEtymology e) {
    final sub = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Container(
        key: const ValueKey('etym-box'),
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: ShapeDecoration(
          color: AppleDesign.fill(context, 0.55),
          shape: AppleDesign.shape(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('語源',
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: AppleDesign.secondaryLabel(context))),
            if (e.parts.isNotEmpty) ...[
              const SizedBox(height: 4),
              SelectableText(e.parts,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(height: 1.55, fontWeight: FontWeight.w600)),
            ],
            if (e.note.isNotEmpty) ...[
              const SizedBox(height: 2),
              SelectableText(e.note,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.55)),
            ],
            if (e.related.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('同じ語源',
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: AppleDesign.secondaryLabel(context))),
              const SizedBox(height: 4),
              for (final (word, ja) in e.related)
                SelectableText.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: word,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (ja.isNotEmpty)
                      TextSpan(text: ' $ja', style: TextStyle(color: sub)),
                  ]),
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _answer(ThemeData theme, Flashcard card) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(height: 1, color: AppleDesign.hairline(context)),
          const SizedBox(height: 16),
          Text('答え',
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: AppleDesign.tint(context))),
          const SizedBox(height: 4),
          SelectableText(card.answer,
              style: theme.textTheme.headlineSmall?.copyWith(
                  color: AppleDesign.tint(context),
                  fontWeight: FontWeight.w700)),
          if (card.etym != null) _etymBox(theme, card.etym!),
          if (card.point.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: ShapeDecoration(
                color: AppleDesign.fill(context, 0.55),
                shape: AppleDesign.shape(14),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(CupertinoIcons.lightbulb,
                        size: 15, color: AppleDesign.secondaryLabel(context)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(card.point,
                        style:
                            theme.textTheme.bodyMedium?.copyWith(height: 1.55)),
                  ),
                ],
              ),
            ),
          ],
          if (card.ja.isNotEmpty) ...[
            const SizedBox(height: 10),
            SelectableText(card.ja,
                style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant, height: 1.55)),
          ],
        ],
      ),
    );
  }

  /// 評価の色。「もう一度」だけ赤、「正解」は強調の青、ほかは灰色。
  static Color gradeColor(ReviewGrade g) => switch (g) {
        ReviewGrade.again => AppleDesign.red,
        ReviewGrade.good => AppleDesign.accent,
        _ => AppleDesign.gray,
      };

  /// 評価のボタン。下に浮かぶガラスのバーに、4つを細い線で区切って並べる。
  Widget _gradeButtons(ThemeData theme, Map<ReviewGrade, Duration> next) {
    return GlassSurface(
      radius: 18,
      liquid: true,
      child: SizedBox(
        height: 56,
        child: Row(
          children: [
            for (var i = 0; i < ReviewGrade.values.length; i++) ...[
              if (i > 0)
                VerticalDivider(
                    width: 1,
                    thickness: 1,
                    indent: 12,
                    endIndent: 12,
                    color: AppleDesign.hairline(context)),
              Expanded(
                child: _GradeSegment(
                  key: ValueKey('grade-${ReviewGrade.values[i].name}'),
                  label: ReviewGrade.values[i].label,
                  detail: formatCardInterval(
                      next[ReviewGrade.values[i]] ?? Duration.zero),
                  color: switch (ReviewGrade.values[i]) {
                    ReviewGrade.again => AppleDesign.red,
                    ReviewGrade.good => AppleDesign.tint(context),
                    _ => AppleDesign.label(context),
                  },
                  // 手書きを読んだ結果のおすすめ(合っていそう→正解、違うかも→もう一度)。
                  suggested: (_verdict == true &&
                          ReviewGrade.values[i] == ReviewGrade.good) ||
                      (_verdict == false &&
                          ReviewGrade.values[i] == ReviewGrade.again),
                  onTap: () => _grade(ReviewGrade.values[i]),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _minutesText() {
    final sec = (_activeMs / 1000).round();
    if (sec < 60) return '1分未満';
    final m = (sec / 60).round();
    return m >= 60 ? '${m ~/ 60}時間${m % 60}分' : '$m分';
  }

  Widget _summary(ThemeData theme) {
    final total = _counts.values.fold(0, (a, b) => a + b);
    final missed = [
      for (final c in widget.cards)
        if (_missed.contains(c.$2.id)) c,
    ];
    final recalled = widget.cards.length - missed.length;
    final ratio = widget.cards.isEmpty ? 1.0 : recalled / widget.cards.length;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProgressRing(
                value: ratio,
                size: 128,
                stroke: 12,
                color: AppleDesign.tint(context),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${(ratio * 100).round()}%',
                        style: theme.textTheme.headlineMedium),
                    Text('思い出せた', style: theme.textTheme.labelSmall),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text('${widget.cards.length}枚 終わりました',
                  style: theme.textTheme.headlineSmall),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final g in ReviewGrade.values)
                    if ((_counts[g] ?? 0) > 0)
                      TagPill('${g.label} ${_counts[g]}', color: gradeColor(g)),
                ],
              ),
              if (total > widget.cards.length) ...[
                const SizedBox(height: 8),
                Text('出し直し ${total - widget.cards.length}回を含む',
                    style: theme.textTheme.bodySmall),
              ],
              const SizedBox(height: 8),
              Text('やった時間 ${_minutesText()}  (Studyplusに入れる分)',
                  style: theme.textTheme.titleSmall),
              const SizedBox(height: 20),
              if (missed.isNotEmpty) ...[
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.pushReplacement(
                      result: true,
                      context,
                      MaterialPageRoute(
                          builder: (_) => FlashcardSessionScreen(
                              title: '${widget.title}(間違えたもの)', cards: missed)),
                    ),
                    icon: const Icon(CupertinoIcons.arrow_counterclockwise),
                    label: Text('間違えた ${missed.length}枚をもう一度'),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('閉じる'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 次に出すまでの間隔の表示(10分・3日・2か月など)。
String formatCardInterval(Duration d) {
  if (d.inMinutes < 60) return '${d.inMinutes.clamp(1, 59)}分';
  if (d.inHours < 24) return '${d.inHours}時間';
  if (d.inDays < 31) return '${d.inDays}日';
  if (d.inDays < 365) return '${(d.inDays / 30).round()}か月';
  return '${(d.inDays / 365).toStringAsFixed(1)}年';
}

/// めくっているカードの後ろに、残りのカードが重なって見える。
/// 評価の直前の状態(取り消し用)。
class _Rating {
  _Rating({
    required this.deck,
    required this.cardId,
    required this.before,
    required this.index,
    required this.roundStart,
    required this.roundSize,
    required this.revealed,
    required this.queue,
    required this.waiting,
    required this.counts,
    required this.missed,
  });

  final String deck;
  final String cardId;
  final CardProgress before;
  final int index;
  final int roundStart;
  final int roundSize;
  final bool revealed;
  final List<(String, Flashcard)> queue;
  final List<(String, Flashcard)> waiting;
  final Map<ReviewGrade, int> counts;
  final Set<String> missed;
}

/// 横にスワイプして評価するカード。指に付いて傾き、離すと飛んでいく
/// (右=できた、左=もう一度)。足りないときはばねで戻る。マウスの文字選択とは競わない。
class _SwipeCard extends StatefulWidget {
  const _SwipeCard({required this.child, required this.onSwipe});

  final Widget child;

  /// 飛ばし終えたあとに呼ぶ。true なら右。
  final void Function(bool right) onSwipe;

  @override
  State<_SwipeCard> createState() => _SwipeCardState();
}

class _SwipeCardState extends State<_SwipeCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this);
  double _dx = 0;
  double _from = 0;
  double _to = 0;
  bool _flying = false;

  static const _threshold = 110.0;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() {
      setState(() =>
          _dx = _from + (_to - _from) * Curves.easeOut.transform(_anim.value));
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  void _animateTo(double target, int ms, {VoidCallback? then}) {
    _from = _dx;
    _to = target;
    _anim.duration = Motion.of(context, Duration(milliseconds: ms));
    _anim.forward(from: 0).whenComplete(() {
      if (mounted) then?.call();
    });
  }

  void _end(DragEndDetails d) {
    if (_flying) return;
    final v = d.velocity.pixelsPerSecond.dx;
    final right = _dx > 0;
    final far = _dx.abs() > _threshold || (v.abs() > 900 && v.sign == _dx.sign);
    if (!far) {
      _animateTo(0, 220);
      return;
    }
    _flying = true;
    HapticFeedback.mediumImpact();
    final width = MediaQuery.sizeOf(context).width;
    _animateTo((right ? 1 : -1) * width * 1.2, 180,
        then: () => widget.onSwipe(right));
  }

  @override
  Widget build(BuildContext context) {
    final t = (_dx / _threshold).clamp(-1.0, 1.0);
    final right = _dx >= 0;
    final color = right ? AppleDesign.green : AppleDesign.red;
    return RawGestureDetector(
      gestures: {
        HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<
            HorizontalDragGestureRecognizer>(
          () => HorizontalDragGestureRecognizer(
            supportedDevices: const {
              ui.PointerDeviceKind.touch,
              ui.PointerDeviceKind.stylus,
              ui.PointerDeviceKind.invertedStylus,
              ui.PointerDeviceKind.trackpad,
            },
          ),
          (r) => r
            ..onUpdate = (d) {
              if (_flying) return;
              _anim.stop();
              setState(() => _dx += d.delta.dx);
            }
            ..onEnd = _end
            ..onCancel = () {
              if (!_flying) _animateTo(0, 220);
            },
        ),
      },
      child: Transform.translate(
        offset: Offset(_dx, 0),
        child: Transform.rotate(
          angle: _dx / 900,
          child: Stack(
            children: [
              widget.child,
              if (t != 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: t.abs() * 0.9,
                      child: Align(
                        alignment:
                            right ? Alignment.topLeft : Alignment.topRight,
                        child: Container(
                          margin: const EdgeInsets.all(18),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            border: Border.all(color: color, width: 2.5),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(right ? 'できた' : 'もう一度',
                              style: TextStyle(
                                  color: color,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CardStack extends StatelessWidget {
  const _CardStack({required this.behind, required this.child});

  final int behind;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    Widget layer(int depth) => Positioned.fill(
          child: Transform.translate(
            offset: Offset(0, 9.0 * depth),
            child: Transform.scale(
              scaleX: 1 - 0.045 * depth,
              alignment: Alignment.bottomCenter,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: Color.lerp(AppleDesign.surface(context),
                      AppleDesign.background(context), 0.35 * depth),
                  shape: AppleDesign.shape(AppleDesign.radiusLg,
                      side: BorderSide(color: AppleDesign.hairline(context))),
                ),
              ),
            ),
          ),
        );
    return Padding(
      padding: EdgeInsets.only(bottom: 9.0 * behind),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var d = behind; d >= 1; d--) layer(d),
          child,
        ],
      ),
    );
  }
}

/// 評価のバーの1つ。マウスを乗せると地が少し濃く、押すと薄くなる。
class _GradeSegment extends StatefulWidget {
  const _GradeSegment({
    super.key,
    required this.label,
    required this.detail,
    required this.color,
    required this.suggested,
    required this.onTap,
  });

  final String label;
  final String detail;
  final Color color;
  final bool suggested;
  final VoidCallback onTap;

  @override
  State<_GradeSegment> createState() => _GradeSegmentState();
}

class _GradeSegmentState extends State<_GradeSegment> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onTap();
        },
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.fast),
          color: widget.suggested
              ? AppleDesign.tintSoft(context)
              : _hover || _down
                  ? AppleDesign.hover(context).withValues(alpha: 0.6)
                  : Colors.transparent,
          child: AnimatedOpacity(
            duration: Motion.of(context, Motion.fast),
            opacity: _down ? 0.6 : 1,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(widget.label,
                    style: theme.textTheme.labelLarge
                        ?.copyWith(color: widget.color)),
                const SizedBox(height: 1),
                Text(widget.detail,
                    style: theme.textTheme.labelSmall?.copyWith(
                        color: AppleDesign.secondaryLabel(context),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 次のテストの範囲を入れる。返り値は (範囲,)。範囲がnullなら消す。
class _TestRangeDialog extends StatefulWidget {
  const _TestRangeDialog({required this.info, this.current});

  final DeckInfo info;
  final TestRange? current;

  @override
  State<_TestRangeDialog> createState() => _TestRangeDialogState();
}

class _TestRangeDialogState extends State<_TestRangeDialog> {
  late final _label = TextEditingController(text: widget.current?.label ?? '');
  late final _from =
      TextEditingController(text: widget.current?.from.toString() ?? '');
  late final _to =
      TextEditingController(text: widget.current?.to.toString() ?? '');
  late final _more = TextEditingController(
      text: (widget.current?.more ?? const [])
          .map((r) => '${r.$1}-${r.$2}')
          .join(', '));
  late String _by = widget.current?.by ??
      (widget.info.parts.any((p) => p.by == 'no') || widget.info.book
          ? 'no'
          : 'page');
  late DateTime? _date = widget.current?.date;
  String? _rangeError;

  @override
  void dispose() {
    _label.dispose();
    _from.dispose();
    _to.dispose();
    _more.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final current = _date;
    // 過去の日付が入っていても、日付ピッカーの範囲の外(assert)にならないよう今日に寄せる。
    final initial =
        current == null || current.isBefore(today) ? today : current;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (picked != null) setState(() => _date = picked);
  }

  void _save() {
    final a = int.tryParse(_from.text.trim());
    final b = int.tryParse(_to.text.trim()) ?? a;
    if (a == null || b == null) {
      setState(() => _rangeError = '範囲の「から」に数字を入れてください');
      return;
    }
    Navigator.pop(context, (
      TestRange(
        deck: widget.info.id,
        by: _by,
        from: math.min(a, b),
        to: math.max(a, b),
        label: _label.text.trim(),
        date: _date,
        // 「494-509, 520-530」のように、2つ目以降の範囲。
        more: [
          for (final m
              in RegExp(r'(\d+)\s*[-–〜~]\s*(\d+)').allMatches(_more.text))
            (
              math.min(int.parse(m.group(1)!), int.parse(m.group(2)!)),
              math.max(int.parse(m.group(1)!), int.parse(m.group(2)!)),
            ),
        ],
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final date = _date;
    return AlertDialog(
      title: const Text('次のテストの範囲'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _label,
              decoration: const InputDecoration(
                  labelText: 'テストの名前(任意)', hintText: '例 GE小テスト'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('test-range-date'),
              onPressed: _pickDate,
              icon: const Icon(CupertinoIcons.calendar, size: 18),
              label: Text(date == null
                  ? 'テストの日を選ぶ'
                  : '${date.month}/${date.day}(${'月火水木金土日'[date.weekday - 1]})'),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'no', label: Text('番号')),
                ButtonSegment(value: 'page', label: Text('ページ')),
              ],
              selected: {_by},
              onSelectionChanged: (v) => setState(() => _by = v.first),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('test-range-from'),
                    controller: _from,
                    keyboardType: TextInputType.number,
                    decoration:
                        InputDecoration(hintText: 'から', errorText: _rangeError),
                  ),
                ),
                const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: Text('〜')),
                Expanded(
                  child: TextField(
                    key: const ValueKey('test-range-to'),
                    controller: _to,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(hintText: 'まで'),
                    onSubmitted: (_) => _save(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('test-range-more'),
              controller: _more,
              decoration: const InputDecoration(
                labelText: 'ほかの範囲(任意)',
                hintText: '例 494-509, 520-530',
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.current != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (null,)),
            child: const Text('消す'),
          ),
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('やめる')),
        FilledButton(
            key: const ValueKey('test-range-save'),
            onPressed: _save,
            child: const Text('保存')),
      ],
    );
  }
}
