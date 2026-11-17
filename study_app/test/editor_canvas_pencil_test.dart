import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:flutter/services.dart';
import 'package:study_app/data/marker_suggestion_service.dart';
import 'package:study_app/ink/native_ink_bridge.dart';
import 'package:study_app/data/page_text_layout.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/state/note_clipboard.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/image_note_thumb.dart';
import 'package:study_app/widgets/page_painter.dart';
import 'package:study_app/widgets/selection_frame.dart';

class _CanvasRepository extends StudyRepository {
  _CanvasRepository()
      : bytes = Uint8List.fromList(
          image.encodePng(image.Image(width: 300, height: 200)),
        );

  final Uint8List bytes;

  @override
  Future<ui.Image> uiImage(String key) => decodeUiImage(bytes);

  @override
  Future<void> save(StudyDocument doc) async {}

  // 画像メモの中身(Hiveを使わず、テスト用の画像を返す)。
  @override
  Uint8List? imageBytes(String key) => bytes;

  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async =>
      'saved-image';

  @override
  Future<Uint8List?> ensureImageBytes(String key) async => bytes;
}

StudyDocument _canvasDocument() {
  final now = DateTime(2026, 7, 20);
  return StudyDocument(
    id: 'pencil-document',
    title: 'Pencil入力テスト',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(
        id: 'page',
        imageKey: 'background',
        imageWidth: 300,
        imageHeight: 200,
      ),
    ],
  );
}

