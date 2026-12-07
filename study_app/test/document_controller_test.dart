import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/notebook_template.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/state/note_clipboard.dart';
import 'package:study_app/widgets/selection_frame.dart';

class _RecordingRepository extends StudyRepository {
  int saveCount = 0;
  int activeSaves = 0;
  int maxActiveSaves = 0;
  final List<Map<String, dynamic>> snapshots = [];
  Completer<void>? firstSaveGate;
  int savedImageCount = 0;

  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async {
    savedImageCount++;
    return 'saved-image-$savedImageCount';
  }

  @override
  Future<void> save(StudyDocument doc) async {
    saveCount++;
    activeSaves++;
    if (activeSaves > maxActiveSaves) maxActiveSaves = activeSaves;
    snapshots.add(doc.toJson());
    if (saveCount == 1 && firstSaveGate != null) {
      await firstSaveGate!.future;
    }
    activeSaves--;
  }
}

StudyDocument _document() {
  final now = DateTime(2026, 1, 1);
  return StudyDocument(
    id: 'document',
    title: 'test',
    subject: 'test',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(
        id: 'page',
        imageKey: 'image',
        imageWidth: 1000,
        imageHeight: 1400,
      ),
    ],
  );
}

Stroke _stroke(int index) => Stroke(
      id: 'stroke-$index',
      color: 0xFF000000,
      width: 4,
      isMarker: false,
      points: [Offset(index.toDouble(), index.toDouble())],
    );

