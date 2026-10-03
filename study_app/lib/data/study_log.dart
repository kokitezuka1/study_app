import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import 'agenda_service.dart';
import 'home_sync_engine.dart';

/// アプリでの勉強の記録(1日ごと)。家のサーバーへ送り、Study Record の隣に書き出される。
///
/// - ノートごとの勉強時間: ノートを開いて、アプリが前面にある間。5分以上なにも
///   操作しなければ数えない。
/// - 暗記マーカーの復習の正解・不正解。
/// - 録音したもの。
///
/// kv `studyLog:{日付}:{端末}` に置く(端末ごとに分けて、書き込みがぶつからないようにする)。
class StudyLog with WidgetsBindingObserver {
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

  static Box<dynamic>? get _box =>
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null;

  void attach(HomeSyncEngine engine) {
    if (_engine != null) return;
    _engine = engine;
    WidgetsBinding.instance.addObserver(this);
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

  void recording(String title) {
    final date = AgendaService.today;
    final day = _day(date);
    day['recordings'] = [...(day['recordings'] as List? ?? const []), title];
    _saveDay(date, day);
  }

  /// 今日の、教科ごとの勉強時間(分)。
  Map<String, int> todayMinutesBySubject() {
    final notes = _day(AgendaService.today)['notes'] as Map? ?? const {};
    final out = <String, int>{};
    for (final n in notes.values) {
      if (n is! Map) continue;
      final subject = (n['subject'] as String?)?.isNotEmpty == true
          ? n['subject'] as String
          : 'その他';
      out[subject] =
          (out[subject] ?? 0) + (((n['seconds'] as num?) ?? 0) / 60).round();
    }
    return out;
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
