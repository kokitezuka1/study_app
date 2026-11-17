import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/search_screen.dart';
import 'package:study_app/state/library_provider.dart';

class _Repo extends StudyRepository {
  _Repo(this.docs);
  final List<StudyDocument> docs;
  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(docs);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
}

StudyPage _page(String id,
        {String? text, List<TextNote>? notes, String? template}) =>
    StudyPage(
      id: id,
      imageKey: 'k$id',
      imageWidth: 10,
      imageHeight: 10,
      extractedText: text,
      textNotes: notes,
    )..backgroundTemplateStyle = template;

void main() {
  test('白紙・罫線のテンプレートとフリーボードは「未取り込み」に数えない', () {
    expect(needsTextImport(_page('a')), isTrue);
    expect(needsTextImport(_page('b', template: 'ruled')), isFalse);
    expect(needsTextImport(_page('c')..infiniteBoard = true), isFalse);
    expect(needsTextImport(_page('d', text: '')), isFalse);
  });

  test('ライブラリの検索欄は、題名・教科・フォルダ・本文・テキストボックスのどれでも見つける', () {
    final doc = StudyDocument(
      id: 'n',
      title: '英語',
      subject: '',
      group: '理科',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      pages: [
        _page('p1', text: 'Mitochondria', notes: [
          TextNote(
              id: 't',
              rect: const Rect.fromLTWH(0, 0, 50, 20),
              text: 'ribosome',
              color: 0xFF000000,
              fontSize: 16)
        ])
      ],
    );
    expect(noteMatchesQuery(doc, '英'), isTrue);
    expect(noteMatchesQuery(doc, '理科'), isTrue);
    expect(noteMatchesQuery(doc, 'mitochon'), isTrue);
    expect(noteMatchesQuery(doc, 'ribo'), isTrue);
    expect(noteMatchesQuery(doc, 'xyz'), isFalse);
  });

  testWidgets('打ち込んだテキストボックスも検索でき、大文字小文字は区別しない', (tester) async {
    final doc = StudyDocument(
      id: 'n',
      title: '英語',
      subject: '',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      pages: [
        _page('p1', template: 'blank', notes: [
          TextNote(
              id: 't',
              rect: const Rect.fromLTWH(0, 0, 50, 20),
              text: 'Photosynthesis is key',
              color: 0xFF000000,
              fontSize: 16)
        ])
      ],
    );
    final lib = LibraryProvider(_Repo([doc]));
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: _Repo([doc])),
        ChangeNotifierProvider<LibraryProvider>.value(value: lib),
      ],
      child: const MaterialApp(home: SearchScreen()),
    ));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'PHOTOSYN');
    await tester.pump();
    expect(find.textContaining('Photosynthesis', findRichText: true),
        findsOneWidget);
    // テンプレートのページしかないので、未取り込みの案内は出ない。
    expect(find.text('テキストを取り込む'), findsNothing);
  });

  testWidgets('広い画面でも、検索の中身は読みやすい幅(760pt)に収まる', (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final lib = LibraryProvider(_Repo([]));
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: _Repo([])),
        ChangeNotifierProvider<LibraryProvider>.value(value: lib),
      ],
      child: const MaterialApp(home: SearchScreen()),
    ));
    await tester.pump();
    expect(tester.getSize(find.byType(TextField).first).width,
        lessThanOrEqualTo(760));
  });
}
