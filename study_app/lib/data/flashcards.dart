import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'agenda_service.dart';
import 'fsrs.dart';
import 'home_sync_api.dart';
import 'chat_edit_tools.dart';
import 'home_sync_engine.dart';
import 'app_boxes.dart';

/// フラッシュカード1枚(家のサーバーが教材から作る)。
@immutable
class Flashcard {
  const Flashcard({
    required this.id,
    required this.front,
    required this.answer,
    this.no = '',
    this.page = 0,
    this.part = '',
    this.section = '',
    this.kind = '',
    this.choices = const [],
    this.point = '',
    this.ja = '',
    this.etym,
    this.dueFrom = '',
  });

  final String id;
  final String no;
  final int page;

  /// サーバーの束の中の、どの部分か(本は始まりのページ)。
  final String part;
  final String section;
  final String kind;
  final String front;
  final List<String> choices;
  final String answer;
  final String point;
  final String ja;

  /// 語源(英単語の束のカードだけ。無い・空なら null)。
  final CardEtymology? etym;

  /// まだめくっていなくても、この日(YYYY-MM-DD)から今日の復習に入れる
  /// (採点で×だった問題のカード)。
  final String dueFrom;

  /// 本の問題番号(数字のときだけ)。
  int? get number => int.tryParse(no);

  static Flashcard? fromJson(Map<String, dynamic> j, String part) {
    String str(String k) => j[k] is String ? j[k] as String : '';
    if (str('id').isEmpty || str('front').isEmpty) return null;
    return Flashcard(
      id: str('id'),
      no: str('no'),
      page: (j['page'] as num?)?.toInt() ?? 0,
      part: part,
      section: str('section'),
      kind: str('kind'),
      front: str('front'),
      choices: [
        for (final c in j['choices'] is List ? j['choices'] as List : const [])
          '$c',
      ],
      answer: str('answer'),
      point: str('point'),
      ja: str('ja'),
      etym: CardEtymology.fromJson(j['etym']),
      dueFrom: str('dueFrom'),
    );
  }
}

/// 英単語の語源。`{"parts": "re-(再び) + ject(投げる)", "note": "…",
/// "related": [{"word": "inject", "ja": "注入する"}]}`。
@immutable
class CardEtymology {
  const CardEtymology({
    this.parts = '',
    this.note = '',
    this.related = const [],
  });

  final String parts;
  final String note;

  /// 同じ語源を持つ他の語((単語, 意味))。
  final List<(String, String)> related;

  /// 壊れた形・空なら null(そのカードは語源なしとして扱う)。
  static CardEtymology? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String str(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final related = <(String, String)>[];
    final list = raw['related'];
    if (list is List) {
      for (final r in list) {
        if (r is! Map) continue;
        final w = r['word'] is String ? (r['word'] as String).trim() : '';
        if (w.isEmpty) continue;
        final ja = r['ja'] is String ? (r['ja'] as String).trim() : '';
        related.add((w, ja));
      }
    }
    final e =
        CardEtymology(parts: str('parts'), note: str('note'), related: related);
    return e.parts.isEmpty && e.note.isEmpty && e.related.isEmpty ? null : e;
  }
}

/// 束(デッキ)の目次。
@immutable
class DeckInfo {
  const DeckInfo({
    required this.id,
    required this.title,
    this.subject = '',
    this.style = '',
    this.book = false,
    this.mistakes = false,
    this.count = 0,
    this.parts = const [],
  });

  final String id;
  final String title;
  final String subject;
  final String style;
  final bool book;

  /// 採点で×だった問題の束。
  final bool mistakes;
  final int count;
  final List<DeckPart> parts;

  String get styleLabel => mistakes
      ? '採点で×だった問題'
      : switch (style) {
          'grammar' => '文法・語法',
          'words' => '単語',
          'term' => '一問一答',
          'cloze' => '穴埋め',
          'kanji' => '漢字',
          'kobun' => '古文・漢文',
          'pronunciation' => '発音',
          _ => '問いと答え',
        };

  static DeckInfo fromJson(String id, Map<String, dynamic> j) {
    final parts = <DeckPart>[];
    final raw = j['parts'];
    if (raw is Map) {
      for (final e in raw.entries) {
        if (e.value is Map) {
          parts.add(DeckPart.fromJson(
              '${e.key}', (e.value as Map).cast<String, dynamic>()));
        }
      }
    }
    parts.sort((a, b) => a.from.compareTo(b.from));
    return DeckInfo(
      id: id,
      title: j['title'] as String? ?? id,
      subject: j['subject'] as String? ?? '',
      style: j['style'] as String? ?? '',
      book: j['book'] == true,
      mistakes: j['mistakes'] == true,
      count: (j['count'] as num?)?.toInt() ?? 0,
      parts: parts,
    );
  }
}

@immutable
class DeckPart {
  const DeckPart({
    required this.part,
    this.from = 0,
    this.to = 0,
    this.by = 'part',
    this.count = 0,
    this.noFrom,
    this.noTo,
    this.sections = const [],
    this.title = '',
  });

  final String part;
  final int from;
  final int to;
  final String by;
  final int count;
  final int? noFrom;
  final int? noTo;
  final List<String> sections;

  /// サーバーが付けた名前(「2026年10月」など)。
  final String title;

  String get label {
    if (title.isNotEmpty) return title;
    if (by == 'page') {
      final nos = noFrom != null ? '  No.$noFrom–$noTo' : '';
      return 'p.$from–$to$nos';
    }
    return '${from + 1}';
  }

  static DeckPart fromJson(String part, Map<String, dynamic> j) => DeckPart(
        part: part,
        from: (j['from'] as num?)?.toInt() ?? 0,
        to: (j['to'] as num?)?.toInt() ?? 0,
        by: j['by'] as String? ?? 'part',
        count: (j['count'] as num?)?.toInt() ?? 0,
        noFrom: (j['noFrom'] as num?)?.toInt(),
        noTo: (j['noTo'] as num?)?.toInt(),
        sections: [
          for (final s
              in j['sections'] is List ? j['sections'] as List : const [])
            '$s',
        ],
        title: j['label'] as String? ?? '',
      );
}

