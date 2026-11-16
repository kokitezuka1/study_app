import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/page_text_layout.dart';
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
