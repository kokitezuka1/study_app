import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import 'agenda_service.dart';
import 'home_sync_engine.dart';
import 'app_boxes.dart';

/// アプリでの勉強の記録(1日ごと)。家のサーバーへ送り、Study Record の隣に書き出される。
///
/// - ノートごとの勉強時間: ノートを開いて、アプリが前面にある間。5分以上なにも
///   操作しなければ数えない。学校の授業の時間(kv `schoolClasses`)も数えない。
/// - 暗記マーカーの復習の正解・不正解。
/// - 録音したもの。
/// - フラッシュカードの枚数(思い出せた・もう一度)と、めくっていた時間。
/// - 自分で記録した勉強時間(手入力・タイマー。紙の問題集など、アプリの外での勉強)。
///
/// kv `studyLog:{日付}:{端末}` に置く(端末ごとに分けて、書き込みがぶつからないようにする)。
/// ほかの端末の記録も受け取り、勉強時間の合計はすべての端末を足して出す。
class StudyLog extends ChangeNotifier with WidgetsBindingObserver {
  StudyLog._();

  static final instance = StudyLog._();

  static const _idleLimit = Duration(minutes: 5);
  static const _pushDelay = Duration(seconds: 60);

  HomeSyncEngine? _engine;
  StudyDocument? _open;
  DateTime? _lastTick;
  DateTime? _lastActivity;
  Timer? _ticker;
  Timer? _pushTimer;
  bool _foreground = true;

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  StreamSubscription<void>? _external;

