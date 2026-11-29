import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/assignment_service.dart';

void main() {
  group('キーボードで答える問題', () {
    Assignment make(String kind, String subject, String md,
            {String problemKey = '', Map<String, dynamic>? content}) =>
        Assignment(
          recordId: 'r',
          assignmentId: 'a',
          kind: kind,
          subject: subject,
          title: '$subject の問題',
          problemKey: problemKey,
          content: content ?? {'problems_markdown': md},
        );

    test('構文の問題は「## 」の見出しごとに入力欄を分ける', () {
      final a = make('daily', '英語',
          '# 構文150\n\nやり方の説明\n\n## 問1 【051】空所補充\nI had ___.\n\n## 問2 【052】英作文\n日本語: 私は…');
      expect(a.keyboardSuited, isTrue);
      expect([for (final i in a.typedItems) i.no],
          ['問1 【051】空所補充', '問2 【052】英作文']);
      expect(a.typedItems.first.prompt, contains('I had'));
      expect(a.typedIntro, contains('やり方の説明'));
    });

    test('解答に無い見出し(長文の本文)は題にせず、下の問題の前に付ける', () {
      final a = make('diagnostic', '英語', '', content: {
        'problems_markdown':
            '## 問1 【語彙】\nA ( ).\n\n## 長文1 【内容一致】\nLong passage.\n\n## 問2 【内容一致】\nWhy?',
        'answers_markdown': '## 問1 【語彙】\n正解: 2\n\n## 問2 【内容一致】\n正解: 3',
      });
      expect([for (final i in a.typedItems) i.no], ['問1 【語彙】', '問2 【内容一致】']);
      expect(a.typedItems[1].prompt, contains('Long passage.'));
      expect(a.kindLabel, '実力診断');
    });

    test('見出しが無い問題は全体で1つの入力欄', () {
      final a = make('daily', '世界史', '1. ローマ帝国を東西に分けた皇帝は？\n2. …');
      expect(a.typedItems.length, 1);
      expect(a.typedItems.first.no, '答え');
    });

    test('数学・理科・本のPDF・数学を含む復習ノートは手書きのまま', () {
      expect(make('daily', '数学', '## (1) 解け').typedItems, isEmpty);
      expect(make('daily', '化学', '## 問1 計算').typedItems, isEmpty);
      expect(
          make('quiz_prep', '英語', '', problemKey: 'p.pdf').typedItems, isEmpty);
      expect(
          make('review', '復習', '## 1.（数学・三角関数）\n解け\n## 2.（英語・語法）\n選べ')
              .typedItems,
          isEmpty);
      expect(make('review', '復習', '## 1.（英語・語法）\n選べ').typedItems.length, 1);
    });

    test('英文和訳は英文が題になる', () {
      final a = make('translation', '英語', '', content: {
        'problems_markdown': '## (1)\nI like it.',
        'items': [
          {'no': '(1)', 'en': 'I like it.'}
        ],
      });
      expect(a.typedItems.single.prompt, 'I like it.');
    });

    test('英語の演習は型・語数・出どころを読み、模範解答は読まない', () {
      final a = make('english', '英語', '', content: {
        'items': [
          {
            'no': '(1) 英作文',
            'type': 'free',
            'prompt': 'Write about school.',
            'words': 80,
            'model': 'secret model',
            'points': ['p'],
            'note': '2023 阪大外国語 第4問',
          },
          {'no': '(2) 和文英訳', 'type': 'ja2en', 'prompt': '私は本を読む。'},
          {'no': '(3) 英文和訳', 'type': 'en2ja', 'prompt': 'I like it.'},
        ],
      });
      expect(a.kindLabel, '英語の演習');
      expect(a.englishItems.length, 3);
      expect(a.englishItems[0].type, 'free');
      expect(a.englishItems[0].words, 80);
      expect(a.englishItems[0].note, '2023 阪大外国語 第4問');
      expect(a.englishItems[1].words, isNull);
      expect(a.keyboardSuited, isTrue);
      expect([for (final i in a.typedItems) i.no],
          ['(1) 英作文', '(2) 和文英訳', '(3) 英文和訳']);
      expect(a.typedItems[1].prompt, '私は本を読む。');
      expect(a.typedIntro, isEmpty);
      // 他の kind の items は英語の演習として読まない。
      expect(
          make('translation', '英語', '', content: {
            'items': [
              {'no': '(1)', 'en': 'x', 'prompt': 'y'}
            ],
          }).englishItems,
          isEmpty);
    });
  });

  test('PocketBaseの行を問題として読む(契約 SERVER.md 3.1)', () {
    final a = Assignment.fromRecord({
      'id': 'abc123def456ghi',
      'assignment_id': '2026-10-05_eigo_quiz',
      'kind': 'quiz_prep',
      'subject': '英語',
      'title': '',
      'for_date': '2026-10-04',
      'due': '2026-10-05',
      'source': {
        'ranges': ['ターゲット1900 1151-1250'],
        'books': ['GE Vintage p.250-265'],
      },
      'status': 'graded',
      'problem_key': 'assignments/2026-10-05_eigo_quiz/problems.pdf',
      'answer_key': 'assignments/2026-10-05_eigo_quiz/answers.pdf',
      'note_id': 'n1',
      'answer_keys': ['assignments/x/submit-1/p01.png'],
      'result': {
        'score': 8,
        'total': 10,
        'items': [
          {'no': 1, 'correct': true, 'tag': '語彙', 'comment': ''},
        ],
        'weak_tags': ['語法'],
      },
    })!;

    expect(a.recordId, 'abc123def456ghi');
    expect(a.displayTitle, '英語 小テスト対策');
    expect(a.rangeText, 'ターゲット1900 1151-1250、GE Vintage p.250-265');
    expect(a.score, 8);
    expect(a.total, 10);
    expect(a.weakTags, ['語法']);
    expect(a.answerKeys, ['assignments/x/submit-1/p01.png']);
    expect(a.todo, isFalse);

    // キャッシュに書いて読み戻しても同じ。
    final back = Assignment.fromRecord(a.toRecord())!;
    expect(back.score, 8);
    expect(back.noteId, 'n1');
    expect(back.source['books'], ['GE Vintage p.250-265']);
  });

  test('消された行・IDのない行は読まない。空の結果は未採点扱い', () {
    expect(
        Assignment.fromRecord({'assignment_id': 'x', 'deleted': true}), isNull);
    expect(Assignment.fromRecord({'title': 'idなし'}), isNull);
    final a = Assignment.fromRecord(
        {'id': 'r', 'assignment_id': 'x', 'result': {}, 'status': ''})!;
    expect(a.result, isNull);
    expect(a.status, 'new');
    expect(a.todo, isTrue);
  });

  test('提出画像のkeyは提出ごとに変わり、ページ順に並ぶ', () {
    expect(
      AssignmentService.submissionKey('2026-10-05_eigo_quiz', 1700, 0),
      'assignments/2026-10-05_eigo_quiz/submit-1700/p01.png',
    );
    expect(
      AssignmentService.submissionKey('a', 1701, 11),
      'assignments/a/submit-1701/p12.png',
    );
  });

  test('自分で採点する問題(コネクト)は self_grade を読み、確認後は「解答確認済み」', () {
    final a = Assignment.fromRecord({
      'id': 'r1',
      'assignment_id': 'connect_2026-10-15_II_280-305_1of1',
      'kind': 'quiz_prep',
      'status': 'graded',
      'problem_key': 'assignments/x/problems.pdf',
      'answer_key': 'assignments/x/answers.pdf',
      'content': {'self_grade': true},
    })!;
    expect(a.selfGrade, isTrue);
    expect(a.hasAnswers, isTrue);
    expect(a.statusLabel, '解答確認済み');
    final b =
        Assignment.fromRecord({'assignment_id': 'x', 'status': 'graded'})!;
    expect(b.selfGrade, isFalse);
    expect(b.statusLabel, '採点済み');
  });
}
