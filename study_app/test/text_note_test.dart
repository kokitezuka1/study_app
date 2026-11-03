import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/pdf_export_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/page_content_thumbnail.dart';
import 'package:study_app/widgets/selection_frame.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}

  @override
  Uint8List? imageBytes(String key) => null;

  @override
  Future<Uint8List?> ensureImageBytes(String key) async => null;

  @override
  Future<ui.Image> uiImage(String key) async {
    final bytes = image.encodePng(image.Image(width: 30, height: 20));
    final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
    return (await codec.getNextFrame()).image;
  }
}

StudyDocument _doc(List<TextNote> notes) {
  final now = DateTime(2026, 11, 4);
  return StudyDocument(
    id: 'doc',
    title: 'ノート',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(
        id: 'page',
        imageKey: 'k',
        imageWidth: 300,
        imageHeight: 200,
        textNotes: notes,
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TextNote の保存', () {
    test('書式・回転・箱のスタイルがJSONで往復する', () {
      final note = TextNote(
        id: 't',
        rect: const Rect.fromLTWH(10, 20, 100, 30),
        text: 'abc',
        color: 0xFFD93025,
        fontSize: 22,
        rotation: 45,
        bold: true,
        italic: true,
        underline: true,
        align: 2,
        boxStyle: 2,
        boxColor: 0xFFBBDEFB,
      );
      final back = TextNote.fromJson(note.toJson());
      expect(back.rotation, 45);
      expect(back.bold, isTrue);
      expect(back.italic, isTrue);
      expect(back.underline, isTrue);
      expect(back.align, 2);
      expect(back.boxStyle, 2);
      expect(back.boxColor, 0xFFBBDEFB);
      expect(back.rect, note.rect);
      expect(back.fontSize, 22);
    });

    test('古いデータ(書式のキーが無い)も既定値で読める。既定のままなら書式のキーは書かない', () {
      final old = TextNote.fromJson({
        'id': 'o',
        'rect': [1, 2, 3, 4],
        'text': 'x',
        'color': 0xFF202124,
        'fs': 24,
      });
      expect(old.rotation, 0);
      expect(old.bold, isFalse);
      expect(old.align, 0);
      expect(old.boxStyle, 0);
      expect(old.toJson().keys,
          unorderedEquals(['id', 'rect', 'text', 'color', 'fs']));
    });

    test('回した箱の当たり判定は回転を戻した座標で行う', () {
      final note = TextNote(
        id: 't',
        rect: const Rect.fromLTWH(60, 50, 100, 40),
        text: 'abc',
        color: 0,
        fontSize: 20,
        rotation: 90,
      );
      // 中心 (110, 70)。90°回すと縦 100 横 40。
      expect(note.contains(const Offset(110, 115)), isTrue);
      expect(note.contains(const Offset(155, 70)), isFalse);
    });
  });

  group('DocumentController', () {
    test('投げ縄の変換でテキストも回り、undo 1回で戻る', () {
      final note = TextNote(
        id: 't',
        rect: const Rect.fromLTWH(80, 120, 60, 20),
        text: 'abc',
        color: 0,
        fontSize: 20,
      );
      final doc = _doc([note]);
      final ctrl = DocumentController(_Repository(), doc);
      addTearDown(ctrl.dispose);
      final page = doc.pages.single;
      final bounds = SelectionSet(texts: [note]).bounds()!;
      ctrl.transformSelection(
        page,
        SelectionSet(texts: [note]),
        FrameGeometry(bounds),
        FrameGeometry(bounds, 90),
      );
      expect(note.rotation, 90);
      expect(note.rect.center.dx, closeTo(110, 0.01));
      ctrl.undo();
      expect(note.rotation, 0);
      expect(note.rect, const Rect.fromLTWH(80, 120, 60, 20));
    });

    test('書式の変更は1回の undo で戻り、複製でも書式が残る', () {
      final note = TextNote(
        id: 't',
        rect: const Rect.fromLTWH(10, 10, 80, 20),
        text: 'abc',
        color: 0xFF202124,
        fontSize: 20,
      );
      final doc = _doc([note]);
      final ctrl = DocumentController(_Repository(), doc);
      addTearDown(ctrl.dispose);
      final page = doc.pages.single;
      ctrl.setTextNoteFormat(note, bold: true, align: 1, boxStyle: 1);
      expect([note.bold, note.align, note.boxStyle], [true, 1, 1]);
      final copy = ctrl.duplicateSelection(page, SelectionSet(texts: [note]));
      final dup = copy.texts.single;
      expect([dup.bold, dup.align, dup.boxStyle], [true, 1, 1]);
      ctrl.undo();
      ctrl.undo();
      expect([note.bold, note.align, note.boxStyle], [false, 0, 0]);
    });

    test('既定の書式は保存先に残り、新しい箱に使われる', () async {
      final dir = await Directory.systemTemp.createTemp('text_defaults');
      Hive.init(dir.path);
      await Hive.openBox<dynamic>('settings');
      addTearDown(() async {
        await Hive.close()
            .timeout(const Duration(seconds: 2), onTimeout: () => const []);
        await dir.delete(recursive: true);
      });
      final note = TextNote(
        id: 't',
        rect: const Rect.fromLTWH(10, 10, 80, 20),
        text: 'abc',
        color: 0xFFD93025,
        fontSize: 300 * 0.028 * 2,
        bold: true,
        align: 1,
        boxStyle: 2,
        boxColor: 0xFFC8E6C9,
      );
      final doc = _doc([note]);
      final first = DocumentController(_Repository(), doc);
      first.saveTextDefaults(doc.pages.single, note);
      first.dispose();

      // 別のコントローラー(アプリを開き直したのと同じ)でも使われる。
      final second = DocumentController(_Repository(), _doc([]));
      addTearDown(second.dispose);
      final page = second.currentPage;
      final added = second.addTextNote(page, const Rect.fromLTWH(0, 0, 50, 20));
      expect(added.color, 0xFFD93025);
      expect(added.bold, isTrue);
      expect(added.align, 1);
      expect(added.boxStyle, 2);
      expect(added.boxColor, 0xFFC8E6C9);
      expect(
          added.fontSize, closeTo(second.textFontSize(page) * 36 / 18, 0.01));
    });
  });

  group('書き出しと一覧', () {
    TextNote styled() => TextNote(
          id: 't',
          rect: const Rect.fromLTWH(20, 30, 120, 40),
          text: 'あいう',
          color: 0xFF202124,
          fontSize: 14,
          rotation: 30,
          bold: true,
          underline: true,
          align: 1,
          boxStyle: 1,
          boxColor: 0xFFFFF59D,
        );

    testWidgets('PDFに書き出せる(回転・太字・揃え・背景つき)', (tester) async {
      final doc = _doc([styled()]);
      final bytes = await tester
          .runAsync(() => PdfExportService().buildPdf(doc, _Repository()));
      expect(bytes, isNotNull);
      expect(String.fromCharCodes(bytes!.take(4)), '%PDF');
    });

    testWidgets('サムネイルでも、回転・背景色・揃えが反映される', (tester) async {
      final doc = _doc([styled()]);
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: 200,
            child: PageContentThumbnail(
              repository: _Repository(),
              page: doc.pages.single,
            ),
          ),
        ),
      ));
      await tester.pump();
      final text = tester.widget<Text>(find.text('あいう'));
      expect(text.textAlign, TextAlign.center);
      expect(text.style!.fontWeight, FontWeight.w700);
      expect(text.style!.decoration, TextDecoration.underline);
      final rotate = tester.widget<Transform>(find.descendant(
          of: find.byKey(const ValueKey('thumbnail-text-note-t')),
          matching: find.byType(Transform)));
      expect(rotate.transform.getRotation().entry(0, 1), isNot(0));
    });
  });
}