/// カード1枚の覚え具合(暗記マーカーと同じ FSRS で次に出す日を決める)。
@immutable
class CardProgress {
  const CardProgress({
    this.stability = 0,
    this.difficulty = 0,
    this.phase = CardState.newCard,
    this.due = 0,
    this.last = 0,
    this.touched = 0,
    this.reps = 0,
    this.lapses = 0,
  });

  final double stability;
  final double difficulty;
  final CardState phase;

  /// 次に出す時刻・最後に答えた時刻(ミリ秒)。
  final int due;
  final int last;

  /// 端末どうしで新しいほうを使うための時刻(ミリ秒)。
  final int touched;
  final int reps;

  /// 「もう一度」を押した回数。
  final int lapses;

  bool get isNew => reps == 0;

  /// 1週間以上たっても思い出せる見込み。
  bool get learned => stability >= 7;
  bool get weak => lapses >= 2 && stability < 21;

  /// 出す時期が来ているか。ふだんはその日の終わりまでに来るものを含めるが、
  /// 「もう一度」のあとの学び直し(10分後など)は、その時刻が来るまで出さない。
  bool isDue(DateTime now) {
    if (isNew) return false;
    if (phase == CardState.learning || phase == CardState.relearning) {
      return due <= now.millisecondsSinceEpoch;
    }
    final end = DateTime(now.year, now.month, now.day + 1);
    return due < end.millisecondsSinceEpoch;
  }

  FsrsMemory? get memory =>
      isNew ? null : FsrsMemory(stability: stability, difficulty: difficulty);

  Map<String, dynamic> toJson() => {
        'st': double.parse(stability.toStringAsFixed(3)),
        'df': double.parse(difficulty.toStringAsFixed(3)),
        'ph': phase.index,
        'due': due,
        // 家のサーバー(学習マネージャー)が読みやすいように、日付も入れる。
        'd': due == 0
            ? ''
            : AgendaService.dateKey(DateTime.fromMillisecondsSinceEpoch(due)),
        'last': last,
        't': touched,
        'n': reps,
        'w': lapses,
      };

  static CardProgress fromJson(Map<dynamic, dynamic> j) {
    final ph = (j['ph'] as num?)?.toInt() ?? 0;
    return CardProgress(
      stability: (j['st'] as num?)?.toDouble() ?? 0,
      difficulty: (j['df'] as num?)?.toDouble() ?? 0,
      phase: CardState.values[ph.clamp(0, CardState.values.length - 1)],
      due: (j['due'] as num?)?.toInt() ?? 0,
      last: (j['last'] as num?)?.toInt() ?? 0,
      touched: (j['t'] as num?)?.toInt() ?? 0,
      reps: (j['n'] as num?)?.toInt() ?? 0,
      lapses: (j['w'] as num?)?.toInt() ?? 0,
    );
  }
}

const _fsrs = FsrsScheduler();

CardProgress scheduleCard(CardProgress p, ReviewGrade grade, DateTime now) {
  final result = _fsrs.review(
    memory: p.memory,
    state: p.phase,
    elapsed: p.last == 0
        ? Duration.zero
        : now.difference(DateTime.fromMillisecondsSinceEpoch(p.last)),
    grade: grade,
  );
  final t = now.millisecondsSinceEpoch;
  return CardProgress(
    stability: result.memory.stability,
    difficulty: result.memory.difficulty,
    phase: result.state,
    due: now.add(result.interval).millisecondsSinceEpoch,
    last: t,
    touched: t,
    reps: p.reps + 1,
    lapses: p.lapses + (grade == ReviewGrade.again ? 1 : 0),
  );
}

/// ボタンに出す、次に出すまでの間隔。
Map<ReviewGrade, Duration> previewCard(CardProgress p, DateTime now) =>
    _fsrs.preview(
      memory: p.memory,
      state: p.phase,
      elapsed: p.last == 0
          ? Duration.zero
          : now.difference(DateTime.fromMillisecondsSinceEpoch(p.last)),
    );

/// カードをどこから出すか(学習マネージャーの予定の指定と同じ形)。
@immutable
class CardRange {
  const CardRange(
      {required this.deck, this.by = 'all', this.from = 0, this.to = 0});

  final String deck;

  /// no(本の問題番号) / page / part / due(今日の復習) / weak(苦手) / new(まだのもの) / all
  final String by;
  final int from;
  final int to;

  static CardRange? fromJson(Object? raw) {
    if (raw is! Map || raw['deck'] is! String) return null;
    return CardRange(
      deck: raw['deck'] as String,
      by: raw['by'] as String? ?? 'all',
      from: (raw['from'] as num?)?.toInt() ?? 0,
      to: (raw['to'] as num?)?.toInt() ?? 0,
    );
  }

  /// 部分の番号の見せ方。ふつうは0から数えた番号(1つ足して出す)。日付で分けた束
  /// (例 古文の毎日の確認 `20261124`)は日付として出す。
  static String _partLabel(int part) {
    if (part >= 19000101 && part <= 29991231) {
      return '${part ~/ 100 % 100}/${part % 100}';
    }
    return '${part + 1}';
  }

  String describe(DeckInfo? info) {
    final name = info?.title ?? deck;
    return switch (by) {
      'no' => '$name No.$from–$to',
      'page' => '$name p.$from–$to',
      'part' => from == to
          ? '$name ${_partLabel(from)}'
          : '$name ${_partLabel(from)}–${_partLabel(to)}',
      'due' => '$name 今日の復習',
      'weak' => '$name 苦手',
      'new' => '$name 新しいカード',
      _ => name,
    };
  }
}

