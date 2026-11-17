import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/page_column.dart';
import 'package:study_app/widgets/page_snap.dart';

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

StudyDocument _doc(int pages) {
  final now = DateTime(2026, 11, 16);
  return StudyDocument(
    id: 'paging',
    title: 'めくり',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      for (var i = 0; i < pages; i++)
        StudyPage(
            id: 'p$i',
            imageKey: 'background',
            imageWidth: 300,
            imageHeight: 200),
    ],
  );
}

Future<DocumentController> _pumpCanvas(
  WidgetTester tester, {
  EditorTool tool = EditorTool.pen,
  void Function(Offset)? onPanBy,
  void Function(Offset)? onPanEnd,
  void Function(int)? onPageSwipe,
  bool pencil = true,
}) async {
  final repo = _Repo();
  final controller = DocumentController(repo, _doc(2),
      pencilInput: PencilInputService.inMemory(pencilDetected: pencil));
  addTearDown(controller.dispose);
  controller.setTool(tool);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<StudyRepository>.value(value: repo),
      ChangeNotifierProvider<DocumentController>.value(value: controller),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: SizedBox.expand(
          child: EditorCanvas(
            page: controller.currentPage,
            onStickerTap: (_) {},
            onImageNoteTap: (_) {},
            onImageNoteCrop: (_) {},
            onQuestionTap: (_) {},
            onPanBy: onPanBy,
            onPanEnd: onPanEnd,
            onPageSwipe: onPageSwipe,
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
  await tester.pump();
  return controller;
}

Future<void> _drag(WidgetTester tester, Offset from, Offset by,
    {int steps = 6, int stepMs = 8}) async {
  final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
  var t = 0;
  await g.down(from, timeStamp: Duration(milliseconds: t));
  for (var i = 1; i <= steps; i++) {
    t += stepMs;
    await g.moveTo(from + by * (i / steps), timeStamp: Duration(milliseconds: t));
  }
  await g.up(timeStamp: Duration(milliseconds: t + 4));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('拡大中の速いパンが端に着いたとき', () {
    Future<(DocumentController, List<Offset>, List<Offset>)> pumpZoomed(
        WidgetTester tester) async {
      final pans = <Offset>[];
      final ends = <Offset>[];
      final c = await _pumpCanvas(tester,
          tool: EditorTool.view, onPanBy: pans.add, onPanEnd: ends.add);
      // 2倍。右へなぞると、あと30だけページの中を動かせる。
      c.pageView.value = Matrix4.diagonal3Values(2, 2, 1)
        ..setTranslationRaw(-30, 0, 0);
      await tester.pump();
      return (c, pans, ends);
    }

    testWidgets('端に着いて渡した距離が短いとき、はじきの速さは使わない(ページをめくらない)', (tester) async {
      final (_, pans, ends) = await pumpZoomed(tester);
      final center = tester.getCenter(find.byType(EditorCanvas));
      // 速く60動かす: 30はページの中、残り30だけ渡す(40未満)。
      await _drag(tester, center, const Offset(60, 0), steps: 4, stepMs: 4);
      expect(pans.fold<double>(0, (a, b) => a + b.dx), closeTo(30, 1));
      expect(ends, hasLength(1));
      expect(ends.single, Offset.zero);
    });

    testWidgets('十分に引っ張ったあと(渡した距離が長い)なら、はじきとして渡す', (tester) async {
      final (_, pans, ends) = await pumpZoomed(tester);
      final center = tester.getCenter(find.byType(EditorCanvas));
      await _drag(tester, center - const Offset(100, 0), const Offset(240, 0),
          steps: 12, stepMs: 8);
      expect(pans.fold<double>(0, (a, b) => a + b.dx), greaterThan(100));
      expect(ends.single.dx, greaterThan(300));
    });

    testWidgets('等倍の横めくりは、速くて短いはじきでも、これまでどおり渡す', (tester) async {
      final pans = <Offset>[];
      final ends = <Offset>[];
      await _pumpCanvas(tester,
          tool: EditorTool.view, onPanBy: pans.add, onPanEnd: ends.add);
      final center = tester.getCenter(find.byType(EditorCanvas));
      await _drag(tester, center, const Offset(-60, 0), steps: 4, stepMs: 4);
      expect(ends.single.dx, lessThan(-300));
    });
  });

  group('Pencilで書いている最中・直後の指は手のひら', () {
    testWidgets('Pencil使用の直後に触れた指ではページを動かさない。1秒以上あけたら動かす', (tester) async {
      final pans = <Offset>[];
      final c = await _pumpCanvas(tester,
          onPanBy: pans.add, onPanEnd: (_) {}, pencil: true);
      final center = tester.getCenter(find.byType(EditorCanvas));
      c.recordPencilInput();
      await _drag(tester, center, const Offset(-80, 0));
      expect(pans, isEmpty);
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await _drag(tester, center, const Offset(-80, 0));
      expect(pans, isNotEmpty);
    });
  });

  group('縦つなぎ', () {
    const view = Size(600, 800);

    Future<PageColumnController> pumpBoxes(WidgetTester tester) async {
      final c = PageColumnController();
      addTearDown(c.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox.fromSize(
            size: view,
            child: PageColumn(
              controller: c,
              pageCount: 4,
              currentIndex: 0,
              panEnabled: true,
              itemBuilder: (_, i) => ColoredBox(color: Colors.primaries[i]),
            ),
          ),
        ),
      ));
      return c;
    }

    testWidgets('下端: 強くはじくだけではページを足さない。実際に引っ張ったときだけ足す', (tester) async {
      final c = await pumpBoxes(tester);
      var added = 0;
      c.onPastEnd = () => added++;
      c.setView(y: c.maxY);
      c.scrollBy(const Offset(0, -30));
      c.fling(const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(added, 0, reason: '引っ張りが足りない');
      c.scrollBy(const Offset(0, -300));
      expect(c.overscroll,
          greaterThanOrEqualTo(PageColumnController.pullToAddDistance));
      // 横に大きくはじいて離したときは、縦の引っ張りではない。
      c.fling(const Offset(4000, -100));
      await tester.pumpAndSettle();
      expect(added, 0);
      c.setView(y: c.maxY);
      c.scrollBy(const Offset(0, -300));
      c.fling(const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(added, 1);
    });

    testWidgets('2本指のダブルタップ・2本指スクロールの揺れ(±4%)では倍率を変えない', (tester) async {
      final c = await pumpBoxes(tester);
      final origin = tester.getTopLeft(find.byType(PageColumn));
      final a = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      final b = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await a.down(origin + const Offset(250, 400));
      await b.down(origin + const Offset(350, 400));
      // 指の間が3%だけ広がる(100 → 103)。
      await a.moveTo(origin + const Offset(248.5, 400));
      await b.moveTo(origin + const Offset(351.5, 400));
      await a.up();
      await b.up();
      await tester.pump();
      expect(c.scale, 1.0);
      expect(c.layoutScale, 1.0);
      // はっきり広げれば拡大する。
      final a2 = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      final b2 = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await a2.down(origin + const Offset(250, 400));
      await b2.down(origin + const Offset(350, 400));
      await a2.moveTo(origin + const Offset(200, 400));
      await b2.moveTo(origin + const Offset(400, 400));
      await a2.up();
      await b2.up();
      await tester.pump();
      expect(c.scale, closeTo(2, 0.01));
    });

    testWidgets('わずかに拡大して終わったピンチは、幅いっぱいに戻す', (tester) async {
      final c = await pumpBoxes(tester);
      c.beginPinch(const Offset(300, 400));
      c.updatePinch(const Offset(300, 400), 1.005);
      expect(c.scale, greaterThan(1));
      c.endPinch();
      expect(c.scale, 1.0);
      expect(c.zoomed, isFalse);
    });

    testWidgets('見えているページかどうか', (tester) async {
      final c = await pumpBoxes(tester);
      expect(c.isPageVisible(0), isTrue);
      expect(c.isPageVisible(1), isFalse);
      c.setView(y: 400);
      expect(c.isPageVisible(0), isTrue);
      expect(c.isPageVisible(1), isTrue);
      expect(c.isPageVisible(2), isFalse);
    });
  });

  group('縦つなぎで、2本の指がページの境目をまたいで触れる', () {
    Future<(DocumentController, PageColumnController)> pumpColumn(
        WidgetTester tester,
        {EditorTool tool = EditorTool.pen,
        double zoom = 1,
        bool boundary = true}) async {
      final col = PageColumnController();
      addTearDown(col.dispose);
      final repo = _Repo();
      final doc = _doc(2);
      final controller = DocumentController(repo, doc,
          pencilInput: PencilInputService.inMemory(pencilDetected: false));
      addTearDown(controller.dispose);
      controller.setTool(tool);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: repo),
          ChangeNotifierProvider<DocumentController>.value(value: controller),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PageColumn(
              controller: col,
              pageCount: doc.pages.length,
              currentIndex: 0,
              panEnabled: false,
              itemBuilder: (context, i) => EditorCanvas(
                key: ValueKey(doc.pages[i].id),
                page: doc.pages[i],
                onStickerTap: (_) {},
                onImageNoteTap: (_) {},
                onImageNoteCrop: (_) {},
                onQuestionTap: (_) {},
                pageSwipeAxis: Axis.vertical,
                column: col,
                onPanBy: col.scrollBy,
                onPanEnd: col.fling,
                onPageSwipe: (_) {},
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      if (zoom != 1) {
        col.setView(scale: zoom, y: 0);
      } else if (boundary) {
        col.setView(y: col.viewport.height / 2);
      }
      await tester.pump();
      // 下のページの背景画像も読み込む。
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      return (controller, col);
    }

    testWidgets('1本ずつ別のページに触れても、2本指の1つの操作として扱い、線を書かない', (tester) async {
      final (c, col) = await pumpColumn(tester);
      final mid = tester.getTopLeft(find.byType(PageColumn)) +
          Offset(col.viewport.width / 2, col.viewport.height / 2);
      final a = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      final b = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await a.down(mid + const Offset(-50, -50));
      await a.moveBy(const Offset(10, 0));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      await b.down(mid + const Offset(50, 150));
      for (var i = 1; i <= 5; i++) {
        await a.moveBy(const Offset(-6, 0));
        await b.moveBy(const Offset(6, 0));
      }
      await a.up();
      await b.up();
      await tester.pump(const Duration(milliseconds: 600));
      for (final page in c.doc.pages) {
        expect(page.strokes, isEmpty, reason: '2本指のあいだに線は書かない');
      }
      expect(col.scale, greaterThan(1), reason: '広げたのでピンチになる');
      await c.flush();
    });

    for (final (zoom, gap) in [(1.0, 3.0), (2.0, 3.0), (2.0, 1.0)]) {
      testWidgets('消しゴムの大きさは、拡大($zoom倍)しても画面上で変わらない: 線から$gap離れた点', (tester) async {
        final (c, col) =
            await pumpColumn(tester, tool: EditorTool.eraser, zoom: zoom, boundary: false);
        c.setEraserType(EraserType.stroke);
        final page = c.doc.pages.first;
        page.strokes.add(Stroke(
            id: 'v',
            color: 0xFF000000,
            width: 0.4,
            isMarker: false,
            points: const [Offset(50, 20), Offset(50, 60)]));
        await tester.pump();
        final topLeft = tester.getTopLeft(find.byType(EditorCanvas).first);
        final fit = col.viewport.width * zoom / 300;
        final boardTop = (col.viewport.height * zoom - 200 * fit) / 2;
        // 画像の座標で、線から3だけ離れた点(画面では 3×fit px)。
        final touch = topLeft + Offset((50 + gap) * fit, boardTop + 40 * fit);
        final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
        await g.down(touch);
        await g.moveBy(const Offset(0, 1));
        await g.up();
        await tester.pump(const Duration(milliseconds: 100));
        // 消しゴムの半径は画像の座標で 4.2÷拡大率(画面上では同じ大きさ)。
        // 3離れた点は、等倍なら届き、2倍なら届かない。1離れた点はどちらでも届く。
        expect(page.strokes.isEmpty, gap < 4.2 / zoom);
        await c.flush();
        await tester.pump(const Duration(milliseconds: 600));
      });
    }

    testWidgets('表示ツール(読み取り専用)の指のドラッグで、縦つなぎがスクロールする(二重には動かない)', (tester) async {
      final (c, col) =
          await pumpColumn(tester, tool: EditorTool.view, boundary: false);
      c.setReadOnly(true);
      await tester.pump();
      expect(col.y, 0);
      final origin = tester.getTopLeft(find.byType(PageColumn));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(origin + const Offset(400, 300));
      for (var i = 1; i <= 5; i++) {
        await g.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(col.y, closeTo(100, 1), reason: '指と同じだけ(1:1)');
      await g.up();
      await tester.pump(const Duration(seconds: 2));
      expect(col.y, greaterThanOrEqualTo(100));
      final settled = col.y;
      await tester.pump(const Duration(seconds: 3));
      expect(col.y, settled, reason: '慣性は止まる');
    });

    testWidgets('拡大した縦つなぎの表示ツールのパン: 横にも指についてくる', (tester) async {
      final (c, col) =
          await pumpColumn(tester, tool: EditorTool.view, boundary: false);
      c.setReadOnly(true);
      col.setView(scale: 2, tx: 0, y: 0);
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      final origin = tester.getTopLeft(find.byType(PageColumn));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(origin + const Offset(500, 300));
      for (var i = 1; i <= 5; i++) {
        await g.moveBy(const Offset(-30, -10));
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(col.tx, closeTo(-150, 1));
      expect(col.y, closeTo(50, 1));
      await g.up();
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('下のページに触れると、そのページが「いまのページ」になる', (tester) async {
      final (c, col) = await pumpColumn(tester);
      expect(c.pageIndex, 0);
      final origin = tester.getTopLeft(find.byType(PageColumn));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(origin + const Offset(400, 450));
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.pageIndex, 1);
      // 画面の真ん中のページが変わるわけではない(見えているページは動かさない)。
      expect(col.isPageVisible(0), isTrue);
      await c.flush();
      await tester.pump(const Duration(milliseconds: 600));
    });

    testWidgets('別のページに触れた2本指のダブルタップで、元に戻す', (tester) async {
      final (c, col) = await pumpColumn(tester);
      col.setView(y: 0);
      await tester.pump();
      final origin = tester.getTopLeft(find.byType(PageColumn));
      // まず1本指で、1ページ目に線を書く(指で書く設定)。
      final pen = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await pen.down(origin + const Offset(100, 100),
          timeStamp: const Duration(milliseconds: 0));
      for (var i = 1; i <= 6; i++) {
        await pen.moveTo(origin + Offset(100 + i * 20, 100),
            timeStamp: Duration(milliseconds: i * 10));
      }
      await pen.up(timeStamp: const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.doc.pages.first.strokes, hasLength(1));
      // 境目: ページ1の下端とページ2の上端をまたぐ。
      col.setView(y: col.viewport.height / 2);
      await tester.pump();
      final mid = origin +
          Offset(col.viewport.width / 2, col.viewport.height / 2);
      Future<void> twoFingerTap(int ms) async {
        final a = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
        final b = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
        await a.down(mid + const Offset(-30, -50),
            timeStamp: Duration(milliseconds: ms));
        // 1本目で下のページの画像が読み直されることがあるので、読み込みを待つ。
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump();
        await b.down(mid + const Offset(30, 150),
            timeStamp: Duration(milliseconds: ms));
        await a.up(timeStamp: Duration(milliseconds: ms + 40));
        await b.up(timeStamp: Duration(milliseconds: ms + 40));
        await tester.pump(const Duration(milliseconds: 20));
      }

      await twoFingerTap(1000);
      expect(c.doc.pages.first.strokes, hasLength(1), reason: '1回目は記録するだけ');
      await twoFingerTap(1150);
      expect(c.doc.pages.first.strokes, isEmpty);
      await c.flush();
      await tester.pump(const Duration(milliseconds: 600));
    });
  });

  group('見えているページとコントローラの位置のずれ', () {
    test('横めくり: 真ん中のページが違えばずれている', () {
      expect(pageViewDesynced(target: 2, shown: 2), isFalse);
      expect(pageViewDesynced(target: 1, shown: 2), isTrue);
      expect(pageViewDesynced(target: 1, shown: null), isFalse);
    });

    test('縦つなぎ: いまのページが画面に見えていれば、真ん中でなくてもずれていない', () {
      expect(pageViewDesynced(target: 1, visible: (i) => i == 1 || i == 0),
          isFalse);
      expect(pageViewDesynced(target: 3, visible: (i) => i == 1 || i == 0),
          isTrue);
    });

    testWidgets('PageViewを動かしてからコントローラ側が別のページを指すと、ずれを検出できる', (tester) async {
      final pc = PageController();
      addTearDown(pc.dispose);
      await tester.pumpWidget(MaterialApp(
        home: PageView.builder(
          controller: pc,
          itemCount: 5,
          itemBuilder: (_, i) => Center(child: Text('p$i')),
        ),
      ));
      pc.jumpToPage(3);
      await tester.pump();
      expect(pageViewDesynced(target: 3, shown: pc.page?.round()), isFalse);
      expect(pageViewDesynced(target: 1, shown: pc.page?.round()), isTrue);
    });
  });
}
