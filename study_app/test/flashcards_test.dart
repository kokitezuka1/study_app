import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/flashcards.dart';
import 'package:study_app/data/fsrs.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:provider/provider.dart';
import 'package:study_app/screens/flashcards_screen.dart';

Map<String, dynamic> _card(String no, int page,
        {String front = 'Q', String answer = 'A', List<String>? choices}) =>
    {
      'id': 'vintage:$no',
      'no': no,
      'page': page,
      'section': 'Section 148',
      'kind': choices == null ? 'phrase' : 'choice',
      'front': '$front $no',
      'choices': choices ?? const [],
      'answer': '$answer $no',
      'point': 'ポイント',
      'ja': '和訳',
    };

Future<void> _putVintage(FlashcardStore store) => store.debugPut({
      'vintage': {
        'title': 'Vintage',
        'subject': '英語',
        'style': 'grammar',
        'book': true,
        'count': 5,
        'parts': {
          '250': {'from': 250, 'to': 259, 'by': 'page', 'count': 5},
        },
      },
    }, {
      'vintage:250': {
        'cards': [
          _card('563', 250, choices: ['a', 'b']),
          _card('564', 250, choices: ['a', 'b']),
          _card('p250-1', 250),
          _card('565', 252, choices: ['a', 'b']),
          _card('p255-1', 255),
        ],
      },
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final store = FlashcardStore.instance;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cards');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    await store.debugReset();
  });

  tearDown(() async {
    await Hive.close()
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await dir.delete(recursive: true);
  });

  test('FSRSで次に出す時期を決め、間違えたら苦手に数える', () {
    final now = DateTime(2026, 10, 4, 9);
    var p = const CardProgress();
    expect(p.isNew, isTrue);
    p = scheduleCard(p, ReviewGrade.good, now);
    expect(p.reps, 1);
    expect(p.isDue(now), isFalse);
    expect(p.toJson()['d'], isNotEmpty);
    final later = now.add(const Duration(days: 30));
    expect(p.isDue(later), isTrue);
    p = scheduleCard(p, ReviewGrade.again, later);
    p = scheduleCard(p, ReviewGrade.again, later);
    expect(p.lapses, 2);
    expect(p.weak, isTrue);
    expect(p.isDue(later), isFalse, reason: 'もう一度のすぐあとには出さない');
    expect(p.isDue(later.add(const Duration(minutes: 9))), isFalse);
    expect(p.isDue(later.add(const Duration(minutes: 10))), isTrue,
        reason: '10分たったら同じ日のうちに出し直す');
    final back = CardProgress.fromJson(p.toJson());
    expect(back.lapses, 2);
    expect(back.phase, p.phase);
    expect(formatCardInterval(const Duration(minutes: 10)), '10分');
    expect(formatCardInterval(const Duration(days: 3)), '3日');
  });

  test('範囲の選び方: 問題番号なら同じページの熟語も、ページ・新しいもの・復習', () async {
    await _putVintage(store);
    List<String> nos(CardRange r) => [for (final c in store.select(r)) c.no];
    expect(nos(const CardRange(deck: 'vintage', by: 'no', from: 563, to: 564)),
        ['563', '564', 'p250-1']);
    expect(
        nos(const CardRange(deck: 'vintage', by: 'page', from: 251, to: 259)),
        ['565', 'p255-1']);
    expect(nos(const CardRange(deck: 'vintage', by: 'due')), isEmpty);
    expect(store.statsOf('vintage').fresh, 5);

    final yesterday = DateTime.now().subtract(const Duration(days: 40));
    store.answer('vintage', 'vintage:563', ReviewGrade.good, now: yesterday);
    store.answer('vintage', 'vintage:564', ReviewGrade.again);
    store.answer('vintage', 'vintage:564', ReviewGrade.again);
    // もう一度を押したカードは、10分たつまで今日の復習に入らない。
    expect(nos(const CardRange(deck: 'vintage', by: 'due')), ['563']);
    expect([
      for (final c in store.select(const CardRange(deck: 'vintage', by: 'due'),
          now: DateTime.now().add(const Duration(minutes: 11))))
        c.no
    ], [
      '563',
      '564'
    ]);
    expect(nos(const CardRange(deck: 'vintage', by: 'weak')), ['564']);
    expect(nos(const CardRange(deck: 'vintage', by: 'new')),
        ['p250-1', '565', 'p255-1']);
    final s = store.statsOf('vintage');
    expect(s.fresh, 3);
    expect(s.weak, 1);
    expect(
        const CardRange(deck: 'vintage', by: 'no', from: 521, to: 560)
            .describe(store.deck('vintage')),
        'Vintage No.521–560');
  });

  test('範囲をめくり直すとき、一度正解して次の復習日が先のカードは出さない', () async {
    await _putVintage(store);
    const range = CardRange(deck: 'vintage', by: 'page', from: 250, to: 250);
    List<String> left() => [
          for (final c in store.unfinished('vintage', store.select(range))) c.no
        ];
    expect(left(), ['563', '564', 'p250-1']);
    store.answer('vintage', 'vintage:563', ReviewGrade.good);
    store.answer('vintage', 'vintage:564', ReviewGrade.again);
    // 正解した563は出さず、間違えた564と、まだの p250-1 は出す。
    expect(left(), ['564', 'p250-1']);
    // 復習の日が来たら、正解したカードもまた出る。
    expect([
      for (final c in store.unfinished('vintage', store.select(range),
          now: DateTime.now().add(const Duration(days: 30))))
        c.no
    ], contains('563'));
  });

  test('次のテストの範囲: 新しいカードは範囲から先に出し、テストの日が過ぎたら使わない', () async {
    await _putVintage(store);
    List<String> fresh() => [
          for (final c
              in store.select(const CardRange(deck: 'vintage', by: 'new')))
            c.no
        ];
    expect(fresh(), ['563', '564', 'p250-1', '565', 'p255-1']);

    final today = DateTime.now();
    await store.setTestRange(
        'vintage',
        TestRange(
            deck: 'vintage',
            by: 'page',
            from: 252,
            to: 255,
            label: 'GE小テスト',
            date: today));
    expect(fresh(), ['565', 'p255-1', '563', '564', 'p250-1']);
    final test = store.testRangeOf('vintage')!;
    expect(test.rangeLabel, 'p.252–255');
    final stats = store.testRangeStats(test);
    expect((stats.total, stats.fresh, stats.learned), (2, 2, 0));
    // 保存した範囲は、開き直しても残る。
    await store.debugReset();
    await store.load();
    expect(store.testRangeOf('vintage')?.label, 'GE小テスト');

    // テストの日が過ぎたら、ふつうの順に戻る。
    expect(
        store.testRangeOf('vintage', now: today.add(const Duration(days: 1))),
        isNull);
    await store.setTestRange('vintage', null);
    expect(fresh(), ['563', '564', 'p250-1', '565', 'p255-1']);
  });

  testWidgets('束の画面で次のテストの範囲を入れると、範囲と覚えた数が出る', (tester) async {
    await tester.runAsync(() => _putVintage(store));
    await tester
        .pumpWidget(const MaterialApp(home: DeckScreen(deckId: 'vintage')));
    await tester.pump();
    expect(find.text('次のテストの範囲を入れる'), findsOneWidget);
    await tester.tap(find.text('次のテストの範囲を入れる'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('test-range-from')), '563');
    await tester.enterText(find.byKey(const ValueKey('test-range-to')), '565');
    await tester.tap(find.byKey(const ValueKey('test-range-save')));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('test-range-card')), findsOneWidget);
    expect(find.textContaining('No.563–565 ・ 覚えた 0/4枚'), findsOneWidget);
    expect(find.text('範囲をめくる 4枚'), findsOneWidget);
    expect(find.text('ページで選ぶ'), findsWidgets);
    await tester.runAsync(() => store.setTestRange('vintage', null));
  });

  test('次のテストの範囲は複数でもよく、カレンダーから入った範囲も読める', () async {
    await _putVintage(store);
    final range = TestRange.fromJson('vintage', {
      'by': 'page',
      'from': 250,
      'to': 250,
      'ranges': [
        [250, 250],
        [255, 255],
      ],
      'date': '2099-10-26',
      'label': 'Vintage小テスト',
      'source': 'calendar',
    })!;
    expect(range.source, 'calendar');
    expect(range.rangeLabel, 'p.250–250, 255–255');
    expect([for (final c in store.testRangeCards(range)) c.no],
        ['563', '564', 'p250-1', 'p255-1']);
    final back = TestRange.fromJson('vintage', range.toJson())!;
    expect(back.more, [(255, 255)]);
    expect(back.source, 'calendar');
  });

  test('予定の項目からカードの範囲を読む', () {
    final item = AgendaItem.fromJson({
      'id': 'b1-1',
      'task': 'Vintage 小テストの範囲',
      'cards': {'deck': 'vintage', 'by': 'no', 'from': 521, 'to': 560},
    }, 'x');
    expect(item.cards?.deck, 'vintage');
    expect(item.cards?.from, 521);
    expect(AgendaItem.fromJson({'id': 'a'}, 'x').cards, isNull);
  });

  test('語源の読み取り: 正常・壊れた形・無し', () {
    Flashcard? read(Object? etym) => Flashcard.fromJson({
          'id': 'w:1',
          'front': 'reject',
          'answer': '拒む',
          if (etym != null) 'etym': etym,
        }, '1');
    final ok = read({
      'parts': 're-(再び) + ject(投げる)',
      'note': '投げ返す → 拒む',
      'related': [
        {'word': 'inject', 'ja': '注入する'},
        {'word': 'project', 'ja': '計画'},
        {'ja': '単語なし'},
        'broken',
      ],
    })!;
    expect(ok.etym!.parts, 're-(再び) + ject(投げる)');
    expect(ok.etym!.note, '投げ返す → 拒む');
    expect(ok.etym!.related, [('inject', '注入する'), ('project', '計画')]);
    expect(read('壊れた')!.etym, isNull);
    expect(read(<String, dynamic>{})!.etym, isNull);
    expect(read({'parts': 5, 'related': 'x'})!.etym, isNull);
    expect(read(null)!.etym, isNull);
    expect(read({'parts': 'a-(b)', 'related': 3})!.etym!.related, isEmpty);
  });

  testWidgets('答えを開くと、語源のあるカードには語源の箱が出る', (tester) async {
    await tester.runAsync(() => store.debugPut({
          'target': {
            'title': 'ターゲット1900',
            'subject': '英語',
            'style': 'words',
            'count': 2,
            'parts': {
              '1': {'from': 1, 'to': 2, 'by': 'no', 'count': 2},
            },
          },
        }, {
          'target:1': {
            'cards': [
              {
                'id': 'target:1',
                'no': '1',
                'front': 'reject',
                'answer': '拒む',
                'etym': {
                  'parts': 're-(再び) + ject(投げる)',
                  'note': '投げ返す → 拒む',
                  'related': [
                    {'word': 'inject', 'ja': '注入する'},
                  ],
                },
              },
              {'id': 'target:2', 'no': '2', 'front': 'plain', 'answer': '普通'},
            ],
          },
        }));
    final cards = [
      for (final c in store.select(
          const CardRange(deck: 'target', by: 'no', from: 1, to: 2)))
        ('target', c),
    ];
    expect(cards.length, 2);
    await tester.pumpWidget(
        MaterialApp(home: FlashcardSessionScreen(title: 'テスト', cards: cards)));
    await tester.pump();
    expect(find.byKey(const ValueKey('etym-box')), findsNothing);
    await tester.tap(find.text('答えを見る'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('etym-box')), findsOneWidget);
    expect(find.text('語源'), findsOneWidget);
    expect(find.text('re-(再び) + ject(投げる)'), findsOneWidget);
    expect(find.text('投げ返す → 拒む'), findsOneWidget);
    expect(find.text('同じ語源'), findsOneWidget);
    expect(find.textContaining('inject', findRichText: true), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('grade-good')));
    await tester.pump(const Duration(milliseconds: 600));
    // 語源の無いカードでは箱を出さない。
    await tester.tap(find.text('答えを見る'));
    await tester.pumpAndSettle();
    expect(find.text('普通'), findsOneWidget);
    expect(find.byKey(const ValueKey('etym-box')), findsNothing);
    await tester.pump(const Duration(seconds: 61));
  });

  testWidgets('答えを見て手ごたえを選ぶ。もう一度のカードは全部終えてからやり直す', (tester) async {
    await tester.runAsync(() => _putVintage(store));
    final cards = [
      for (final c in store.select(
          const CardRange(deck: 'vintage', by: 'page', from: 250, to: 250)))
        ('vintage', c),
    ];
    expect(cards.length, 3);
    await tester.pumpWidget(
        MaterialApp(home: FlashcardSessionScreen(title: 'テスト', cards: cards)));
    await tester.pump();

    expect(find.text('Q 563'), findsOneWidget);
    expect(find.text('a'), findsOneWidget, reason: '選択肢');
    expect(find.text('A 563'), findsNothing);
    await tester.tap(find.text('答えを見る'));
    await tester.pumpAndSettle();
    expect(find.text('A 563'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('grade-again')));
    await tester.pumpAndSettle();

    Future<void> answerGood(String expected) async {
      expect(find.text(expected), findsOneWidget);
      await tester.tap(find.text('答えを見る'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const ValueKey('grade-good')));
      await tester.pump(const Duration(milliseconds: 600));
    }

    for (final expected in ['Q 564', 'Q p250-1']) {
      await answerGood(expected);
    }
    // 「もう一度」のカードは途中に混ぜず、全部めくり終えてからやり直す。
    expect(find.text('間違えたカード 1 / 1'), findsOneWidget);
    await answerGood('Q 563');
    expect(find.text('3枚 終わりました'), findsOneWidget);
    expect(find.text('間違えた 1枚をもう一度'), findsOneWidget);
    expect(store.stateOf('vintage', 'vintage:563').lapses, 1);
    await tester.pump(const Duration(seconds: 61));
  });

  testWidgets('途中で閉じたら、開き直したときに続きから始める', (tester) async {
    await tester.runAsync(() => _putVintage(store));
    final cards = [
      for (final c in store.select(
          const CardRange(deck: 'vintage', by: 'page', from: 250, to: 250)))
        ('vintage', c),
    ];
    Future<void> open() async {
      await tester.pumpWidget(
          MaterialApp(home: FlashcardSessionScreen(title: '続き', cards: cards)));
      await tester.pump();
    }

    Future<void> grade(String key) async {
      await tester.tap(find.text('答えを見る'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump(const Duration(milliseconds: 600));
    }

    await open();
    expect(find.text('Q 563'), findsOneWidget);
    await grade('grade-again');
    expect(find.text('Q 564'), findsOneWidget);
    // 閉じる(画面を外す)。
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    // 開き直すと、まだの 564 から。間違えた 563 は最後のやり直しに回る。
    await open();
    expect(find.text('Q 564'), findsOneWidget);
    expect(find.textContaining('続きから'), findsOneWidget);
    await grade('grade-good');
    await grade('grade-good');
    expect(find.text('間違えたカード 1 / 1'), findsOneWidget);
    expect(find.text('Q 563'), findsOneWidget);
    await grade('grade-good');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 61));
  });

  test('調べた文字から、登録する英単語を取り出す', () {
    expect(FlashcardStore.lookupWordOf(' Consider, '), 'consider');
    expect(FlashcardStore.lookupWordOf('a man of few words.'),
        'a man of few words');
    expect(FlashcardStore.lookupWordOf('well-known'), 'well-known');
    expect(FlashcardStore.lookupWordOf('口数'), isNull);
    expect(
        FlashcardStore.lookupWordOf(
            'this is a much longer sentence than an idiom'),
        isNull);
  });

  test('採点で×だった問題のカードは、めくる前から次の日の復習に入る', () async {
    await store.debugPut({
      'miss-abc': {
        'title': '間違えた問題（英語）',
        'subject': '英語',
        'style': 'qa',
        'mistakes': true,
        'count': 2,
        'parts': {
          '202610': {
            'from': 202610,
            'to': 202610,
            'by': 'month',
            'count': 2,
            'label': '2026年10月'
          },
        },
      },
    }, {
      'miss-abc:202610': {
        'cards': [
          {
            'id': 'miss-abc:a#1',
            'no': '1',
            'front': 'Q1',
            'answer': 'A1',
            'dueFrom': '2026-10-05'
          },
          {
            'id': 'miss-abc:a#2',
            'no': '2',
            'front': 'Q2',
            'answer': 'A2',
            'dueFrom': '2026-10-09'
          },
        ],
      },
    });
    final info = store.deck('miss-abc')!;
    expect(info.mistakes, isTrue);
    expect(info.styleLabel, '採点で×だった問題');
    expect(info.parts.single.label, '2026年10月');
    final day = DateTime(2026, 10, 5, 8);
    expect(store.statsOf('miss-abc', now: day).due, 1);
    expect([
      for (final c in store.select(const CardRange(deck: 'miss-abc', by: 'due'),
          now: day))
        c.no
    ], [
      '1'
    ]);
    expect(
        store
            .select(const CardRange(
                deck: 'miss-abc', by: 'part', from: 202610, to: 202610))
            .length,
        2);
  });

  testWidgets('書いて答える: 手書き欄を出し、次のカードで消す', (tester) async {
    await tester.runAsync(() => _putVintage(store));
    final cards = [
      for (final c in store.select(
          const CardRange(deck: 'vintage', by: 'page', from: 250, to: 250)))
        ('vintage', c),
    ];
    await tester.pumpWidget(
        MaterialApp(home: FlashcardSessionScreen(title: 'テスト', cards: cards)));
    await tester.pump();
    expect(find.text('ここに答えを書く'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('toggle-write')));
    await tester.pump();
    expect(find.text('ここに答えを書く'), findsOneWidget);
    expect(Hive.box<dynamic>('settings').get('flashcardWrite'), isTrue);

    final pad = tester.getCenter(find.byKey(const ValueKey('answer-pad')));
    final pen = await tester.startGesture(pad, kind: PointerDeviceKind.stylus);
    await pen.moveBy(const Offset(40, 0));
    await pen.up();
    await tester.pump();
    expect(find.text('ここに答えを書く'), findsNothing);

    await tester.tap(find.text('答えを見る'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('grade-good')));
    await tester.pumpAndSettle();
    expect(find.text('Q 564'), findsOneWidget);
    expect(find.text('ここに答えを書く'), findsOneWidget, reason: '次のカードでは消す');
    await tester.pump(const Duration(seconds: 61));
  });

  testWidgets('右にスワイプすると「できた」で評価され、取り消すと覚え具合も戻る', (tester) async {
    await tester.runAsync(() => _putVintage(store));
    final cards = [
      for (final c in store.select(
          const CardRange(deck: 'vintage', by: 'page', from: 250, to: 250)))
        ('vintage', c),
    ];
    await tester.pumpWidget(
        MaterialApp(home: FlashcardSessionScreen(title: 'テスト', cards: cards)));
    await tester.pump();
    expect(find.text('Q 563'), findsOneWidget);
    expect(store.stateOf('vintage', 'vintage:563').reps, 0);

    // 答えを見る前でも、右へ飛ばすと「できた」。
    await tester.fling(
        find.byKey(const ValueKey('card-vintage:563-0')), const Offset(400, 0), 2000);
    await tester.pumpAndSettle();
    expect(store.stateOf('vintage', 'vintage:563').reps, 1);
    expect(store.stateOf('vintage', 'vintage:563').lapses, 0);
    expect(find.text('Q 564'), findsOneWidget);

    // 取り消すと、前のカードに戻り、覚え具合も答える前になる。
    await tester.tap(find.byKey(const ValueKey('undo-grade')));
    await tester.pumpAndSettle();
    expect(find.text('Q 563'), findsOneWidget);
    expect(store.stateOf('vintage', 'vintage:563').reps, 0);
    expect(store.stateOf('vintage', 'vintage:563').isNew, isTrue);

    // 左は「もう一度」。
    await tester.fling(
        find.byKey(const ValueKey('card-vintage:563-0')), const Offset(-400, 0), 2000);
    await tester.pumpAndSettle();
    expect(store.stateOf('vintage', 'vintage:563').lapses, 1);
    await tester.pump(const Duration(seconds: 61));
  });

  testWidgets('Apple Pencil: 握る=答え→もう一度握る=間違い、ダブルタップ=正解', (tester) async {
    await tester.runAsync(() => _putVintage(store));
    final cards = [
      for (final c in store.select(
          const CardRange(deck: 'vintage', by: 'page', from: 250, to: 250)))
        ('vintage', c),
    ];
    final pencil = PencilInputService.inMemory(pencilDetected: true);
    await tester.pumpWidget(Provider<PencilInputService>.value(
        value: pencil,
        child: MaterialApp(
            home: FlashcardSessionScreen(title: 'ペン', cards: cards))));
    await tester.pump();
    expect(find.textContaining('ペンを握る'), findsOneWidget);
    const squeeze = PencilInteractionEvent(
        gesture: PencilGesture.squeeze, preferredAction: 'showContextualPalette');
    const doubleTap = PencilInteractionEvent(
        gesture: PencilGesture.doubleTap, preferredAction: 'switchPrevious');

    // 握ると答えが出る(まだ評価しない)。
    pencil.debugEmit(squeeze);
    await tester.pumpAndSettle();
    expect(find.text('A 563'), findsOneWidget);
    expect(store.stateOf('vintage', 'vintage:563').reps, 0);

    // もう一度握ると「もう一度」(間違い)。
    pencil.debugEmit(squeeze);
    await tester.pumpAndSettle();
    expect(store.stateOf('vintage', 'vintage:563').lapses, 1);
    expect(find.text('Q 564'), findsOneWidget);

    // 答えを見てからダブルタップで正解。
    pencil.debugEmit(squeeze);
    await tester.pumpAndSettle();
    pencil.debugEmit(doubleTap);
    await tester.pumpAndSettle();
    expect(store.stateOf('vintage', 'vintage:564').reps, 1);
    expect(store.stateOf('vintage', 'vintage:564').lapses, 0);

    // 答えを見る前のダブルタップも正解(右スワイプと同じ)。
    expect(find.text('Q p250-1'), findsOneWidget);
    pencil.debugEmit(doubleTap);
    await tester.pumpAndSettle();
    expect(store.stateOf('vintage', 'vintage:p250-1').reps, 1);

    // 設定で「何もしない」にしてあるときは何もしない。
    pencil.debugEmit(const PencilInteractionEvent(
        gesture: PencilGesture.squeeze, preferredAction: 'ignore'));
    await tester.pumpAndSettle();
    expect(find.text('A 565'), findsNothing);
    await tester.pump(const Duration(seconds: 61));
  });
}
