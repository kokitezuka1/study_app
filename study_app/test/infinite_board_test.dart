import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/freeboard_layout.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/page_painter.dart';

class _Repository extends StudyRepository {
  @override
  Future<ui.Image> uiImage(String key) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 4, 4), Paint()..color = Colors.white);
    return recorder.endRecording().toImage(4, 4);
  }

  @override
  Uint8List? imageBytes(String key) => null;

  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyPage _boardPage() => StudyPage(
      id: 'board',
      imageKey: 'blank',
      imageWidth: 300,
      imageHeight: 200,
      infiniteBoard: true,
      boardLeft: 150,
      boardTop: 150,
      boardRight: 150,
      boardBottom: 150,
    );

Stroke _line(Offset a, Offset b) => Stroke(
    id: 's${a.dx}',
    points: [a, b],
    color: 0xFF000000,
    width: 2,
    isMarker: false);

void main() {
  test('書いたものが端に近づくと、その向きだけ広がる', () {
    final page = _boardPage();
    expect(freeboardBounds(page), const Rect.fromLTRB(-150, -150, 450, 350));

    // 右端の近く。
    expect(growBoardFor(page, const Rect.fromLTRB(100, 0, 420, 50)), isTrue);
    expect(page.boardRight, greaterThan(150));
    expect(page.boardLeft, 150);
    expect(page.boardTop, 150);

    // 真ん中なら広がらない。
    final before = freeboardBounds(page);
    expect(growBoardFor(page, const Rect.fromLTRB(0, 0, 100, 100)), isFalse);
    expect(freeboardBounds(page), before);

    // ずっと遠くまで描いても、届くまで広がる。
    growBoardFor(page, const Rect.fromLTRB(-2000, 0, 0, 10));
    expect(freeboardBounds(page).left, lessThan(-2000));

    // 無限でないページは広がらない。
    final normal =
        StudyPage(id: 'n', imageKey: 'k', imageWidth: 300, imageHeight: 200);
    expect(growBoardFor(normal, const Rect.fromLTRB(-500, 0, 0, 0)), isFalse);
  });

  test('広がった範囲を保存して読み戻せる', () {
    final page = _boardPage()..boardRight = 900;
    final back = StudyPage.fromJson(page.toJson());
    expect(back.infiniteBoard, isTrue);
    expect(
        freeboardInsets(back), const EdgeInsets.fromLTRB(150, 150, 900, 150));
    // 前からのページは、無限でも広がりもない。
    final old = StudyPage.fromJson(
        {'id': 'o', 'img': 'k', 'w': 300, 'h': 200, 'boardExpansion': 0});
    expect(old.infiniteBoard, isFalse);
    expect(freeboardInsets(old), EdgeInsets.zero);
  });

  test('線を書くと、保存のときに必要なだけ広がる', () {
    final page = _boardPage();
    final ctrl = DocumentController(
      _Repository(),
      StudyDocument(
        id: 'd',
        title: 'ボード',
        subject: '',
        createdAt: DateTime(2026, 10, 4),
        updatedAt: DateTime(2026, 10, 4),
        pages: [page],
      ),
    );
    addTearDown(ctrl.dispose);
    ctrl.addStroke(page, _line(const Offset(0, 0), const Offset(-140, 0)));
    expect(page.boardLeft, greaterThan(150));
  });

  testWidgets('最初はページが画面に収まり、広がっても見ている所は動かない', (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final page = _boardPage();
    final repository = _Repository();
    final ctrl = DocumentController(
      repository,
      StudyDocument(
        id: 'd',
        title: 'ボード',
        subject: '',
        createdAt: DateTime(2026, 10, 4),
        updatedAt: DateTime(2026, 10, 4),
        pages: [page],
      ),
      pencilInput: PencilInputService.inMemory(pencilDetected: true),
    );
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        ChangeNotifierProvider<DocumentController>.value(value: ctrl),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: EditorCanvas(
              page: page,
              onStickerTap: (_) {},
              onImageNoteTap: (_) {},
              onImageNoteCrop: (_) {},
              onImageRectPicked: (_) {},
              onQuestionTap: (_) {},
              vocabulary: const [],
              onVocabularyTap: (_) {},
            ),
          ),
        ),
      ),
    ));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pump();

    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer).first);
    Offset screenOf(Offset p) {
      final viewport = tester.getRect(find.byType(EditorCanvas));
      final insets = freeboardInsets(page);
      final bw = page.imageWidth + insets.horizontal;
      final bh = page.imageHeight + insets.vertical;
      final f = math.min(viewport.width / bw, viewport.height / bh);
      final c =
          Offset((viewport.width - bw * f) / 2, (viewport.height - bh * f) / 2);
      final m = viewer.transformationController!.value;
      final z = m.getMaxScaleOnAxis();
      final t = Offset(m.storage[12], m.storage[13]);
      return viewport.topLeft +
          t +
          (c + (p + Offset(insets.left, insets.top)) * f) * z;
    }

    // ページ(300x200)が900x600の画面にちょうど収まる。
    final topLeft = screenOf(Offset.zero);
    final bottomRight = screenOf(const Offset(300, 200));
    expect(bottomRight.dx - topLeft.dx, closeTo(900, 1));
    expect(bottomRight.dy - topLeft.dy, closeTo(600, 1));

    final watched = screenOf(const Offset(120, 80));
    ctrl.addStroke(page, _line(const Offset(0, 0), const Offset(-140, -140)));
    await tester.pump();
    expect(page.boardLeft, greaterThan(150), reason: '左上へ広がった');
    expect(screenOf(const Offset(120, 80)).dx, closeTo(watched.dx, 0.5));
    expect(screenOf(const Offset(120, 80)).dy, closeTo(watched.dy, 0.5));
    final width =
        screenOf(const Offset(300, 200)).dx - screenOf(Offset.zero).dx;
    expect(width, closeTo(900, 1), reason: '大きさも変わらない');
    await tester.pump(const Duration(milliseconds: 200));
  });

  test('無限フリーボードは、ページの縁を描かずボード全体にドットを敷く', () async {
    final page = _boardPage();
    final image = await _Repository().uiImage('blank');
    Future<(int, int)> render(bool seamless) async {
      final recorder = ui.PictureRecorder();
      const size = Size(600, 500);
      PagePainter(
        image: image,
        imageSize: Size(page.imageWidth, page.imageHeight),
        strokes: const [],
        workspaceInsets: freeboardInsets(page),
        boardColor: const Color(0xFFEEEEEE),
        seamlessBoard: seamless,
      ).paint(Canvas(recorder), size);
      final img = await recorder.endRecording().toImage(600, 500);
      final raw = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      int at(int x, int y) => raw.getUint8((y * 600 + x) * 4);
      // ページの外(左上の隅)の明るさと、ドットのような少し暗い点の数。
      var dots = 0;
      for (var i = 0; i < raw.lengthInBytes; i += 4) {
        final v = raw.getUint8(i);
        if (v > 120 && v < 235) dots++;
      }
      return (at(5, 5), dots);
    }

    final (outsideNormal, _) = await render(false);
    final (outsideSeamless, dots) = await render(true);
    expect(outsideNormal, 0xEE, reason: 'ふつうはページの外を作業領域の色で塗る');
    expect(outsideSeamless, greaterThan(0xEE), reason: '無限ボードは外も白い紙');
    expect(dots, greaterThan(500), reason: 'ボード全体にドット方眼');
  });
}
