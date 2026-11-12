import 'dart:async';

import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import '../screens/quiz_screen.dart';
import 'app_boxes.dart';
import 'home_sync_engine.dart';

/// 暗記モードの途中経過(どの付箋に答えたか・×・今の位置)を端末内に残す。
/// 端末内(settingsのbox)に残し、同期が有効なら kv `quiz:<キー>` で他の端末にも送る
/// (古い版のアプリはこの kv を読まないだけで、ノートには触れない)。
/// FSRSへの記録は答えるたびに別途済んでいる。
class QuizProgress {
  QuizProgress({
    required this.round,
    required this.answers,
    required this.wrong,
    required this.index,
    required this.roundNo,
    required this.savedAt,
  });

  /// 保存してから、続きから再開できる期間。
  static const validFor = Duration(hours: 24);

  /// 周の付箋idの並び。
  final List<String> round;

  /// 回答済み {付箋id: 覚えていたか}。
  final Map<String, bool> answers;

  /// ×の付箋id。
  final List<String> wrong;
  final int index;

  /// 何周目か(0が最初の周、「もう一度」の再挑戦で増える)。
  final int roundNo;
  final DateTime savedAt;

  static String keyForNote(String noteId, {required bool weak}) =>
      'quizProgress:$noteId:${weak ? 'weak' : 'all'}';

