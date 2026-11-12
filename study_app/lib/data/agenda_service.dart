import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'flashcards.dart';
import 'home_server.dart';
import 'home_sync_api.dart';
import 'home_sync_engine.dart';
import 'repository.dart';
import 'app_boxes.dart';

/// 学習マネージャーの予定の1項目(何を何分やるか)。
@immutable
class AgendaItem {
  const AgendaItem({
    required this.id,
    this.subject = '',
    this.task = '',
    this.minutes = 0,
    this.reason = '',
    this.due = '',
    this.noteId = '',
    this.assignmentId = '',
    this.material = '',
    this.range = '',
    this.problemError = '',
    this.cards,
    this.when = '',
    this.classQuestion = '',
  });

  final String id;
  final String subject;
  final String task;
  final int minutes;
  final String reason;
  final String due;
  final String noteId;
  final String assignmentId;

  /// 問題ノートを作った教材と範囲(学習マネージャーが作ったとき)。
  final String material;
  final String range;
  final String problemError;

  /// カードで覚える項目のとき、どの束のどこを出すか。
  final CardRange? cards;

  /// 向いている時間(「すき間時間」「内職」「帰宅後」など。今日のタスクの方式で使う)。
  final String when;

  /// 授業でわからなかったこと(kv classQuestion:{id})を振り返る項目のとき、その id。
  final String classQuestion;

  static AgendaItem fromJson(Map<String, dynamic> j, String fallbackId) {
    String str(String k) => j[k] is String ? j[k] as String : '';
    final problems = j['problems'];
    return AgendaItem(
      id: str('id').isEmpty ? fallbackId : str('id'),
      subject: str('subject'),
      task: str('task'),
      minutes: (j['minutes'] as num?)?.toInt() ?? 0,
      reason: str('reason'),
      due: str('due'),
      noteId: str('note_id'),
      assignmentId: str('assignment_id'),
      material: problems is Map ? '${problems['material'] ?? ''}' : '',
      range: problems is Map ? '${problems['range'] ?? ''}' : '',
      problemError: str('problemError'),
      cards: CardRange.fromJson(j['cards']),
      when: str('when'),
      classQuestion: str('class_question'),
    );
  }
}

/// 予定のまとまり。今日のタスクの方式では優先度(最優先・できれば今日・余裕があれば)、
/// 以前の予定では時間帯(朝・何限の内職・帰宅後など)。
@immutable
class AgendaBlock {
  const AgendaBlock({
    required this.id,
    required this.slot,
    this.start = '',
    this.end = '',
    this.kind = '',
    this.items = const [],
  });

  final String id;
  final String slot;
  final String start;
  final String end;
  final String kind;
  final List<AgendaItem> items;

  String get timeText => [start, end].where((t) => t.isNotEmpty).join('〜');

  int get minutes => items.fold(0, (sum, i) => sum + i.minutes);

  /// 今日のタスクの優先度のまとまり(最優先 must / できれば should / 余裕があれば extra)か。
  /// 2026-10-28 までの予定は時間帯(morning・class など)で、そのときは false。
  bool get isPriority => kind == 'must' || kind == 'should' || kind == 'extra';
}

/// 1日の予定。
@immutable
class Agenda {
  const Agenda({
    required this.date,
    this.summary = '',
    this.blocks = const [],
    this.deadlines = const [],
    this.untilTitle = '',
    this.untilDate = '',
    this.untilDays = const [],
    this.notes = '',
    this.generatedAt,
    this.source = '',
    this.request = '',
    this.diary = const AgendaDiary(),
    this.diaryUpdatedAt = 0,
  });

  final String date;

  /// 日記(Obsidian)から読み取ったこと。
  final AgendaDiary diary;

  /// 予定を作ったときに読んだ日記の更新時刻(ミリ秒)。
  final int diaryUpdatedAt;
  final String summary;
  final List<AgendaBlock> blocks;

  /// 近い提出物・小テスト・考査([日付, 内容, 教科])。
  final List<(String, String, String)> deadlines;