Future<void> _pumpCanvas(
  WidgetTester tester,
  _CanvasRepository repository,
  DocumentController controller, {
  List<VocabularyEntry> vocabulary = const [],
  void Function(VocabularyEntry)? onVocabularyTap,
  void Function(int)? onPageSwipe,
  void Function(Offset)? onPanBy,
  void Function(Offset)? onPanEnd,
  void Function(Sticker)? onStickerTap,
  VoidCallback? onHandwritingChanged,
  Axis pageSwipeAxis = Axis.horizontal,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        ChangeNotifierProvider<DocumentController>.value(value: controller),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: EditorCanvas(
              page: controller.currentPage,
              onStickerTap: onStickerTap ?? (_) {},
              onImageNoteTap: (_) {},
              onImageNoteCrop: (_) {},
              onQuestionTap: (_) {},
              vocabulary: vocabulary,
              onVocabularyTap: onVocabularyTap,
              onPageSwipe: onPageSwipe,
              onPanBy: onPanBy,
              onPanEnd: onPanEnd,
              onHandwritingChanged: onHandwritingChanged,
              pageSwipeAxis: pageSwipeAxis,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
  expect(find.byType(Listener), findsWidgets);
}

void _expectRect(Rect actual, Rect expected) {
  for (final (a, e) in [
    (actual.left, expected.left),
    (actual.top, expected.top),
    (actual.right, expected.right),
    (actual.bottom, expected.bottom),
  ]) {
    expect(a, closeTo(e, 0.01), reason: '$actual != $expected');
  }
}

Offset _imagePointOnScreen(
  WidgetTester tester,
  StudyPage page,
  Offset imagePoint,
) {
  final viewport = tester.getRect(find.byType(EditorCanvas));
  final margin = page.imageWidth * page.freeboardExpansion;
  final boardWidth = page.imageWidth + margin * 2;
  final boardHeight = page.imageHeight + margin * 2;
  final scale = math.min(
    viewport.width / boardWidth,
    viewport.height / boardHeight,
  );
  final boardOrigin = Offset(
    viewport.left + (viewport.width - boardWidth * scale) / 2,
    viewport.top + (viewport.height - boardHeight * scale) / 2,
  );
  return boardOrigin + (imagePoint + Offset(margin, margin)) * scale;
}

Future<void> _draw(
  WidgetTester tester,
  ui.PointerDeviceKind kind,
  Offset start,
) async {
  if (kind == ui.PointerDeviceKind.stylus ||
      kind == ui.PointerDeviceKind.invertedStylus) {
    await tester.sendEventToBinding(PointerDownEvent(
      pointer: 91,
      device: 91,
      position: start,
      kind: kind,
      buttons: kPrimaryButton,
      pressure: 0.45,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.sendEventToBinding(PointerMoveEvent(
      pointer: 91,
      device: 91,
      position: start + const Offset(30, 18),
      delta: const Offset(30, 18),
      kind: kind,
      buttons: kPrimaryButton,
      pressure: 0.65,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.sendEventToBinding(PointerUpEvent(
      pointer: 91,
      device: 91,
      position: start + const Offset(30, 18),
      kind: kind,
      pressure: 0,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();
    return;
  }
  final gesture = await tester.createGesture(kind: kind);
  await gesture.down(start);
  await gesture.moveTo(start + const Offset(30, 18));
  await gesture.up();
  await tester.pump();
}

void main() {
  group('取り込んだ画像の上から書く', () {
    int paintIndex(WidgetTester tester, bool Function(Widget) test) =>
        tester.allWidgets.toList().indexWhere(test);
    bool isStrokes(Widget w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == 'EraseAwareStrokesPainter';

    testWidgets('画像は手書きの線より下に描かれ、ペンで画像の上にも書ける', (tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      addTearDown(controller.dispose);
      const rect = Rect.fromLTWH(60, 50, 150, 100);
      page.imageNotes
          .add(ImageNote(id: 'image', rect: rect, imageKey: 'missing'));
      controller.setTool(EditorTool.pen);
      await _pumpCanvas(tester, repository, controller);

      final image = paintIndex(tester, (w) => w is ImageNoteThumb);
      final strokes = paintIndex(tester, isStrokes);
      expect(image, greaterThanOrEqualTo(0));
      expect(strokes, greaterThan(image), reason: '線(手書き層)は画像の上に描く');

      await _draw(tester, ui.PointerDeviceKind.stylus,
          _imagePointOnScreen(tester, page, rect.center));
      expect(page.strokes, hasLength(1), reason: '画像の上でもペンで書ける');
      expect(page.imageNotes, hasLength(1));
      expect(page.imageNotes.single.rect, rect, reason: 'ペンは画像を動かさない');
      await controller.flush();
    });

    testWidgets('消しゴムは画像の上の線だけを消し、画像は消さない', (tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      addTearDown(controller.dispose);
      const rect = Rect.fromLTWH(60, 50, 150, 100);
      page.imageNotes
          .add(ImageNote(id: 'image', rect: rect, imageKey: 'missing'));
      page.strokes.add(Stroke(
        id: 's',
        color: 0xFF000000,
        width: 3,
        isMarker: false,
        points: const [Offset(80, 100), Offset(180, 100)],
      ));
      controller.setTool(EditorTool.eraser);
      await _pumpCanvas(tester, repository, controller);

      final from = _imagePointOnScreen(tester, page, const Offset(70, 100));
      final to = _imagePointOnScreen(tester, page, const Offset(190, 100));
      final gesture =
          await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await gesture.down(from);
      await gesture.moveTo((from + to) / 2);
      await gesture.moveTo(to);
      await gesture.up();
      await tester.pump();
      expect(page.strokes, isEmpty);
      expect(page.imageNotes, hasLength(1));
      await controller.flush();
    });

    testWidgets('「写真・図」ツールでは画像を選べる', (tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      addTearDown(controller.dispose);
      const rect = Rect.fromLTWH(60, 50, 150, 100);
      page.imageNotes
          .add(ImageNote(id: 'image', rect: rect, imageKey: 'missing'));
      page.strokes.add(Stroke(
        id: 's',
        color: 0xFF000000,
        width: 3,
        isMarker: false,
        points: const [Offset(80, 100), Offset(180, 100)],
      ));
      controller.setTool(EditorTool.image);
      await _pumpCanvas(tester, repository, controller);
      await tester.tapAt(_imagePointOnScreen(tester, page, rect.center));
      await tester.pump();
      expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
      await controller.flush();
    });
  });

  testWidgets('Pencil検出後は鉛筆・万年筆でも指の線が入らない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      repository,
      document,
      pencilInput: pencilInput,
    );
    addTearDown(controller.dispose);
    var handwritingChanges = 0;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      onHandwritingChanged: () => handwritingChanges++,
    );
    final center = tester.getCenter(find.byType(EditorCanvas));

    for (final tool in const [EditorTool.pencil, EditorTool.fountainPen]) {
      controller.setTool(tool);
      await tester.pump();
      await _draw(tester, ui.PointerDeviceKind.touch, center);
      expect(
        controller.currentPage.strokes,
        isEmpty,
        reason: '${tool.name}で指ストロークを保存しない',
      );
    }

    await _draw(tester, ui.PointerDeviceKind.stylus, center);
    expect(controller.currentPage.strokes, hasLength(1));
    expect(controller.currentPage.strokes.single.isFountain, isTrue);
    expect(handwritingChanges, 1, reason: '線を確定した時だけ関数検出を予約する');
    final stroke = controller.currentPage.strokes.single;
    expect(stroke.ink, isNotNull, reason: '描いた時点のペン設定を線に保存する');
    expect(
      stroke.pressures,
      hasLength(stroke.points.length),
      reason: '筆圧は中心線の各点と1対1で保存する',
    );
    expect(stroke.usesInkOutline, isTrue);
    await controller.flush();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Pencilで書いた直後の2本指タップでは元に戻さない(手のひらの誤タップ)。時間がたてば戻す',
      (tester) async {
    final repository = _CanvasRepository();
    final controller = DocumentController(
      repository,
      _canvasDocument(),
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final center = tester.getCenter(find.byType(EditorCanvas));

    Future<void> twoFingerTap() async {
      final a = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      final b = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await a.down(center + const Offset(-40, 60));
      await b.down(center + const Offset(40, 60));
      await a.up();
      await b.up();
      await tester.pump();
    }

    await _draw(tester, ui.PointerDeviceKind.stylus, center);
    expect(controller.currentPage.strokes, hasLength(1));

    await twoFingerTap();
    expect(controller.currentPage.strokes, hasLength(1),
        reason: 'Pencilの直後の2本指タップは、手のひらとみなして無視する');

    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1200)));
    await twoFingerTap();
    expect(controller.currentPage.strokes, hasLength(1),
        reason: 'Goodnotesと同じ: 2本指の1回タップでは戻さない(ダブルタップで戻す)');
    await twoFingerTap();
    expect(controller.currentPage.strokes, isEmpty,
        reason: '時間がたてば2本指ダブルタップで元に戻る');
    await controller.flush();
  });

  testWidgets('Pencil Proのhoverで先に始まった指ストロークを破棄する', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final pencilInput = PencilInputService.inMemory();
    final controller = DocumentController(
      repository,
      document,
      pencilInput: pencilInput,
    );
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final center = tester.getCenter(find.byType(EditorCanvas));

    final touch = await tester.createGesture(
      kind: ui.PointerDeviceKind.touch,
    );
    await touch.down(center);
    await touch.moveTo(center + const Offset(24, 12));

    final pencilHover = await tester.createGesture(
      kind: ui.PointerDeviceKind.stylus,
    );
    await pencilHover.addPointer(location: center + const Offset(40, 0));
    await pencilHover.moveTo(center + const Offset(42, 2));
    await tester.pump();
    expect(pencilInput.pencilDetected, isTrue);

    await touch.up();
    await pencilHover.removePointer();
    await tester.pump();
    expect(controller.currentPage.strokes, isEmpty);

    await _draw(tester, ui.PointerDeviceKind.stylus, center);
    expect(controller.currentPage.strokes, hasLength(1));
    await controller.flush();
    expect(tester.takeException(), isNull);
  });

  testWidgets('筆圧0のPencilイベントでは接触前の線を作らない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final controller = DocumentController(repository, document);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final center = tester.getCenter(find.byType(EditorCanvas));

    await tester.sendEventToBinding(PointerDownEvent(
      pointer: 71,
      device: 71,
      position: center,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.sendEventToBinding(PointerMoveEvent(
      pointer: 71,
      device: 71,
      position: center + const Offset(35, 10),
      delta: const Offset(35, 10),
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.sendEventToBinding(PointerUpEvent(
      pointer: 71,
      device: 71,
      position: center + const Offset(35, 10),
      kind: ui.PointerDeviceKind.stylus,
      pressure: 0,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();

    expect(controller.currentPage.strokes, isEmpty);
  });

  testWidgets('Pencil専用描画中の1本指スワイプはページ移動になり線を作らない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      repository,
      document,
      pencilInput: pencilInput,
    );
    addTearDown(controller.dispose);
    var direction = 0;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      onPageSwipe: (value) => direction = value,
    );
    final center = tester.getCenter(find.byType(EditorCanvas));

    final touch = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await touch.down(center + const Offset(80, 0));
    await touch.moveTo(center - const Offset(20, 0));
    await touch.up();
    await tester.pump();

    expect(direction, 1);
    expect(controller.currentPage.strokes, isEmpty);
  });

  testWidgets('無限フリーボード: Pencilを使っている間の指1本で、動かした分だけ画面がついてくる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    document.pages.single.infiniteBoard = true;
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      repository,
      document,
      pencilInput: pencilInput,
    );
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final center = tester.getCenter(find.byType(EditorCanvas));
    Offset shift() {
      final m = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!
          .value;
      return Offset(m.storage[12], m.storage[13]);
    }

    Future<Offset> drag(Offset by, {Offset? from}) async {
      final before = shift();
      final touch =
          await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      final start = from ?? center;
      await touch.down(start);
      for (var i = 1; i <= 10; i++) {
        await touch.moveTo(start + by * (i / 10));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await touch.up();
      await tester.pump();
      return shift() - before;
    }

    // Pencilを使っている間の指(ふだんの書く道具のまま)。以前は全く動かなかった。
    final withPencil = await drag(const Offset(60, 40));
    expect(withPencil.dx, closeTo(60, 0.5), reason: '指と同じだけ動く(ページの端で止まらない)');
    expect(withPencil.dy, closeTo(40, 0.5));
    final back = await drag(const Offset(-200, -150));
    expect(back.dx, closeTo(-200, 0.5));
    expect(back.dy, closeTo(-150, 0.5));
    expect(controller.currentPage.strokes, isEmpty);

    // 縮尺を変えても、指と同じ量だけ動く(拡大でも縮小でも動きが変わらない)。
    final viewer = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;
    for (final zoom in [0.4, 2.5]) {
      viewer.value = Matrix4.identity()
        ..scaleByDouble(zoom, zoom, 1, 1)
        ..setTranslationRaw(30, 20, 0);
      await tester.pump();
      final moved = await drag(const Offset(50, 30),
          from: tester.getTopLeft(find
                  .descendant(
                      of: find.byType(InteractiveViewer),
                      matching: find.byType(MouseRegion))
                  .first) +
              const Offset(60, 60));
      expect(moved.dx, closeTo(50, 0.5), reason: '縮尺$zoomでも1:1');
      expect(moved.dy, closeTo(30, 0.5), reason: '縮尺$zoomでも1:1');
    }

    await controller.flush();
  });

  testWidgets('暗記付箋のツールでも、Pencil使用中の指スワイプはページ移動になる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      repository,
      document,
      pencilInput: pencilInput,
    );
    final page = document.pages.single;
    const stickerRect = Rect.fromLTWH(20, 20, 60, 30);
    final sticker = controller.addSticker(page, stickerRect);
    controller.setTool(EditorTool.sticker);
    addTearDown(controller.dispose);
    var direction = 0;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      onPageSwipe: (value) => direction = value,
    );
    final center = tester.getCenter(find.byType(EditorCanvas));

    final touch = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await touch.down(center + const Offset(80, 0));
    await touch.moveTo(center - const Offset(20, 0));
    await touch.up();
    await tester.pump();

    expect(direction, 1);
    expect(page.stickers, hasLength(1), reason: '指でなぞった跡で付箋を作らない');

    // 付箋に触れた指は、今までどおり付箋を動かせる。
    final from = _imagePointOnScreen(tester, page, stickerRect.center);
    final drag = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await drag.down(from);
    await drag.moveTo(_imagePointOnScreen(
        tester, page, stickerRect.center + const Offset(30, 10)));
    await drag.up();
    await tester.pump();
    _expectRect(sticker.rect, stickerRect.shift(const Offset(30, 10)));
    await controller.flush();
  });

  testWidgets('単語マーカーはPencil専用描画中でも指タップで単語カードを開く', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final pencilInput = PencilInputService.inMemory(pencilDetected: true);
    final controller = DocumentController(
      repository,
      document,
      pencilInput: pencilInput,
    );
    addTearDown(controller.dispose);
    final entry = VocabularyEntry(
      id: 'vocabulary',
      word: '単語',
      pageId: controller.currentPage.id,
      sourceRect: const Rect.fromLTWH(120, 75, 60, 50),
      createdAt: DateTime(2026, 7, 21),
    );
    VocabularyEntry? opened;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      vocabulary: [entry],
      onVocabularyTap: (value) => opened = value,
    );
    final center = tester.getCenter(find.byType(EditorCanvas));

    await tester.tapAt(center);
    await tester.pump();

    expect(opened, same(entry));
    expect(controller.currentPage.strokes, isEmpty);
  });

  testWidgets('フリーボード拡張中も指定した画像座標に付箋を作成する', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single..freeboardExpansion = 0.25;
    final controller = DocumentController(repository, document)
      ..setTool(EditorTool.sticker);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    const start = Offset(40, 45);
    const end = Offset(155, 105);
    final gesture =
        await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await gesture.down(_imagePointOnScreen(tester, page, start));
    await gesture.moveTo(_imagePointOnScreen(tester, page, end));
    await gesture.up();
    await tester.pump();

    // 付箋ツールでなぞると、なぞった形の暗記マーカー付箋になる。
    expect(page.stickers, hasLength(1));
    final sticker = page.stickers.single;
    expect(sticker.isMarker, isTrue);
    expect(controller.isStickerHidden(page, sticker), isTrue,
        reason: '暗記マーカーは引いた瞬間から隠れる');
    final mask = sticker.maskPoints!;
    final first = sticker.rect.topLeft + mask.first;
    final last = sticker.rect.topLeft + mask.last;
    expect(first.dx, closeTo(start.dx, 0.01));
    expect(first.dy, closeTo(start.dy, 0.01));
    expect(last.dx, closeTo(end.dx, 0.01));
    expect(last.dy, closeTo(end.dy, 0.01));
    final halfWidth = sticker.maskWidth! / 2;
    expect(sticker.rect.left, closeTo(start.dx - halfWidth, 0.01));
    expect(sticker.rect.bottom, closeTo(end.dy + halfWidth, 0.01));
    await controller.flush();
  });

  testWidgets('作成済み付箋をドラッグで移動しUndoで元に戻せる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single..freeboardExpansion = 0.25;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(90, 65, 80, 45);
    final sticker = controller.addSticker(page, original);
    controller.setTool(EditorTool.sticker);
    addTearDown(controller.dispose);
    var tapCount = 0;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      onStickerTap: (_) => tapCount++,
    );

    const imageDelta = Offset(35, -20);
    final start = original.center;
    final gesture =
        await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await gesture.down(_imagePointOnScreen(tester, page, start));
    await gesture.moveTo(
      _imagePointOnScreen(tester, page, start + imageDelta),
    );
    await gesture.up();
    await tester.pump();

    expect(sticker.rect.left, closeTo(original.left + imageDelta.dx, 0.01));
    expect(sticker.rect.top, closeTo(original.top + imageDelta.dy, 0.01));
    expect(sticker.rect.size, original.size);
    expect(tapCount, 0, reason: '移動操作で編集シートを開かない');

    controller.undo();
    await tester.pump();
    expect(sticker.rect, original);

    await tester.tapAt(_imagePointOnScreen(tester, page, original.center));
    await tester.pump();
    expect(tapCount, 1, reason: 'タップ操作は従来どおり付箋編集を開く');
    await controller.flush();
  });

  testWidgets('テキストボックスはGoogleスライドのように、高さは文字に合わせ、横幅をつまみで変え、そろえ線に吸い付く',
      (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(60, 50, 100, 40);
    final note = controller.addTextNote(page, original)..text = 'abc';
    controller.setTool(EditorTool.text);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    Future<void> drag(Offset from, Offset to) async {
      final gesture =
          await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await gesture.down(_imagePointOnScreen(tester, page, from));
      await gesture.moveTo(_imagePointOnScreen(tester, page, (from + to) / 2));
      await gesture.moveTo(_imagePointOnScreen(tester, page, to));
      await gesture.up();
      await tester.pump();
    }

    // 編集していない箱は、押したまま動かすと移動する(編集は始まらない)。
    await drag(original.center, original.center + const Offset(20, 10));
    _expectRect(note.rect, original.shift(const Offset(20, 10)));
    expect(find.byType(TextField), findsNothing);
    controller.undo();
    await tester.pump();
    _expectRect(note.rect, original);

    // 動かした箱は選ばれている(枠とメニューが出る)。ここでもう一度タップすると編集になる。
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
    expect(find.byKey(const ValueKey('object-menu')), findsOneWidget);

    // 選んである箱をタップすると編集が始まり、高さが1行ぶん(文字に合わせた高さ)になる。
    await tester.tapAt(_imagePointOnScreen(tester, page, original.center));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
    final h = note.rect.height;
    expect(h, lessThan(original.height));
    _expectRect(note.rect, Rect.fromLTWH(60, 50, 100, h));

    // 右の辺: 横だけ広がる(1行に収まるので高さは同じ)。
    await drag(Offset(160, 50 + h / 2), Offset(200, 50 + h / 2));
    _expectRect(note.rect, Rect.fromLTWH(60, 50, 140, h));

    // 改行すると、高さが1行ぶん伸びる。
    await tester.enterText(find.byType(TextField), 'abc\ndef');
    await tester.pump();
    expect(note.rect.height, greaterThan(h * 1.5));
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pump();
    _expectRect(note.rect, Rect.fromLTWH(60, 50, 140, h));

    // 文字の大きさは1ポイントずつ。大きくすると高さも文字に合わせて伸びる。
    expect(find.text('18'), findsOneWidget);
    await tester.tap(find.byTooltip('文字を大きく'));
    await tester.pump();
    expect(find.text('19'), findsOneWidget);
    expect(page.textNotes, [note], reason: '帯を押しても新しい箱を作らない');
    expect(note.rect.height, greaterThan(h));
    controller.undo();
    await tester.pump();
    _expectRect(note.rect, Rect.fromLTWH(60, 50, 140, h));
    expect(find.text('18'), findsOneWidget);
    await controller.flush();
  });

  group('テキストボックスの選択・書式・回転', () {
    const original = Rect.fromLTWH(60, 50, 100, 40);

    Future<(DocumentController, StudyPage, TextNote)> pumpText(
        WidgetTester tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      final note = controller.addTextNote(page, original)..text = 'abc';
      controller.setTool(EditorTool.text);
      addTearDown(controller.dispose);
      await _pumpCanvas(tester, repository, controller);
      return (controller, page, note);
    }

    Future<void> tapAtImage(
        WidgetTester tester, StudyPage page, Offset p) async {
      await tester.tapAt(_imagePointOnScreen(tester, page, p));
      await tester.pump();
    }

    double displayScale(WidgetTester tester, StudyPage page) =>
        (_imagePointOnScreen(tester, page, const Offset(1, 0)) -
                _imagePointOnScreen(tester, page, Offset.zero))
            .dx;

    testWidgets('テキストの箱を1回タップすると選ぶだけ(枠とメニュー)、もう1回で編集、空きをタップで新しい箱',
        (tester) async {
      final (controller, page, note) = await pumpText(tester);
      await tapAtImage(tester, page, original.center);
      expect(find.byType(TextField), findsNothing);
      expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
      expect(find.byKey(const ValueKey('object-menu')), findsOneWidget);
      expect(find.text('Aa'), findsOneWidget);
      _expectRect(note.rect, original);

      await tapAtImage(tester, page, original.center);
      expect(find.byType(TextField), findsOneWidget);

      // Goodnotesと同じ: 編集中に空きをタップすると編集を終え、投げ縄に戻る(新しい箱は作らない)。
      await tapAtImage(tester, page, const Offset(240, 170));
      expect(page.textNotes, hasLength(1));
      expect(find.byType(TextField), findsNothing);
      expect(controller.tool, EditorTool.lasso);

      // テキストツールを選び直して空きをタップすると、新しい箱が作られる。
      controller.setTool(EditorTool.text);
      await tester.pump();
      await tapAtImage(tester, page, const Offset(240, 170));
      expect(page.textNotes, hasLength(2));
      expect(find.byType(TextField), findsOneWidget);
      controller.setTool(EditorTool.view);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await controller.flush();
    });

    testWidgets('文字を打つたびに箱へ反映され、他の端末の変更で入力中の箱が入れ替わっても消えない', (tester) async {
      final (controller, page, note) = await pumpText(tester);
      await tapAtImage(tester, page, original.center);
      await tapAtImage(tester, page, original.center);
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'こんにちは');
      await tester.pump();
      expect(note.text, 'こんにちは', reason: '確定前でも箱の文字に反映される(保存の対象になる)');
      expect(controller.editingTextNoteId, note.id);

      // 受信で箱が別のオブジェクトに入れ替わっても、idで入力をつなぎ直す。
      final replacement = TextNote.fromJson(note.toJson());
      page.textNotes
        ..clear()
        ..add(replacement);
      controller.notifyListeners();
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'こんにちは世界');
      await tester.pump();
      expect(replacement.text, 'こんにちは世界');

      controller.setTool(EditorTool.view);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(page.textNotes.single.text, 'こんにちは世界');
      await controller.flush();
    });

    testWidgets('入力中に元に戻すと文字が1手戻り、入力欄にも反映され、入力は続く', (tester) async {
      final (controller, page, note) = await pumpText(tester);
      await tapAtImage(tester, page, original.center);
      await tapAtImage(tester, page, original.center);
      final before = note.text;
      await tester.enterText(find.byType(TextField), '$before追加');
      await tester.pump();
      expect(controller.canUndo, isTrue);

      controller.undo();
      await tester.pump();
      await tester.pump();
      expect(page.textNotes.single.text, before);
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          before);
      controller.setTool(EditorTool.view);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await controller.flush();
    });

    testWidgets('角のつまみを2倍の幅まで引くと fontSize も2倍になり、左上は止まり、undo 1回で戻る',
        (tester) async {
      final (controller, page, note) = await pumpText(tester);
      final fontSize = note.fontSize;
      await tapAtImage(tester, page, original.center);
      expect(find.byType(TextField), findsNothing);

      // 右下 (160, 90) を右へ 100 引く → 幅 200(2倍)。
      await _dragImagePoints(tester, page, original.bottomRight,
          original.bottomRight + const Offset(100, 0));
      expect(note.fontSize, closeTo(fontSize * 2, 0.01));
      expect(note.rect.left, closeTo(60, 0.01));
      expect(note.rect.top, closeTo(50, 0.01));
      expect(note.rect.width, closeTo(200, 0.01));
      expect(find.byType(TextField), findsNothing, reason: 'つまみを引いても編集は始まらない');

      controller.undo();
      await tester.pump();
      expect(note.fontSize, fontSize);
      _expectRect(note.rect, original);
      await controller.flush();
    });

    testWidgets('回転つまみで回すと rotation が付き、回した箱は回転を戻した座標で当たる', (tester) async {
      final (controller, page, note) = await pumpText(tester);
      await tapAtImage(tester, page, original.center);
      final ds = displayScale(tester, page);
      final knob = Offset(original.center.dx, original.bottom + 24 / ds);
      // 下のつまみを、中心の左へ回す(時計回りに90°)。
      await _dragImagePoints(
          tester,
          page,
          knob,
          Offset(original.center.dx - (knob.dy - original.center.dy),
              original.center.dy));
      expect(note.rotation, closeTo(90, 0.01));
      _expectRect(note.rect, original);
      expect(find.byType(TextField), findsNothing);

      // 90°回すと縦長になる: 元の枠の外(下)でも、回した箱の中なら当たる。
      expect(note.contains(const Offset(110, 105)), isTrue);
      expect(note.contains(const Offset(155, 70)), isFalse);
      await tapAtImage(tester, page, const Offset(110, 105));
      expect(find.byType(TextField), findsOneWidget,
          reason: '選んである箱の回した範囲をタップ=編集');

      controller.undo();
      await tester.pump();
      expect(note.rotation, 0);
      await controller.flush();
    });

    testWidgets('「Aa」の書式パネルで 太字・中央揃え・背景色 を付け、既定として保存すると新しい箱に使われる',
        (tester) async {
      final (controller, page, note) = await pumpText(tester);
      await tapAtImage(tester, page, original.center);
      expect(find.byKey(const ValueKey('text-format-panel')), findsNothing);
      await tester.tap(find.text('Aa'));
      await tester.pump();
      expect(find.byKey(const ValueKey('text-format-panel')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('text-bold')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text-italic')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text-underline')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text-align-1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text-box-1')));
      await tester.pump();
      expect(note.bold, isTrue);
      expect(note.italic, isTrue);
      expect(note.underline, isTrue);
      expect(note.align, 1);
      expect(note.boxStyle, 1);

      await tester.tap(find.byKey(const ValueKey('text-save-defaults')));
      await tester.pump();
      final added =
          controller.addTextNote(page, const Rect.fromLTWH(10, 10, 50, 20));
      expect(added.bold, isTrue);
      expect(added.align, 1);
      expect(added.boxStyle, 1);
      expect(added.fontSize, closeTo(note.fontSize, 0.01));

      // 元に戻すと書式も戻る。
      controller.undo();
      await tester.pump();
      expect(page.textNotes, [note], reason: '1つ目の undo は追加した箱を消す');
      controller.undo();
      await tester.pump();
      expect(note.boxStyle, 0);
      expect(note.align, 1);
      await controller.flush();
    });

    testWidgets('投げ縄でテキストを選んで回転すると、箱の向きも回り、undo 1回で戻る', (tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      const textRect = Rect.fromLTWH(80, 120, 60, 20);
      final text = controller.addTextNote(page, textRect)..text = 'abc';
      controller.setTool(EditorTool.lasso);
      addTearDown(controller.dispose);
      await _pumpCanvas(tester, repository, controller);

      await _lassoAround(tester, page, const Rect.fromLTRB(70, 110, 150, 150));
      final ds = displayScale(tester, page);
      final knob = Offset(textRect.center.dx, textRect.bottom + 24 / ds);
      await _dragImagePoints(
          tester,
          page,
          knob,
          Offset(textRect.center.dx - (knob.dy - textRect.center.dy),
              textRect.center.dy));
      expect(text.rotation, closeTo(90, 0.01));
      _expectRect(text.rect, textRect);

      controller.undo();
      await tester.pump();
      expect(text.rotation, 0);
      await controller.flush();
    });
  });

  testWidgets('「写真・図」で何もないところを押す・ドラッグしても写真は入らず、選びが外れるだけ', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(60, 80, 100, 60);
    page.imageNotes
        .add(ImageNote(id: 'image', rect: original, imageKey: 'missing'));
    controller.setTool(EditorTool.image);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    await tester.tapAt(_imagePointOnScreen(tester, page, original.center));
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);

    await tester
        .tapAt(_imagePointOnScreen(tester, page, const Offset(250, 160)));
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-frame')), findsNothing,
        reason: '何もないところのタップは選びを外すだけ');
    expect(find.byType(BottomSheet), findsNothing);

    final gesture =
        await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await gesture
        .down(_imagePointOnScreen(tester, page, const Offset(200, 120)));
    await gesture
        .moveTo(_imagePointOnScreen(tester, page, const Offset(230, 140)));
    await gesture
        .moveTo(_imagePointOnScreen(tester, page, const Offset(260, 170)));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(page.imageNotes, hasLength(1), reason: 'ドラッグで枠を引いて入れる動きは無い');
    await controller.flush();
  });

  testWidgets('入れたばかりの画像は、投げ縄に切り替わって選ばれた枠が出る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    controller.setTool(EditorTool.view);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    await tester.runAsync(() => controller.addImageNote(
        page, const Rect.fromLTWH(60, 50, 100, 60), repository.bytes));
    controller.setTool(EditorTool.lasso);
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
    await controller.flush();
  });

  testWidgets('テキストボックスを動かすと、ページの中央の線に吸い付く', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(60, 50, 100, 20);
    final note = controller.addTextNote(page, original)..text = 'abc';
    controller.setTool(EditorTool.text);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    // 中心(110, 60)を、ページの中央(横150)の少し手前(149.5)まで動かす。
    final gesture =
        await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await gesture.down(_imagePointOnScreen(tester, page, original.center));
    await gesture.moveTo(_imagePointOnScreen(
        tester, page, original.center + const Offset(20, 3)));
    await gesture.moveTo(_imagePointOnScreen(
        tester, page, original.center + const Offset(39.5, 3)));
    await tester.pump();
    // 動かしている間は、中心がそろった点線のそろえ線が出る。
    expect(_guideLines(tester),
        contains(const GuideLine(vertical: true, at: 150, center: true)));
    await gesture.up();
    await tester.pump();
    expect(note.rect.center.dx, closeTo(150, 0.01));
    expect(note.rect.top, closeTo(53, 0.01));
    expect(_guideLines(tester), isEmpty, reason: '離すとそろえ線は消える');
    await controller.flush();
  });

  testWidgets('投げ縄で選んだ線をドラッグしている間は、画面を作り直さず、選んでいない線の絵も作り直さない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    final picked = _selectionTestStroke();
    final other = Stroke(
      id: 'other-stroke',
      color: 0xFF1A73E8,
      width: 2,
      isMarker: false,
      points: const [Offset(220, 30), Offset(260, 40), Offset(250, 70)],
    );
    controller
      ..addStroke(page, picked)
      ..addStroke(page, other)
      ..setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    await _lassoAround(tester, page, const Rect.fromLTRB(70, 50, 180, 140));
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
    final startX = picked.points.first.dx;
    final otherPoints = List.of(other.points);

    final from = _imagePointOnScreen(tester, page, const Offset(120, 95));
    final gesture =
        await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await gesture.down(from);
    await tester.pump();
    // 押した直後(ドラッグの始まり)に1回作り直した後の数を基準にする。
    final canvasBuilds = editorCanvasBuilds;
    final pictureBuilds = pagePainterPictureBuilds;
    for (var i = 1; i <= 12; i++) {
      await gesture.moveTo(from + Offset(i * 3.0, i * 2.0));
      await tester.pump();
    }
    expect(editorCanvasBuilds, canvasBuilds, reason: '動かしている間はキャンバスを作り直さない');
    expect(pagePainterPictureBuilds - pictureBuilds, lessThanOrEqualTo(1),
        reason: '選んでいない線の絵は、動くたびに作り直さない(最初に1回だけ)');
    // 動かしている間はデータは変えない(離したときに1回で確定)。
    expect(picked.points.first.dx, startX);
    // 枠は指についてくる。
    final frame = tester.getRect(find.byKey(const ValueKey('selection-frame')));
    expect(frame.center.dx, greaterThan(from.dx));

    await gesture.up();
    await tester.pump();
    expect(picked.points.first.dx, greaterThan(startX));
    expect(other.points, otherPoints);
    controller.undo();
    await tester.pump();
    expect(picked.points.first.dx, startX);
    await tester.pump(DocumentController.saveDelay * 2);
  });

  testWidgets('投げ縄で選ぶと枠が出て、右下のつまみを引くと左上が止まったまま比率を保って大きくなり、undo 1回で戻る',
      (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    final stroke = _selectionTestStroke();
    controller
      ..addStroke(page, stroke)
      ..setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final original = List.of(stroke.points);

    expect(find.byKey(const ValueKey('selection-frame')), findsNothing);
    await _lassoAround(tester, page, const Rect.fromLTRB(70, 50, 180, 140));
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
    // 縮小・拡大・15°回転のボタンは無くなり、色・複製・削除が残る。
    expect(find.byTooltip('縮小'), findsNothing);
    expect(find.byTooltip('拡大'), findsNothing);
    expect(find.byTooltip('15°回転'), findsNothing);
    expect(find.byTooltip('複製'), findsOneWidget);
    expect(find.byTooltip('削除'), findsOneWidget);

    // 枠は線の外接矩形(太さぶん広い): (98,78)-(142,112)。右下を 2 倍の大きさまで引く。
    final gesture = await _dragImagePoints(
        tester, page, const Offset(142, 112), const Offset(186, 146),
        hold: true);
    expect(stroke.points, original, reason: 'ドラッグ中はデータを変えない(見た目だけ)');
    await gesture.up();
    await tester.pump();
    // 左上(98,78)が止まったまま 2 倍。
    expect(stroke.points.first.dx, closeTo(102, 0.01));
    expect(stroke.points.first.dy, closeTo(82, 0.01));
    expect(stroke.points.last.dx, closeTo(182, 0.01));
    expect(stroke.points.last.dy, closeTo(142, 0.01));
    expect(stroke.width, closeTo(4, 0.001));

    controller.undo();
    await tester.pump();
    expect(stroke.points, original);
    expect(stroke.width, 2);
    await controller.flush();
  });

  testWidgets('投げ縄の枠の下のつまみを回すと90°回り、枠の中のドラッグは移動で、そろえ線が出る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    final stroke = _selectionTestStroke();
    controller
      ..addStroke(page, stroke)
      ..setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final original = List.of(stroke.points);
    await _lassoAround(tester, page, const Rect.fromLTRB(70, 50, 180, 140));

    // Goodnotesと同じく、黒いメニューは枠の上、回転つまみは枠の下。
    final menuRect = tester.getRect(find.byKey(const ValueKey('object-menu')));
    final frameRect =
        tester.getRect(find.byKey(const ValueKey('selection-frame')));
    expect(menuRect.bottom, lessThanOrEqualTo(frameRect.top + 1));

    // 回転つまみ: 下辺の中央から画面で24px下。真下から真左へ回す(時計回りに90°)。
    final center = _imagePointOnScreen(tester, page, const Offset(120, 95));
    final bottom = _imagePointOnScreen(tester, page, const Offset(120, 112));
    final knob = bottom + const Offset(0, 24);
    final turn = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await turn.down(knob);
    // ドラッグ中はメニューとつまみが消えて、細い枠だけになる。
    await turn.moveTo(center + const Offset(-60, 60));
    await tester.pump();
    expect(find.byKey(const ValueKey('object-menu')), findsNothing);
    expect(
        tester
            .widget<SelectionFrameOverlay>(
                find.byKey(const ValueKey('selection-frame')))
            .thin,
        isTrue);
    await turn.moveTo(center + const Offset(-120, 0));
    await turn.up();
    await tester.pump();
    expect(find.byKey(const ValueKey('object-menu')), findsOneWidget,
        reason: '離すと戻る');
    expect(
        tester
            .widget<SelectionFrameOverlay>(
                find.byKey(const ValueKey('selection-frame')))
            .thin,
        isFalse);
    await tester.pump();
    // (100,80) は中心(120,95)まわりに 90° 回って (135,75) へ。
    expect(stroke.points.first.dx, closeTo(135, 0.05));
    expect(stroke.points.first.dy, closeTo(75, 0.05));
    controller.undo();
    await tester.pump();
    expect(stroke.points, original);

    // 枠の中をドラッグ = 移動。枠の中心(横120)が、ページの中央(150)の手前(149.5)まで来ると吸い付く。
    final move = await _dragImagePoints(
        tester, page, const Offset(120, 95), const Offset(149.5, 55),
        hold: true);
    expect(_guideLines(tester),
        contains(const GuideLine(vertical: true, at: 150, center: true)),
        reason: '中心がそろった線は点線');
    await move.up();
    await tester.pump();
    expect(_guideLines(tester), isEmpty);
    expect(stroke.points.first.dx, closeTo(130, 0.01));
    expect(stroke.points.first.dy, closeTo(40, 0.01));
    controller.undo();
    await tester.pump();
    expect(stroke.points, original);
    await controller.flush();
  });

  testWidgets('画像の帯のボタンを押しても、選択は外れない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(60, 80, 100, 60);
    page.imageNotes
        .add(ImageNote(id: 'image', rect: original, imageKey: 'missing'));
    controller.setTool(EditorTool.image);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    await tester.tapAt(_imagePointOnScreen(tester, page, original.center));
    await tester.pump();
    await tester.tap(find.byTooltip('コピー'));
    await tester.pump();
    expect(controller.hasCopiedImageNote, isTrue);
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget,
        reason: '選択はそのまま');
    await tester.pump(const Duration(seconds: 2));
    await controller.flush();
  });

  testWidgets('画像のメニューは枠の上の黒い角丸で、切り抜き・切り取り・複製・削除が並び、ドラッグ中は細い枠だけ',
      (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(60, 80, 100, 60);
    final note = ImageNote(id: 'image', rect: original, imageKey: 'missing');
    page.imageNotes.add(note);
    controller.setTool(EditorTool.image);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    await tester.tapAt(_imagePointOnScreen(tester, page, original.center));
    await tester.pump();
    final menu = find.byKey(const ValueKey('object-menu'));
    expect(menu, findsOneWidget);
    expect(find.text('切り抜き'), findsOneWidget);
    for (final t in ['切り取り', 'コピー', '複製', '削除', 'その他']) {
      expect(find.byTooltip(t), findsOneWidget, reason: t);
    }
    final frame = tester.getRect(find.byKey(const ValueKey('selection-frame')));
    expect(tester.getRect(menu).bottom, lessThanOrEqualTo(frame.top + 1));

    // ドラッグ中はメニューとつまみが消え、離すと戻る。
    final drag = await _dragImagePoints(
        tester, page, original.center, original.center + const Offset(20, 0),
        hold: true);
    expect(menu, findsNothing);
    expect(
        tester
            .widget<SelectionFrameOverlay>(
                find.byKey(const ValueKey('selection-frame')))
            .thin,
        isTrue);
    await drag.up();
    await tester.pump();
    expect(menu, findsOneWidget);

    // 複製は1枚増え、複製した方が選ばれる。切り取りは消してコピーに入る。
    await tester.tap(find.byTooltip('複製'));
    await tester.pump();
    expect(page.imageNotes, hasLength(2));
    await tester.tap(find.byTooltip('切り取り'));
    await tester.pump();
    expect(page.imageNotes, hasLength(1));
    expect(controller.hasCopiedImageNote, isTrue);
    expect(menu, findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await controller.flush();
  });

  testWidgets('画像を選ぶと投げ縄と同じ枠が出て、角の拡大縮小は比率固定、端がそろうと実線のそろえ線が出る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const original = Rect.fromLTWH(60, 50, 100, 60);
    final note = ImageNote(id: 'image', rect: original, imageKey: 'missing');
    page.imageNotes.add(note);
    controller.setTool(EditorTool.image);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    await tester.tapAt(_imagePointOnScreen(tester, page, original.center));
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);

    // 右下を 1.5 倍の位置へ。左上は動かない。
    await _dragImagePoints(
        tester, page, original.bottomRight, const Offset(210, 140));
    _expectRect(note.rect, const Rect.fromLTRB(60, 50, 210, 140));
    controller.undo();
    await tester.pump();
    _expectRect(note.rect, original);

    // 動かして右の端がページの右端(300)の近くに来ると、実線で吸い付く。
    final move = await _dragImagePoints(
        tester, page, original.center, original.center + const Offset(139, 3),
        hold: true);
    expect(_guideLines(tester),
        contains(const GuideLine(vertical: true, at: 300, center: false)));
    await move.up();
    await tester.pump();
    expect(note.rect.right, closeTo(300, 0.01));
    controller.undo();
    await tester.pump();
    _expectRect(note.rect, original);
    await controller.flush();
  });

  testWidgets('暗記中は付箋名に隠した答えが入っていても番号だけ表示する', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    controller.addSticker(
      page,
      const Rect.fromLTWH(90, 65, 80, 45),
      label: 'ミトコンドリア',
    );
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    expect(find.text('ミトコンドリア'), findsNothing);
    expect(find.text('1'), findsOneWidget);

    controller.setTool(EditorTool.sticker);
    await tester.pump();
    expect(find.text('ミトコンドリア'), findsOneWidget,
        reason: '付箋編集中だけは識別用の名前を確認できる');
    await controller.flush();
  });

  testWidgets('隠した暗記マーカーの上にPencilで書くと、その付箋のヒントになる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    final sticker = controller.addMarkerSticker(
      page,
      const [Offset(60, 100), Offset(200, 100)],
      30,
    );
    controller
      ..setStickersHidden(page, true)
      ..setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);

    final onSticker = _imagePointOnScreen(tester, page, const Offset(80, 100));
    await _draw(tester, ui.PointerDeviceKind.stylus, onSticker);
    expect(page.strokes, isEmpty, reason: '隠した付箋の上の線はページに書かない');
    expect(sticker.hints, hasLength(1));
    expect(
      sticker.hints.single.points.first.dx,
      closeTo(80 - sticker.rect.left, 0.5),
      reason: 'ヒントは付箋の左上からの相対座標で持つ',
    );

    // すべて表示に戻すと、同じ場所に書いた線は通常の書き込みになる。
    controller.setStickersHidden(page, false);
    await tester.pump();
    await _draw(tester, ui.PointerDeviceKind.stylus, onSticker);
    expect(page.strokes, hasLength(1));
    expect(sticker.hints, hasLength(1));
    await controller.flush();
    expect(tester.takeException(), isNull);
  });

  testWidgets('付箋を隠したページでは、指でタップした付箋だけめくれる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    final first = controller.addMarkerSticker(
      page,
      const [Offset(40, 50), Offset(140, 50)],
      24,
    );
    final second = controller.addMarkerSticker(
      page,
      const [Offset(40, 150), Offset(140, 150)],
      24,
    );
    controller
      ..setStickersHidden(page, true)
      ..setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);

    final onFirst = _imagePointOnScreen(tester, page, const Offset(90, 50));
    await tester.tapAt(onFirst);
    await tester.pump();
    expect(controller.isStickerHidden(page, first), isFalse);
    expect(controller.isStickerHidden(page, second), isTrue);

    await tester.tapAt(onFirst);
    await tester.pump();
    expect(controller.isStickerHidden(page, first), isTrue);
    expect(page.strokes, isEmpty);
    expect(first.hints, isEmpty, reason: 'めくるためのタップは書き込みにしない');
    await controller.flush();
  });

  testWidgets('こすって消去: 線の上を往復して塗りつぶすと、その線が消える', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    )..setScribbleToErase(true);
    addTearDown(controller.dispose);
    final target = Stroke(
      id: 'target',
      color: 0xFF000000,
      width: 2,
      isMarker: false,
      points: [for (var x = 80.0; x <= 200; x += 5) Offset(x, 100)],
    );
    controller
      ..addStroke(page, target)
      ..setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);

    final zigzag = [
      for (var i = 0; i < 8; i++)
        for (var x = 0; x <= 10; x++)
          Offset(
            i.isEven ? 80.0 + x * 12 : 200.0 - x * 12,
            96.0 + (i % 3) * 4,
          ),
    ];
    await _drawPath(tester, [
      for (final p in zigzag) _imagePointOnScreen(tester, page, p),
    ]);
    expect(page.strokes, isEmpty, reason: '下の線は消え、こすった線も残さない');

    // 普通の線ではこすって消去にならない。
    await _draw(tester, ui.PointerDeviceKind.stylus,
        _imagePointOnScreen(tester, page, const Offset(60, 40)));
    expect(page.strokes, hasLength(1));

    // 元に戻すと消した線が戻る。
    controller.undo();
    controller.undo();
    expect(page.strokes.single.id, 'target');
    await controller.flush();
  });

  testWidgets('レーザーペンの線は保存されず、しばらくすると消える', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    addTearDown(controller.dispose);
    controller.selectPenSlot(
      controller.penCase.indexWhere((s) => s.type.name == 'laser'),
    );
    expect(controller.tool, EditorTool.laser);
    await _pumpCanvas(tester, repository, controller);

    await _drawPath(tester, [
      for (var x = 60.0; x <= 200; x += 20)
        _imagePointOnScreen(tester, page, Offset(x, 80)),
    ]);
    expect(page.strokes, isEmpty);
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    await controller.flush();
  });

  testWidgets('ページのめくり方が「垂直」なら、1本指の上下スワイプでページを送る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    var direction = 0;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      onPageSwipe: (value) => direction = value,
      pageSwipeAxis: Axis.vertical,
    );
    final center = tester.getCenter(find.byType(EditorCanvas));

    // 横のスワイプではページを送らない。
    final sideways =
        await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await sideways.down(center + const Offset(80, 0));
    await sideways.moveTo(center - const Offset(20, 0));
    await sideways.up();
    await tester.pump();
    expect(direction, 0);

    // 上へスワイプすると次のページ。
    final up = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await up.down(center + const Offset(0, 80));
    await up.moveTo(center - const Offset(0, 20));
    await up.up();
    await tester.pump();
    expect(direction, 1);
    expect(controller.currentPage.strokes, isEmpty);
  });

  testWidgets('投げ縄でインクの線を囲んで選択・移動しても描画が壊れない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);
    await _drawPath(tester, [
      for (var x = 100.0; x <= 180; x += 10)
        _imagePointOnScreen(tester, page, Offset(x, 100)),
    ]);
    expect(page.strokes.single.usesInkOutline, isTrue);

    controller.selectPenSlot(
      controller.penCase.indexWhere((s) => s.type.name == 'lasso'),
    );
    await tester.pump();
    await _drawPath(tester, [
      for (final p in const [
        Offset(80, 70),
        Offset(200, 70),
        Offset(200, 130),
        Offset(80, 130),
        Offset(80, 70),
      ])
        _imagePointOnScreen(tester, page, p),
    ]);
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 選択範囲をドラッグして移動する。
    await _drawPath(tester, [
      _imagePointOnScreen(tester, page, const Offset(140, 100)),
      _imagePointOnScreen(tester, page, const Offset(160, 120)),
    ]);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(page.strokes.single.points.first.dy, greaterThan(100));
    await controller.flush();
  });

  testWidgets('文字選択: Pencil使用中は指の長押しで文字を選び、コピー・暗記マーカーにできる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    PageTextLayoutService.instance.debugSetLayout(
      page,
      PageTextLayout([
        OcrLine(
          text: '鎌倉幕府を開く',
          bounds: const Rect.fromLTWH(50, 80, 140, 20),
          chars: [
            for (var i = 0; i < 7; i++)
              Rect.fromLTWH(50 + i * 20.0, 80, 20, 20),
          ],
        ),
      ]),
    );
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    controller.setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);
    await tester.pump();

    // 指でさっと動かすだけ(スクロール)では選ばない。
    final scroll = await tester.startGesture(
        _imagePointOnScreen(tester, page, const Offset(55, 90)),
        kind: ui.PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 50));
    await scroll.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 600));
    await scroll.up();
    await tester.pump();
    expect(find.text('コピー'), findsNothing);

    // 「鎌」を長押しして、「府」まで指でなぞる。
    final finger = await tester.startGesture(
        _imagePointOnScreen(tester, page, const Offset(55, 90)),
        kind: ui.PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 500));
    for (final x in const [80.0, 105.0, 125.0]) {
      await finger.moveTo(_imagePointOnScreen(tester, page, Offset(x, 90)));
      await tester.pump();
    }
    await finger.up();
    await tester.pump();
    expect(find.text('コピー'), findsOneWidget);
    // メニューの板は文字の大きさだけ。ページ全体を覆わない。
    final pill = tester.getRect(find
        .ancestor(
            of: find.text('コピー'),
            matching: find.byWidgetPredicate(
                (w) => w.runtimeType.toString() == '_GlassPill'))
        .first);
    expect(pill.height, lessThan(80));
    expect(pill.width, lessThan(500));

    await tester.tap(find.text('コピー'));
    await tester.pump();
    expect(copied, '鎌倉幕府');
    expect(page.strokes, isEmpty);

    await tester.tap(find.text('暗記マーカー'));
    await tester.pump();
    expect(page.stickers, hasLength(1));
    final sticker = page.stickers.single;
    expect(sticker.isMarker, isTrue);
    expect(controller.isStickerHidden(page, sticker), isTrue);
    expect(sticker.rect.left, lessThanOrEqualTo(50));
    expect(sticker.rect.right, greaterThanOrEqualTo(130));
    await tester.pump(const Duration(seconds: 2));
    await controller.flush();
  });

  testWidgets('Pencilで書いた直後の手のひらの長押しでは、文字を選ばない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    PageTextLayoutService.instance.debugSetLayout(
      page,
      PageTextLayout([
        OcrLine(
          text: '鎌倉幕府',
          bounds: const Rect.fromLTWH(50, 80, 80, 20),
          chars: [
            for (var i = 0; i < 4; i++)
              Rect.fromLTWH(50 + i * 20.0, 80, 20, 20),
          ],
        ),
      ]),
    );
    controller.setTool(EditorTool.pen);
    await _pumpCanvas(tester, repository, controller);
    await _drawPath(tester, [
      _imagePointOnScreen(tester, page, const Offset(150, 150)),
      _imagePointOnScreen(tester, page, const Offset(190, 160)),
    ]);
    await tester.pump();
    final palm = await tester.startGesture(
        _imagePointOnScreen(tester, page, const Offset(55, 90)),
        kind: ui.PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 600));
    await palm.up();
    await tester.pump();
    expect(find.text('コピー'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await controller.flush();
  });

  testWidgets('AIの候補をページ上で採用・不採用にできる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.pen);
    controller.setMarkerSuggestions(page, [
      MarkerSuggestion(
        id: 'a',
        rect: const Rect.fromLTWH(40, 60, 80, 20),
        text: '源頼朝',
        reason: '人物',
        priority: 1,
      ),
      MarkerSuggestion(
        id: 'b',
        rect: const Rect.fromLTWH(40, 130, 80, 20),
        text: '1192',
        reason: '年号',
        priority: 2,
      ),
    ]);
    await _pumpCanvas(tester, repository, controller);
    expect(find.text('人物'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('不採用').last);
    await tester.pump();
    expect(controller.markerSuggestionsFor(page).map((s) => s.id), ['a']);
    expect(page.stickers, isEmpty);

    await tester.tap(find.bySemanticsLabel('採用'));
    await tester.pump();
    expect(controller.markerSuggestionsFor(page), isEmpty);
    expect(page.stickers.single.isMarker, isTrue);
    expect(
        page.stickers.single.rect.overlaps(const Rect.fromLTWH(40, 60, 80, 20)),
        isTrue);
    // ボタンを押した指・ペンでは線を書かない。
    expect(page.strokes, isEmpty);
    await controller.flush();
  });

  testWidgets('消しゴムでPencilを浮かせると円が出て、離れると消える', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.eraser);
    await _pumpCanvas(tester, repository, controller);
    final tip = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_HoverTipPainter');
    expect(tip, findsNothing);

    final at = _imagePointOnScreen(tester, page, const Offset(150, 100));
    await tester.sendEventToBinding(PointerAddedEvent(
      pointer: 95,
      device: 95,
      position: at,
      kind: ui.PointerDeviceKind.stylus,
    ));
    await tester.sendEventToBinding(PointerHoverEvent(
      pointer: 95,
      device: 95,
      position: at,
      kind: ui.PointerDeviceKind.stylus,
    ));
    await tester.pump();
    expect(tip, findsOneWidget);

    // 止めて浮かせているあいだは、消えない。
    await tester.pump(const Duration(milliseconds: 800));
    expect(tip, findsOneWidget);

    // ペンが離れる(範囲外に出る)と消える。
    await tester.sendEventToBinding(PointerRemovedEvent(
      pointer: 95,
      device: 95,
      position: at,
      kind: ui.PointerDeviceKind.stylus,
    ));
    await tester.pump();
    expect(tip, findsNothing);
  });

  testWidgets('消しゴムで消しているあいだも、ペン先に円が付いてくる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.eraser);
    await _pumpCanvas(tester, repository, controller);
    final tip = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_HoverTipPainter');
    Offset tipCenter() =>
        (tester.widget<CustomPaint>(tip).painter! as dynamic).center as Offset;

    final from = _imagePointOnScreen(tester, page, const Offset(100, 100));
    final to = _imagePointOnScreen(tester, page, const Offset(200, 120));
    await tester.sendEventToBinding(PointerDownEvent(
      pointer: 98,
      device: 98,
      position: from,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.5,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();
    expect(tip, findsOneWidget);
    final start = tipCenter();

    await tester.sendEventToBinding(PointerMoveEvent(
      pointer: 98,
      device: 98,
      position: to,
      delta: to - from,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.5,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();
    expect(tip, findsOneWidget);
    expect(tipCenter().dx, greaterThan(start.dx), reason: 'ペン先に付いてくる');

    await tester.sendEventToBinding(PointerUpEvent(
      pointer: 98,
      device: 98,
      position: to,
      kind: ui.PointerDeviceKind.stylus,
    ));
    await tester.pump();
    expect(tip, findsNothing);
  });

  testWidgets('消しゴムでなぞる間は画面全体を作り直さず、離したときに保存・元に戻す(1回)をまとめる', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    // 横に並んだ線を5本。なぞった先の3本だけ消える位置に置く。
    for (var i = 0; i < 5; i++) {
      page.strokes.add(Stroke(
        id: 'e$i',
        color: 0xFF000000,
        width: 3,
        isMarker: false,
        points: [Offset(100.0 + i * 100, 100), Offset(100.0 + i * 100, 120)],
      ));
    }
    controller.setTool(EditorTool.eraser);
    await _pumpCanvas(tester, repository, controller);
    var notified = 0;
    controller.addListener(() => notified++);

    final from = _imagePointOnScreen(tester, page, const Offset(50, 110));
    final mid = _imagePointOnScreen(tester, page, const Offset(250, 110));
    final to = _imagePointOnScreen(tester, page, const Offset(320, 110));
    await tester.sendEventToBinding(PointerDownEvent(
      pointer: 99,
      device: 99,
      position: from,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.5,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();
    for (final (a, b) in [(from, mid), (mid, to)]) {
      await tester.sendEventToBinding(PointerMoveEvent(
        pointer: 99,
        device: 99,
        position: b,
        delta: b - a,
        kind: ui.PointerDeviceKind.stylus,
        buttons: kPrimaryButton,
        pressure: 0.5,
        pressureMin: 0,
        pressureMax: 1,
      ));
      await tester.pump();
    }
    // 間をとばさず、通り道の3本(x=100,200,300)が消えている。
    expect(page.strokes.map((s) => s.id), ['e3', 'e4']);
    // なぞっている間は、コントローラの通知(全体の作り直し)をしていない。
    expect(notified, 0);

    await tester.sendEventToBinding(PointerUpEvent(
      pointer: 99,
      device: 99,
      position: to,
      kind: ui.PointerDeviceKind.stylus,
    ));
    await tester.pump();
    expect(notified, 1, reason: '離したときに1回だけ更新');
    expect(page.strokes.length, 2);
    controller.undo();
    expect(page.strokes.map((s) => s.id), ['e0', 'e1', 'e2', 'e3', 'e4'],
        reason: '1回の元に戻すで、なぞった分が全部戻る');
    await controller.flush();
  });

  testWidgets('線が多いページ(画像を使う経路)でも、なぞった線だけが消え、1回で元に戻る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    // 100本(y=100の行に20本、残りは下の行)。y=100の行だけをなぞる。
    for (var i = 0; i < 100; i++) {
      final x = 20.0 + (i % 20) * 10;
      final y = 100.0 + (i ~/ 20) * 60;
      page.strokes.add(Stroke(
        id: 'm$i',
        color: 0xFF000000,
        width: 3,
        isMarker: false,
        points: [Offset(x, y), Offset(x, y + 20)],
      ));
    }
    controller.setTool(EditorTool.eraser);
    await _pumpCanvas(tester, repository, controller);
    var notified = 0;
    controller.addListener(() => notified++);

    final from = _imagePointOnScreen(tester, page, const Offset(5, 110));
    final to = _imagePointOnScreen(tester, page, const Offset(215, 110));
    await tester.sendEventToBinding(PointerDownEvent(
      pointer: 97,
      device: 97,
      position: from,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.5,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();
    await tester.sendEventToBinding(PointerMoveEvent(
      pointer: 97,
      device: 97,
      position: to,
      delta: to - from,
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.5,
      pressureMin: 0,
      pressureMax: 1,
    ));
    await tester.pump();
    expect(page.strokes.length, 80, reason: 'y=100の行の20本だけ消える');
    expect(page.strokes.every((s) => s.points.first.dy >= 160), isTrue);
    expect(notified, 0);
    await tester.sendEventToBinding(PointerUpEvent(
      pointer: 97,
      device: 97,
      position: to,
      kind: ui.PointerDeviceKind.stylus,
    ));
    await tester.pump();
    expect(notified, 1);
    controller.undo();
    expect(page.strokes.length, 100);
    await controller.flush();
  });

  testWidgets('iPadでマウスの移動として届くPencilの浮かせでも、円が出る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.eraser);
    await _pumpCanvas(tester, repository, controller);
    final tip = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_HoverTipPainter');

    final at = _imagePointOnScreen(tester, page, const Offset(150, 100));
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: at);
    await mouse.moveTo(at + const Offset(3, 2));
    await tester.pump();
    expect(tip, findsOneWidget);

    await mouse.removePointer();
    await tester.pump();
    expect(tip, findsNothing);
    // 手書きは増えていない。
    expect(page.strokes, isEmpty);
  });

  testWidgets('浮かせたときの円は消しゴムだけで、ほかのツールでは出ない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final tip = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_HoverTipPainter');
    final at = _imagePointOnScreen(tester, page, const Offset(150, 100));
    await tester.sendEventToBinding(PointerAddedEvent(
      pointer: 97,
      device: 97,
      position: at,
      kind: ui.PointerDeviceKind.stylus,
    ));
    for (final tool in const [
      EditorTool.pen,
      EditorTool.marker,
      EditorTool.eraser,
      EditorTool.lasso,
      EditorTool.laser,
      EditorTool.shape,
      EditorTool.ruler,
    ]) {
      controller.setTool(tool);
      await tester.pump();
      await tester.sendEventToBinding(PointerHoverEvent(
        pointer: 97,
        device: 97,
        position: at + Offset(tool.index.toDouble(), 0),
        kind: ui.PointerDeviceKind.stylus,
      ));
      await tester.pump();
      expect(tip, tool == EditorTool.eraser ? findsOneWidget : findsNothing,
          reason: tool.name);
    }
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('消しゴムは拡大しても画面上の大きさが変わらない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.eraser);
    await _pumpCanvas(tester, repository, controller);
    final tip = find.byWidgetPredicate((w) =>
        w is CustomPaint &&
        w.painter.runtimeType.toString() == '_HoverTipPainter');

    Future<double> hoverDiameter() async {
      final at = _imagePointOnScreen(tester, page, const Offset(150, 100));
      await tester.sendEventToBinding(PointerHoverEvent(
        pointer: 96,
        device: 96,
        position: at,
        kind: ui.PointerDeviceKind.stylus,
      ));
      await tester.pump();
      final painter = tester.widget<CustomPaint>(tip).painter! as dynamic;
      return painter.diameter as double;
    }

    await tester.sendEventToBinding(const PointerAddedEvent(
      pointer: 96,
      device: 96,
      kind: ui.PointerDeviceKind.stylus,
    ));
    final atFit = await hoverDiameter();
    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer).first);
    viewer.transformationController!.value = Matrix4.diagonal3Values(2, 2, 1);
    await tester.pump();
    final zoomed = await hoverDiameter();
    // ページ上では半分の大きさ = 拡大後の画面上では同じ大きさ。
    expect(zoomed, closeTo(atFit / 2, 0.01));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('普通のページも100%未満まで縮小でき、離すと中央に戻る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.view);
    await _pumpCanvas(tester, repository, controller);
    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer).first);
    final transform = viewer.transformationController!;
    final viewport = tester.getRect(find.byType(EditorCanvas));

    // 左上寄りで2本指をつまむ(ピンチイン)。
    final a = viewport.center + const Offset(-200, -150);
    final b = viewport.center + const Offset(-40, -30);
    final f1 = await tester.startGesture(a, kind: ui.PointerDeviceKind.touch);
    final f2 = await tester.startGesture(b, kind: ui.PointerDeviceKind.touch);
    await tester.pump();
    final mid = (a + b) / 2;
    for (var i = 1; i <= 10; i++) {
      final t = i / 10 * 0.35;
      await f1.moveTo(Offset.lerp(a, mid, t)!);
      await f2.moveTo(Offset.lerp(b, mid, t)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await f1.up();
    await f2.up();
    await tester.pumpAndSettle();

    final m = transform.value;
    final zoom = m.getMaxScaleOnAxis();
    expect(zoom, lessThan(0.9));
    expect(zoom, greaterThanOrEqualTo(0.5));
    expect(m.storage[12], closeTo(viewport.width * (1 - zoom) / 2, 0.5));
    expect(m.storage[13], closeTo(viewport.height * (1 - zoom) / 2, 0.5));
  });

  testWidgets('見開きの2ページは1枚としてまとめて拡大縮小する', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    document.pages.add(StudyPage(
      id: 'page2',
      imageKey: 'background',
      imageWidth: 300,
      imageHeight: 200,
    ));
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.view);
    final zoom = SharedCanvasZoom();
    addTearDown(zoom.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: repository),
          ChangeNotifierProvider<DocumentController>.value(value: controller),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SharedZoomViewer(
              zoom: zoom,
              panEnabled: true,
              child: Row(
                children: [
                  for (final page in document.pages)
                    Expanded(
                      child: EditorCanvas(
                        key: ValueKey(page.id),
                        page: page,
                        sharedZoom: zoom,
                        onStickerTap: (_) {},
                        onImageNoteTap: (_) {},
                        onImageNoteCrop: (_) {},
                        onQuestionTap: (_) {},
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
    // ページごとの拡大縮小はなく、外側の1つだけ。
    expect(find.byType(InteractiveViewer), findsOneWidget);
    final left = find.byKey(const ValueKey('page'));
    final right = find.byKey(const ValueKey('page2'));
    final leftBefore = tester.getRect(left);
    final rightBefore = tester.getRect(right);

    // 左のページの上でピンチアウトする。
    final center = leftBefore.center;
    final f1 = await tester.startGesture(center - const Offset(20, 0),
        kind: ui.PointerDeviceKind.touch);
    final f2 = await tester.startGesture(center + const Offset(20, 0),
        kind: ui.PointerDeviceKind.touch);
    await tester.pump();
    for (var i = 1; i <= 10; i++) {
      await f1.moveTo(center - Offset(20.0 + i * 8, 0));
      await f2.moveTo(center + Offset(20.0 + i * 8, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await f1.up();
    await f2.up();
    await tester.pumpAndSettle();

    final leftAfter = tester.getRect(left);
    final rightAfter = tester.getRect(right);
    final leftScale = leftAfter.width / leftBefore.width;
    final rightScale = rightAfter.width / rightBefore.width;
    expect(leftScale, greaterThan(1.5));
    expect(rightScale, closeTo(leftScale, 0.001));
    // 2ページは並んだまま(右のページは左のページのすぐ右)。
    expect(rightAfter.left, closeTo(leftAfter.right, 0.5));
  });

  testWidgets('見開きでは、左のページから右のページへ続けて書ける', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    document.pages.add(StudyPage(
      id: 'page2',
      imageKey: 'background',
      imageWidth: 300,
      imageHeight: 200,
    ));
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.pen);
    final zoom = SharedCanvasZoom();
    addTearDown(zoom.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: repository),
          ChangeNotifierProvider<DocumentController>.value(value: controller),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SharedZoomViewer(
              zoom: zoom,
              panEnabled: false,
              child: Row(
                children: [
                  for (final page in document.pages)
                    Expanded(
                      child: EditorCanvas(
                        key: ValueKey(page.id),
                        page: page,
                        sharedZoom: zoom,
                        onStickerTap: (_) {},
                        onImageNoteTap: (_) {},
                        onImageNoteCrop: (_) {},
                        onQuestionTap: (_) {},
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();

    // 左のページの画像座標→画面の対応(ページは区画の中央に収まる)。
    (Offset, double) frameOf(Finder canvas) {
      final rect = tester.getRect(canvas);
      final scale = math.min(rect.width / 300, rect.height / 200);
      return (
        rect.topLeft +
            Offset((rect.width - 300 * scale) / 2,
                (rect.height - 200 * scale) / 2),
        scale,
      );
    }

    final (leftOrigin, leftScale) = frameOf(find.byKey(const ValueKey('page')));
    final (rightOrigin, rightScale) =
        frameOf(find.byKey(const ValueKey('page2')));
    // 左のページの真ん中から、右のページの真ん中まで横に1本。
    final start = leftOrigin + const Offset(150, 100) * leftScale;
    final end = rightOrigin + const Offset(150, 100) * rightScale;
    final points = [
      for (var i = 0; i <= 40; i++)
        (Offset.lerp(start, end, i / 40)! - leftOrigin) / leftScale,
    ];
    NativeInkBridge.instance.registerStart(
      'cross',
      NativeStrokeStart(
        color: controller.currentColor,
        style: controller.currentPenStyle,
        isMarker: false,
      ),
    );
    final left =
        tester.state(find.byKey(const ValueKey('page'))) as NativeInkClient;
    left.onNativeStrokeEnded(NativeInkStroke(
      id: 'cross',
      began: const Duration(seconds: 5),
      points: points,
      pressures: List.filled(points.length, 0.5),
      width: 2,
      spacing: 0.5,
      viewOrigin: leftOrigin,
      viewScale: leftScale,
    ));
    await tester.pump();

    final leftStrokes = document.pages[0].strokes;
    final rightStrokes = document.pages[1].strokes;
    expect(leftStrokes, hasLength(1));
    expect(rightStrokes, hasLength(1));
    // 左のページの部分は左端の外へ出ず、右のページの部分は右のページの座標になる。
    expect(leftStrokes.single.points.first.dx, closeTo(150, 0.01));
    expect(leftStrokes.single.points.last.dx, lessThanOrEqualTo(300));
    expect(rightStrokes.single.points.first.dx, greaterThanOrEqualTo(0));
    expect(rightStrokes.single.points.last.dx, closeTo(150, 0.01));
    expect(rightStrokes.single.points.last.dy, closeTo(100, 0.01));
    expect(
        rightStrokes.single.width, closeTo(2 * leftScale / rightScale, 1e-6));
    // 書き終えた右のページが今のページになる。
    expect(controller.pageIndex, 1);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
  });

  testWidgets('縦スクロールでは、指でなぞった分だけ動かし、ページ単位でめくらない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    var swiped = 0;
    var scrolled = 0.0;
    double? released;
    await _pumpCanvas(
      tester,
      repository,
      controller,
      onPageSwipe: (value) => swiped = value,
      onPanBy: (d) => scrolled += d.dy,
      onPanEnd: (v) => released = v.dy,
      pageSwipeAxis: Axis.vertical,
    );
    final center = tester.getCenter(find.byType(EditorCanvas));
    final finger = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await finger.down(center + const Offset(0, 60));
    for (var i = 1; i <= 6; i++) {
      await finger.moveTo(center + Offset(0, 60 - i * 10.0),
          timeStamp: Duration(milliseconds: 16 * i));
    }
    await finger.up(timeStamp: const Duration(milliseconds: 112));
    await tester.pump();
    expect(scrolled, closeTo(-60, 0.01));
    expect(released, isNotNull);
    expect(released!, lessThan(0));
    expect(swiped, 0);
    expect(controller.currentPage.strokes, isEmpty);
  });

  testWidgets('ページをめくっても、拡大縮小と位置はそのまま', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    document.pages.add(StudyPage(
      id: 'page2',
      imageKey: 'background',
      imageWidth: 300,
      imageHeight: 200,
    ));
    final controller = DocumentController(
      repository,
      document,
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final zoomed = Matrix4.diagonal3Values(2, 2, 1)
      ..setTranslationRaw(-100, -50, 0);
    tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!
        .value = zoomed;
    await tester.pump();

    // 前のページのキャンバスは閉じ、次のページは新しく作られる(アプリと同じ)。
    await tester.pumpWidget(const SizedBox());
    controller.setPageIndex(1);
    await _pumpCanvas(tester, repository, controller);
    final next = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!
        .value;
    expect(tester.widget<EditorCanvas>(find.byType(EditorCanvas)).page.id,
        'page2');
    expect(next, zoomed);
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('投げ縄で手書き・画像・テキストを囲むと3つとも選ばれ、一緒に動き、undo 1回で戻る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    final stroke = _selectionTestStroke();
    const imageRect = Rect.fromLTWH(170, 55, 40, 30);
    const textRect = Rect.fromLTWH(80, 120, 60, 20);
    final image = ImageNote(id: 'image', rect: imageRect, imageKey: 'missing');
    page.imageNotes.add(image);
    controller.addStroke(page, stroke);
    final text = controller.addTextNote(page, textRect)..text = 'abc';
    controller.setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    final original = List.of(stroke.points);

    await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));
    // 枠は3つをまとめて囲む。テキストを含んでいても回転のつまみは出る。
    final frame = tester.widget<SelectionFrameOverlay>(
        find.byKey(const ValueKey('selection-frame')));
    expect(frame.showRotate, isTrue);

    // 枠の中をドラッグ(30, 12)。ドラッグ中はデータを変えない。
    final gesture = await _dragImagePoints(
        tester, page, const Offset(120, 100), const Offset(150, 112),
        hold: true);
    expect(stroke.points, original);
    expect(image.rect, imageRect);
    expect(text.rect, textRect);
    await gesture.up();
    await tester.pump();
    expect(stroke.points.first.dx, closeTo(130, 0.01));
    expect(stroke.points.first.dy, closeTo(92, 0.01));
    _expectRect(image.rect, imageRect.shift(const Offset(30, 12)));
    _expectRect(text.rect, textRect.shift(const Offset(30, 12)));

    controller.undo();
    await tester.pump();
    expect(stroke.points, original);
    expect(image.rect, imageRect);
    expect(text.rect, textRect);
    await controller.flush();
  });

  testWidgets('投げ縄の「選ぶもの」で画像をオフにすると、画像は選ばれない', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    const imageRect = Rect.fromLTWH(170, 55, 40, 30);
    final image = ImageNote(id: 'image', rect: imageRect, imageKey: 'missing');
    page.imageNotes.add(image);
    controller
      ..addStroke(page, _selectionTestStroke())
      ..setWritingFlag('lassoImages', false)
      ..setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));
    // 枠は手書きだけを囲む(画像は枠の外)。動かしても画像は動かない。
    await _dragImagePoints(
        tester, page, const Offset(120, 95), const Offset(150, 107));
    expect(image.rect, imageRect);
    expect(page.strokes.single.points.first.dx, closeTo(130, 0.01));
    await controller.flush();
  });

  testWidgets('四角の投げ縄は、四角に入ったものだけを選ぶ', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    final stroke = _selectionTestStroke();
    const inside = Rect.fromLTWH(60, 120, 40, 30);
    const outside = Rect.fromLTWH(200, 120, 40, 30);
    final imageIn = ImageNote(id: 'in', rect: inside, imageKey: 'missing');
    final imageOut = ImageNote(id: 'out', rect: outside, imageKey: 'missing');
    page.imageNotes.addAll([imageIn, imageOut]);
    controller
      ..addStroke(page, stroke)
      ..setWritingFlag('lassoRect', true)
      ..setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);

    // 対角にドラッグするだけで四角を引く(手書き・左下の画像は入り、右の画像は入らない)。
    await _dragImagePoints(
        tester, page, const Offset(50, 60), const Offset(180, 160));
    expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
    // 枠の中をドラッグして、選ばれたものだけが動くことを確かめる。
    await _dragImagePoints(
        tester, page, const Offset(120, 95), const Offset(150, 107));
    expect(stroke.points.first.dx, closeTo(130, 0.01));
    _expectRect(imageIn.rect, inside.shift(const Offset(30, 12)));
    expect(imageOut.rect, outside);
    controller.undo();
    await tester.pump();
    expect(imageIn.rect, inside);
    await controller.flush();
  });

  testWidgets('投げ縄の複製・削除は手書き・画像・テキストにまとめて効き、undo 1回で戻る', (tester) async {
    final repository = _CanvasRepository();
    final document = _canvasDocument();
    final page = document.pages.single;
    final controller = DocumentController(repository, document);
    final image = ImageNote(
        id: 'image',
        rect: const Rect.fromLTWH(170, 55, 40, 30),
        imageKey: 'missing');
    page.imageNotes.add(image);
    controller.addStroke(page, _selectionTestStroke());
    controller.addTextNote(page, const Rect.fromLTWH(80, 120, 60, 20)).text =
        'abc';
    controller.setTool(EditorTool.lasso);
    addTearDown(controller.dispose);
    await _pumpCanvas(tester, repository, controller);
    await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));

    await tester.tap(find.byTooltip('複製'));
    await tester.pump();
    expect(page.strokes, hasLength(2));
    expect(page.imageNotes, hasLength(2));
    expect(page.textNotes, hasLength(2));
    controller.undo();
    await tester.pump();
    expect(page.strokes, hasLength(1));
    expect(page.imageNotes, hasLength(1));
    expect(page.textNotes, hasLength(1));

    await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));
    await tester.tap(find.byTooltip('削除'));
    await tester.pump();
    expect(page.strokes, isEmpty);
    expect(page.imageNotes, isEmpty);
    expect(page.textNotes, isEmpty);
    controller.undo();
    await tester.pump();
    expect(page.strokes, hasLength(1));
    expect(page.imageNotes, [image]);
    expect(page.textNotes, hasLength(1));
    await controller.flush();
  });

  test('投げ縄の「選ぶもの」は最後の1つをオフにできない', () {
    final controller =
        DocumentController(_CanvasRepository(), _canvasDocument());
    addTearDown(controller.dispose);
    controller
      ..setLassoPick('lassoImages', false)
      ..setLassoPick('lassoTexts', false)
      ..setLassoPick('lassoStrokes', false);
    expect(controller.lassoPicksStrokes, isTrue);
    expect(controller.lassoPicksImages, isFalse);
    expect(controller.lassoPicksTexts, isFalse);
  });
  group('丸で囲んで選ぶ(Circle to Lasso)', () {
    Offset onCircle(double deg) {
      final r = deg * math.pi / 180;
      return Offset(150 + 50 * math.cos(r), 110 + 50 * math.sin(r));
    }

    Future<(DocumentController, StudyPage)> pumpPen(WidgetTester tester,
        {bool flag = true}) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document)
        ..setTool(EditorTool.pen);
      if (!flag) controller.setWritingFlag('circleToLasso', false);
      addTearDown(controller.dispose);
      controller.addStroke(
        page,
        Stroke(
          id: 'inside',
          color: 0xFF000000,
          width: 2,
          isMarker: false,
          points: [for (var x = 130.0; x <= 170; x += 5) Offset(x, 110)],
        ),
      );
      await _pumpCanvas(tester, repository, controller);
      return (controller, page);
    }

    Future<void> drawCircle(WidgetTester tester, StudyPage page) async {
      await _drawPath(tester, [
        for (var d = 0; d <= 360; d += 15)
          _imagePointOnScreen(tester, page, onCircle(d.toDouble())),
      ]);
    }

    Future<TestGesture> hold(WidgetTester tester, StudyPage page, Offset at,
        ui.PointerDeviceKind kind,
        {int ms = 450}) async {
      final gesture = await tester.createGesture(kind: kind);
      await gesture.down(_imagePointOnScreen(tester, page, at));
      await tester.pump(Duration(milliseconds: ms));
      return gesture;
    }

    testWidgets('丸を書いて指で長押しすると、丸の線が消えて中が投げ縄で選ばれ、取り消しには残らない', (tester) async {
      final (controller, page) = await pumpPen(tester);
      await drawCircle(tester, page);
      expect(page.strokes, hasLength(2));
      await tester.pump(const Duration(milliseconds: 300));

      final gesture =
          await hold(tester, page, onCircle(90), ui.PointerDeviceKind.touch);
      expect(controller.tool, EditorTool.lasso);
      expect(page.strokes.map((s) => s.id), ['inside'], reason: '丸の線は消える');
      expect(find.byKey(const ValueKey('page-long-press-menu')), findsNothing);
      expect(find.byTooltip('削除'), findsOneWidget, reason: '選択のメニューが出る');
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('page-long-press-menu')), findsNothing);

      // 取り消しは「insideを書いた」まで戻る(丸の線は履歴にない)。
      controller.undo();
      expect(page.strokes, isEmpty);
      await controller.flush();
    });

    testWidgets('Pencilの長押しでも同じ。丸から遠い所の長押しは選ばない', (tester) async {
      final (controller, page) = await pumpPen(tester);
      await drawCircle(tester, page);
      final far = await hold(
          tester, page, const Offset(150, 110), ui.PointerDeviceKind.touch);
      expect(controller.tool, EditorTool.pen);
      expect(page.strokes, hasLength(2));
      await far.up();
      await tester.pump(const Duration(milliseconds: 600));

      final pencil = await tester.createGesture(
        kind: ui.PointerDeviceKind.stylus,
        pointer: 77,
      );
      await pencil.down(_imagePointOnScreen(tester, page, onCircle(0)));
      await tester.pump(const Duration(milliseconds: 450));
      expect(controller.tool, EditorTool.lasso);
      expect(page.strokes.map((s) => s.id), ['inside']);
      await pencil.up();
      await tester.pump();
      expect(page.strokes.map((s) => s.id), ['inside'], reason: '点の線は残らない');
      await controller.flush();
    });

    testWidgets('1.5秒たつと忘れる', (tester) async {
      final (controller, page) = await pumpPen(tester);
      await drawCircle(tester, page);
      await tester.pump(const Duration(milliseconds: 1600));
      final late =
          await hold(tester, page, onCircle(90), ui.PointerDeviceKind.touch);
      expect(controller.tool, EditorTool.pen);
      expect(page.strokes, hasLength(2));
      await late.up();
      await tester.pump(const Duration(milliseconds: 600));
      await controller.flush();
    });

    testWidgets('設定「丸で囲んで選ぶ」をオフにすると長押ししても選ばない', (tester) async {
      final (controller, page) = await pumpPen(tester, flag: false);
      await drawCircle(tester, page);
      final g =
          await hold(tester, page, onCircle(90), ui.PointerDeviceKind.touch);
      expect(controller.tool, EditorTool.pen);
      expect(page.strokes, hasLength(2));
      await g.up();
      await tester.pump(const Duration(milliseconds: 600));
      await controller.flush();
    });

    testWidgets('開いた線(コの字)は覚えない', (tester) async {
      final (controller, page) = await pumpPen(tester);
      await _drawPath(tester, [
        for (final d in [0, 30, 60, 90, 120, 150, 180, 210, 240])
          _imagePointOnScreen(tester, page, onCircle(d.toDouble())),
      ]);
      final g =
          await hold(tester, page, onCircle(90), ui.PointerDeviceKind.touch);
      expect(controller.tool, EditorTool.pen);
      await g.up();
      await tester.pump(const Duration(milliseconds: 600));
      await controller.flush();
    });
  });

  group('ページの長押しメニュー', () {
    setUp(() => NoteClipboard.instance.clear());
    tearDown(() => NoteClipboard.instance.clear());

    const menuKey = ValueKey('page-long-press-menu');

    Future<(DocumentController, StudyPage)> pumpEmpty(
        WidgetTester tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      addTearDown(controller.dispose);
      await _pumpCanvas(tester, repository, controller);
      return (controller, page);
    }

    Future<TestGesture> press(WidgetTester tester, StudyPage page, Offset at,
        ui.PointerDeviceKind kind,
        {Offset? moveBy}) async {
      final gesture = await tester.createGesture(kind: kind);
      await gesture.down(_imagePointOnScreen(tester, page, at));
      await tester.pump(const Duration(milliseconds: 200));
      if (moveBy != null) {
        await gesture.moveBy(moveBy);
      }
      await tester.pump(const Duration(milliseconds: 400));
      return gesture;
    }

    testWidgets('指で長押し → ここに文字を入力 で、その点に1行の文字の箱ができ、キーボード用の入力欄が出る',
        (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      final gesture = await press(
          tester, page, const Offset(100, 80), ui.PointerDeviceKind.touch);
      expect(find.byKey(menuKey), findsOneWidget);
      expect(find.text('ここに文字を入力'), findsOneWidget);
      expect(find.text('写真を入れる'), findsOneWidget);
      expect(find.text('ペースト'), findsNothing);
      await gesture.up();
      await tester.pump();
      // 指を離してもメニューは残り、キャンバスには何も描かれない。
      expect(find.byKey(menuKey), findsOneWidget);
      expect(page.strokes, isEmpty);

      await tester.tap(find.text('ここに文字を入力'));
      await tester.pump();
      expect(find.byKey(menuKey), findsNothing);
      expect(page.textNotes, hasLength(1));
      final note = page.textNotes.single;
      expect(controller.tool, EditorTool.text);
      expect(note.rect.left, closeTo(100, 0.5));
      expect(note.rect.top, closeTo(80, 0.5));
      expect(note.rect.height, lessThan(page.imageHeight * 0.06 + 1));
      expect(find.byType(TextField), findsOneWidget);
      // 空のまま閉じる(新しい箱は消える)。保存の待ちを残さない。
      await tester.pumpWidget(const SizedBox());
      await controller.flush();
    });

    testWidgets('Apple Pencilの長押しではメニューを出さない', (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      final gesture = await press(
          tester, page, const Offset(100, 80), ui.PointerDeviceKind.stylus);
      expect(find.byKey(menuKey), findsNothing);
      await gesture.up();
      await tester.pump();
      expect(find.byKey(menuKey), findsNothing);
      await controller.flush();
    });

    testWidgets('長押しの途中で15px動かすとメニューは出ない', (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      final gesture = await press(
          tester, page, const Offset(100, 80), ui.PointerDeviceKind.touch,
          moveBy: const Offset(15, 0));
      expect(find.byKey(menuKey), findsNothing);
      await gesture.up();
      await tester.pump();
      expect(find.byKey(menuKey), findsNothing);
      await controller.flush();
    });

    testWidgets('2本目の指が触れると取り消される', (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      final first =
          await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await first
          .down(_imagePointOnScreen(tester, page, const Offset(100, 80)));
      await tester.pump(const Duration(milliseconds: 200));
      final second =
          await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await second
          .down(_imagePointOnScreen(tester, page, const Offset(200, 120)));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(menuKey), findsNothing);
      await first.up();
      await second.up();
      await tester.pump();
      await controller.flush();
    });

    testWidgets('指で描き始めていたら、メニューが出たときに書きかけの線を捨てる', (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      final gesture = await press(
          tester, page, const Offset(100, 80), ui.PointerDeviceKind.touch);
      expect(find.byKey(menuKey), findsOneWidget);
      await gesture.up();
      await tester.pump();
      expect(page.strokes, isEmpty);
      await controller.flush();
    });

    testWidgets('テキストの箱の上を長押しすると、その箱を選んでオブジェクトメニューを出す', (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      controller.addTextNote(page, const Rect.fromLTWH(80, 100, 80, 20)).text =
          'abc';
      await tester.pump();
      final gesture = await press(
          tester, page, const Offset(100, 110), ui.PointerDeviceKind.touch);
      await gesture.up();
      await tester.pump();
      expect(find.byKey(menuKey), findsNothing);
      expect(controller.tool, EditorTool.lasso);
      expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
      expect(find.byKey(const ValueKey('object-menu')), findsOneWidget);
      await controller.flush();
    });

    testWidgets('ペーストはクリップボードに中身があるときだけ出て、その点に貼る', (tester) async {
      final (controller, page) = await pumpEmpty(tester);
      controller.addStroke(page, _selectionTestStroke());
      await tester.pump();

      // 空のときは出ない。
      var gesture = await press(
          tester, page, const Offset(220, 160), ui.PointerDeviceKind.touch);
      expect(find.byKey(menuKey), findsOneWidget);
      expect(find.text('ペースト'), findsNothing);
      await gesture.up();
      await tester.pump();

      // コピーしてからは出る。
      controller.setTool(EditorTool.lasso);
      await tester.pump();
      await _lassoAround(tester, page, const Rect.fromLTRB(90, 70, 150, 120));
      await tester.tap(find.byTooltip('コピー'));
      await tester.pump();
      expect(controller.hasClipboardContent, isTrue);

      gesture = await press(
          tester, page, const Offset(220, 160), ui.PointerDeviceKind.touch);
      expect(find.text('ペースト'), findsOneWidget);
      await gesture.up();
      await tester.pump();
      await tester.tap(find.text('ペースト'));
      await tester.pump();
      expect(find.byKey(menuKey), findsNothing);
      expect(page.strokes, hasLength(2));
      final pasted = controller.takePendingSelection(page) ??
          SelectionSet(strokes: [page.strokes.last]);
      expect(pasted.bounds()!.center.dx, closeTo(220, 1));
      expect(pasted.bounds()!.center.dy, closeTo(160, 1));
      await controller.flush();
    });
  });

  group('オブジェクトメニューとアプリ内クリップボード', () {
    setUp(() => NoteClipboard.instance.clear());
    tearDown(() => NoteClipboard.instance.clear());

    Future<(DocumentController, StudyPage)> pumpMixed(
        WidgetTester tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      page.imageNotes.add(ImageNote(
          id: 'image',
          rect: const Rect.fromLTWH(170, 55, 40, 30),
          imageKey: 'missing'));
      controller.addStroke(page, _selectionTestStroke());
      controller.addTextNote(page, const Rect.fromLTWH(80, 120, 60, 20)).text =
          'abc';
      controller.setTool(EditorTool.lasso);
      addTearDown(controller.dispose);
      await _pumpCanvas(tester, repository, controller);
      await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));
      return (controller, page);
    }

    testWidgets('コピーして貼ると新しいidで増え、元は残り、貼ったものが選ばれ、undoは1回', (tester) async {
      final (controller, page) = await pumpMixed(tester);
      final oldIds = {
        for (final s in page.strokes) s.id,
        for (final i in page.imageNotes) i.id,
        for (final t in page.textNotes) t.id,
      };

      await tester.tap(find.byTooltip('コピー'));
      await tester.pump();
      expect(controller.hasClipboardContent, isTrue);
      expect(page.strokes, hasLength(1));

      // 長押しメニュー(P1-d)から呼ぶ入口。ページの別の場所へ貼る。
      final pasted = controller.pasteAt(page, const Offset(100, 100))!;
      await tester.pump();
      expect(page.strokes, hasLength(2));
      expect(page.imageNotes, hasLength(2));
      expect(page.textNotes, hasLength(2));
      for (final s in pasted.strokes) {
        expect(oldIds, isNot(contains(s.id)));
      }
      for (final i in pasted.images) {
        expect(oldIds, isNot(contains(i.id)));
        expect(i.imageKey, 'missing');
      }
      final bounds = pasted.bounds()!;
      expect(bounds.center.dx, closeTo(100, 1));
      expect(bounds.center.dy, closeTo(100, 1));
      // 貼ったものが投げ縄の選択になり、メニューが出る。
      expect(controller.tool, EditorTool.lasso);
      expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
      expect(find.byKey(const ValueKey('object-menu')), findsOneWidget);

      controller.undo();
      await tester.pump();
      expect(page.strokes, hasLength(1));
      expect(page.imageNotes, hasLength(1));
      expect(page.textNotes, hasLength(1));
      await controller.flush();
    });

    testWidgets('切り取りは消してクリップボードに入れ、undo 1回で戻り、貼り付けでも戻せる', (tester) async {
      final (controller, page) = await pumpMixed(tester);

      await tester.tap(find.byTooltip('切り取り'));
      await tester.pump();
      expect(page.strokes, isEmpty);
      expect(page.imageNotes, isEmpty);
      expect(page.textNotes, isEmpty);
      expect(find.byKey(const ValueKey('selection-frame')), findsNothing);
      expect(controller.hasClipboardContent, isTrue);

      controller.undo();
      await tester.pump();
      expect(page.strokes, hasLength(1));
      expect(page.imageNotes, hasLength(1));
      expect(page.textNotes, hasLength(1));

      // もう一度切って、貼り付けで戻す(元と同じ場所を少しずらして)。
      await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));
      await tester.tap(find.byTooltip('切り取り'));
      await tester.pump();
      controller.pasteClipboard(page);
      await tester.pump();
      expect(page.strokes, hasLength(1));
      expect(page.imageNotes, hasLength(1));
      expect(page.textNotes, hasLength(1));
      expect(find.byKey(const ValueKey('selection-frame')), findsOneWidget);
      await controller.flush();
    });

    testWidgets('同じ場所へ続けて貼ると少しずつずれる', (tester) async {
      final (controller, page) = await pumpMixed(tester);
      await tester.tap(find.byTooltip('コピー'));
      await tester.pump();
      final first = controller.pasteAt(page, const Offset(100, 100))!;
      final second = controller.pasteAt(page, const Offset(100, 100))!;
      await tester.pump();
      expect(second.bounds()!.left, greaterThan(first.bounds()!.left));
      await controller.flush();
    });

    testWidgets('画像の「…」→背面へで並びが変わり、undoで戻る。前面へ・画像として保存も並ぶ', (tester) async {
      final repository = _CanvasRepository();
      final document = _canvasDocument();
      final page = document.pages.single;
      final controller = DocumentController(repository, document);
      final back = ImageNote(
          id: 'back',
          rect: const Rect.fromLTWH(60, 50, 100, 60),
          imageKey: 'missing');
      final front = ImageNote(
          id: 'front',
          rect: const Rect.fromLTWH(90, 70, 100, 60),
          imageKey: 'missing');
      page.imageNotes.addAll([back, front]);
      controller.setTool(EditorTool.image);
      addTearDown(controller.dispose);
      await _pumpCanvas(tester, repository, controller);

      // 前にある画像(重なりの外側)を選ぶ。
      await tester
          .tapAt(_imagePointOnScreen(tester, page, const Offset(180, 120)));
      await tester.pump();
      await tester.tap(find.byTooltip('その他'));
      await tester.pumpAndSettle();
      expect(find.text('前面へ'), findsOneWidget);
      expect(find.text('画像として保存'), findsOneWidget);
      await tester.tap(find.text('背面へ'));
      await tester.pump();
      expect(page.imageNotes, [front, back]);

      controller.undo();
      await tester.pump();
      expect(page.imageNotes, [back, front]);
      await controller.flush();
    });

    testWidgets('キーボードの入口: コピー・複製・切り取り・削除は選んでいるものに効く', (tester) async {
      final (controller, page) = await pumpMixed(tester);

      expect(EditorCanvas.hasSelection(page.id), isTrue);
      expect(EditorCanvas.copySelection(page.id), isTrue);
      expect(controller.hasClipboardContent, isTrue);

      expect(EditorCanvas.duplicateSelection(page.id), isTrue);
      await tester.pump();
      expect(page.strokes, hasLength(2));
      expect(page.imageNotes, hasLength(2));

      // 複製した方が選ばれているので、削除すると元だけが残る。
      expect(EditorCanvas.deleteSelection(page.id), isTrue);
      await tester.pump();
      expect(page.strokes, hasLength(1));
      expect(page.imageNotes, hasLength(1));
      expect(page.imageNotes.single.id, 'image');
      expect(EditorCanvas.hasSelection(page.id), isFalse);
      expect(EditorCanvas.deleteSelection(page.id), isFalse);

      await _lassoAround(tester, page, const Rect.fromLTRB(70, 45, 230, 150));
      expect(EditorCanvas.copySelection(page.id, cut: true), isTrue);
      await tester.pump();
      expect(page.strokes, isEmpty);
      controller.undo();
      await tester.pump();
      expect(page.strokes, hasLength(1));
      await controller.flush();
    });
  });
}