  /// ほかのウィンドウで増えた勉強時間・タイマーを、こちらの表示にも出す。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key.startsWith('studyLog') || key == 'studyTimer') notifyListeners();
    });
  }

  void attach(HomeSyncEngine engine) {
    if (_engine != null) return;
    _engine = engine;
    WidgetsBinding.instance.addObserver(this);
    engine.onKv('studyLog:', _receiveRemote);
    // 家のサーバーが学校のカレンダー(時間割)から置く、日ごとの授業の時間。
    engine.onKv('schoolClasses', (_, value, __) async {
      if (value != null) await _box?.put('schoolClasses', value);
    });
  }

  /// [t] が学校の授業の時間か(その日の時間割がなければ false)。
  bool inClass(DateTime t) {
    final raw = _box?.get('schoolClasses');
    final days = raw is Map ? raw['days'] : null;
    final periods = days is Map ? days[AgendaService.dateKey(t)] : null;
    if (periods is! List) return false;
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    for (final p in periods) {
      if (p is List && p.length >= 2 && p[0] is String && p[1] is String) {
        if ((p[0] as String).compareTo(hm) <= 0 &&
            hm.compareTo(p[1] as String) < 0) {
          return true;
        }
      }
    }
    return false;
  }

  /// ほかの端末の、その日の記録(`{日付}:{端末}`)。
  Future<void> _receiveRemote(String id, Map<String, dynamic>? value,
      Map<String, dynamic> record) async {
    final box = _box;
    if (box == null) return;
    if (value == null) {
      await box.delete('studyLogRemote:$id');
    } else {
      await box.put('studyLogRemote:$id', value);
    }
    notifyListeners();
  }

  /// その日の、この端末とほかの端末の記録。
  List<Map<String, dynamic>> _daysOf(String date) {
    final box = _box;
    final out = <Map<String, dynamic>>[_day(date)];
    if (box == null) return out;
    final prefix = 'studyLogRemote:$date:';
    for (final key in box.keys) {
      if (key is String && key.startsWith(prefix)) {
        final raw = box.get(key);
        if (raw is Map) out.add(Map<String, dynamic>.from(raw));
      }
    }
    return out;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_foreground && !active) {
      _tick();
      _push();
    }
    _foreground = active;
    _lastTick = DateTime.now();
    if (active) _lastActivity = DateTime.now();
  }

  // ---- その日の記録(端末に保存) ----

  Map<String, dynamic> _day(String date) {
    final raw = _box?.get('studyLog:$date');
    return raw is Map ? Map<String, dynamic>.from(raw) : {};
  }

  void _saveDay(String date, Map<String, dynamic> day) {
    unawaited(_box?.put('studyLog:$date', day));
    _pushTimer ??= Timer(_pushDelay, _push);
    notifyListeners();
  }

  Map<String, dynamic> _entry(
      Map<String, dynamic> day, String section, StudyDocument doc) {
    final map = Map<String, dynamic>.from(day[section] as Map? ?? {});
    final entry = Map<String, dynamic>.from(map[doc.id] as Map? ?? {});
    entry['title'] = doc.title;
    entry['subject'] = doc.subject;
    entry['folder'] = doc.group;
    map[doc.id] = entry;
    day[section] = map;
    return entry;
  }

  // ---- ノートを開いている時間 ----

  void open(StudyDocument doc) {
    _tick();
    _open = doc;
    _lastTick = DateTime.now();
    _lastActivity = DateTime.now();
    _ticker ??= Timer.periodic(const Duration(seconds: 30), (_) => _tick());
  }

  void close(StudyDocument doc) {
    if (_open?.id != doc.id) return;
    _tick();
    _open = null;
    _ticker?.cancel();
    _ticker = null;
    _push();
  }

  /// 書く・めくるなどの操作があったとき(何もしない時間を数えないため)。
  void activity() => _lastActivity = DateTime.now();

  void _tick() {
    final doc = _open;
    final last = _lastTick;
    final now = DateTime.now();
    _lastTick = now;
    if (doc == null || last == null || !_foreground) return;
    // タイマーで測っている間は、二重に数えない。
    if (timerRunning) return;
    // 授業中にノートを使っていても、自分の勉強時間には数えない。
    if (inClass(last.add(now.difference(last) ~/ 2))) return;
    final idle = now.difference(_lastActivity ?? now);
    if (idle > _idleLimit) return;
    var seconds = now.difference(last).inMilliseconds / 1000;
    if (seconds <= 0) return;
    seconds = seconds.clamp(0, _idleLimit.inSeconds).toDouble();
    final date = AgendaService.dateKey(now);
    final day = _day(date);
    final entry = _entry(day, 'notes', doc);
    entry['seconds'] = ((entry['seconds'] as num?) ?? 0) + seconds;
    _saveDay(date, day);
  }

  // ---- 復習・録音 ----

  void review(StudyDocument doc, {required bool correct}) {
    final date = AgendaService.today;
    final day = _day(date);
    final entry = _entry(day, 'reviews', doc);
    final key = correct ? 'correct' : 'wrong';
    entry[key] = ((entry[key] as num?) ?? 0) + 1;
    _saveDay(date, day);
  }

  // ---- フラッシュカード ----

  Map<String, dynamic> _cardEntry(
      Map<String, dynamic> day, String deck, String subject) {
    final map = Map<String, dynamic>.from(day['cards'] as Map? ?? {});
    final entry = Map<String, dynamic>.from(map[deck] as Map? ?? {});
    entry['subject'] = subject;
    map[deck] = entry;
    day['cards'] = map;
    return entry;
  }

  /// カードを1枚答えたとき([deck]は束の名前)。
  void card(String deck, String subject, {required bool recalled}) {
    final date = AgendaService.today;
    final day = _day(date);
    final entry = _cardEntry(day, deck, subject);
    final key = recalled ? 'recalled' : 'again';
    entry[key] = ((entry[key] as num?) ?? 0) + 1;
    _saveDay(date, day);
  }

  /// カードをめくっていた時間。
  void cardSeconds(String deck, String subject, int seconds) {
    if (!_foreground || timerRunning) return;
    final date = AgendaService.today;
    final day = _day(date);
    final entry = _cardEntry(day, deck, subject);
    entry['seconds'] = ((entry['seconds'] as num?) ?? 0) + seconds;
    _saveDay(date, day);
  }

  void recording(String title) {
    final date = AgendaService.today;
    final day = _day(date);
    day['recordings'] = [...(day['recordings'] as List? ?? const []), title];
    _saveDay(date, day);
  }

  // ---- 自分で記録した勉強時間 ----

  /// 勉強時間を記録する(手入力・タイマー)。[date] の日の記録に入れる。
  StudyEntry addManual({
    required String subject,
    required String title,
    required int seconds,
    String memo = '',
    DateTime? date,
    String source = 'manual',
  }) {
    final now = DateTime.now();
    final key = AgendaService.dateKey(date ?? now);
    final day = _day(key);
    final entry = StudyEntry(
      id: '${now.microsecondsSinceEpoch.toRadixString(36)}'
          '${_engine?.device ?? ''}',
      subject: subject,
      title: title,
      seconds: seconds,
      memo: memo,
      at: now,
      source: source,
    );
    day['manual'] = [
      ...(day['manual'] as List? ?? const []),
      entry.toMap(),
    ];
    _saveDay(key, day);
    _push();
    return entry;
  }

  /// 自分で記録した勉強時間を消す(この端末で記録したものだけ)。
  void removeManual(String date, String id) {
    final day = _day(date);
    final list = [
      for (final e in day['manual'] as List? ?? const [])
        if (!(e is Map && e['id'] == id)) e,
    ];
    day['manual'] = list;
    _saveDay(date, day);
    _push();
  }

  /// その日の記録(すべての端末)。新しい順。ノート・カードは [minSeconds] 秒以上のものだけ。
  List<StudyEntry> entriesOn(DateTime date, {int minSeconds = 60}) {
    final key = AgendaService.dateKey(date);
    final days = _daysOf(key);
    final out = <StudyEntry>[];
    for (var i = 0; i < days.length; i++) {
      final day = days[i];
      final mine = i == 0; // 最初はこの端末の記録。
      for (final e in day['manual'] as List? ?? const []) {
        if (e is Map) {
          out.add(StudyEntry.fromMap(Map<String, dynamic>.from(e),
              date: key, editable: mine));
        }
      }
      for (final section in ['notes', 'cards']) {
        final map = day[section] as Map? ?? const {};
        for (final MapEntry(:key, :value) in map.entries) {
          if (value is! Map) continue;
          final seconds = ((value['seconds'] as num?) ?? 0).ceil();
          if (seconds < minSeconds || seconds <= 0) continue;
          out.add(StudyEntry(
            id: '$section:$key',
            subject: value['subject'] as String? ?? '',
            title: section == 'cards'
                ? 'カード: $key'
                : (value['title'] as String? ?? 'ノート'),
            seconds: seconds,
            at: null,
            source: section == 'cards' ? 'cards' : 'note',
            date: AgendaService.dateKey(date),
          ));
        }
      }
    }
    // 同じノート・束を複数の端末で使った分はまとめる。
    final merged = <String, StudyEntry>{};
    for (final e in out) {
      final prev = merged[e.id];
      merged[e.id] =
          prev == null ? e : prev.copyWith(seconds: prev.seconds + e.seconds);
    }
    final list = merged.values.toList()
      ..sort((a, b) {
        final at = a.at, bt = b.at;
        if (at != null && bt != null) return bt.compareTo(at);
        if (at != null) return -1;
        if (bt != null) return 1;
        return b.seconds.compareTo(a.seconds);
      });
    return list;
  }

  /// その日の勉強時間(秒、すべての端末)。ノート・カード・自分で記録した分の合計。
  int secondsOn(DateTime date) {
    var seconds = 0.0;
    for (final day in _daysOf(AgendaService.dateKey(date))) {
      for (final section in ['notes', 'cards']) {
        final map = day[section] as Map? ?? const {};
        for (final e in map.values) {
          if (e is Map) seconds += ((e['seconds'] as num?) ?? 0).toDouble();
        }
      }
      for (final e in day['manual'] as List? ?? const []) {
        if (e is Map) seconds += ((e['seconds'] as num?) ?? 0).toDouble();
      }
    }
    return seconds.round();
  }

  /// 直近7日(古い順、最後が今日)の勉強時間(分、すべての端末)。
  List<(DateTime, int)> weekMinutes({DateTime? now}) {
    final today = now ?? DateTime.now();
    return [
      for (var i = 6; i >= 0; i--)
        () {
          final d = DateTime(today.year, today.month, today.day - i);
          return (d, (secondsOn(d) / 60).round());
        }(),
    ];
  }

  /// その日の、教科ごとの勉強時間(分、多い順)。
  Map<String, int> minutesBySubject([DateTime? date]) {
    final seconds = <String, int>{};
    for (final e in entriesOn(date ?? DateTime.now(), minSeconds: 0)) {
      final subject = e.subject.isNotEmpty ? e.subject : 'その他';
      seconds[subject] = (seconds[subject] ?? 0) + e.seconds;
    }
    final sorted = seconds.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return {for (final e in sorted) e.key: (e.value / 60).round()};
  }

  /// 今日の、教科ごとの勉強時間(分)。
  Map<String, int> todayMinutesBySubject() => minutesBySubject();

  /// 記録したことのある教材・内容(新しい順、重複なし)。入力の候補に使う。
  List<String> recentTitles({String? subject, int days = 30}) {
    final now = DateTime.now();
    final out = <String>[];
    for (var i = 0; i < days; i++) {
      final d = DateTime(now.year, now.month, now.day - i);
      for (final e in entriesOn(d)) {
        if (e.source != 'manual' && e.source != 'timer') continue;
        if (subject != null && subject.isNotEmpty && e.subject != subject) {
          continue;
        }
        if (e.title.isNotEmpty && !out.contains(e.title)) out.add(e.title);
      }
    }
    return out;
  }

  // ---- タイマー(紙の問題集などを解く時間を測る) ----

  Map<String, dynamic> get _timer {
    final raw = _box?.get('studyTimer');
    return raw is Map ? Map<String, dynamic>.from(raw) : {};
  }

  void _setTimer(Map<String, dynamic>? value) {
    if (value == null) {
      unawaited(_box?.delete('studyTimer'));
    } else {
      unawaited(_box?.put('studyTimer', value));
    }
    notifyListeners();
  }

  /// タイマーを使っているか(止めている間も含む)。
  bool get timerActive => _timer.isNotEmpty;

  /// タイマーが進んでいるか。
  bool get timerRunning => _timer['startedAt'] is int;

  String get timerSubject => _timer['subject'] as String? ?? '';
  String get timerTitle => _timer['title'] as String? ?? '';

  /// 測った時間。
  Duration get timerElapsed {
    final t = _timer;
    var ms = (t['accumulated'] as num? ?? 0).toInt();
    final started = t['startedAt'];
    if (started is int) {
      ms += DateTime.now().millisecondsSinceEpoch - started;
    }
    return Duration(milliseconds: ms.clamp(0, 1 << 40));
  }

  /// 進んでいるタイマーが 0 から始まったとみなせる時刻(ウィジェットで秒を数えるため)。
  DateTime? get timerBase =>
      timerRunning ? DateTime.now().subtract(timerElapsed) : null;

  void startTimer({required String subject, required String title}) {
    _tick();
    _setTimer({
      'subject': subject,
      'title': title,
      'startedAt': DateTime.now().millisecondsSinceEpoch,
      'accumulated': 0,
    });
  }

  void pauseTimer() {
    final t = _timer;
    if (t['startedAt'] is! int) return;
    t['accumulated'] = timerElapsed.inMilliseconds;
    t.remove('startedAt');
    _setTimer(t);
  }

  void resumeTimer() {
    final t = _timer;
    if (t.isEmpty || t['startedAt'] is int) return;
    t['startedAt'] = DateTime.now().millisecondsSinceEpoch;
    _setTimer(t);
  }

  /// 教科・内容を変える。
  void editTimer({String? subject, String? title}) {
    final t = _timer;
    if (t.isEmpty) return;
    if (subject != null) t['subject'] = subject;
    if (title != null) t['title'] = title;
    _setTimer(t);
  }

  /// タイマーを止めて記録する(1分未満なら記録しない)。記録したものを返す。
  StudyEntry? finishTimer({String memo = ''}) {
    final elapsed = timerElapsed;
    final subject = timerSubject, title = timerTitle;
    _lastTick = DateTime.now();
    _setTimer(null);
    if (elapsed.inSeconds < 60) return null;
    return addManual(
      subject: subject,
      title: title,
      seconds: elapsed.inSeconds,
      memo: memo,
      source: 'timer',
    );
  }

  void discardTimer() {
    _lastTick = DateTime.now();
    _setTimer(null);
  }

  void _push() {
    _pushTimer?.cancel();
    _pushTimer = null;
    final engine = _engine;
    if (engine == null || engine.device.isEmpty) return;
    final now = DateTime.now();
    for (final date in {
      AgendaService.dateKey(now),
      AgendaService.dateKey(now.subtract(const Duration(hours: 3))),
    }) {
      final day = _day(date);
      if (day.isEmpty) continue;
      unawaited(engine.putKv('studyLog:$date:${engine.device}',
          {...day, 'updated': now.toIso8601String()}));
    }
  }
}