  /// 次の大きなテストまでの日割り([日付, 重点])。
  final String untilTitle;
  final String untilDate;
  final List<(String, String)> untilDays;
  final String notes;
  final DateTime? generatedAt;
  final String source;
  final String request;

  List<AgendaItem> get items => [for (final b in blocks) ...b.items];

  /// [ids] の項目を除いた予定(アプリ側で「削除」した項目を隠す)。空になった時間帯は出さない。
  Agenda withoutItems(Set<String> ids) {
    if (ids.isEmpty) return this;
    final next = <AgendaBlock>[];
    for (final b in blocks) {
      final kept = [
        for (final i in b.items)
          if (!ids.contains(i.id)) i,
      ];
      if (kept.length == b.items.length) {
        next.add(b);
      } else if (kept.isNotEmpty) {
        next.add(AgendaBlock(
          id: b.id,
          slot: b.slot,
          start: b.start,
          end: b.end,
          kind: b.kind,
          items: kept,
        ));
      }
    }
    return Agenda(
      date: date,
      summary: summary,
      blocks: next,
      deadlines: deadlines,
      untilTitle: untilTitle,
      untilDate: untilDate,
      untilDays: untilDays,
      notes: notes,
      generatedAt: generatedAt,
      source: source,
      request: request,
      diary: diary,
      diaryUpdatedAt: diaryUpdatedAt,
    );
  }

