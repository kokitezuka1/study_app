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
import 'package:study_app/widgets/editor_canvas.dart';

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
  void Function(double)? onScrollBy,
  void Function(double)? onScrollEnd,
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
              onImageRectPicked: (_) {},
              onQuestionTap: (_) {},
              vocabulary: vocabulary,
              onVocabularyTap: onVocabularyTap,
              onPageSwipe: onPageSwipe,
              onScrollBy: onScrollBy,
              onScrollEnd: onScrollEnd,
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

  testWidgets('文字選択: なぞった範囲の文字をコピーし、暗記マーカーにできる', (tester) async {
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
    controller.setTool(EditorTool.textSelect);
    await _pumpCanvas(tester, repository, controller);
    await tester.pump();

    // 「鎌」から「府」までなぞる。
    await _drawPath(tester, [
      for (final x in const [55.0, 80.0, 105.0, 125.0])
        _imagePointOnScreen(tester, page, Offset(x, 90)),
    ]);
    await tester.pump();
    expect(find.text('コピー'), findsOneWidget);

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

  testWidgets('Pencilを浮かせると、ペン先の太さの円が出て、離れると消える', (tester) async {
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

  testWidgets('ペンケースのどのツールでも、浮かせるとペン先の円が出る', (tester) async {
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
      expect(tip, findsOneWidget, reason: '${tool.name}で円が出る');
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
                        onImageRectPicked: (_) {},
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
                        onImageRectPicked: (_) {},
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
    zoom.inkDowns.add(const Duration(seconds: 5));
    final left = tester.state(find.byKey(const ValueKey('page')))
        as NativeInkClient;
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
    expect(rightStrokes.single.width, closeTo(2 * leftScale / rightScale, 1e-6));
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
      onScrollBy: (d) => scrolled += d,
      onScrollEnd: (v) => released = v,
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
    final zoomed = Matrix4.diagonal3Values(2, 2, 1)..setTranslationRaw(-100, -50, 0);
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
    expect(tester.widget<EditorCanvas>(find.byType(EditorCanvas)).page.id, 'page2');
    expect(next, zoomed);
    await tester.pump(const Duration(milliseconds: 400));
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
