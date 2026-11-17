import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';

class _Repo extends StudyRepository {
  _Repo()
      : bytes = Uint8List.fromList(
          image.encodePng(image.Image(width: 300, height: 200)),
        );
  final Uint8List bytes;
  @override
  Future<ui.Image> uiImage(String key) => decodeUiImage(bytes);
  @override
  Future<void> save(StudyDocument doc) async {}
  @override
  Uint8List? imageBytes(String key) => bytes;
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => bytes;
}

StudyDocument _doc() {
  final now = DateTime(2026, 7, 20);
  return StudyDocument(
    id: 'd',
    title: 't',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(
          id: 'p', imageKey: 'bg', imageWidth: 300, imageHeight: 200),
    ],
  );
}

Future<DocumentController> _pump(WidgetTester tester) async {
  final repo = _Repo();
  final ctrl = DocumentController(repo, _doc());
  addTearDown(ctrl.dispose);
  ctrl.setTool(EditorTool.pen);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<StudyRepository>.value(value: repo),
      ChangeNotifierProvider<DocumentController>.value(value: ctrl),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: SizedBox.expand(
          child: EditorCanvas(
            page: ctrl.currentPage,
            onStickerTap: (_) {},
            onImageNoteTap: (_) {},
            onImageNoteCrop: (_) {},
            onQuestionTap: (_) {},
            vocabulary: const [],
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)));
  await tester.pump();
  return ctrl;
}

Future<void> _trace(
    WidgetTester tester, TestGesture g, List<Offset> corners) async {
  for (var i = 0; i < corners.length - 1; i++) {
    for (var s = 1; s <= 12; s++) {
      await g.moveTo(corners[i] + (corners[i + 1] - corners[i]) * (s / 12));
    }
  }
}

