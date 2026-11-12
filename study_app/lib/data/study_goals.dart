import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'agenda_service.dart';
import 'home_sync_engine.dart';
import 'app_boxes.dart';

/// 目標の日(試験日など)。ウィジェットとダッシュボードで「あと何日」を出す。
@immutable
class StudyGoal {
  const StudyGoal({
    required this.id,
    required this.title,
    required this.date,
    this.pinned = false,
  });

  factory StudyGoal.fromMap(Map<String, dynamic> map) => StudyGoal(
        id: map['id'] as String? ?? '',
        title: map['title'] as String? ?? '',
        date: DateTime.tryParse(map['date'] as String? ?? '') ?? DateTime.now(),
        pinned: map['pinned'] == true,
      );

  final String id;
  final String title;

  /// その日(時刻は使わない)。
  final DateTime date;

  /// ウィジェットとダッシュボードに出す目標。
  final bool pinned;

  /// 今日から数えて、あと何日か(当日は 0、過ぎていれば負)。
  int daysLeft([DateTime? now]) {
    final n = now ?? DateTime.now();
    final today = DateTime.utc(n.year, n.month, n.day);
    final day = DateTime.utc(date.year, date.month, date.day);
    return day.difference(today).inDays;
  }

  StudyGoal copyWith({String? title, DateTime? date, bool? pinned}) =>
      StudyGoal(
        id: id,
        title: title ?? this.title,
        date: date ?? this.date,
        pinned: pinned ?? this.pinned,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'title': title,
        'date': AgendaService.dateKey(date),
        if (pinned) 'pinned': true,
      };
}

/// 目標の日の一覧。端末に置き、kv `studyGoals` で家のサーバー経由ですべての端末にそろえる。
class StudyGoals extends ChangeNotifier {
  StudyGoals._();

  static final instance = StudyGoals._();

  static const _key = 'studyGoals';

  HomeSyncEngine? _engine;

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  StreamSubscription<void>? _external;

  /// ほかのウィンドウで変えた目標を、こちらの表示にも出す。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key == _key || key == _coachKey) notifyListeners();
    });
  }

  void attach(HomeSyncEngine engine) {
    if (_engine != null) return;
    _engine = engine;
    engine.onKv(_key, (id, value, record) async {
      if (id.isNotEmpty) return;
      final mine = (_box?.get(_key) as Map?)?['updated'] as String? ?? '';
      final theirs = value?['updated'] as String? ?? '';
      if (value != null && theirs.compareTo(mine) <= 0) return;
      await _box?.put(_key, value ?? {'goals': const [], 'updated': theirs});
      notifyListeners();
    });
    // 家庭教師(サーバーの goal_coach.py)の、目標ごとの分析。
    engine.onKv(_coachKey, (id, value, record) async {
      if (id.isNotEmpty) return;
      await _box?.put(_coachKey, value ?? const {});
      notifyListeners();
    });
  }

  static const _coachKey = 'goalCoach';

  /// 目標ごとの家庭教師の分析(試験の内容・実力の見立て・弱点・1日のめやすなど)。無ければnull。
  Map<String, dynamic>? coachFor(String goalId) {
    final raw = _box?.get(_coachKey);
    final goals = raw is Map ? raw['goals'] : null;
    final entry = goals is Map ? goals[goalId] : null;
    return entry is Map ? Map<String, dynamic>.from(entry) : null;
  }

  /// 日付の近い順。
  List<StudyGoal> get goals {
    final raw = _box?.get(_key);
    final list = raw is Map ? raw['goals'] as List? ?? const [] : const [];
    return [
      for (final g in list)
        if (g is Map) StudyGoal.fromMap(Map<String, dynamic>.from(g)),
    ]..sort((a, b) => a.date.compareTo(b.date));
  }

  /// 出す目標: 印を付けたもの(まだ過ぎていなければ)、なければいちばん近い目標。
  StudyGoal? get main {
    final upcoming = goals.where((g) => g.daysLeft() >= 0).toList();
    for (final g in upcoming) {
      if (g.pinned) return g;
    }
    return upcoming.isEmpty ? null : upcoming.first;
  }

  void _save(List<StudyGoal> goals) {
    final value = {
      'goals': [for (final g in goals) g.toMap()],
      'updated': DateTime.now().toUtc().toIso8601String(),
    };
    unawaited(_box?.put(_key, value));
    unawaited(_engine?.putKv(_key, value));
    notifyListeners();
  }

  StudyGoal add(String title, DateTime date) {
    final goal = StudyGoal(
      id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
      title: title,
      date: DateTime(date.year, date.month, date.day),
    );
    _save([...goals, goal]);
    return goal;
  }

  void update(StudyGoal goal) =>
      _save([for (final g in goals) g.id == goal.id ? goal : g]);

  void remove(String id) => _save([
        for (final g in goals)
          if (g.id != id) g
      ]);

  /// 消した目標を、同じ id のまま戻す(「元に戻す」用)。
  void restore(StudyGoal goal) =>
      _save([for (final g in goals) if (g.id != goal.id) g, goal]);

  /// [id] の目標をウィジェットに出す(もう一度押すと外す)。
  void pin(String id) {
    final current = goals.firstWhere((g) => g.id == id).pinned;
    _save([for (final g in goals) g.copyWith(pinned: g.id == id && !current)]);
  }
}