/// 次のテストの範囲(Vintage の小テスト、ターゲットの小テストなど)。
/// kv `testRanges` に `{デッキ: {label, date, by, from, to, ranges, source, updated}}` で置き、
/// 端末どうしと家のサーバー(予定づくり)で共有する。おすすめ(新しいカード・予定のカード)はこの範囲から出す。
/// 範囲は複数あってよい(例 Vintage 文法語法 p.280-301 とイディオム p.494-509)。`source` が
/// `calendar` のものは、家のサーバーがカレンダーの小テストの予定から自動で入れたもの。
class TestRange {
  const TestRange({
    required this.deck,
    required this.by,
    required this.from,
    required this.to,
    this.label = '',
    this.date,
    this.more = const [],
    this.source = 'app',
  });

  final String deck;

  /// 2つ目以降の範囲。
  final List<(int, int)> more;

  /// app(自分で入れた) / calendar(カレンダーから自動)
  final String source;

  /// no(本の問題番号・見出し語番号) / page(ページ)
  final String by;
  final int from;
  final int to;
  final String label;

  /// テストの日(この日が過ぎたら使わない)。
  final DateTime? date;

  /// 範囲(1つ目と、2つ目以降)。
  List<CardRange> get ranges => [
        CardRange(deck: deck, by: by, from: from, to: to),
        for (final (a, b) in more)
          CardRange(deck: deck, by: by, from: a, to: b),
      ];

  /// テストの日がまだ来ていない(当日を含む)。日付がなければずっと有効。
  bool activeOn(DateTime day) {
    final d = date;
    if (d == null) return true;
    return !DateTime(d.year, d.month, d.day)
        .isBefore(DateTime(day.year, day.month, day.day));
  }

  String get rangeLabel {
    final spans =
        [(from, to), ...more].map((r) => '${r.$1}–${r.$2}').join(', ');
    return by == 'page' ? 'p.$spans' : 'No.$spans';
  }

  static TestRange? fromJson(String deck, Object? raw) {
    if (raw is! Map) return null;
    final from = (raw['from'] as num?)?.toInt();
    final to = (raw['to'] as num?)?.toInt();
    if (from == null || to == null) return null;
    final date =
        raw['date'] is String ? DateTime.tryParse(raw['date'] as String) : null;
    final spans = <(int, int)>[
      for (final r in raw['ranges'] is List ? raw['ranges'] as List : const [])
        if (r is List && r.length == 2 && r[0] is num && r[1] is num)
          ((r[0] as num).toInt(), (r[1] as num).toInt()),
    ];
    return TestRange(
      deck: deck,
      by: raw['by'] == 'page' ? 'page' : 'no',
      from: from,
      to: to,
      label: raw['label'] is String ? raw['label'] as String : '',
      date: date,
      more: spans.length > 1 ? spans.sublist(1) : const [],
      source: raw['source'] is String ? raw['source'] as String : 'app',
    );
  }

  Map<String, dynamic> toJson() => {
        'by': by,
        'from': from,
        'to': to,
        'ranges': [
          [from, to],
          for (final (a, b) in more) [a, b],
        ],
        'source': source,
        if (label.isNotEmpty) 'label': label,
        if (date != null)
          'date': '${date!.year.toString().padLeft(4, '0')}-'
              '${date!.month.toString().padLeft(2, '0')}-'
              '${date!.day.toString().padLeft(2, '0')}',
        'updated': DateTime.now().millisecondsSinceEpoch,
      };
}

/// フラッシュカード: 家のサーバーが作った束を受け取り、覚え具合を端末どうしで合わせる。
///
/// - 束: kv `decks`(目次)と `deck:{デッキ}:{部分}`(カード)。サーバーが書く。
/// - 覚え具合: kv `cardProgress:{デッキ}:{端末}`。端末ごとに書き、読むときに
///   カードごとに新しいほうを使う(書き込みがぶつからないように)。
class FlashcardStore extends ChangeNotifier with WidgetsBindingObserver {
  FlashcardStore._();

  static final instance = FlashcardStore._();

  static const _boxName = 'flashcards';

  Box<dynamic>? _box;
  HomeSyncEngine? _engine;
  final Map<String, DeckInfo> _decks = {};
  final Map<String, List<Flashcard>> _cards = {};

  /// デッキ → 端末 → カード → 覚え具合。
  final Map<String, Map<String, Map<String, CardProgress>>> _progress = {};

  /// デッキ → 次のテストの範囲。
  final Map<String, TestRange> _testRanges = {};
  bool loading = false;
  String? lastError;
  Timer? _pushTimer;
  final Set<String> _dirty = {};

  String get _device => _engine?.device ?? 'local';

  List<DeckInfo> get decks {
    final list = _decks.values.toList()
      ..sort((a, b) {
        final s = a.subject.compareTo(b.subject);
        if (s != 0) return s;
        // 教科の中では、間違えた問題の束を先に出す。
        if (a.mistakes != b.mistakes) return a.mistakes ? -1 : 1;
        return a.title.compareTo(b.title);
      });
    return list;
  }

  DeckInfo? deck(String id) => _decks[id];

  Future<void> load() async {
    if (_box != null) return;
    _box = await AppBoxes.open(_boxName);
    _external ??= AppBoxes.watchExternal(_boxName, _onExternal);
    final index = _box!.get('decks');
    if (index is String) _applyIndex(jsonDecode(index) as Map);
    final ranges = _box!.get('testRanges');
    if (ranges is String) _applyTestRanges(jsonDecode(ranges) as Map);
    for (final key in _box!.keys) {
      final k = '$key';
      if (k.startsWith('progress:')) {
        final parts = k.split(':');
        final raw = _box!.get(k);
        if (parts.length >= 3 && raw is String) {
          _setProgress(
              parts[1], parts.sublist(2).join(':'), jsonDecode(raw) as Map);
        }
      }
    }
    notifyListeners();
  }