void main() {
  testWidgets('描いて止めた図形は、ペンを動かすと図形(や始点)を中心に拡大縮小・回転する', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ctrl = await _pump(tester);
    final page = ctrl.currentPage;
    final base = tester.getCenter(find.byType(EditorCanvas)) -
        const Offset(120, 80);
    final tri = [
      base + const Offset(0, 160),
      base + const Offset(240, 160),
      base + const Offset(120, 0),
      base + const Offset(0, 160),
    ];
    final g = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await g.down(tri.first);
    await _trace(tester, g, tri);
    await tester.pump(const Duration(milliseconds: 500)); // 止める
    await g.moveTo(tri.first + const Offset(-1, -3));
    await g.up();
    await tester.pump();
    expect(page.strokes, hasLength(1));
    expect(page.strokes.single.shape, StrokeShape.polygon);
    expect(page.strokes.single.points.length, 3);
    final width0 = _span(page.strokes.single.points);

    // 止めたまま遠くへ動かすと、大きくなる。
    page.strokes.clear();
    final g2 = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await g2.down(tri.first);
    await _trace(tester, g2, tri);
    await tester.pump(const Duration(milliseconds: 500));
    // 描き終わり(始点付近)から、図形の中心から遠ざかるように引く
    await g2.moveTo(tri.first + const Offset(-100, 60));
    await g2.up();
    await tester.pump();
    expect(page.strokes, hasLength(1));
    expect(_span(page.strokes.single.points), greaterThan(width0 * 1.5));
    await tester.pump(const Duration(seconds: 5)); // ホバー表示のタイマー
  });

  testWidgets('図形ツール(自動): 描いた形を図形にして置き、投げ縄に切り替わる', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ctrl = await _pump(tester);
    ctrl.setTool(EditorTool.shape);
    expect(ctrl.shapeAuto, isTrue);
    final page = ctrl.currentPage;
    final base = tester.getCenter(find.byType(EditorCanvas)) -
        const Offset(120, 80);
    final box = [
      base,
      base + const Offset(240, 0),
      base + const Offset(240, 160),
      base + const Offset(0, 160),
      base + const Offset(0, 4),
    ];
    final g = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await g.down(box.first);
    await _trace(tester, g, box);
    await g.up();
    await tester.pump();
    expect(page.strokes, hasLength(1));
    expect(page.strokes.single.shape, StrokeShape.rectangle);
    expect(ctrl.tool, EditorTool.lasso, reason: '置いたあとは投げ縄(その図形が選ばれる)');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('図形ツールで図形の種類を選ぶと、従来のドラッグで引く方式になる', (tester) async {
    final ctrl = await _pump(tester);
    ctrl.setShapeTool(StrokeShape.ellipse);
    expect(ctrl.shapeAuto, isFalse);
    ctrl.setShapeAuto();
    expect(ctrl.shapeAuto, isTrue);
  });

  testWidgets('テキストツール: 入力中にほかの所をタップすると、投げ縄に戻る', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ctrl = await _pump(tester);
    ctrl.setTool(EditorTool.text);
    final page = ctrl.currentPage;
    final c = tester.getCenter(find.byType(EditorCanvas));
    await tester.tapAt(c + const Offset(-200, -150));
    await tester.pump();
    expect(page.textNotes, hasLength(1));
    expect(ctrl.tool, EditorTool.text, reason: '入力中はテキストツールのまま');
    await tester.enterText(find.byType(EditableText), '答え');
    await tester.pump();
    await tester.tapAt(c + const Offset(150, 100));
    await tester.pump();
    expect(ctrl.tool, EditorTool.lasso);
    expect(page.textNotes, hasLength(1), reason: '2つ目の箱は作らない');
    expect(page.textNotes.single.text, '答え');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('⌘A相当: ページの中身をすべて選んで投げ縄になり、Esc相当で外れる', (tester) async {
    final ctrl = await _pump(tester);
    final page = ctrl.currentPage;
    page.strokes.add(Stroke(
        id: 'a',
        color: 1,
        width: 2,
        isMarker: false,
        points: const [Offset(10, 10), Offset(50, 50)]));
    ctrl.setTool(EditorTool.pen);
    await tester.pump();
    expect(EditorCanvas.selectAll(page.id), isTrue);
    expect(ctrl.tool, EditorTool.lasso);
    expect(EditorCanvas.hasSelection(page.id), isTrue);
    expect(EditorCanvas.clearSelection(page.id), isTrue);
    expect(EditorCanvas.hasSelection(page.id), isFalse);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('読み取り専用: ペンで書いても何も起きず、ツールも変えられない。解除で元に戻る', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ctrl = await _pump(tester);
    final page = ctrl.currentPage;
    ctrl.setTool(EditorTool.marker);
    ctrl.setReadOnly(true);
    await tester.pump();
    expect(ctrl.readOnly, isTrue);
    expect(ctrl.tool, EditorTool.view);

    final c = tester.getCenter(find.byType(EditorCanvas));
    final g = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await g.down(c);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(c + Offset(i * 8.0, i * 4.0));
    }
    await g.up();
    await tester.pump();
    expect(page.strokes, isEmpty, reason: '読み取り専用ではペンで書けない');

    ctrl.setTool(EditorTool.pen);
    expect(ctrl.tool, EditorTool.view, reason: 'ツールは変えられない');
    ctrl.selectPenSlot(0);
    expect(ctrl.tool, EditorTool.view);
    expect(ctrl.canUndo, isFalse);

    ctrl.setReadOnly(false);
    expect(ctrl.tool, EditorTool.marker, reason: '解除すると読み取り専用にする前のツールへ');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('「描いて止める」がオフなら、止めてから離しても図形にならない(Flutterの経路)', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ctrl = await _pump(tester);
    final slot = ctrl.activeSlotIndex!;
    ctrl.updatePenSlot(slot, ctrl.penCase[slot].copyWith(holdToShape: false));
    expect(ctrl.currentPenStyle.holdToShape, isFalse);
    final page = ctrl.currentPage;
    final base = tester.getCenter(find.byType(EditorCanvas)) -
        const Offset(120, 80);
    final box = [
      base,
      base + const Offset(240, 0),
      base + const Offset(240, 160),
      base + const Offset(0, 160),
      base,
    ];
    final g = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    var t = 0;
    await g.down(box.first, timeStamp: Duration(milliseconds: t));
    for (var i = 0; i < box.length - 1; i++) {
      for (var s = 1; s <= 12; s++) {
        t += 8;
        await g.moveTo(box[i] + (box[i + 1] - box[i]) * (s / 12),
            timeStamp: Duration(milliseconds: t));
      }
    }
    await tester.pump(const Duration(milliseconds: 500)); // 止める
    await g.up(timeStamp: Duration(milliseconds: t + 600));
    await tester.pump();
    expect(page.strokes, hasLength(1));
    expect(page.strokes.single.shape, isNull, reason: 'オフなら手書きの線のまま');
    await ctrl.flush();
    await tester.pump(const Duration(seconds: 5));
  });

}

double _span(List<Offset> pts) {
  var best = 0.0;
  for (final a in pts) {
    for (final b in pts) {
      best = math.max(best, (a - b).distance);
    }
  }
  return best;
}