Future<void> _drawPath(WidgetTester tester, List<Offset> points) async {
  await tester.sendEventToBinding(PointerDownEvent(
    pointer: 92,
    device: 92,
    position: points.first,
    kind: ui.PointerDeviceKind.stylus,
    buttons: kPrimaryButton,
    pressure: 0.5,
    pressureMin: 0,
    pressureMax: 1,
  ));
  for (var i = 1; i < points.length; i++) {
    await tester.sendEventToBinding(PointerMoveEvent(
      pointer: 92,
      device: 92,
      position: points[i],
      delta: points[i] - points[i - 1],
      kind: ui.PointerDeviceKind.stylus,
      buttons: kPrimaryButton,
      pressure: 0.5,
      pressureMin: 0,
      pressureMax: 1,
    ));
  }
  await tester.sendEventToBinding(PointerUpEvent(
    pointer: 92,
    device: 92,
    position: points.last,
    kind: ui.PointerDeviceKind.stylus,
    pressure: 0,
    pressureMin: 0,
    pressureMax: 1,
  ));
  await tester.pump();
}

/// いま出ているそろえ線(出ていなければ空)。
List<GuideLine> _guideLines(WidgetTester tester) {
  final found = find.byType(SelectionGuideLines);
  if (found.evaluate().isEmpty) return const [];
  return tester.widget<SelectionGuideLines>(found).lines;
}

