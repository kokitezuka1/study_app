import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/widgets/page_column.dart';

/// 縦スクロールで、ページの形がばらばらでも、ページ同士が一定の細いすき間で
/// 途切れなくつながる(スクロール中も、拡大しても変わらない)ことを確かめる。
void main() {
  const view = Size(600, 800);
  // 高さ÷幅: 縦長(A4)・横長(スライド)・正方形・とても縦長が混ざる。
  const aspects = [1.414, 0.5625, 1.0, 2.0, 0.75, 1.414];

  Widget host(PageColumnController c, double width, int current) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: width,
            height: view.height,
            child: PageColumn(
              controller: c,
              pageCount: aspects.length,
              currentIndex: current,
              panEnabled: true,
              pageAspect: (i) => aspects[i],
              itemBuilder: (_, i) => ColoredBox(
                key: ValueKey('box$i'),
                color: Colors.primaries[i],
              ),
            ),
          ),
        ),
      );

  Future<PageColumnController> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(700, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = PageColumnController();
    addTearDown(c.dispose);
    await tester.pumpWidget(host(c, view.width, 0));
    return c;
  }

  Map<int, Rect> visible(WidgetTester tester) => {
        for (var i = 0; i < aspects.length; i++)
          if (find.byKey(ValueKey('box$i')).evaluate().isNotEmpty)
            i: tester.getRect(find.byKey(ValueKey('box$i'))),
      };

  void expectTight(Map<int, Rect> rects, double scale) {
    final keys = rects.keys.toList()..sort();
    for (var k = 0; k + 1 < keys.length; k++) {
      expect(keys[k + 1], keys[k] + 1);
      expect(rects[keys[k + 1]]!.top - rects[keys[k]]!.bottom,
          closeTo(PageColumnController.pageGap * scale, 0.01),
          reason: 'page ${keys[k]} と ${keys[k + 1]} の間');
    }
    for (final i in keys) {
      expect(rects[i]!.width, closeTo(view.width * scale, 0.01));
      expect(rects[i]!.height, closeTo(view.width * scale * aspects[i], 0.01));
    }
  }

  testWidgets('形の違うページが、スクロール中ずっと同じ細いすき間でつながる', (tester) async {
    final c = await pump(tester);
    var checked = 0;
    for (var step = 0; step < 90; step++) {
      final rects = visible(tester);
      if (rects.length >= 2) {
        expectTight(rects, 1);
        checked++;
      }
      // 見えているページが画面の下端まで続く(すき間以外に背景が見えない)。
      if (c.y < c.maxY - 1) {
        final last = rects.keys.reduce((a, b) => a > b ? a : b);
        final top = tester.getTopLeft(find.byType(PageColumn)).dy;
        expect(
            rects[last]!.bottom - top,
            greaterThanOrEqualTo(
                view.height - PageColumnController.pageGap - 0.01));
      }
      c.scrollBy(const Offset(0, -45), rubber: false);
      await tester.pump();
    }
    expect(checked, greaterThan(20));
    expect(c.y, closeTo(c.maxY, 0.01));
  });

  testWidgets('拡大しても、すき間は倍率に比例して縮み・広がる', (tester) async {
    final c = await pump(tester);
    for (final s in [2.0, 3.5, 1.0]) {
      c.setView(scale: s, y: 0);
      await tester.pump();
      // 2ページ目と3ページ目の境目が画面の真ん中に来る位置。
      final boundary = view.width * (aspects[0] + aspects[1]) +
          2 * PageColumnController.pageGap;
      c.setView(y: boundary * s - view.height / 2);
      await tester.pump();
      final rects = visible(tester);
      expect(rects.length, greaterThanOrEqualTo(2));
      expectTight(rects, s);
    }
  });

  testWidgets('ページへ移動すると、そのページが現在のページになる(低いページも)', (tester) async {
    final c = await pump(tester);
    for (final i in [1, 2, 4, 3, 0, 5]) {
      c.jumpToPage(i);
      await tester.pump();
      expect(c.currentIndex, i);
      expect(c.isPageVisible(i), isTrue);
    }
  });

  testWidgets('画面の幅が変わっても、見ているページが保たれる', (tester) async {
    final c = await pump(tester);
    c.jumpToPage(3);
    await tester.pump();
    await tester.pumpWidget(host(c, 400, 3));
    await tester.pump();
    expect(c.currentIndex, 3);
  });
}
