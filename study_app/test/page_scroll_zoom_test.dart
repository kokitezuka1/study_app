import 'dart:async';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:flutter/services.dart';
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
    id: 'scroll',
    title: 'スクロール',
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

class _NoUserScroll extends ClampingScrollPhysics {
  const _NoUserScroll({super.parent});
  @override
  _NoUserScroll applyTo(ScrollPhysics? ancestor) =>
      _NoUserScroll(parent: buildParent(ancestor));
  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) => false;
}

Future<void> _pinch(WidgetTester tester,
    {required Offset a0,
    required Offset b0,
    required Offset a1,
    required Offset b1}) async {
  final g1 = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
  final g2 = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
  await g1.down(a0);
  await g2.down(b0);
  for (var i = 1; i <= 5; i++) {
    final t = i / 5;
    await g1.moveTo(Offset.lerp(a0, a1, t)!);
    await g2.moveTo(Offset.lerp(b0, b1, t)!);
  }
  await g1.up();
  await g2.up();
  await tester.pump();
}

Future<DocumentController> _pumpSingle(WidgetTester tester,
    {bool pencil = true, EditorTool tool = EditorTool.pen}) async {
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

Future<void> _tap(WidgetTester tester, Offset at, int ms) async {
  final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
  await g.down(at, timeStamp: Duration(milliseconds: ms));
  await g.up(timeStamp: Duration(milliseconds: ms + 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('横めくり', () {
    Future<(PageController, PageSnapDriver)> pump(WidgetTester tester) async {
      final controller = PageController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(
        home: PageView.builder(
          controller: controller,
          pageSnapping: false,
          physics: const _NoUserScroll(),
          itemCount: 10,
          itemBuilder: (_, i) => Center(child: Text('page $i')),
        ),
      ));
      return (controller, PageSnapDriver(controller));
    }

    testWidgets('指に合わせてページが動き、離すと近いページに合う', (tester) async {
      final (c, d) = await pump(tester);
      final w = c.position.viewportDimension;
      d.dragBy(-w * 0.3);
      expect(c.position.pixels, closeTo(w * 0.3, 0.01));
      d.dragBy(-w * 0.1);
      expect(c.position.pixels, closeTo(w * 0.4, 0.01));
      d.dragEnd(0, 10); // 止めて離した: 近いのは0ページ目
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(0, 0.01));

      d.dragBy(-w * 0.6);
      d.dragEnd(0, 10);
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(w, 0.01));
    });

    testWidgets('続けてはじくと、はじいた回数だけ進む', (tester) async {
      final (c, d) = await pump(tester);
      final w = c.position.viewportDimension;
      for (var i = 0; i < 5; i++) {
        d.dragBy(-40);
        d.dragEnd(-1500, 10);
        // 前のアニメーションが終わる前に次のはじき。
        await tester.pump(const Duration(milliseconds: 70));
      }
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(5 * w, 0.01));
    });

    testWidgets('1回のはじきで進むのは1ページ、戻るはじきで戻る', (tester) async {
      final (c, d) = await pump(tester);
      final w = c.position.viewportDimension;
      d.dragBy(-200);
      d.dragEnd(-4000, 10);
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(w, 0.01));
      d.dragBy(200);
      d.dragEnd(4000, 10);
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(0, 0.01));
      // 端では、はじいても先へは進まない。
      d.dragBy(200);
      d.dragEnd(4000, 10);
      await tester.pumpAndSettle();
      expect(c.position.pixels, closeTo(0, 0.01));
    });

    testWidgets('最後のページをさらに引っ張る・はじくとページを足す合図が出る', (tester) async {
      final (c, d) = await pump(tester);
      var added = 0;
      d.onPastEnd = () => added++;
      final w = c.position.viewportDimension;
      c.jumpTo(9 * w);
      await tester.pump();
      // 少しだけ引っ張って離す: 足さない。
      d.dragBy(-30);
      expect(c.position.pixels, greaterThan(9 * w));
      d.dragEnd(0, 10);
      await tester.pumpAndSettle();
      expect(added, 0);
      expect(c.position.pixels, closeTo(9 * w, 0.01));
      // 十分に引っ張って離す。
      d.dragBy(-100);
      d.dragEnd(0, 10);
      await tester.pumpAndSettle();
      expect(added, 1);
      expect(c.position.pixels, closeTo(9 * w, 0.01));
      // 最後のページでのはじき。
      d.dragBy(-20);
      d.dragEnd(-2000, 10);
      await tester.pumpAndSettle();
      expect(added, 2);
      // 途中のページのはじきでは足さない。
      c.jumpTo(3 * w);
      d.dragBy(-20);
      d.dragEnd(-2000, 10);
      await tester.pumpAndSettle();
      expect(added, 2);
    });

    testWidgets('拡大したページは、ページの中を先に動かし、端で初めてめくる', (tester) async {
      final repo = _Repo();
      final controller = DocumentController(repo, _doc(2),
          pencilInput: PencilInputService.inMemory(pencilDetected: true));
      addTearDown(controller.dispose);
      final pans = <Offset>[];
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
                onPanBy: pans.add,
                onPanEnd: (_) {},
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      // 2倍で、左へ30だけ動いた位置(右へなぞると30動かせる)。
      controller.pageView.value = Matrix4.diagonal3Values(2, 2, 1)
        ..setTranslationRaw(-30, 0, 0);
      await tester.pump();
      final center = tester.getCenter(find.byType(EditorCanvas));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(center);
      await g.moveBy(const Offset(20, 0));
      await tester.pump();
      expect(pans, isEmpty, reason: 'まだページの中で動かせる');
      await g.moveBy(const Offset(40, 0));
      await tester.pump();
      final handed = pans.fold(Offset.zero, (a, b) => a + b);
      expect(handed.dx, closeTo(30, 1));
      await g.up();
      await tester.pump(const Duration(milliseconds: 400));
    });
  });

  group('ダブルタップで拡大', () {
    testWidgets('指のダブルタップで2倍、もう一度で幅いっぱいに戻る(ページ単位)', (tester) async {
      final c = await _pumpSingle(tester);
      final center = tester.getCenter(find.byType(EditorCanvas));
      await _tap(tester, center, 0);
      await _tap(tester, center, 150);
      await tester.pumpAndSettle();
      expect(c.pageView.value.getMaxScaleOnAxis(), closeTo(2, 0.01));
      await _tap(tester, center, 1000);
      await _tap(tester, center, 1150);
      await tester.pumpAndSettle();
      expect(c.pageView.value.getMaxScaleOnAxis(), closeTo(1, 0.01));
      expect(c.currentPage.strokes, isEmpty);
    });

    testWidgets('指で書く設定のペンでは、ダブルタップは書き込みでズームしない', (tester) async {
      final c = await _pumpSingle(tester, pencil: false);
      final center = tester.getCenter(find.byType(EditorCanvas));
      await _tap(tester, center, 0);
      await _tap(tester, center, 150);
      await tester.pumpAndSettle();
      expect(c.pageView.value.getMaxScaleOnAxis(), closeTo(1, 0.01));
      await c.flush();
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('2本指のタップ(取り消し)や、間があいたタップでは拡大しない', (tester) async {
      final c = await _pumpSingle(tester);
      final center = tester.getCenter(find.byType(EditorCanvas));
      await _tap(tester, center, 0);
      await _tap(tester, center, 900);
      await tester.pumpAndSettle();
      expect(c.pageView.value.getMaxScaleOnAxis(), closeTo(1, 0.01));
      final a = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      final b = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await a.down(center, timeStamp: const Duration(milliseconds: 2000));
      await b.down(center + const Offset(60, 0),
          timeStamp: const Duration(milliseconds: 2000));
      await a.up(timeStamp: const Duration(milliseconds: 2050));
      await b.up(timeStamp: const Duration(milliseconds: 2050));
      await tester.pumpAndSettle();
      expect(c.pageView.value.getMaxScaleOnAxis(), closeTo(1, 0.01));
    });

    testWidgets('縦スクロールでは、ページ全体の共有ズームが2倍になり、戻る', (tester) async {
      final col = PageColumnController();
      addTearDown(col.dispose);
      final repo = _Repo();
      final doc = _doc(3);
      final controller = DocumentController(repo, doc,
          pencilInput: PencilInputService.inMemory(pencilDetected: true));
      addTearDown(controller.dispose);
      controller.setTool(EditorTool.view);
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
              panEnabled: true,
              itemBuilder: (_, i) => EditorCanvas(
                key: ValueKey(doc.pages[i].id),
                page: doc.pages[i],
                column: col,
                pageSwipeAxis: Axis.vertical,
                onPanBy: col.scrollBy,
                onPanEnd: col.fling,
                onStickerTap: (_) {},
                onImageNoteTap: (_) {},
                onImageNoteCrop: (_) {},
                onQuestionTap: (_) {},
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      final at = const Offset(500, 300);
      // タップした点の下の紙が、拡大しても同じ場所にある。
      final before = (at.dy + col.y) / col.scale;
      await _tap(tester, at, 0);
      await _tap(tester, at, 150);
      await tester.pumpAndSettle();
      expect(col.scale, closeTo(2, 0.01));
      expect(col.layoutScale, closeTo(2, 0.01));
      expect((at.dy + col.y) / col.scale, closeTo(before, 0.5));
      await _tap(tester, at, 1000);
      await _tap(tester, at, 1150);
      await tester.pumpAndSettle();
      expect(col.scale, closeTo(1, 0.01));
    });
  });

  group('ホイール・トラックパッド・キーボード', () {
    testWidgets('縦スクロール: ホイールでスクロール、⌘+ホイールで拡大', (tester) async {
      final c = PageColumnController();
      addTearDown(c.dispose);
      await tester.pumpWidget(MaterialApp(
        home: PageColumn(
          controller: c,
          pageCount: 4,
          currentIndex: 0,
          panEnabled: true,
          itemBuilder: (_, i) => ColoredBox(color: Colors.primaries[i]),
        ),
      ));
      final mouse = TestPointer(7, ui.PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(400, 300)));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 200)));
      await tester.pump();
      expect(c.y, closeTo(200, 0.01));
      expect(c.scale, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -150)));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.scale, greaterThan(1.5));
      expect(c.layoutScale, closeTo(c.scale, 1e-9));
    });

    testWidgets('ページ単位: ホイールでページ送り、⌘+ホイールで拡大、⌘0で戻る', (tester) async {
      final repo = _Repo();
      final controller = DocumentController(repo, _doc(2),
          pencilInput: PencilInputService.inMemory(pencilDetected: true));
      addTearDown(controller.dispose);
      var swipe = 0;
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
                onPageSwipe: (d) => swipe = d,
                onStickerTap: (_) {},
                onImageNoteTap: (_) {},
                onImageNoteCrop: (_) {},
                onQuestionTap: (_) {},
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      final center = tester.getCenter(find.byType(EditorCanvas));
      final mouse = TestPointer(8, ui.PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 80)));
      await tester.pump();
      expect(swipe, 1);
      expect(controller.pageView.value.getMaxScaleOnAxis(), closeTo(1, 1e-6));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.pageView.value.getMaxScaleOnAxis(), greaterThan(1.3));

      // キーボード: ⌘0 で戻り、⌘+ で拡大。
      expect(EditorCanvas.zoomPage('p0', ZoomCommand.fit), isTrue);
      await tester.pumpAndSettle();
      expect(controller.pageView.value.getMaxScaleOnAxis(), closeTo(1, 0.01));
      EditorCanvas.zoomPage('p0', ZoomCommand.zoomIn);
      await tester.pumpAndSettle();
      expect(
          controller.pageView.value.getMaxScaleOnAxis(), closeTo(1.25, 0.01));
      EditorCanvas.zoomPage('p0', ZoomCommand.fitWidth);
      await tester.pumpAndSettle();
      expect(controller.pageView.value.getMaxScaleOnAxis(),
          greaterThanOrEqualTo(1));
      EditorCanvas.zoomPage('p0', ZoomCommand.fit);
      await tester.pumpAndSettle();
      expect(controller.pageView.value.getMaxScaleOnAxis(), closeTo(1, 0.01));
    });

    testWidgets('縦スクロール: キーボードの拡大・縮小・幅に合わせる', (tester) async {
      final col = PageColumnController();
      addTearDown(col.dispose);
      final repo = _Repo();
      final doc = _doc(3);
      final controller = DocumentController(repo, doc,
          pencilInput: PencilInputService.inMemory(pencilDetected: true));
      addTearDown(controller.dispose);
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
              panEnabled: true,
              itemBuilder: (_, i) => EditorCanvas(
                key: ValueKey(doc.pages[i].id),
                page: doc.pages[i],
                column: col,
                pageSwipeAxis: Axis.vertical,
                onPanBy: col.scrollBy,
                onPanEnd: col.fling,
                onStickerTap: (_) {},
                onImageNoteTap: (_) {},
                onImageNoteCrop: (_) {},
                onQuestionTap: (_) {},
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      EditorCanvas.zoomPage('p0', ZoomCommand.zoomIn);
      await tester.pumpAndSettle();
      expect(col.scale, closeTo(1.25, 0.01));
      EditorCanvas.zoomPage('p0', ZoomCommand.zoomOut);
      await tester.pumpAndSettle();
      expect(col.scale, closeTo(1, 0.01));
      EditorCanvas.zoomPage('p0', ZoomCommand.fitWidth);
      await tester.pumpAndSettle();
      // 横長のページ(300x200)は画面の幅に収まるので、幅に合わせても等倍。
      expect(col.scale, greaterThanOrEqualTo(1));
      EditorCanvas.zoomPage('p0', ZoomCommand.fit);
      await tester.pumpAndSettle();
      expect(col.scale, closeTo(1, 0.01));
    });
  });

  group('縦スクロールの拡大', () {
    const view = Size(600, 800);

    Future<PageColumnController> pumpBoxes(WidgetTester tester,
        {int pages = 4, List<int>? changed}) async {
      final c = PageColumnController();
      addTearDown(c.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox.fromSize(
            size: view,
            child: PageColumn(
              controller: c,
              pageCount: pages,
              currentIndex: 0,
              panEnabled: true,
              onPageChanged: changed?.add,
              itemBuilder: (_, i) => ColoredBox(
                key: ValueKey('box$i'),
                color: Colors.primaries[i],
                child: Text('$i'),
              ),
            ),
          ),
        ),
      ));
      return c;
    }

    testWidgets('ピンチで全ページが同じ倍率になり、隙間なくつながる', (tester) async {
      final c = await pumpBoxes(tester);
      final origin = tester.getTopLeft(find.byType(PageColumn));
      // 1ページ目の上のほうでピンチ。
      await _pinch(tester,
          a0: origin + const Offset(250, 300),
          b0: origin + const Offset(350, 300),
          a1: origin + const Offset(200, 300),
          b1: origin + const Offset(400, 300));
      await tester.pump();
      expect(c.scale, closeTo(2, 0.01));
      expect(c.layoutScale, closeTo(2, 0.01));
      // 指の下の点は動かない: 始めの中心(300,300)の紙の点は今も(300,300)。
      expect((300 - c.tx) / c.scale, closeTo(300, 0.5));
      expect((300 + c.y) / c.scale, closeTo(300, 0.5));
      expect(c.viewport.height, greaterThan(300));

      // 1ページ目の下端と2ページ目の上端が見えるところまでスクロール。
      c.scrollBy(const Offset(0, -700));
      await tester.pump();
      final rects = <int, Rect>{};
      for (var i = 0; i < 4; i++) {
        final f = find.byKey(ValueKey('box$i'));
        if (f.evaluate().isNotEmpty) rects[i] = tester.getRect(f);
      }
      expect(rects.length, greaterThanOrEqualTo(2));
      final keys = rects.keys.toList()..sort();
      for (final i in keys) {
        expect(rects[i]!.width, closeTo(c.viewport.width * 2, 0.01));
        expect(rects[i]!.height, closeTo(c.viewport.height * 2, 0.01));
      }
      for (var k = 0; k + 1 < keys.length; k++) {
        expect(rects[keys[k + 1]]!.top, closeTo(rects[keys[k]]!.bottom, 0.01));
        expect(rects[keys[k + 1]]!.left, closeTo(rects[keys[k]]!.left, 0.01));
      }
      // 拡大したまま、続けてスクロールできる。
      final before = c.y;
      c.scrollBy(const Offset(0, -300));
      await tester.pump();
      expect(c.y, closeTo(before + 300, 0.01));
    });

    testWidgets('幅いっぱいより小さくならない・拡大中でも今のページが分かる', (tester) async {
      final changed = <int>[];
      final c = await pumpBoxes(tester, changed: changed);
      final origin = tester.getTopLeft(find.byType(PageColumn));
      await _pinch(tester,
          a0: origin + const Offset(200, 400),
          b0: origin + const Offset(400, 400),
          a1: origin + const Offset(280, 400),
          b1: origin + const Offset(320, 400));
      expect(c.scale, 1);
      c.setView(scale: 2);
      c.jumpToPage(2);
      await tester.pump();
      expect(c.page, closeTo(2, 0.001));
      expect(c.currentIndex, 2);
      expect(changed.last, 2);
      final top = tester.getTopLeft(find.byKey(const ValueKey('box2')));
      expect(top.dy, closeTo(origin.dy, 0.01));
      unawaited(c.animateToPage(0));
      await tester.pumpAndSettle();
      expect(c.currentIndex, 0);
      expect(c.y, closeTo(0, 0.01));
    });

    testWidgets('端を越えて引っ張ると重くなり、離すとゴムのように戻る', (tester) async {
      final c = await pumpBoxes(tester);
      c.scrollBy(const Offset(0, 100)); // 上端でさらに下へ引っ張る
      expect(c.y, lessThan(0));
      expect(c.y, greaterThan(-100)); // 指の動きより小さい
      expect(c.overscroll, greaterThan(0));
      c.fling(Offset.zero);
      await tester.pumpAndSettle();
      expect(c.y, closeTo(0, 0.6));

      // 下端でも同じ。
      c.setView(y: c.maxY);
      c.scrollBy(const Offset(0, -100));
      expect(c.y, greaterThan(c.maxY));
      c.fling(Offset.zero);
      await tester.pumpAndSettle();
      expect(c.y, closeTo(c.maxY, 0.6));
    });

    testWidgets('縦: 最後のページを引っ張って離すとページを足す合図', (tester) async {
      final c = await pumpBoxes(tester);
      var added = 0;
      c.onPastEnd = () => added++;
      c.setView(y: c.maxY);
      c.scrollBy(const Offset(0, -40));
      c.fling(Offset.zero);
      await tester.pumpAndSettle();
      expect(added, 0);
      c.scrollBy(const Offset(0, -300));
      expect(c.overscroll,
          greaterThanOrEqualTo(PageColumnController.pullToAddDistance));
      c.fling(Offset.zero);
      await tester.pumpAndSettle();
      expect(added, 1);
      // 途中では足さない。
      c.setView(y: 200);
      c.fling(const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(added, 1);
    });

    testWidgets('はじくと慣性で流れ、端では行き過ぎて戻る', (tester) async {
      final c = await pumpBoxes(tester);
      c.fling(const Offset(0, -3000));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.y, greaterThan(100));
      await tester.pumpAndSettle();
      expect(c.y, inInclusiveRange(0, c.maxY + 0.6));
    });

    testWidgets('拡大中のページに書くと、2ページ目でもページの座標に入る', (tester) async {
      final repo = _Repo();
      final doc = _doc(3);
      final controller = DocumentController(repo, doc,
          pencilInput: PencilInputService.inMemory(pencilDetected: false));
      addTearDown(controller.dispose);
      controller.setTool(EditorTool.pen);
      final col = PageColumnController();
      addTearDown(col.dispose);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: repo),
          ChangeNotifierProvider<DocumentController>.value(value: controller),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox.expand(
              child: PageColumn(
                controller: col,
                pageCount: doc.pages.length,
                currentIndex: controller.pageIndex,
                panEnabled: false,
                onPageChanged: controller.setPageIndex,
                itemBuilder: (_, i) => EditorCanvas(
                  key: ValueKey(doc.pages[i].id),
                  page: doc.pages[i],
                  column: col,
                  pageSwipeAxis: Axis.vertical,
                  onPanBy: col.scrollBy,
                  onPanEnd: col.fling,
                  onStickerTap: (_) {},
                  onImageNoteTap: (_) {},
                  onImageNoteCrop: (_) {},
                  onQuestionTap: (_) {},
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      // 3倍に拡大し、2ページ目の上のほうを画面に出す。
      col.setView(scale: 3, tx: -1200, y: col.viewport.height * 3 * 1 + 100);
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
      expect(col.currentIndex, 1);

      final page = doc.pages[1];
      final canvas = tester.getRect(find.byKey(const ValueKey('p1')));
      expect(canvas.width, closeTo(col.viewport.width * 3, 0.01));
      final scale = math.min(canvas.width / 300, canvas.height / 200);
      final origin = Offset(canvas.left + (canvas.width - 300 * scale) / 2,
          canvas.top + (canvas.height - 200 * scale) / 2);
      Offset onScreen(Offset p) => origin + p * scale;
      // 画面に見えている範囲のなかの点で書く。
      final visible = Offset.zero & col.viewport;
      final p0 = const Offset(220, 20);
      final p1 = const Offset(260, 60);
      expect(
          visible.contains(
              onScreen(p0) - tester.getTopLeft(find.byType(PageColumn))),
          isTrue,
          reason: '${onScreen(p0)}');
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(onScreen(p0));
      await g.moveTo(Offset.lerp(onScreen(p0), onScreen(p1), 0.5)!);
      await g.moveTo(onScreen(p1));
      await g.up();
      await tester.pump();
      expect(page.strokes, hasLength(1));
      expect(doc.pages[0].strokes, isEmpty);
      final pts = page.strokes.single.points;
      expect(pts.first.dx, closeTo(p0.dx, 1.0));
      expect(pts.first.dy, closeTo(p0.dy, 1.0));
      expect(pts.last.dx, closeTo(p1.dx, 1.0));
      expect(pts.last.dy, closeTo(p1.dy, 1.0));
      await controller.flush();
      await tester.pump(const Duration(milliseconds: 500));
    });
  });
}
