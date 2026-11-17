import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/fsrs.dart';
import 'package:study_app/data/quiz_progress.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/review_done_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/quiz_screen.dart';

class _Repo extends StudyRepository {
  @override
  Future<Never> uiImage(String key) => Future.error('no image');
}

StudyDocument _doc() => StudyDocument(
    id: 'n1',
    title: 'n1',
    subject: '',
    createdAt: DateTime(2026, 11, 1),
    updatedAt: DateTime(2026, 11, 1));

Sticker _s(String id) =>
    Sticker(id: id, rect: const Rect.fromLTWH(0, 0, 10, 10), color: 0xFFFFEB3B);

StudyPage _page() =>
    StudyPage(id: 'p1', imageKey: 'k', imageWidth: 100, imageHeight: 100);

List<QuizTarget> _targets(List<String> ids) {
  final doc = _doc();
  final page = _page();
  return [for (final id in ids) QuizTarget(doc, page, _s(id))];
}

void main() {
  late Directory dir;
  // テストごとに別のキーを使う(ウィジェットテストの偽の時間の中ではHiveの
  // ファイル入出力を待てないので、boxは最初に1回だけ開く)。
  var counter = 0;
  late String key;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('quizprogress');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
  });

  setUp(() => key = 'quizProgress:n1:all$counter${counter++}');

  tearDownAll(() {
    // ウィジェットテストの保存が残っていてcloseが終わらないことがあるため、
    // 閉じずに一時フォルダだけ消す(テストの処理ごと終わる)。
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<List<String>> pump(WidgetTester tester, List<QuizTarget> targets,
      {String? progressKey, bool noKey = false}) async {
    final answered = <String>[];
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: _Repo()),
        ChangeNotifierProvider(create: (_) => ReviewDoneService()),
      ],
      child: MaterialApp(
        home: QuizScreen(
          targets: targets,
          progressKey: noKey ? null : (progressKey ?? key),
          onAnswer: (t, g) => answered.add(t.sticker.id),
        ),
      ),
    ));
    await tester.pump();
    return answered;
  }

  QuizProgress mk({
    List<String> round = const ['a', 'b', 'c'],
    Map<String, bool> answers = const {'a': true, 'b': false},
    List<String> wrong = const ['b'],
    int index = 2,
    int roundNo = 0,
    DateTime? savedAt,
  }) =>
      QuizProgress(
          round: round,
          answers: answers,
          wrong: wrong,
          index: index,
          roundNo: roundNo,
          savedAt: savedAt ?? DateTime.now());

  test('保存して読み直すと位置・回答済み・×が復元される', () {
    QuizProgress.write(key, mk());
    final r = QuizProgress.read(key)!.resolve(_targets(['a', 'b', 'c']))!;
    expect(r.index, 2);
    expect(r.answers, {'a': true, 'b': false});
    expect([for (final t in r.wrong) t.sticker.id], ['b']);
    expect(r.remaining, 1);
    expect(r.total, 3);
    expect(r.finished, isFalse);
  });

  test('消された付箋は除き、増えた付箋は最後に未回答で足す', () {
    QuizProgress.write(key, mk());
    final r = QuizProgress.read(key)!.resolve(_targets(['a', 'c', 'd']))!;
    expect([for (final t in r.round) t.sticker.id], ['a', 'c', 'd']);
    expect(r.answers, {'a': true});
    expect(r.wrong, isEmpty);
    expect(r.remaining, 2);
  });

  test('回答済みが全部なら finished', () {
    QuizProgress.write(
        key, mk(answers: {'a': true, 'b': true, 'c': true}, wrong: []));
    final r = QuizProgress.read(key)!.resolve(_targets(['a', 'b', 'c']))!;
    expect(r.finished, isTrue);
  });

  test('24時間を超えた保存は捨てる・壊れた保存も読めない', () {
    QuizProgress.write(
        key, mk(savedAt: DateTime.now().subtract(const Duration(hours: 25))));
    expect(QuizProgress.read(key), isNull);
    QuizProgress.write(
        key, mk(savedAt: DateTime.now().subtract(const Duration(hours: 23))));
    expect(QuizProgress.read(key), isNotNull);
    Hive.box<dynamic>('settings').put(key, 'broken');
    expect(QuizProgress.read(key), isNull);
  });

  test('キーの形', () {
    expect(QuizProgress.keyForNote('x', weak: true), 'quizProgress:x:weak');
    expect(QuizProgress.keyForToday(DateTime(2026, 1, 2)),
        'quizProgress:today:2026-01-02');
  });

  test('2台の進み具合は新しいほうを採り、同じ周なら回答済みを和集合にする', () {
    final old = mk(
        answers: {'a': true},
        wrong: [],
        index: 1,
        savedAt: DateTime(2026, 11, 12, 9));
    final fresh = mk(
        answers: {'b': false},
        wrong: ['b'],
        index: 2,
        savedAt: DateTime(2026, 11, 12, 10));
    for (final m in [
      QuizProgress.merge(old, fresh),
      QuizProgress.merge(fresh, old)
    ]) {
      expect(m.answers, {'a': true, 'b': false});
      expect(m.wrong, ['b']);
      expect(m.index, 2);
      expect(m.savedAt, DateTime(2026, 11, 12, 10));
    }
    // 周が違えば新しいほうだけ
    final retry = mk(
        round: ['b'],
        answers: {},
        wrong: [],
        roundNo: 1,
        savedAt: DateTime(2026, 11, 12, 11));
    expect(QuizProgress.merge(old, retry).round, ['b']);
    expect(QuizProgress.merge(old, retry).answers, isEmpty);
  });

  test('JSONに通しても同じ(同期で送れる形)', () {
    final p = mk();
    final back = jsonDecode(jsonEncode(p.toMap())) as Map<String, dynamic>;
    QuizProgress.write(key, mk());
    Hive.box<dynamic>('settings').put(key, back);
    final r = QuizProgress.read(key)!;
    expect(r.answers, p.answers);
    expect(r.wrong, p.wrong);
    expect(r.round, p.round);
  });

  group('記録からの復元', () {
    final now = DateTime(2026, 11, 12, 15);
    StudyDocument docWith(List<(String, Duration, bool)> rs) {
      final d = _doc();
      for (final (id, ago, ok) in rs) {
        d.reviews.add(ReviewRecord(
            stickerId: id,
            pageId: 'p1',
            label: '',
            at: now.subtract(ago),
            correct: ok));
      }
      return d;
    }

    test('最新の判定を採り、×も戻る', () {
      final d = docWith([
        ('a', const Duration(minutes: 20), false),
        ('a', const Duration(minutes: 10), true),
        ('b', const Duration(minutes: 5), false),
      ]);
      final p =
          QuizProgress.fromReviews(d, _targets(['a', 'b', 'c']), now: now)!;
      expect(p.answers, {'a': true, 'b': false});
      expect(p.wrong, ['b']);
      expect(p.index, 2);
    });

    test('30分以上の切れ目より前は使わない', () {
      final d = docWith([
        ('a', const Duration(hours: 3), true),
        ('b', const Duration(minutes: 10), true),
      ]);
      final p =
          QuizProgress.fromReviews(d, _targets(['a', 'b', 'c']), now: now)!;
      expect(p.answers, {'b': true});
    });

    test('6時間より前・全部答え済み・記録なしは復元しない', () {
      final t = _targets(['a', 'b']);
      expect(
          QuizProgress.fromReviews(
              docWith([('a', const Duration(hours: 7), true)]), t,
              now: now),
          isNull);
      expect(
          QuizProgress.fromReviews(
              docWith([
                ('a', const Duration(minutes: 3), true),
                ('b', const Duration(minutes: 2), true)
              ]),
              t,
              now: now),
          isNull);
      expect(QuizProgress.fromReviews(_doc(), t, now: now), isNull);
    });
  });

  testWidgets('答えるたびに保存され、作り直すと続きから出る', (tester) async {
    await pump(tester, _targets(['a', 'b', 'c']));
    await tester.tap(find.text('めくって確認する'));
    await tester.pump();
    await tester.tap(find.text(ReviewGrade.again.label));
    await tester.pump();
    final saved = QuizProgress.read(key)!;
    expect(saved.answers, {'a': false});
    expect(saved.wrong, ['a']);

    await tester.pumpWidget(const SizedBox());
    final answered = await pump(tester, _targets(['a', 'b', 'c']));
    expect(answered, isEmpty);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(find.text('× 1'), findsOneWidget);
  });

  testWidgets('onFinished は最後まで答えたときだけ呼ばれる(1問で閉じても復習は済みにならない)',
      (tester) async {
    var finished = 0;
    Future<void> show(List<QuizTarget> t) async {
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: _Repo()),
          ChangeNotifierProvider(create: (_) => ReviewDoneService()),
        ],
        child: MaterialApp(
          home: QuizScreen(
            targets: t,
            progressKey: key,
            onAnswer: (t, g) {},
            onFinished: () => finished++,
          ),
        ),
      ));
      await tester.pump();
    }

    await show(_targets(['a', 'b']));
    await tester.tap(find.text('めくって確認する'));
    await tester.pump();
    await tester.tap(find.text(ReviewGrade.good.label));
    await tester.pump();
    expect(finished, 0, reason: '2問中1問では済みにしない');
    await tester.tap(find.text('めくって確認する'));
    await tester.pump();
    await tester.tap(find.text(ReviewGrade.good.label));
    await tester.pump();
    expect(finished, 1);
  });

  testWidgets('全部覚えて終わると保存が消える', (tester) async {
    await pump(tester, _targets(['a']));
    await tester.tap(find.text('めくって確認する'));
    await tester.pump();
    await tester.tap(find.text(ReviewGrade.good.label));
    await tester.pump();
    expect(find.text('全問クリア!'), findsOneWidget);
    expect(QuizProgress.read(key), isNull);
  });

  testWidgets('×があって結果から閉じると消え、もう一度で保存し直す', (tester) async {
    await pump(tester, _targets(['a', 'b']));
    for (final g in [ReviewGrade.again, ReviewGrade.good]) {
      await tester.tap(find.text('めくって確認する'));
      await tester.pump();
      await tester.tap(find.text(g.label));
      await tester.pump();
    }
    expect(find.text('おつかれさま!'), findsOneWidget);
    expect(QuizProgress.read(key), isNotNull); // 結果の画面でも強制終了に備える
    await tester.tap(find.textContaining('間違えた付箋だけもう一度'));
    await tester.pump();
    final retry = QuizProgress.read(key)!;
    expect(retry.roundNo, 1);
    expect(retry.round, ['a']);
    expect(retry.answers, isEmpty);

    await tester.tap(find.text('めくって確認する'));
    await tester.pump();
    await tester.tap(find.text(ReviewGrade.again.label));
    await tester.pump();
    expect(find.text('おつかれさま!'), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // 閉じる
    expect(QuizProgress.read(key), isNull);
  });

  testWidgets('progressKey なしなら何も保存しない', (tester) async {
    await pump(tester, _targets(['a', 'b']), noKey: true);
    await tester.tap(find.text('めくって確認する'));
    await tester.pump();
    await tester.tap(find.text(ReviewGrade.again.label));
    await tester.pump();
    expect(QuizProgress.read(key), isNull);
  });
}
