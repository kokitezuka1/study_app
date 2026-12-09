import 'package:flutter/rendering.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/freeboard_layout.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/page_column.dart';

class _Repo extends StudyRepository {
  _Repo()
      : bytes = Uint8List.fromList(
            image.encodePng(image.Image(width: 300, height: 200)));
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

void main() {
  for (final expansion in [0.0, 0.18]) {
    testWidgets('縦つなぎ: 倍率を変えても、画像・線のページの中での位置は変わらない(フリーボード $expansion)',
        (tester) async {
      await _run(tester, expansion);
    });
  }
}

Future<void> _run(WidgetTester tester, double expansion) async {
  {
    tester.view.physicalSize = const Size(1000, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 12, 9);
    final m = 300 * expansion;
    final bw = 300 + 2 * m;
    final note = ImageNote(
        id: 'n1', rect: const Rect.fromLTWH(30, 20, 90, 60), imageKey: 'k');
    final doc = StudyDocument(
      id: 'd',
      title: 't',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(
            id: 'p0',
            imageKey: 'b',
            imageWidth: 300,
            imageHeight: 200,
            freeboardExpansion: expansion,
            imageNotes: [
              note
            ],
            strokes: [
              Stroke(
                  id: 's1',
                  color: 0xFFFF0000,
                  width: 6,
                  isMarker: false,
                  points: [for (var x = 10.0; x <= 70; x += 5) Offset(x, 100)])
            ]),
        StudyPage(id: 'p1', imageKey: 'b', imageWidth: 300, imageHeight: 200),
      ],
    );
    final repo = _Repo();
    final ctrl = DocumentController(repo, doc,
        pencilInput: PencilInputService.inMemory(pencilDetected: true));
    addTearDown(ctrl.dispose);
    final column = PageColumnController();
    addTearDown(column.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repo),
        ChangeNotifierProvider<DocumentController>.value(value: ctrl),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: RepaintBoundary(
              key: const ValueKey('shot'),
              child: PageColumn(
                controller: column,
                pageCount: 2,
                currentIndex: 0,
                panEnabled: false,
                pageAspect: (i) {
                  final b = freeboardBounds(doc.pages[i]);
                  return b.height / b.width;
                },
                itemBuilder: (_, i) => EditorCanvas(
                  key: ValueKey('c$i'),
                  page: doc.pages[i],
                  column: column,
                  onStickerTap: (_) {},
                  onImageNoteTap: (_) {},
                  onImageNoteCrop: (_) {},
                  onQuestionTap: (_) {},
                ),
              )),
        ),
      ),
    ));
    await tester.pump();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    Future<void> check(String s) async {
      final page = tester.getRect(find.byKey(const ValueKey('c0')));
      final img = tester.getRect(find.byKey(const ValueKey('image-n1')));
      expect((img.left - page.left) / page.width, closeTo((30 + m) / bw, 2e-3),
          reason: 'scale $s left');
      expect((img.top - page.top) / page.width, closeTo((20 + m) / bw, 2e-3),
          reason: 'scale $s top');
      expect(img.width / page.width, closeTo(90 / bw, 1e-3));
      // 手書きの線(赤)の中心も、同じ割合の位置にある。
      final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')));
      final shot = (await tester.runAsync(() => boundary.toImage()))!;
      final data = (await tester.runAsync(
          () => shot.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      double sx = 0, sy = 0, n = 0;
      for (var y = 0; y < shot.height; y++) {
        for (var x = 0; x < shot.width; x++) {
          final o = (y * shot.width + x) * 4;
          if (data.getUint8(o) > 200 &&
              data.getUint8(o + 1) < 60 &&
              data.getUint8(o + 2) < 60) {
            sx += x;
            sy += y;
            n++;
          }
        }
      }
      expect(n, greaterThan(50), reason: 'scale $s: 赤い線が見えない');
      expect((sx / n - page.left) / page.width, closeTo((40 + m) / bw, 5e-3),
          reason: 'scale $s: 線のx');
      expect((sy / n - page.top) / page.width, closeTo((100 + m) / bw, 5e-3),
          reason: 'scale $s: 線のy');
    }

    for (final s in [1.0, 1.7, 3.0]) {
      column.setView(scale: s, tx: 0, y: 0);
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      await check('$s');
    }
    // ピンチの途中(キャンバスは作り直さず、見た目だけ拡大している)と、離したあと。
    column.setView(scale: 1, tx: 0, y: 0);
    await tester.pump();
    column.beginPinch(const Offset(2, 2));
    column.updatePinch(const Offset(2, 2), 2.2);
    await tester.pump();
    await check('pinch-mid');
    column.endPinch();
    await tester.pump();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await check('pinch-end');
  }
}
