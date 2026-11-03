import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/fsrs.dart';
import 'package:study_app/data/srs.dart';
import 'package:study_app/models/models.dart';

Sticker _sticker() =>
    Sticker(id: 's', rect: const Rect.fromLTWH(0, 0, 10, 10), color: 0);

void main() {
  const scheduler = FsrsScheduler();

  test('新しいカードの間隔はFSRS-5の初期安定度どおり', () {
    final preview = scheduler.preview(
      memory: null,
      state: CardState.newCard,
      elapsed: Duration.zero,
    );
    expect(preview[ReviewGrade.again], const Duration(minutes: 10));
    expect(preview[ReviewGrade.hard], const Duration(days: 1));
    expect(preview[ReviewGrade.good], const Duration(days: 3));
    expect(preview[ReviewGrade.easy], const Duration(days: 16));
  });

  test('安定度と同じ日数が経つと、思い出せる確率は90%になる', () {
    const memory = FsrsMemory(stability: 12, difficulty: 5);
    expect(scheduler.retrievability(memory, 12), closeTo(0.9, 1e-9));
    expect(scheduler.retrievability(memory, 0), 1);
    expect(scheduler.retrievability(memory, 60), lessThan(0.9));
    expect(scheduler.intervalDays(12), closeTo(12, 1e-9));
  });

  test('復習段階では「難しい ≤ 正解 < 簡単」の順に間隔が並ぶ', () {
    const memory = FsrsMemory(stability: 8, difficulty: 6);
    final preview = scheduler.preview(
      memory: memory,
      state: CardState.review,
      elapsed: const Duration(days: 8),
    );
    expect(preview[ReviewGrade.hard]! <= preview[ReviewGrade.good]!, isTrue);
    expect(preview[ReviewGrade.good]! < preview[ReviewGrade.easy]!, isTrue);
    expect(preview[ReviewGrade.again], const Duration(minutes: 10));
  });

  test('期限どおりに「正解」を続けると、復習の間隔が伸びていく', () {
    final sticker = _sticker();
    var now = DateTime(2026, 10, 1, 9);
    final intervals = <int>[];
    for (var i = 0; i < 5; i++) {
      applySrs(sticker, ReviewGrade.good, now);
      final next = sticker.nextReviewAt!;
      intervals.add(next.difference(now).inDays);
      now = next;
    }
    for (var i = 1; i < intervals.length; i++) {
      expect(intervals[i], greaterThan(intervals[i - 1]));
    }
    expect(sticker.reps, 5);
    expect(sticker.correctCount, 5);
    expect(sticker.cardState, CardState.review);
  });

  test('覚えていたカードを忘れると、安定度が下がり再学習になる', () {
    final sticker = _sticker();
    final start = DateTime(2026, 10, 1, 9);
    applySrs(sticker, ReviewGrade.good, start);
    final reviewAt = sticker.nextReviewAt!;
    final before = sticker.memory!.stability;

    applySrs(sticker, ReviewGrade.again, reviewAt);
    expect(sticker.memory!.stability, lessThan(before));
    expect(sticker.cardState, CardState.relearning);
    expect(sticker.lapses, 1);
    expect(sticker.lastWrong, isTrue);
    expect(
      sticker.nextReviewAt!.difference(reviewAt),
      const Duration(minutes: 10),
    );
  });

  test('一度も復習していない付箋は期限扱い、復習後は次の予定日まで期限外', () {
    final sticker = _sticker();
    final now = DateTime(2026, 10, 1, 9);
    expect(isDue(sticker, now), isTrue);
    expect(retentionOf(sticker, now), isNull);

    applySrs(sticker, ReviewGrade.good, now);
    expect(isDue(sticker, now.add(const Duration(days: 1))), isFalse);
    expect(isDue(sticker, sticker.nextReviewAt!), isTrue);
    expect(retentionOf(sticker, now.add(const Duration(days: 1))),
        greaterThan(0.9));
  });

  test('次の復習までの間隔を短い日本語で表す', () {
    expect(formatReviewInterval(const Duration(minutes: 10)), '10分後');
    expect(formatReviewInterval(const Duration(hours: 5)), '5時間後');
    expect(formatReviewInterval(const Duration(days: 3)), '3日後');
    expect(formatReviewInterval(const Duration(days: 60)), '2か月後');
    expect(formatReviewInterval(const Duration(days: 547)), '1.5年後');
  });

  test('記憶状態とマーカーの形・ヒントはJSONで復元できる', () {
    final sticker = Sticker(
      id: 'm',
      rect: const Rect.fromLTWH(100, 50, 60, 20),
      color: 0xFFFFC107,
      maskPoints: const [Offset(10, 10), Offset(50, 10)],
      maskWidth: 20,
      hints: [
        Stroke(
          id: 'h',
          color: 0xFF000000,
          width: 2,
          isMarker: false,
          points: const [Offset(5, 5), Offset(15, 8)],
        ),
      ],
    );
    applySrs(sticker, ReviewGrade.easy, DateTime(2026, 10, 1));

    final restored = Sticker.fromJson(sticker.toJson());
    expect(restored.isMarker, isTrue);
    expect(restored.maskPoints, sticker.maskPoints);
    expect(restored.maskWidth, 20);
    expect(restored.hints.single.points.last, const Offset(15, 8));
    expect(
        restored.memory!.stability, closeTo(sticker.memory!.stability, 1e-3));
    expect(restored.cardState, CardState.review);
    expect(restored.nextReviewAt, sticker.nextReviewAt);
  });

  test('なぞった形の上だけが付箋として反応する', () {
    final sticker = Sticker(
      id: 'm',
      rect: const Rect.fromLTWH(100, 50, 60, 20),
      color: 0,
      maskPoints: const [Offset(10, 10), Offset(50, 10)],
      maskWidth: 20,
    );
    expect(sticker.hitTest(const Offset(130, 60)), isTrue);
    expect(sticker.hitTest(const Offset(130, 69)), isTrue);
    // 四角形の内側でも、なぞった線から外れた角は反応しない。
    expect(sticker.hitTest(const Offset(101, 51)), isFalse);
    expect(sticker.hitTest(const Offset(300, 60)), isFalse);
  });
}