/// 投げ縄で、四角い囲みを指でなぞって選ぶ。
Future<void> _lassoAround(
    WidgetTester tester, StudyPage page, Rect area) async {
  final gesture = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
  await gesture.down(_imagePointOnScreen(tester, page, area.topLeft));
  for (final p in [
    area.topRight,
    area.bottomRight,
    area.bottomLeft,
    area.topLeft + const Offset(0, 4),
  ]) {
    await gesture.moveTo(_imagePointOnScreen(tester, page, p));
  }
  await gesture.up();
  await tester.pump();
}

/// 指で [from] から [to] へなぞる(途中を1回はさむ)。[hold] なら離さずに返す。
Future<TestGesture> _dragImagePoints(
  WidgetTester tester,
  StudyPage page,
  Offset from,
  Offset to, {
  bool hold = false,
}) async {
  final gesture = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
  await gesture.down(_imagePointOnScreen(tester, page, from));
  await gesture.moveTo(_imagePointOnScreen(tester, page, (from + to) / 2));
  await gesture.moveTo(_imagePointOnScreen(tester, page, to));
  await tester.pump();
  if (!hold) {
    await gesture.up();
    await tester.pump();
  }
  return gesture;
}

Stroke _selectionTestStroke() => Stroke(
      id: 'selected-stroke',
      color: 0xFF000000,
      width: 2,
      isMarker: false,
      points: const [Offset(100, 80), Offset(140, 80), Offset(140, 110)],
    );