/// 勉強の記録1件(自分で記録したもの、またはノート・カードで数えたもの)。
@immutable
class StudyEntry {
  const StudyEntry({
    required this.id,
    required this.subject,
    required this.title,
    required this.seconds,
    required this.at,
    required this.source,
    this.memo = '',
    this.date = '',
    this.editable = false,
  });

  factory StudyEntry.fromMap(Map<String, dynamic> map,
          {String date = '', bool editable = false}) =>
      StudyEntry(
        id: map['id'] as String? ?? '',
        subject: map['subject'] as String? ?? '',
        title: map['title'] as String? ?? '',
        seconds: ((map['seconds'] as num?) ?? 0).round(),
        memo: map['memo'] as String? ?? '',
        at: DateTime.tryParse(map['at'] as String? ?? ''),
        source: map['source'] as String? ?? 'manual',
        date: date,
        editable: editable,
      );

  final String id;
  final String subject;
  final String title;
  final int seconds;
  final String memo;

  /// 記録した時刻(ノート・カードで数えた分は null)。
  final DateTime? at;

  /// manual(手入力)・timer・note・cards。
  final String source;

  /// 日付(yyyy-MM-dd)。
  final String date;

  /// この端末で記録したもの(消せる)。
  final bool editable;

  bool get manual => source == 'manual' || source == 'timer';

  int get minutes => (seconds / 60).round();

  StudyEntry copyWith({int? seconds}) => StudyEntry(
        id: id,
        subject: subject,
        title: title,
        seconds: seconds ?? this.seconds,
        memo: memo,
        at: at,
        source: source,
        date: date,
        editable: editable,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'subject': subject,
        'title': title,
        'seconds': seconds,
        if (memo.isNotEmpty) 'memo': memo,
        if (at != null) 'at': at!.toIso8601String(),
        'source': source,
      };
}

/// 「1時間20分」「45分」。
String formatStudyMinutes(int minutes) => minutes >= 60
    ? '${minutes ~/ 60}時間${minutes % 60 == 0 ? '' : '${minutes % 60}分'}'
    : '$minutes分';