  void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    // 裏に回る・閉じる前に、答えた分を送り切る(すぐ別の端末で続けられるように)。
    WidgetsBinding.instance.addObserver(this);
    engine.onKv('decks', (_, value, __) async {
      if (value == null) return;
      await _storeIndex(value);
    });
    engine.onKv('deck:', (rest, value, __) async {
      final i = rest.lastIndexOf(':');
      if (i <= 0) return;
      await _storePart(rest.substring(0, i), rest.substring(i + 1), value);
    });
    // 途中で閉じたカードの続き(ほかの端末で閉じた分)。新しいほうを残す。
    engine.onKv('cardSession:', (title, value, __) async {
      final settings = AppBoxes.maybe('settings');
      if (settings == null) return;
      final key = 'cardSession:$title';
      if (value == null || value['left'] == null) {
        await settings.delete(key);
        return;
      }
      final mine = settings.get(key);
      final mineAt = mine is Map ? mine['at'] as int? ?? 0 : 0;
      if ((value['at'] as int? ?? 0) > mineAt) await settings.put(key, value);
    });
    engine.onKv('testRanges', (_, value, __) async {
      _applyTestRanges(value ?? const {});
      await _box?.put('testRanges', jsonEncode(value ?? const {}));
      notifyListeners();
    });
    engine.onKv('cardProgress:', (rest, value, __) async {
      final i = rest.indexOf(':');
      if (i <= 0 || value == null) return;
      final deck = rest.substring(0, i);
      final device = rest.substring(i + 1);
      _setProgress(deck, device, value);
      await _box?.put('progress:$deck:$device', jsonEncode(value));
      notifyListeners();
    });
  }

  void _applyTestRanges(Map<dynamic, dynamic> raw) {
    _testRanges.clear();
    for (final e in raw.entries) {
      final range = TestRange.fromJson('${e.key}', e.value);
      if (range != null) _testRanges['${e.key}'] = range;
    }
  }

  /// [deck]の次のテストの範囲(テストの日が過ぎたものは返さない)。
  TestRange? testRangeOf(String deck, {DateTime? now}) {
    final range = _testRanges[deck];
    if (range == null || !range.activeOn(now ?? DateTime.now())) return null;
    return range;
  }

  /// 次のテストの範囲を決める(nullで消す)。ほかの端末と予定づくりにも伝わる。
  Future<void> setTestRange(String deck, TestRange? range) async {
    if (range == null) {
      _testRanges.remove(deck);
    } else {
      _testRanges[deck] = range;
    }
    final json = {for (final e in _testRanges.entries) e.key: e.value.toJson()};
    notifyListeners();
    await _box?.put('testRanges', jsonEncode(json));
    await _engine?.putKv('testRanges', json);
  }

  /// テスト範囲のカード(範囲が複数なら、まとめて重ならないように)。
  List<Flashcard> testRangeCards(TestRange range, {DateTime? now}) {
    final seen = <String>{};
    return [
      for (final r in range.ranges)
        for (final c in select(r, now: now))
          if (seen.add(c.id)) c,
    ];
  }

  /// まだ答えていないカード・間違えて学び直し中のカード・復習の時期が来ているカードだけ
  /// (並びはそのまま)。一度正解して次に出す日がまだ先のカードは、範囲をめくり直しても出さない。
  List<Flashcard> unfinished(String deck, List<Flashcard> cards,
      {DateTime? now}) {
    final day = now ?? DateTime.now();
    bool left(Flashcard c) {
      final s = stateOf(deck, c.id);
      return s.isNew ||
          s.phase == CardState.learning ||
          s.phase == CardState.relearning ||
          isDueCard(deck, c, day);
    }

    return [
      for (final c in cards)
        if (left(c)) c
    ];
  }

  /// テスト範囲の中の、覚えた枚数と全体の枚数。
  ({int learned, int total, int fresh}) testRangeStats(TestRange range,
      {DateTime? now}) {
    final day = now ?? DateTime.now();
    final cards = testRangeCards(range, now: day);
    var learned = 0, fresh = 0;
    for (final c in cards) {
      final s = stateOf(range.deck, c.id);
      if (s.learned) learned++;
      if (s.isNew && !isDueCard(range.deck, c, day)) fresh++;
    }
    return (learned: learned, total: cards.length, fresh: fresh);
  }

  /// テスト範囲の中で、今めくるカード(まだのものと今日の復習)の枚数。
  int testRangeLeft(TestRange range, {DateTime? now}) =>
      unfinished(range.deck, testRangeCards(range, now: now), now: now).length;

  void _applyIndex(Map<dynamic, dynamic> raw) {
    _decks.clear();
    for (final e in raw.entries) {
      if (e.value is Map) {
        _decks['${e.key}'] = DeckInfo.fromJson(
            '${e.key}', (e.value as Map).cast<String, dynamic>());
      }
    }
  }

  Future<void> _storeIndex(Map<String, dynamic> value) async {
    _applyIndex(value);
    await _box?.put('decks', jsonEncode(value));
    notifyListeners();
  }

  Future<void> _storePart(
      String deck, String part, Map<String, dynamic>? value) async {
    if (value == null) {
      await _box?.delete('deck:$deck:$part');
    } else {
      await _box?.put('deck:$deck:$part', jsonEncode(value));
    }
    _cards.remove(deck);
    notifyListeners();
  }

  StreamSubscription<void>? _external;

  /// ほかのウィンドウが書き換えた値を読み直す(答えたカード・届いた束など)。
  void _onExternal(String key) {
    final raw = _box?.get(key);
    if (key == 'decks') {
      if (raw is String) _applyIndex(jsonDecode(raw) as Map);
      _cards.clear();
    } else if (key.startsWith('deck:')) {
      _cards.remove(key.split(':')[1]);
    } else if (key == 'testRanges') {
      _applyTestRanges(raw is String ? jsonDecode(raw) as Map : const {});
    } else if (key.startsWith('progress:')) {
      final parts = key.split(':');
      if (parts.length < 3 || raw is! String) return;
      _mergeProgress(
          parts[1], parts.sublist(2).join(':'), jsonDecode(raw) as Map);
    } else {
      return;
    }
    notifyListeners();
  }

  /// 覚え具合を、カードごとに新しいほう(touched)で合わせる。同じ端末の
  /// 別のウィンドウで答えた分を、こちらの書き込みで消さないため。
  void _mergeProgress(String deck, String device, Map<dynamic, dynamic> value) {
    final cards = value['cards'];
    if (cards is! Map) return;
    final mine = (_progress[deck] ??= {})[device] ??= {};
    for (final e in cards.entries) {
      if (e.value is! Map) continue;
      final next = CardProgress.fromJson(e.value as Map);
      final old = mine['${e.key}'];
      if (old == null || next.touched >= old.touched) mine['${e.key}'] = next;
    }
  }

  void _setProgress(String deck, String device, Map<dynamic, dynamic> value) {
    final cards = value['cards'];
    if (cards is! Map) return;
    (_progress[deck] ??= {})[device] = {
      for (final e in cards.entries)
        if (e.value is Map) '${e.key}': CardProgress.fromJson(e.value as Map),
    };
  }

  /// 家のサーバーから、目次と、まだ手元にない部分を読む(初めて開いたときなど)。
  Future<void> refresh() async {
    final api = _engine?.api;
    if (api == null) return;
    loading = true;
    notifyListeners();
    try {
      final row = await api.get('kv', HomeSyncApi.recordId('k:decks'));
      final data = row?['data'];
      if (data is Map) await _storeIndex(data.cast<String, dynamic>());
      for (final info in _decks.values) {
        for (final p in info.parts) {
          final stored = _box?.get('deck:${info.id}:${p.part}');
          if (stored is String) {
            final count =
                ((jsonDecode(stored) as Map)['cards'] as List?)?.length;
            if (count == p.count) continue;
          }
          final part = await api.get(
              'kv', HomeSyncApi.recordId('k:deck:${info.id}:${p.part}'));
          final value = part?['data'];
          if (value is Map) {
            await _storePart(info.id, p.part, value.cast<String, dynamic>());
          }
        }
      }
      final progress = await api.list('kv',
          filter: 'key ~ "cardProgress:" && deleted != true', limit: 200);
      for (final r in progress) {
        final key = r['key'] as String? ?? '';
        final parts = key.split(':');
        final value = r['data'];
        if (parts.length < 3 || value is! Map) continue;
        final device = parts.sublist(2).join(':');
        if (device == _device) continue;
        _setProgress(parts[1], device, value);
        await _box?.put('progress:${parts[1]}:$device', jsonEncode(value));
      }
      lastError = null;
    } catch (error) {
      lastError = '$error';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  // ---- ノートのAIチャットが作るカード ----

  /// ノートごとの束の名前(`chat-ノートid`。覚え具合のキーが「:」で区切られるので、束の名前に「:」は入れない)。
  static String chatDeckId(String noteId) => 'chat-$noteId';

  static const _chatPart = 'main';

  /// 目次(サーバーの最新があればそれ、無ければ手元)。他の束はそのまま残す。
  Future<Map<String, dynamic>> _currentIndex(ChatEditBackend backend) async {
    final remote = await backend.readKv('decks');
    if (remote != null) return Map<String, dynamic>.of(remote);
    final raw = _box?.get('decks');
    if (raw is String) {
      return Map<String, dynamic>.of(
          (jsonDecode(raw) as Map).cast<String, dynamic>());
    }
    return {};
  }

  /// その束の「ノートのAI」部分のカード(サーバーの最新があればそれ、無ければ手元)。
  Future<List<Map<String, dynamic>>> _currentChatCards(
      ChatEditBackend backend, String deckId) async {
    final key = 'deck:$deckId:$_chatPart';
    Object? cards = (await backend.readKv(key))?['cards'];
    if (cards == null) {
      final raw = _box?.get(key);
      if (raw is String) cards = (jsonDecode(raw) as Map)['cards'];
    }
    return [
      for (final c in cards is List ? cards : const [])
        if (c is Map) c.cast<String, dynamic>(),
    ];
  }

  Future<void> _writeChatDeck(
    ChatEditBackend backend, {
    required String deckId,
    required Map<String, dynamic> index,
    required List<Map<String, dynamic>> cards,
  }) async {
    final key = 'deck:$deckId:$_chatPart';
    if (cards.isEmpty) {
      index.remove(deckId);
      await backend.writeKv(key, null);
      await backend.writeKv('decks', index);
      await _storePart(deckId, _chatPart, null);
    } else {
      final part = <String, dynamic>{'cards': cards};
      await backend.writeKv(key, part);
      await backend.writeKv('decks', index);
      await _storePart(deckId, _chatPart, part);
    }
    await _storeIndex(index);
  }

  static Map<String, dynamic> _chatPartInfo(int count) => {
        _chatPart: {
          'from': 0,
          'to': count - 1,
          'by': 'part',
          'count': count,
          'label': 'ノートのAIで追加',
        },
      };

  /// チャットで頼んだカードを、そのノートの束「(ノート名)のカード」に足す。
  /// 目次の他の束は触らない。同じ表面のカードは入れない。
  Future<ChatCardsResult> addChatCards({
    required String noteId,
    required String noteTitle,
    String subject = '',
    required List<ChatCardDraft> cards,
    required ChatEditBackend backend,
    DateTime? now,
  }) async {
    await load();
    final deckId = chatDeckId(noteId);
    final existing = await _currentChatCards(backend, deckId);
    final seen = {for (final c in existing) '${c['front']}'.trim()};
    var serial = 0;
    for (final c in existing) {
      final n = int.tryParse('${c['no']}') ?? 0;
      if (n > serial) serial = n;
    }
    final at = now ?? DateTime.now();
    final today = AgendaService.dateKey(at);
    final added = <Map<String, dynamic>>[];
    var skipped = 0;
    for (final draft in cards) {
      if (!seen.add(draft.front)) {
        skipped++;
        continue;
      }
      serial++;
      added.add({
        'id': '$deckId:$serial',
        'no': '$serial',
        'page': 0,
        'section': '',
        'kind': draft.kind,
        'front': draft.front,
        'choices': draft.choices,
        'answer': draft.back,
        'point': draft.point,
        'ja': '',
        'dueFrom': today,
      });
    }
    final title = '$noteTitleのカード';
    if (added.isNotEmpty) {
      final all = [...existing, ...added];
      final index = await _currentIndex(backend);
      index[deckId] = {
        'title': title,
        'subject': subject,
        'style': 'qa',
        'source': 'chat',
        'fingerprint': '',
        'count': all.length,
        'parts': _chatPartInfo(all.length),
        'updated': at.toIso8601String(),
      };
      await _writeChatDeck(backend, deckId: deckId, index: index, cards: all);
    }
    return ChatCardsResult(
        deckId: deckId,
        deckTitle: title,
        ids: [for (final c in added) c['id'] as String],
        skipped: skipped);
  }

  /// [addChatCards] で入れたカードを取り消す(束が空になれば束ごと外す)。
  Future<void> removeChatCards(ChatCardsResult result,
      {required ChatEditBackend backend}) async {
    await load();
    final existing = await _currentChatCards(backend, result.deckId);
    final left = [
      for (final c in existing)
        if (!result.ids.contains(c['id'])) c,
    ];
    if (left.length == existing.length) return;
    final index = await _currentIndex(backend);
    final entry = index[result.deckId];
    if (left.isNotEmpty && entry is Map) {
      index[result.deckId] = {
        ...entry.cast<String, dynamic>(),
        'count': left.length,
        'parts': _chatPartInfo(left.length),
      };
    }
    await _writeChatDeck(backend,
        deckId: result.deckId, index: index, cards: left);
  }

  // ---- 秘書(アプリの操作の口)が使う、束・カードの読み書き ----

  /// 束の目次(サーバーの最新があればそれ、無ければ手元)。
  Future<Map<String, dynamic>> deckIndexJson(ChatEditBackend backend) async {
    await load();
    return _currentIndex(backend);
  }

  /// 束の1部分([part])の中身(サーバーの最新があればそれ、無ければ手元)。無ければ null。
  Future<Map<String, dynamic>?> deckPartJson(
      ChatEditBackend backend, String deck, String part) async {
    await load();
    final key = 'deck:$deck:$part';
    final remote = await backend.readKv(key);
    if (remote != null) return Map<String, dynamic>.of(remote);
    final raw = _box?.get(key);
    if (raw is String) {
      return Map<String, dynamic>.of(
          (jsonDecode(raw) as Map).cast<String, dynamic>());
    }
    return null;
  }

  /// 束の目次を書く(他の束はそのまま)。
  Future<void> writeDeckIndex(
      ChatEditBackend backend, Map<String, dynamic> index) async {
    await backend.writeKv('decks', index);
    await _storeIndex(index);
  }

  /// 束の1部分を書く(nullなら外す)。
  Future<void> writeDeckPart(ChatEditBackend backend, String deck, String part,
      Map<String, dynamic>? json) async {
    await backend.writeKv('deck:$deck:$part', json);
    await _storePart(deck, part, json);
  }

  /// 次のテストの範囲(日付が過ぎていても、そのまま)。
  TestRange? rawTestRange(String deck) => _testRanges[deck];

  /// 覚え具合を、まとめて[before]の内容に戻す(秘書の「進み具合を戻す」「元に戻す」用)。
  /// ほかの端末の記録より必ず新しい時刻にして、戻した状態を勝たせる。
  Future<void> restoreProgressBulk(
      String deck, Map<String, CardProgress> before) async {
    if (before.isEmpty) return;
    final t = DateTime.now().millisecondsSinceEpoch;
    final mine = (_progress[deck] ??= {})[_device] ??= {};
    for (final e in before.entries) {
      final b = e.value;
      mine[e.key] = CardProgress(
        stability: b.stability,
        difficulty: b.difficulty,
        phase: b.phase,
        due: b.due,
        last: b.last,
        touched: t,
        reps: b.reps,
        lapses: b.lapses,
      );
    }
    _dirty.add(deck);
    await _box?.put('progress:$deck:$_device', jsonEncode(_progressJson(deck)));
    _pushTimer ??= Timer(_pushDelay, flush);
    notifyListeners();
  }

  /// その束のカード全部(本の順)。
  List<Flashcard> cardsOf(String deck) {
    final cached = _cards[deck];
    if (cached != null) return cached;
    final info = _decks[deck];
    final out = <Flashcard>[];
    for (final p in info?.parts ?? const <DeckPart>[]) {
      final raw = _box?.get('deck:$deck:${p.part}');
      if (raw is! String) continue;
      final cards = (jsonDecode(raw) as Map)['cards'];
      for (final c in cards is List ? cards : const []) {
        if (c is Map) {
          final card = Flashcard.fromJson(c.cast<String, dynamic>(), p.part);
          if (card != null) out.add(card);
        }
      }
    }
    if (out.isNotEmpty) _cards[deck] = out;
    return out;
  }

  /// その束が、まだ端末に届いていない部分を持つか。
  bool missingParts(String deck) {
    final info = _decks[deck];
    if (info == null) return true;
    return info.parts.any((p) => _box?.get('deck:$deck:${p.part}') is! String);
  }

  /// 今日の復習に入るか(採点で×だったカードは、めくる前から入る)。
  bool isDueCard(String deck, Flashcard card, DateTime now) {
    final s = stateOf(deck, card.id);
    if (s.isDue(now)) return true;
    return s.isNew &&
        card.dueFrom.isNotEmpty &&
        card.dueFrom.compareTo(AgendaService.dateKey(now)) <= 0;
  }

  CardProgress stateOf(String deck, String cardId) {
    CardProgress best = const CardProgress();
    for (final device in (_progress[deck] ?? const {}).values) {
      final s = device[cardId];
      if (s != null && s.touched >= best.touched) best = s;
    }
    return best;
  }

  /// 束ごとの数(覚えた・今日の復習・苦手・まだ)。
  ({int learned, int due, int weak, int fresh}) statsOf(String deck,
      {DateTime? now}) {
    final day = now ?? DateTime.now();
    var learned = 0, due = 0, weak = 0, fresh = 0;
    final cards = cardsOf(deck);
    for (final c in cards) {
      final s = stateOf(deck, c.id);
      if (s.isNew) {
        if (isDueCard(deck, c, day)) {
          due++;
        } else {
          fresh++;
        }
        continue;
      }
      if (s.learned) learned++;
      if (s.isDue(day)) due++;
      if (s.weak) weak++;
    }
    if (cards.isEmpty) fresh = _decks[deck]?.count ?? 0;
    return (learned: learned, due: due, weak: weak, fresh: fresh);
  }

  /// 範囲に入るカードを、出す順に並べる。
  List<Flashcard> select(CardRange range, {DateTime? now, int newLimit = 30}) {
    final day = now ?? DateTime.now();
    final all = cardsOf(range.deck);
    bool inRange(Flashcard c) {
      switch (range.by) {
        case 'no':
          final n = c.number;
          return n != null && n >= range.from && n <= range.to;
        case 'page':
          return c.page >= range.from && c.page <= range.to;
        case 'part':
          final p = int.tryParse(c.part) ?? -1;
          return p >= range.from && p <= range.to;
        default:
          return true;
      }
    }

    var picked = all.where(inRange).toList();
    if (range.by == 'no' && picked.isNotEmpty) {
      // 問題番号の範囲なら、同じページの熟語などのカードも一緒に出す。
      final pages = picked.map((c) => c.page).toSet();
      picked = all
          .where(
              (c) => inRange(c) || (c.number == null && pages.contains(c.page)))
          .toList();
    }
    switch (range.by) {
      case 'due':
        return picked.where((c) => isDueCard(range.deck, c, day)).toList();
      case 'weak':
        return picked.where((c) => stateOf(range.deck, c.id).weak).toList();
      case 'new':
        final fresh = picked.where((c) =>
            stateOf(range.deck, c.id).isNew && !isDueCard(range.deck, c, day));
        // 次のテストの範囲があれば、新しく覚えるカードはその範囲から先に出す。
        final test = range.by == 'all' || range.by == 'new'
            ? testRangeOf(range.deck, now: day)
            : null;
        if (test != null) {
          final inTest =
              testRangeCards(test, now: day).map((c) => c.id).toSet();
          final sorted = [
            ...fresh.where((c) => inTest.contains(c.id)),
            ...fresh.where((c) => !inTest.contains(c.id)),
          ];
          return sorted.take(newLimit).toList();
        }
        return fresh.take(newLimit).toList();
    }
    // 範囲の指定なら、よく覚えていて期限の来ていないものは後ろに回す。
    final rest = <Flashcard>[];
    final first = <Flashcard>[];
    for (final c in picked) {
      final s = stateOf(range.deck, c.id);
      (s.stability >= 21 && !s.isDue(day) ? rest : first).add(c);
    }
    return [...first, ...rest];
  }

  /// 答えを記録する。
  CardProgress answer(String deck, String cardId, ReviewGrade grade,
      {DateTime? now}) {
    final next =
        scheduleCard(stateOf(deck, cardId), grade, now ?? DateTime.now());
    final mine = (_progress[deck] ??= {})[_device] ??= {};
    mine[cardId] = next;
    _dirty.add(deck);
    unawaited(
        _box?.put('progress:$deck:$_device', jsonEncode(_progressJson(deck))));
    _pushTimer ??= Timer(_pushDelay, flush);
    notifyListeners();
    return next;
  }

  /// 答えてから送るまでの待ち(続けて答えた分をまとめて送る)。
  static const _pushDelay = Duration(seconds: 5);

  /// まだ家のサーバーへ送っていない答えがあるか。
  bool get hasUnsent =>
      _dirty.isNotEmpty ||
      (_engine?.hasPendingKv((k) => k.startsWith('cardProgress:')) ?? false);

  /// 最後に家のサーバーとやり取りできた時刻と、失敗していればその理由。
  DateTime? get lastSyncAt => _engine?.lastSyncAt;
  String? get syncError => _engine?.lastError;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed &&
        (_dirty.isNotEmpty || _timeDirty.isNotEmpty)) {
      unawaited(flush());
    }
  }

  // ---- カードをやった時間(Studyplus に手で入れる分。22:00 に秘書が送る) ----

  /// 時間を記録し直した日(yyyyMMdd)。flush で送る。
  final Set<String> _timeDirty = {};

  static String dayKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}'
      '${t.month.toString().padLeft(2, '0')}'
      '${t.day.toString().padLeft(2, '0')}';

  /// その日に、この端末で束ごとにやった時間(ミリ秒)。
  Map<String, int> studyTimeOn(DateTime day) {
    final raw = _box?.get('cardTime:${dayKey(day)}');
    if (raw is! String) return {};
    final decks = (jsonDecode(raw) as Map)['decks'] as Map? ?? const {};
    return {for (final e in decks.entries) '${e.key}': (e.value as num).toInt()};
  }

  /// カードを1枚答えるのにかかった時間を足す(その日・その束に)。
  void addStudyTime(String deck, int ms, {DateTime? at}) {
    if (ms <= 0) return;
    final day = at ?? DateTime.now();
    final key = dayKey(day);
    final decks = studyTimeOn(day);
    decks[deck] = (decks[deck] ?? 0) + ms;
    unawaited(_box?.put('cardTime:$key', jsonEncode({'decks': decks})));
    _timeDirty.add(key);
    _pushTimer ??= Timer(_pushDelay, flush);
  }

  Map<String, dynamic> _studyTimeJson(String key) {
    final y = int.parse(key.substring(0, 4));
    final m = int.parse(key.substring(4, 6));
    final d = int.parse(key.substring(6, 8));
    final decks = studyTimeOn(DateTime(y, m, d));
    return {
      'date': key,
      'decks': decks,
      'titles': {for (final id in decks.keys) id: _decks[id]?.title ?? id},
      'totalMs': decks.values.fold(0, (a, b) => a + b),
      'updated': DateTime.now().toIso8601String(),
    };
  }

  /// カードを始める前に、ほかの端末で答えた分を受け取る(つながらなければ待たない)。
  /// 自分の送信待ちも先に送る。
  Future<void> catchUp(
      {Duration timeout = const Duration(milliseconds: 2500)}) async {
    final engine = _engine;
    if (engine == null) return;
    try {
      await Future.wait([flush(), engine.pullNow()]).timeout(timeout);
    } catch (_) {}
  }

  /// 調べた英単語・熟語(1〜6語の英語)を「わからない単語」として記録する。家のサーバー
  /// (lookup_deck.py)が文脈での意味を付けて、束 `lookup`(調べた英単語)のカードにし、
  /// 調べた次の日から今日の復習に出す。英語でなければ何もせず null、記録したら語を返す。
  String? recordLookup(String text, {String context = ''}) {
    final word = lookupWordOf(text);
    if (word == null) return null;
    final settings = AppBoxes.maybe('settings');
    final seen = settings?.get('lookupWords');
    final counts =
        seen is Map ? Map<String, dynamic>.from(seen) : <String, dynamic>{};
    final count = ((counts[word] as int?) ?? 0) + 1;
    counts[word] = count;
    unawaited(settings?.put('lookupWords', counts));
    unawaited(_engine?.putKv('lookupWord:$word', {
      'word': word,
      'context': context
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .characters
          .take(300)
          .toString(),
      'at': DateTime.now().millisecondsSinceEpoch,
      'date': AgendaService.dateKey(DateTime.now()),
      'count': count,
    }));
    return word;
  }

  /// 選んだ文字から、登録する英単語(小文字、前後の記号を除く)。英語でなければ null。
  static String? lookupWordOf(String text) {
    final t = text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r"^[^A-Za-z]+|[^A-Za-z]+$"), '');
    if (!RegExp(r"^[A-Za-z][A-Za-z'\-]*( [A-Za-z][A-Za-z'\-]*){0,5}$")
        .hasMatch(t)) {
      return null;
    }
    return t.toLowerCase();
  }

  /// 途中で閉じたカードの続きを、ほかの端末にも伝える(nullなら終わった)。
  void shareSession(String title, Map<String, dynamic>? value) {
    unawaited(_engine?.putKv('cardSession:$title',
        value ?? {'at': DateTime.now().millisecondsSinceEpoch}));
  }

  /// 送って受け取り、束の目次と部分も読み直す(更新ボタン)。
  Future<void> syncNow() async {
    await catchUp(timeout: const Duration(seconds: 8));
    await refresh();
  }

  /// 直前の答えを取り消して、答える前の覚え具合に戻す(⌘Z・「取り消す」)。
  /// ほかの端末の記録より必ず新しい時刻にして、戻した状態を勝たせる。
  void restoreProgress(String deck, String cardId, CardProgress before) {
    final restored = CardProgress(
      stability: before.stability,
      difficulty: before.difficulty,
      phase: before.phase,
      due: before.due,
      last: before.last,
      touched: DateTime.now().millisecondsSinceEpoch,
      reps: before.reps,
      lapses: before.lapses,
    );
    final mine = (_progress[deck] ??= {})[_device] ??= {};
    mine[cardId] = restored;
    _dirty.add(deck);
    unawaited(
        _box?.put('progress:$deck:$_device', jsonEncode(_progressJson(deck))));
    _pushTimer ??= Timer(_pushDelay, flush);
    notifyListeners();
  }

  Map<String, dynamic> _progressJson(String deck) => {
        'cards': {
          for (final e in (_progress[deck]?[_device] ?? const {}).entries)
            e.key: e.value.toJson(),
        },
      };

  /// たまっている覚え具合を家のサーバーへ送る。
  Future<void> flush() async {
    _pushTimer?.cancel();
    _pushTimer = null;
    final engine = _engine;
    if (engine == null) return;
    for (final deck in _dirty.toList()) {
      _dirty.remove(deck);
      await engine.putKv('cardProgress:$deck:${engine.device}', {
        ..._progressJson(deck),
        'updated': DateTime.now().toIso8601String(),
      });
    }
    for (final day in _timeDirty.toList()) {
      _timeDirty.remove(day);
      // 端末ごとに1件(その日の合計で上書き)。サーバーで端末をまたいで足す。
      await engine.putKv('cardTime:$day:${engine.device}', _studyTimeJson(day));
    }
  }

  /// テスト用: 束を直接入れる。
  @visibleForTesting
  Future<void> debugPut(Map<String, dynamic> index,
      Map<String, Map<String, dynamic>> parts) async {
    await load();
    await _storeIndex(index);
    for (final e in parts.entries) {
      final i = e.key.lastIndexOf(':');
      await _storePart(e.key.substring(0, i), e.key.substring(i + 1), e.value);
    }
  }

  @visibleForTesting
  Future<void> debugReset() async {
    _decks.clear();
    _cards.clear();
    _progress.clear();
    _testRanges.clear();
    _dirty.clear();
    _timeDirty.clear();
    _pushTimer?.cancel();
    _pushTimer = null;
    await _external?.cancel();
    _external = null;
    _box = null;
  }
}
