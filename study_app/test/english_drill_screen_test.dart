import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/assignment_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/screens/assignments_screen.dart';
import 'package:study_app/screens/typed_answer_screen.dart';

Assignment _english() => Assignment(
      recordId: 'r',
      assignmentId: 'english-20261130',
      kind: 'english',
      subject: '英語',
      title: '英語の演習 11/30',
      status: 'in_progress',
      content: {
        'items': [
          {
            'no': '(1) 英作文',
            'type': 'free',
            'prompt': 'Write about school life.',
            'words': 80,
            'note': '2023 阪大外国語 第4問',
          },
          {'no': '(2) 和文英訳', 'type': 'ja2en', 'prompt': '私は本を読む。'},
          {'no': '(3) 英文和訳', 'type': 'en2ja', 'prompt': 'I like it.'},
        ],
      },
    );

void main() {
  testWidgets('英語の演習: 型の名前・やり方・語数・出どころが出て、つづりの指摘が切れている', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      Provider<StudyRepository>.value(
        value: StudyRepository(),
        child: MaterialApp(home: TypedAnswerScreen(assignment: _english())),
      ),
    );
    await tester.pump();
    expect(find.textContaining('英作文'), findsWidgets);
    expect(find.text('英語で約80語で書いてください'), findsOneWidget);
    expect(find.text('英語に訳してください'), findsOneWidget);
    expect(find.text('日本語に訳してください'), findsOneWidget);
    expect(find.text('2023 阪大外国語 第4問'), findsOneWidget);
    expect(find.text('0 / 80語'), findsOneWidget);
    expect(find.text('0語'), findsOneWidget); // 和文英訳
    expect(find.text('英文を入力'), findsNWidgets(2));
    expect(find.text('訳を入力'), findsOneWidget);
    // 英文和訳には語数を出さない: 語数の表示は2つだけ。
    expect(find.byKey(const ValueKey('typed-count-(3) 英文和訳')), findsNothing);

    await tester.enterText(
        find.byKey(const ValueKey('typed-(1) 英作文')), 'I recieve a letter.');
    await tester.pump();
    expect(find.text('4 / 80語'), findsOneWidget);

    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(fields.length, 3);
    for (final f in fields) {
      expect(f.autocorrect, isFalse);
      expect(f.enableSuggestions, isFalse);
      expect(f.spellCheckConfiguration?.spellCheckService, isNull);
      expect(f.smartDashesType, SmartDashesType.disabled);
      expect(f.smartQuotesType, SmartQuotesType.disabled);
    }
  });

  testWidgets('採点結果: 直した答え・模範解答・講評・ミス・つづりが出る', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: EnglishItemResult(item: {
            'no': '(1) 英作文',
            'grade': 'C',
            'points': 6,
            'corrected': 'I receive a letter.',
            'model': 'I got a letter.',
            'review': '冠詞に注意。',
            'errors': ['冠詞'],
            'mistakes': [
              {
                'kind': 'spelling',
                'wrong': 'recieve',
                'right': 'receive',
                'note': 'ei/ie'
              }
            ],
            'spelling': [
              {'wrong': 'recieve', 'right': 'receive', 'meaning': '受け取る'}
            ],
          }),
        ),
      ),
    ));
    expect(find.text('C  6点'), findsOneWidget);
    expect(find.text('I receive a letter.'), findsOneWidget);
    expect(find.text('I got a letter.'), findsOneWidget);
    expect(find.text('冠詞に注意。'), findsOneWidget);
    expect(find.text('× recieve → ○ receive(ei/ie)'), findsOneWidget);
    expect(find.text('つづり(カードに入れました)'), findsOneWidget);
    expect(find.text('receive'), findsOneWidget);
  });
}