  static String keyForToday(DateTime day) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'quizProgress:today:${day.year}-${two(day.month)}-${two(day.day)}';
  }

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  Map<String, dynamic> toMap() => {
        'round': round,
        'answers': answers,
        'wrong': wrong,
        'index': index,
        'roundNo': roundNo,
        'savedAt': savedAt.millisecondsSinceEpoch,
      };

  /// 保存を読む。無い・壊れている・24時間を過ぎているときはnull。
  static QuizProgress? read(String key, {DateTime? now}) {
    try {
      final raw = _box?.get(key);
      if (raw is! Map) return null;
      final savedAt =
          DateTime.fromMillisecondsSinceEpoch((raw['savedAt'] as num).toInt());
      final age = (now ?? DateTime.now()).difference(savedAt);
      if (age > validFor) return null;
      return QuizProgress(
        round: [for (final e in raw['round'] as List) e as String],
        answers: {
          for (final e in (raw['answers'] as Map).entries)
            e.key as String: e.value as bool,
        },
        wrong: [for (final e in raw['wrong'] as List) e as String],
        index: (raw['index'] as num).toInt(),
        roundNo: (raw['roundNo'] as num).toInt(),
        savedAt: savedAt,
      );
    } catch (_) {
      return null;
    }
  }

  static const _kvPrefix = 'quiz:';
  static const _localPrefix = 'quizProgress:';
  static HomeSyncEngine? _engine;

  static String _kvKey(String key) => key.startsWith(_localPrefix)
      ? '$_kvPrefix${key.substring(_localPrefix.length)}'
      : '$_kvPrefix$key';

  /// 他の端末との同期をつなぐ(同期が有効なときだけ)。
  static void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    engine.onKv(_kvPrefix, (id, value, record) async {
      final key = '$_localPrefix$id';
      final edited = (record['edited'] as num?)?.toInt() ?? 0;
      if (value == null) {
        // 他の端末で終わった。こちらがそれより新しい保存でなければ消す。
        final local = _readRaw(key);
        if (local == null || local.savedAt.millisecondsSinceEpoch <= edited) {
          await _box?.delete(key);
        }
        return;
      }
      final remote = _fromMap(value);
      if (remote == null) return;
      final local = _readRaw(key);
      await _box?.put(
          key, (local == null ? remote : merge(local, remote)).toMap());
    });
  }

  /// 2台の進み具合を1つにする。保存時刻が新しいほうを採り、
  /// 同じ周なら回答済みは和集合にする。
  static QuizProgress merge(QuizProgress a, QuizProgress b) {
    final newer = b.savedAt.isAfter(a.savedAt) ? b : a;
    final older = identical(newer, a) ? b : a;
    if (newer.roundNo != older.roundNo) return newer;
    final answers = {...older.answers, ...newer.answers};
    final wrong = [
      for (final id in newer.round)
        if (answers[id] == false) id,
      for (final id in answers.keys)
        if (answers[id] == false && !newer.round.contains(id)) id,
    ];
    return QuizProgress(
      round: newer.round,
      answers: answers,
      wrong: wrong,
      index: newer.index,
      roundNo: newer.roundNo,
      savedAt: newer.savedAt,
    );
  }

  static QuizProgress? _readRaw(String key) {
    final raw = _box?.get(key);
    return raw is Map ? _fromMap(raw) : null;
  }

  static QuizProgress? _fromMap(Map raw) {
    try {
      return QuizProgress(
        round: [for (final e in raw['round'] as List) e as String],
        answers: {
          for (final e in (raw['answers'] as Map).entries)
            e.key as String: e.value as bool,
        },
        wrong: [for (final e in raw['wrong'] as List) e as String],
        index: (raw['index'] as num).toInt(),
        roundNo: (raw['roundNo'] as num).toInt(),
        savedAt: DateTime.fromMillisecondsSinceEpoch(
            (raw['savedAt'] as num).toInt()),
      );
    } catch (_) {
      return null;
    }
  }

  static void write(String key, QuizProgress progress) {
    final map = progress.toMap();
    unawaited(_box?.put(key, map));
    unawaited(_engine?.putKv(_kvKey(key), map));
  }

  static void clear(String key) {
    unawaited(_box?.delete(key));
    unawaited(_engine?.putKv(_kvKey(key), null));
  }

  /// 暗記の記録(ReviewRecord)から、さっきまでの進み具合を組み立てる。
  /// 直近6時間の記録のうち、30分以上の切れ目より後のかたまりだけを使い、
  /// 同じ付箋は最新の判定を採る。答えた付箋が無い・全部答えていれば null。
  static QuizProgress? fromReviews(
    StudyDocument doc,
    List<QuizTarget> targets, {
    DateTime? now,
  }) {
    final n = now ?? DateTime.now();
    final recent = [
      for (final r in doc.reviews)
        if (!r.at.isBefore(n.subtract(const Duration(hours: 6))) &&
            !r.at.isAfter(n))
          r,
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (recent.isEmpty) return null;
    var start = recent.length - 1;
    while (start > 0 &&
        recent[start].at.difference(recent[start - 1].at) <
            const Duration(minutes: 30)) {
      start--;
    }
    final ids = {for (final t in targets) t.sticker.id};
    final answers = <String, bool>{};
    final order = <String>[];
    for (final r in recent.sublist(start)) {
      if (!ids.contains(r.stickerId)) continue;
      if (!answers.containsKey(r.stickerId)) order.add(r.stickerId);
      answers[r.stickerId] = r.correct;
    }
    if (answers.isEmpty || answers.length >= targets.length) return null;
    final round = [for (final t in targets) t.sticker.id];
    final first = round.indexWhere((id) => !answers.containsKey(id));
    return QuizProgress(
      round: round,
      answers: answers,
      wrong: [
        for (final id in order)
          if (answers[id] == false) id,
      ],
      index: first < 0 ? 0 : first,
      roundNo: 0,
      savedAt: n,
    );
  }

  /// いま在る付箋[targets]に合わせて復元する。消された付箋は除き、
  /// 最初の周なら新しく増えた付箋を周の最後に未回答として足す。
  /// 復元できる付箋が無ければnull。
  RestoredQuiz? resolve(List<QuizTarget> targets) {
    final byId = {for (final t in targets) t.sticker.id: t};
    final round = <QuizTarget>[
      for (final id in this.round)
        if (byId[id] != null) byId[id]!,
    ];
    if (roundNo == 0) {
      final inRound = {for (final t in round) t.sticker.id};
      round.addAll(targets.where((t) => !inRound.contains(t.sticker.id)));
    }
    if (round.isEmpty) return null;
    final ids = {for (final t in round) t.sticker.id};
    final restoredAnswers = {
      for (final e in answers.entries)
        if (ids.contains(e.key)) e.key: e.value,
    };
    final restoredWrong = [
      for (final id in wrong)
        if (ids.contains(id) && byId[id] != null) byId[id]!,
    ];
    final finished = restoredAnswers.length >= round.length;
    var idx = 0;
    if (!finished) {
      final start = index.clamp(0, round.length - 1);
      for (var i = 0; i < round.length; i++) {
        final j = (start + i) % round.length;
        if (!restoredAnswers.containsKey(round[j].sticker.id)) {
          idx = j;
          break;
        }
      }
    }
    return RestoredQuiz(
      round: round,
      answers: restoredAnswers,
      wrong: restoredWrong,
      index: idx,
      roundNo: roundNo,
      finished: finished,
    );
  }
}

class RestoredQuiz {
  RestoredQuiz({
    required this.round,
    required this.answers,
    required this.wrong,
    required this.index,
    required this.roundNo,
    required this.finished,
  });

  final List<QuizTarget> round;
  final Map<String, bool> answers;
  final List<QuizTarget> wrong;
  final int index;
  final int roundNo;
  final bool finished;

  int get total => round.length;
  int get remaining => round.length - answers.length;
}
