import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/search_screen.dart';
import 'package:study_app/state/document_controller.dart';

/// 他の端末の変更を流せ、Hive の代わりに最新のノートを返すテスト用リポジトリ。
class _Repo extends StudyRepository {
  final StreamController<String> remote = StreamController<String>.broadcast();
  StudyDocument? stored;
  final List<StudyDocument> saved = [];

  @override
  Stream<String> get remoteDocumentChanges => remote.stream;

  @override
  StudyDocument? documentById(String id) => stored;

  // 開いているノートへの反映は、Hive の最新の JSON を読むので、Hive の代わりに返す。
  @override
  Map<String, dynamic>? localDocumentJson(String id) => stored?.toJson();

  @override
  Future<void> save(StudyDocument doc) async {
    saved.add(StudyDocument.fromJson(
        (jsonDecode(jsonEncode(doc.toJson())) as Map).cast<String, dynamic>()));
    stored = saved.last;
  }
}

StudyDocument _doc() => StudyDocument(
      id: 'doc',
      title: 't',
      subject: '',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      pages: [
        StudyPage(
            id: 'page', imageKey: 'img', imageWidth: 1000, imageHeight: 1400),
      ],
    );

DocumentController _controller(_Repo repo, StudyDocument doc) =>
    DocumentController(repo, doc, pencilInput: PencilInputService.inMemory());

void main() {
  group('テキストボックスの入力中', () {
    testWidgets('他の端末の変更が届いても、入力中の文字は消えず、箱もつなぎ直される', (tester) async {
      {
        final repo = _Repo();
        final doc = _doc();
        final ctrl = _controller(repo, doc);
        final page = doc.pages.first;
        final note =
            ctrl.addTextNote(page, const Rect.fromLTWH(10, 10, 200, 40));
        ctrl.beginTextEdit(note, isNew: true);
        ctrl.markTextEdited(note, 'こんにちは');

        // 他の端末の変更が届く(Hive の最新には、まだ打った文字がない)。
        repo.stored = _doc();
        repo.remote.add('doc');
        await tester.pump(const Duration(seconds: 1));
        expect(page.textNotes.single, same(note), reason: '入力中は入れ替えない');
        expect(page.textNotes.single.text, 'こんにちは');

        // 入力が止まっても、確定するまでは入れ替えない。
        await tester.pump(const Duration(seconds: 10));
        expect(doc.pages.first.textNotes.single, same(note));
        expect(ctrl.editingTextNoteId, note.id);

        // 確定すると保存され、そのあと入れ替わっても文字は残る。
        ctrl.endTextEdit(page, note, 'こんにちは');
        await ctrl.flush();
        expect(repo.saved, isNotEmpty);
        await tester.pump(const Duration(seconds: 5));
        final after = doc.pages.first.textNotes;
        expect(after, hasLength(1));
        expect(after.single.text, 'こんにちは');
        expect(after.single.id, note.id);
        ctrl.dispose();
      }
    });

    testWidgets('打った文字は、確定前でも保存される(裏に回す・強制終了で失われない)', (tester) async {
      {
        final repo = _Repo();
        final doc = _doc();
        final ctrl = _controller(repo, doc);
        final note = ctrl.addTextNote(
            doc.pages.first, const Rect.fromLTWH(10, 10, 200, 40));
        ctrl.beginTextEdit(note, isNew: true);
        ctrl.markTextEdited(note, '途中');
        await ctrl.flush();
        expect(repo.saved.last.pages.first.textNotes.single.text, '途中');
        ctrl.dispose();
      }
    });

    test('新しい箱に文字を打って元に戻すと、まず文字が戻り、もう一度で箱が消える', () {
      final repo = _Repo();
      final doc = _doc();
      final ctrl = _controller(repo, doc);
      final page = doc.pages.first;
      final note = ctrl.addTextNote(page, const Rect.fromLTWH(10, 10, 200, 40));
      ctrl.beginTextEdit(note, isNew: true);
      ctrl.markTextEdited(note, 'あいう');
      ctrl.endTextEdit(page, note, 'あいう');
      expect(page.textNotes.single.text, 'あいう');

      ctrl.undo();
      expect(page.textNotes, hasLength(1), reason: '1回目は文字だけが戻る');
      expect(page.textNotes.single.text, '');

      ctrl.undo();
      expect(page.textNotes, isEmpty, reason: '2回目で箱が消える');

      ctrl.redo();
      expect(page.textNotes, hasLength(1));
      ctrl.dispose();
    });

    test('入力中に元に戻すと、打った文字が1手として戻り、入力は続く', () {
      final repo = _Repo();
      final doc = _doc();
      final ctrl = _controller(repo, doc);
      final page = doc.pages.first;
      final note = ctrl.addTextNote(page, const Rect.fromLTWH(10, 10, 200, 40));
      ctrl.beginTextEdit(note, isNew: true);
      ctrl.textEditCheckpoint = () => ctrl.checkpointTextEdit(note, 'abc');
      ctrl.markTextEdited(note, 'abc');
      expect(ctrl.canUndo, isTrue);

      ctrl.undo();
      expect(page.textNotes.single.text, '', reason: '打った文字だけが戻る');
      expect(ctrl.editingTextNoteId, note.id, reason: '入力は続く');
      ctrl.dispose();
    });

    test('新しい箱を空のまま閉じると、箱も取り消しの履歴も残さない', () {
      final repo = _Repo();
      final doc = _doc();
      final ctrl = _controller(repo, doc);
      final page = doc.pages.first;
      final note = ctrl.addTextNote(page, const Rect.fromLTWH(10, 10, 200, 40));
      ctrl.beginTextEdit(note, isNew: true);
      ctrl.endTextEdit(page, note, '  ');
      expect(page.textNotes, isEmpty);
      expect(ctrl.canUndo, isFalse);
      ctrl.dispose();
    });

    test('古いデータ(editedAtなし)も読め、editedAtは保存される', () {
      final old = TextNote.fromJson({
        'id': 't',
        'rect': [0, 0, 10, 10],
        'text': 'x',
        'color': 1,
        'fs': 20,
      });
      expect(old.editedAt, 0);
      expect(old.toJson().containsKey('ed'), isFalse);
      old.editedAt = 123;
      expect(TextNote.fromJson(old.toJson()).editedAt, 123);
    });
  });

  group('検索画面の文字の取り込み', () {
    test('保存の直前にノートを読み直し、文字の欄だけを書き込む(その間の手書きを消さない)', () async {
      final repo = _Repo();
      // 認識を始めたときの古いノート。
      final stale = _doc();
      // 認識している間に、ノート側で線が足された。
      final latest = _doc();
      latest.pages.first.strokes.add(Stroke(
        id: 's',
        color: 0xFF000000,
        width: 4,
        isMarker: false,
        points: [const Offset(1, 1)],
      ));
      repo.stored = latest;

      await saveIndexedText(repo, stale.id,
          handwritten: {'page': '手書きの文字'}, extracted: {'page': '抽出'});

      final written = repo.saved.single.pages.first;
      expect(written.strokes, hasLength(1), reason: '最新の線が残る');
      expect(written.handwrittenText, '手書きの文字');
      expect(written.extractedText, '抽出');
    });

    test('ノートが消えていたら何も書かない', () async {
      final repo = _Repo();
      await saveIndexedText(repo, 'gone', handwritten: {'page': 'x'});
      expect(repo.saved, isEmpty);
    });
  });
}
