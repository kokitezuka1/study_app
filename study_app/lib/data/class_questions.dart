import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'agenda_service.dart';
import 'app_boxes.dart';
import 'home_sync_engine.dart';

/// 授業でわからなかったこと(1件)。
@immutable
class ClassQuestion {
  const ClassQuestion({
    required this.id,
    required this.text,
    this.subject = '',
    this.date = '',
    this.noteId = '',
    this.page,
    this.resolved = false,
    this.at = 0,
  });

  final String id;
  final String text;
  final String subject;

  /// 記録した日(YYYY-MM-DD)。
  final String date;

  /// 付けたノートとページ(ノートの画面から記録したとき。ページは0から)。
  final String noteId;
  final int? page;

  /// わかった(振り返り済み)。
  final bool resolved;

  /// 最後に変えた時刻(ミリ秒。端末どうしで新しいほうを使う)。
  final int at;

  static ClassQuestion? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final text = raw['text'];
    if (id is! String || text is! String || id.isEmpty) return null;
    return ClassQuestion(
      id: id,
      text: text,
      subject: raw['subject'] as String? ?? '',
      date: raw['date'] as String? ?? '',
      noteId: raw['note_id'] as String? ?? '',
      page: (raw['page'] as num?)?.toInt(),
      resolved: raw['resolved'] == true,
      at: (raw['at'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'subject': subject,
        'date': date,
        if (noteId.isNotEmpty) 'note_id': noteId,
        if (page != null) 'page': page,
        'resolved': resolved,
        'at': at,
      };

  ClassQuestion copyWith({bool? resolved}) => ClassQuestion(
        id: id,
        text: text,
        subject: subject,
        date: date,
        noteId: noteId,
        page: page,
        resolved: resolved ?? this.resolved,
        at: DateTime.now().millisecondsSinceEpoch,
      );
}

/// 授業でわからなかったことの記録。端末に置き、kv `classQuestion:{id}` で全端末にそろえる。
/// 家のサーバーの予定づくり(agenda_job.py)が、まだ解決していないものを振り返りのタスクにする。
class ClassQuestions extends ChangeNotifier {
  ClassQuestions._();

  static final instance = ClassQuestions._();

  static const _key = 'classQuestions';
  HomeSyncEngine? _engine;
  StreamSubscription<void>? _external;

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  Map<String, ClassQuestion> get _all {
    final raw = _box?.get(_key);
    return {
      if (raw is Map)
        for (final v in raw.values)
          if (ClassQuestion.fromJson(v) case final q?) q.id: q,
    };
  }

  /// まだ解決していないもの(古い順)。
  List<ClassQuestion> get open => _all.values.where((q) => !q.resolved).toList()
    ..sort((a, b) => a.date.compareTo(b.date));

  ClassQuestion? byId(String id) => _all[id];

  void attach(HomeSyncEngine engine) {
    if (_engine != null) return;
    _engine = engine;
    engine.onKv('classQuestion:', (id, value, _) async {
      final q = ClassQuestion.fromJson(value);
      if (q == null) return;
      final mine = _all[q.id];
      if (mine != null && mine.at > q.at) return;
      await _store(q);
    });
  }

  /// ほかのウィンドウで記録・解決したものを、こちらの表示にも出す。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key == _key) notifyListeners();
    });
  }

  Future<void> _store(ClassQuestion q) async {
    final raw = _box?.get(_key);
    final map =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    map[q.id] = q.toJson();
    await _box?.put(_key, map);
    notifyListeners();
  }

  /// 記録する。翌朝の予定づくりで振り返りのタスクになる。
  Future<ClassQuestion> add(String text,
      {String subject = '', String noteId = '', int? page}) async {
    final now = DateTime.now();
    final q = ClassQuestion(
      id: '${now.millisecondsSinceEpoch.toRadixString(36)}'
          '${Random().nextInt(1 << 20).toRadixString(36)}',
      text: text.trim(),
      subject: subject.trim(),
      date: AgendaService.dateKey(now),
      noteId: noteId,
      page: page,
      at: now.millisecondsSinceEpoch,
    );
    await _store(q);
    unawaited(_engine?.putKv('classQuestion:${q.id}', q.toJson()));
    return q;
  }

  /// わかった(振り返り済み)にする・戻す。
  Future<void> setResolved(String id, bool resolved) async {
    final q = _all[id];
    if (q == null || q.resolved == resolved) return;
    final next = q.copyWith(resolved: resolved);
    await _store(next);
    unawaited(_engine?.putKv('classQuestion:$id', next.toJson()));
  }
}