  static Agenda? fromJson(Map<String, dynamic>? j) {
    if (j == null || j['blocks'] is! List) return null;
    String str(Object? v) => v is String ? v : '';
    final blocks = <AgendaBlock>[];
    var bi = 0;
    for (final raw in j['blocks'] as List) {
      if (raw is! Map) continue;
      final b = raw.cast<String, dynamic>();
      bi++;
      final bid = str(b['id']).isEmpty ? 'b$bi' : str(b['id']);
      var ii = 0;
      blocks.add(AgendaBlock(
        id: bid,
        slot: str(b['slot']),
        start: str(b['start']),
        end: str(b['end']),
        kind: str(b['kind']),
        items: [
          for (final item in b['items'] is List ? b['items'] as List : const [])
            if (item is Map)
              AgendaItem.fromJson(item.cast<String, dynamic>(), '$bid-${++ii}'),
        ],
      ));
    }
    final until = j['untilTest'] is Map
        ? (j['untilTest'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    return Agenda(
      date: str(j['date']),
      summary: str(j['summary']),
      blocks: blocks,
      deadlines: [
        for (final d
            in j['deadlines'] is List ? j['deadlines'] as List : const [])
          if (d is Map) (str(d['date']), str(d['title']), str(d['subject'])),
      ],
      untilTitle: str(until['title']),
      untilDate: str(until['date']),
      untilDays: [
        for (final d
            in until['days'] is List ? until['days'] as List : const [])
          if (d is Map) (str(d['date']), str(d['focus'])),
      ],
      notes: str(j['notes']),
      generatedAt: DateTime.tryParse(str(j['generatedAt'])),
      source: str(j['source']),
      request: str(j['request']),
      diary: AgendaDiary.fromJson(j['diary']),
      diaryUpdatedAt: (j['diaryUpdatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 予定を作るときに、日記(前日の気分・体調・やりたいこと・予定)から読み取ったこと。
class AgendaDiary {
  const AgendaDiary({
    this.mood = '',
    this.health = '',
    this.wishes = const [],
    this.events = const [],
    this.adjust = '',
    this.read = const [],
    this.studyRecords = const [],
  });

  factory AgendaDiary.fromJson(Object? raw) {
    if (raw is! Map) return const AgendaDiary();
    String str(Object? v) => v is String ? v.trim() : '';
    List<String> list(Object? v) => [
          if (v is List)
            for (final e in v)
              if (str(e).isNotEmpty) str(e),
        ];
    return AgendaDiary(
      mood: str(raw['mood']),
      health: str(raw['health']),
      wishes: list(raw['wishes']),
      events: list(raw['events']),
      adjust: str(raw['adjust']),
      read: list(raw['read']),
      studyRecords: list(raw['studyRecords']),
    );
  }

  final String mood;
  final String health;
  final List<String> wishes;
  final List<String> events;
  final String adjust;

  /// 読んだ日記の日付。
  final List<String> read;

  /// 読んだ Study Record の日付。
  final List<String> studyRecords;

  bool get isEmpty =>
      mood.isEmpty &&
      health.isEmpty &&
      wishes.isEmpty &&
      events.isEmpty &&
      adjust.isEmpty;
}

/// 学習マネージャー: 家のサーバーが作った今日の予定を読み、チェックを付け、作り直す。
///
/// 予定は kv `agenda:{日付}`(サーバーが書く)、チェックは kv `agendaChecks:{日付}`
/// (アプリが書く)。契約は家のサーバーの SERVER.md 3.2。
class AgendaService extends ChangeNotifier {
  AgendaService._();

  static final instance = AgendaService._();

  final Map<String, Agenda> _agendas = {};
  final Map<String, Map<String, String>> _checks = {};

  /// 外した記録(項目id → 外した時刻)。2台で付ける・外すが食い違ったとき、新しい方に合わせる。
  final Map<String, Map<String, String>> _unchecks = {};

  /// アプリで「削除」して隠した項目(項目id → 隠した時刻)と、隠すのをやめた記録。
  /// 予定はサーバーが作るので消せない代わりに、この端末と他の端末で見えなくする。
  final Map<String, Map<String, String>> _hidden = {};
  final Map<String, Map<String, String>> _unhidden = {};
  HomeSyncEngine? _engine;
  bool loading = false;
  String? lastError;

  /// 作り直しの進み具合(作っていなければnull)。
  String? generating;

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  StreamSubscription<void>? _external;

  /// ほかのウィンドウで付けたチェック・届いた予定を読み直す(どのウィンドウでも同じに)。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key.startsWith('agendaChecks:')) {
        _checks.remove(key.substring('agendaChecks:'.length));
      } else if (key.startsWith('agendaUnchecks:')) {
        _unchecks.remove(key.substring('agendaUnchecks:'.length));
      } else if (key.startsWith('agendaHidden:')) {
        _hidden.remove(key.substring('agendaHidden:'.length));
      } else if (key.startsWith('agendaUnhidden:')) {
        _unhidden.remove(key.substring('agendaUnhidden:'.length));
      } else if (key.startsWith('agenda:')) {
        _agendas.remove(key.substring('agenda:'.length));
      } else if (key != 'diaryStatus') {
        return;
      }
      notifyListeners();
    });
  }

  static String dateKey(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  static String get today => dateKey(DateTime.now());

  /// 作り直している途中の、書き終わった時間帯までの予定(作り直しが終わると消す)。
  final Map<String, Agenda> _previews = {};

  Agenda? agendaFor(String date) {
    final preview = _previews[date];
    if (preview != null) return preview;
    final base = _loadAgenda(date);
    if (base == null) return null;
    final hidden = hiddenFor(date).keys.toSet();
    return hidden.isEmpty ? base : base.withoutItems(hidden);
  }

  Agenda? _loadAgenda(String date) {
    final cached = _agendas[date];
    if (cached != null) return cached;
    final raw = _box?.get('agenda:$date');
    if (raw is String) {
      final a =
          Agenda.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
      if (a != null) _agendas[date] = a;
      return a;
    }
    return null;
  }

  Map<String, String> hiddenFor(String date) =>
      _hidden[date] ??= _stringMap(_box?.get('agendaHidden:$date'));

  Map<String, String> unhiddenFor(String date) =>
      _unhidden[date] ??= _stringMap(_box?.get('agendaUnhidden:$date'));

  Map<String, String> checksFor(String date) {
    final cached = _checks[date];
    if (cached != null) return cached;
    final raw = _box?.get('agendaChecks:$date');
    final map = <String, String>{
      if (raw is Map)
        for (final e in raw.entries) '${e.key}': '${e.value}',
    };
    return _checks[date] = map;
  }

  Map<String, String> unchecksFor(String date) {
    final cached = _unchecks[date];
    if (cached != null) return cached;
    final raw = _box?.get('agendaUnchecks:$date');
    return _unchecks[date] = <String, String>{
      if (raw is Map)
        for (final e in raw.entries) '${e.key}': '${e.value}',
    };
  }

  static int _ms(String? iso) =>
      iso == null ? -1 : (DateTime.tryParse(iso)?.millisecondsSinceEpoch ?? 0);

  /// 手元と受け取ったチェックを、項目ごとに合わせる。付けた時刻と外した時刻の
  /// 新しい方が勝つ(片方が付けた項目を、もう片方の古い内容で消さない)。
  @visibleForTesting
  static ({Map<String, String> checked, Map<String, String> unchecked})
      mergeChecks({
    required Map<String, String> localChecked,
    required Map<String, String> localUnchecked,
    required Map<String, String> remoteChecked,
    required Map<String, String> remoteUnchecked,
  }) {
    String? later(String? a, String? b) => _ms(a) >= _ms(b) ? a : b;
    final checked = <String, String>{};
    final unchecked = <String, String>{};
    final ids = {
      ...localChecked.keys,
      ...localUnchecked.keys,
      ...remoteChecked.keys,
      ...remoteUnchecked.keys,
    };
    for (final id in ids) {
      final on = later(localChecked[id], remoteChecked[id]);
      final off = later(localUnchecked[id], remoteUnchecked[id]);
      if (off != null) unchecked[id] = off;
      // 付けた時刻が外した時刻より新しい(または外した記録がない)なら付いたまま。
      if (on != null && (off == null || _ms(on) > _ms(off))) checked[id] = on;
    }
    return (checked: checked, unchecked: unchecked);
  }

  Map<String, String> _stringMap(Object? raw) => {
        if (raw is Map)
          for (final e in raw.entries) '${e.key}': '${e.value}',
      };

  /// サーバーから受け取ったチェックを手元に合わせる。結果が受け取った内容と違えば true
  /// (手元にしかない変更があるので、送り返す)。
  bool _mergeRemoteChecks(String date, Object? checked, Object? unchecked,
      [Object? hidden, Object? unhidden]) {
    final remoteChecked = _stringMap(checked);
    final remoteUnchecked = _stringMap(unchecked);
    final remoteHidden = _stringMap(hidden);
    final remoteUnhidden = _stringMap(unhidden);
    final merged = mergeChecks(
      localChecked: checksFor(date),
      localUnchecked: unchecksFor(date),
      remoteChecked: remoteChecked,
      remoteUnchecked: remoteUnchecked,
    );
    // 隠した項目も、付ける・外すと同じ決め方(新しい時刻の方が勝つ)。
    final mergedHidden = mergeChecks(
      localChecked: hiddenFor(date),
      localUnchecked: unhiddenFor(date),
      remoteChecked: remoteHidden,
      remoteUnchecked: remoteUnhidden,
    );
    _checks[date] = merged.checked;
    _unchecks[date] = merged.unchecked;
    _hidden[date] = mergedHidden.checked;
    _unhidden[date] = mergedHidden.unchecked;
    _persistChecks(date);
    bool differs(Map<String, String> a, Map<String, String> b) =>
        a.length != b.length || a.entries.any((e) => b[e.key] != e.value);
    return differs(merged.checked, remoteChecked) ||
        merged.unchecked.length != remoteUnchecked.length ||
        differs(mergedHidden.checked, remoteHidden) ||
        mergedHidden.unchecked.length != remoteUnhidden.length;
  }

  void _persistChecks(String date) {
    unawaited(_box?.put('agendaChecks:$date', _checks[date]));
    unawaited(_box?.put('agendaUnchecks:$date', _unchecks[date]));
    unawaited(_box?.put('agendaHidden:$date', hiddenFor(date)));
    unawaited(_box?.put('agendaUnhidden:$date', unhiddenFor(date)));
  }

  Map<String, dynamic> _checksPayload(String date) => {
        'checked': checksFor(date),
        if (unchecksFor(date).isNotEmpty) 'unchecked': unchecksFor(date),
        if (hiddenFor(date).isNotEmpty) 'hidden': hiddenFor(date),
        if (unhiddenFor(date).isNotEmpty) 'unhidden': unhiddenFor(date),
      };

  /// 予定を作った後に、日記(前日・今日)が書き足されたか。
  bool diaryChangedSince(String date) {
    final agenda = agendaFor(date);
    final raw = _box?.get('diaryStatus');
    if (agenda == null || raw is! Map || raw['date'] != date) return false;
    final updated = (raw['updatedAt'] as num?)?.toInt() ?? 0;
    // 古い予定(日記の時刻を持っていない)では知らせない。
    return agenda.diaryUpdatedAt > 0 && updated > agenda.diaryUpdatedAt + 1000;
  }

  bool isChecked(String date, String itemId) =>
      checksFor(date).containsKey(itemId);

  /// サーバーの予定が届いたら画面に出す。チェックは他の端末とも合わせる。
  void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    engine.onKv('agenda:', (date, value, _) async {
      _store(date, value);
    });
    engine.onKv('diaryStatus', (id, value, _) async {
      if (id.isNotEmpty) return;
      await _box?.put('diaryStatus', value ?? const {});
      notifyListeners();
    });
    engine.onKv('agendaChecks:', (date, value, _) async {
      // 丸ごと入れ替えず、項目ごとに合わせる(手元で付けた分を消さない)。
      final differs = _mergeRemoteChecks(date, value?['checked'],
          value?['unchecked'], value?['hidden'], value?['unhidden']);
      if (differs) {
        unawaited(_engine?.putKv('agendaChecks:$date', _checksPayload(date)));
      }
      notifyListeners();
    });
  }

  void _store(String date, Map<String, dynamic>? value) {
    final agenda = Agenda.fromJson(value);
    if (agenda == null) {
      _agendas.remove(date);
      unawaited(_box?.delete('agenda:$date'));
    } else {
      _agendas[date] = agenda;
      unawaited(_box?.put('agenda:$date', jsonEncode(value)));
    }
    notifyListeners();
  }

  static HomeSyncApi _api(StudyRepository repo) {
    final api = repo.homeSync.api;
    if (api == null) throw HomeServerException('自宅サーバーにつながっていません');
    return api;
  }

  /// サーバーから最新の予定とチェックを読む。
  Future<void> refresh(StudyRepository repo, String date) async {
    loading = true;
    notifyListeners();
    try {
      final api = _api(repo);
      final row = await api.get('kv', HomeSyncApi.recordId('k:agenda:$date'));
      final data = row?['data'];
      if (row != null && row['deleted'] != true && data is Map) {
        _store(date, data.cast<String, dynamic>());
      }
      final checks =
          await api.get('kv', HomeSyncApi.recordId('k:agendaChecks:$date'));
      final checkData = checks?['data'];
      if (checkData is Map && checks?['deleted'] != true) {
        final differs = _mergeRemoteChecks(date, checkData['checked'],
            checkData['unchecked'], checkData['hidden'], checkData['unhidden']);
        if (differs) {
          unawaited(_engine?.putKv('agendaChecks:$date', _checksPayload(date)));
        }
      }
      lastError = null;
    } catch (error) {
      lastError = '$error';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  void toggle(String date, String itemId) {
    final checks = checksFor(date);
    final now = DateTime.now().toIso8601String();
    if (checks.remove(itemId) == null) {
      checks[itemId] = now;
    } else {
      // 外した記録を残す(別の端末の古い「付けた」で戻らないように)。
      unchecksFor(date)[itemId] = now;
    }
    _persistChecks(date);
    unawaited(_engine?.putKv('agendaChecks:$date', _checksPayload(date)));
    notifyListeners();
  }

  /// 項目の印を「付いている / 付いていない」のどちらかにする(切り替えではなく、そうなっていればそのまま)。
  /// 秘書の操作用: 2回実行しても同じ結果になる。
  void setChecked(String date, String itemId, bool checked) {
    if (isChecked(date, itemId) == checked) return;
    toggle(date, itemId);
  }

  /// 項目を「隠している / 隠していない」のどちらかにする(2回実行しても同じ)。
  void setHidden(String date, String itemId, bool hidden) {
    if (hiddenFor(date).containsKey(itemId) == hidden) return;
    if (hidden) {
      hide(date, itemId);
    } else {
      unhide(date, itemId);
    }
  }

  bool isHidden(String date, String itemId) =>
      hiddenFor(date).containsKey(itemId);

  /// 隠した項目も含む、その日の予定(サーバーが作ったままの内容)。
  Agenda? fullAgendaFor(String date) => _loadAgenda(date);

  /// 項目を「削除」して隠す(サーバーの予定は消さず、この予定から見えなくする)。
  void hide(String date, String itemId) {
    final now = DateTime.now().toIso8601String();
    hiddenFor(date)[itemId] = now;
    unhiddenFor(date).remove(itemId);
    _persistChecks(date);
    unawaited(_engine?.putKv('agendaChecks:$date', _checksPayload(date)));
    notifyListeners();
  }

  /// 隠した項目を戻す(「元に戻す」)。隠した記録より新しい時刻を残して、他の端末にも戻す。
  void unhide(String date, String itemId) {
    hiddenFor(date).remove(itemId);
    unhiddenFor(date)[itemId] = DateTime.now().toIso8601String();
    _persistChecks(date);
    unawaited(_engine?.putKv('agendaChecks:$date', _checksPayload(date)));
    notifyListeners();
  }

  /// 家のサーバーの学習マネージャーに、予定を作り直してもらう(数分かかる)。
  Future<void> regenerate(StudyRepository repo, String date,
      {String request = ''}) async {
    if (generating != null) return;
    final config = HomeServerConfig.load();
    if (!config.hasAi) throw HomeServerException('自宅サーバーを設定してください');
    final client = HomeServerClient(config);
    generating = '送っています…';
    lastError = null;
    notifyListeners();
    try {
      final started = await client.request(
        'POST',
        '/ai/agenda',
        body: utf8.encode(jsonEncode({'date': date, 'request': request})),
        contentType: ContentType.json,
      );
      final job = started.json['job'];
      if (!started.ok || job is! String) {
        throw HomeServerException('予定づくりを始められませんでした(${started.statusCode})');
      }
      final deadline = DateTime.now().add(const Duration(minutes: 30));
      var shown = false;
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 3));
        final status = (await client.request('GET', '/ai/agenda/$job')).json;
        final state = status['state'];
        generating = status['stage'] as String? ?? generating;
        notifyListeners();
        // 書き終わった時間帯から先に見せる。
        final partial = status['partial'];
        if (partial is Map && !shown) {
          final preview = Agenda.fromJson(partial.cast<String, dynamic>());
          if (preview != null && preview.blocks.isNotEmpty) {
            _previews[date] = preview;
            notifyListeners();
          }
        }
        // 予定そのものができたら先に出す(問題ノートは後から届く)。
        if (status['planReady'] == true && !shown) {
          shown = true;
          _previews.remove(date);
          await refresh(repo, date);
        }
        if (state == 'done') {
          await refresh(repo, date);
          return;
        }
        if (state == 'error' || state == 'missing') {
          throw HomeServerException('予定を作れませんでした: ${status['error'] ?? ''}');
        }
      }
      throw HomeServerException('時間内に予定ができませんでした');
    } finally {
      _previews.remove(date);
      generating = null;
      notifyListeners();
    }
  }
}