void main() {
  test('単語マーカーの位置をJSONへ保存して復元できる', () {
    final entry = VocabularyEntry(
      id: 'word',
      word: 'photosynthesis',
      pageId: 'page',
      sourceRect: const Rect.fromLTWH(12.25, 34.5, 90.75, 22.5),
      createdAt: DateTime(2026, 7, 21),
    );

    final restored = VocabularyEntry.fromJson(entry.toJson());

    expect(restored.sourceRect, const Rect.fromLTWH(12.25, 34.5, 90.75, 22.5));
    expect(restored.pageId, 'page');
  });

  test('Pencil操作で消しゴムと直前のツールを往復できる', () {
    final controller = DocumentController(_RecordingRepository(), _document());

    expect(controller.tool, EditorTool.pen);
    controller.toggleEraserTool();
    expect(controller.tool, EditorTool.eraser);
    controller.toggleEraserTool();
    expect(controller.tool, EditorTool.pen);

    controller.setTool(EditorTool.shape);
    controller.setTool(EditorTool.lasso);
    controller.switchToPreviousTool();
    expect(controller.tool, EditorTool.shape);
    controller.switchToPreviousTool();
    expect(controller.tool, EditorTool.lasso);

    // 外したペンの仲間(蛍光ペン・鉛筆・万年筆・レーザー)には、Pencilでも切り替わらない。
    for (final removed in DocumentController.removedTools) {
      controller.setTool(removed);
      controller.setTool(EditorTool.lasso);
      controller.switchToPreviousTool();
      expect(controller.tool, EditorTool.pen, reason: removed.name);
    }

    controller.dispose();
  });

  test('ページごとの拡張率を変更し、undoで戻せる', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;

    expect(page.freeboardExpansion, 0);
    controller.setFreeboardExpansion(page, 0.35);
    expect(page.freeboardExpansion, 0.35);
    controller.undo();
    expect(page.freeboardExpansion, 0);

    await controller.flush();
    controller.dispose();
  });

  test('切り取り後の画像へ差し替え、undoで元画像へ戻せる', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final note = ImageNote(
      id: 'image-note',
      rect: const Rect.fromLTWH(10, 10, 200, 100),
      imageKey: 'original-image',
    );
    document.pages.single.imageNotes.add(note);

    await controller.replaceImageNoteImage(note, Uint8List.fromList([1, 2]));
    expect(note.imageKey, 'saved-image-1');
    controller.undo();
    expect(note.imageKey, 'original-image');

    await controller.flush();
    controller.dispose();
  });

  test('Pencil使用中は全描画ツールの指入力だけを除外する', () {
    final repository = _RecordingRepository();
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      repository,
      _document(),
      pencilInput: pencilInput,
    );

    for (final tool in const [
      EditorTool.pen,
      EditorTool.pencil,
      EditorTool.fountainPen,
      EditorTool.marker,
      EditorTool.eraser,
      EditorTool.lasso,
      EditorTool.shape,
      EditorTool.ruler,
    ]) {
      controller.setTool(tool);
      expect(
        controller.shouldRejectPointer(PointerDeviceKind.touch),
        isTrue,
        reason: '${tool.name}で指の編集操作を通さない',
      );
      expect(
        controller.shouldRejectPointer(PointerDeviceKind.stylus),
        isFalse,
        reason: '${tool.name}でApple Pencilは常に使える',
      );
    }

    for (final tool in const [
      EditorTool.view,
      EditorTool.text,
      EditorTool.image,
      EditorTool.sticker,
      EditorTool.question,
    ]) {
      controller.setTool(tool);
      expect(
        controller.shouldRejectPointer(PointerDeviceKind.touch),
        isFalse,
        reason: '${tool.name}のタップ操作は指でも使える',
      );
    }

    controller.dispose();
  });

  test('短時間の連続編集を1回の保存へまとめる', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;

    controller.addStroke(page, _stroke(1));
    controller.addStroke(page, _stroke(2));
    controller.addStroke(page, _stroke(3));
    await controller.flush();

    expect(repository.saveCount, 1);
    expect(repository.snapshots.single['pages'][0]['strokes'], hasLength(3));
    controller.dispose();
  });

  test('投げ縄の拡大・回転・色変更をundoできる', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;
    final stroke = Stroke(
      id: 'shape',
      color: 0xFF000000,
      width: 4,
      isMarker: false,
      points: const [Offset(0, 0), Offset(10, 0)],
      shape: StrokeShape.line,
    );
    page.strokes.add(stroke);
    page.handwrittenText = 'indexed';

    controller.transformStrokes(
      page,
      [stroke],
      scale: 2,
      rotationDegrees: 90,
    );
    expect(stroke.points.first.dx, closeTo(5, 0.001));
    expect(stroke.points.first.dy, closeTo(-10, 0.001));
    expect(stroke.points.last.dx, closeTo(5, 0.001));
    expect(stroke.points.last.dy, closeTo(10, 0.001));
    expect(stroke.width, 8);
    expect(page.handwrittenText, isNull);

    controller.undo();
    expect(stroke.points, const [Offset(0, 0), Offset(10, 0)]);
    expect(stroke.width, 4);

    controller.recolorStrokes(page, [stroke], 0xFFFF0000);
    expect(stroke.color, 0xFFFF0000);
    controller.undo();
    expect(stroke.color, 0xFF000000);

    await controller.flush();
    controller.dispose();
  });

  test('レイヤー表示・ロックと背景差し替えを保持する', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;

    controller.setLayerVisibility(page, PageLayer.images, false);
    controller.setLayerLocked(page, PageLayer.handwriting, true);
    expect(page.layerSettings.isVisible(PageLayer.images), isFalse);
    expect(page.layerSettings.isLocked(PageLayer.handwriting), isTrue);

    await controller.replacePageBackground(
      page,
      Uint8List.fromList([1, 2, 3]),
      const NotebookPageTemplate(
        style: NotebookPageStyle.grid,
        spacingMm: 12,
      ),
    );
    expect(page.imageKey, 'saved-image-1');
    expect(page.originalImageKey, 'image');
    expect(page.backgroundTemplateStyle, 'grid');
    expect(page.backgroundSpacingMm, 12);

    controller.restoreOriginalBackground(page);
    expect(page.imageKey, 'image');
    expect(page.originalImageKey, isNull);
    expect(page.backgroundTemplateStyle, isNull);

    await controller.flush();
    controller.dispose();
  });

  test('挿入画像を画質劣化なしでコピー・貼り付けしてundoできる', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;
    final source = ImageNote(
      id: 'source-image',
      rect: const Rect.fromLTWH(10, 20, 200, 100),
      imageKey: 'shared-image-key',
    );
    page.imageNotes.add(source);

    controller.copyImageNote(source);
    expect(controller.hasCopiedImageNote, isTrue);
    final pasted = controller.pasteImageNote(page)!;

    expect(pasted.id, isNot(source.id));
    expect(pasted.imageKey, source.imageKey);
    expect(pasted.rect, const Rect.fromLTWH(35, 45, 200, 100));
    expect(page.imageNotes, hasLength(2));

    controller.undo();
    expect(page.imageNotes, [source]);

    await controller.flush();
    controller.dispose();
  });

  test('保存中の追加編集は直列に保存する', () async {
    final repository = _RecordingRepository()
      ..firstSaveGate = Completer<void>();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;

    controller.addStroke(page, _stroke(1));
    final firstFlush = controller.flush();
    await Future<void>.delayed(Duration.zero);
    expect(repository.saveCount, 1);

    controller.addStroke(page, _stroke(2));
    final secondFlush = controller.flush();
    await Future<void>.delayed(Duration.zero);
    expect(repository.saveCount, 1);

    repository.firstSaveGate!.complete();
    await firstFlush;
    await secondFlush;

    expect(repository.saveCount, 2);
    expect(repository.maxActiveSaves, 1);
    expect(repository.snapshots.last['pages'][0]['strokes'], hasLength(2));
    controller.dispose();
  });

  test('別のページ・別のノートへ手書きと画像を貼れる(新しいid、元は残る、undoは1回)', () async {
    NoteClipboard.instance.clear();
    final repository = _RecordingRepository();
    final document = _document();
    final other = StudyPage(
      id: 'other',
      imageKey: 'image',
      imageWidth: 1000,
      imageHeight: 1400,
    );
    document.pages.add(other);
    final controller = DocumentController(repository, document);
    final page = document.pages.first;
    final stroke = _stroke(1);
    final note = ImageNote(
      id: 'source-image',
      rect: const Rect.fromLTWH(300, 300, 200, 100),
      imageKey: 'shared-image-key',
    );
    page.strokes.add(stroke);
    page.imageNotes.add(note);

    controller.copySelection(
        page, SelectionSet(strokes: [stroke], images: [note]));
    final pasted = controller.pasteAt(other, const Offset(500, 700))!;

    expect(other.strokes, hasLength(1));
    expect(other.imageNotes, hasLength(1));
    expect(other.strokes.single.id, isNot(stroke.id));
    expect(other.imageNotes.single.id, isNot(note.id));
    expect(other.imageNotes.single.imageKey, 'shared-image-key');
    expect(pasted.bounds()!.center.dx, closeTo(500, 1));
    expect(page.strokes, [stroke]);
    expect(page.imageNotes, [note]);
    expect(controller.takePendingSelection(other)!.images, hasLength(1));
    expect(controller.takePendingSelection(other), isNull);

    controller.undo();
    expect(other.strokes, isEmpty);
    expect(other.imageNotes, isEmpty);
    expect(page.strokes, [stroke]);

    await controller.flush();
    controller.dispose();
  });

  test('前面へ・背面へは種類ごとの並びを変え、undo 1回で戻る', () async {
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;
    final a = _stroke(1), b = _stroke(2), c = _stroke(3);
    page.strokes.addAll([a, b, c]);

    controller.reorderSelection(page, SelectionSet(strokes: [a]),
        toFront: true);
    expect(page.strokes, [b, c, a]);
    controller.reorderSelection(page, SelectionSet(strokes: [c, a]),
        toFront: false);
    expect(page.strokes, [c, a, b]);
    // 変わらないときはundoを積まない。
    controller.reorderSelection(page, SelectionSet(strokes: [b]),
        toFront: true);
    controller.undo();
    expect(page.strokes, [b, c, a]);
    controller.undo();
    expect(page.strokes, [a, b, c]);

    await controller.flush();
    controller.dispose();
  });

  test('ロックされた層には貼らない', () async {
    NoteClipboard.instance.clear();
    final repository = _RecordingRepository();
    final document = _document();
    final controller = DocumentController(repository, document);
    final page = document.pages.single;
    final note = ImageNote(
        id: 'i', rect: const Rect.fromLTWH(10, 10, 50, 50), imageKey: 'k');
    page.imageNotes.add(note);
    controller.copySelection(page, SelectionSet(images: [note]));
    page.layerSettings.locked[PageLayer.images] = true;
    expect(controller.pasteClipboard(page), isNull);
    expect(page.imageNotes, hasLength(1));

    await controller.flush();
    controller.dispose();
  });

  test('触れている間と、離した直後は「書いている最中」とみなす(裏の重い仕事を入れない)', () async {
    final repository = _RecordingRepository();
    final controller = DocumentController(repository, _document());
    expect(controller.isActivelyEditing, isFalse);
    controller.pointerContact(1, down: true);
    expect(controller.isActivelyEditing, isTrue);
    controller.pointerContact(1, down: false);
    expect(controller.isInteracting, isFalse);
    // 消しゴムの線と線のあいだの一瞬は、まだ手が止まったことにしない。
    expect(controller.isActivelyEditing, isTrue);
    controller.dispose();
  });
}
