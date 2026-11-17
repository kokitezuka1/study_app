import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/notebook_template.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/library_provider.dart';
import 'package:study_app/widgets/new_note_sheet.dart';

class _Repo extends StudyRepository {
  _Repo(this.docs);
  final List<StudyDocument> docs;
  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(docs);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
}

StudyDocument _doc(String title, {bool trashed = false}) => StudyDocument(
      id: title,
      title: title,
      subject: '',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      trashedAt: trashed ? DateTime.now() : null,
      pages: const [],
    );

void main() {
  test('既定の題名は重ならない(「ノート 11/17 (2)」)', () async {
    final lib = LibraryProvider(
        _Repo([_doc('ノート 11/17'), _doc('ノート 11/17 (2)', trashed: true)]));
    await pumpEventQueue();
    expect(lib.uniqueTitle('ノート 11/18'), 'ノート 11/18');
    expect(lib.uniqueTitle('ノート 11/17'), 'ノート 11/17 (3)');
  });

  test('用紙は縦横を入れ替えられる', () {
    final (w, h) = NotePaper.a4.pixels();
    expect(h, greaterThan(w));
    final (lw, lh) = NotePaper.a4.pixels(landscape: true);
    expect((lw, lh), (h, w));
  });

  testWidgets('1つのフォームで題名・紙・フォルダを決め、「作成」で返す', (tester) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    NewNoteSpec? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await showNewNoteForm(
            context,
            initialTitle: 'ノート 11/17',
            folders: const ['英語', '英語/文法'],
            initialFolder: '英語',
          ),
          child: const Text('開く'),
        ),
      ),
    ));
    await tester.tap(find.text('開く'));
    await tester.pumpAndSettle();
    expect(find.text('新しいノート'), findsOneWidget);
    expect(find.text('作成'), findsOneWidget);
    // 題名は既定値が入っていて、直せる。
    await tester.enterText(
        find.byKey(const ValueKey('new-note-title')), '単語テスト');
    await tester.tap(find.text('方眼（メッシュ）'));
    await tester.tap(find.text('横'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('new-note-create')));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.title, '単語テスト');
    expect(result!.folder, '英語', reason: '開いているフォルダが初期値');
    expect(result!.template.style, NotebookPageStyle.grid);
    expect(result!.landscape, isTrue);
  });
}
