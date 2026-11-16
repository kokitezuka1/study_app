import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/toc_panel.dart';

class _Repo extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc() {
  final now = DateTime(2026, 1, 1);
  return StudyDocument(
    id: 'd',
    title: '日本史',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      for (var i = 1; i <= 8; i++)
        StudyPage(
            id: 'p$i', imageKey: 'k$i', imageWidth: 1000, imageHeight: 1400),
    ],
    toc: [
      TocEntry(
          id: 'c1',
          title: '第1章 江戸時代',
          pageId: 'p2',
          summary: '幕藩体制のしくみ',
          source: TocEntry.sourceAi),
      TocEntry(
          id: 's1',
          title: '1-1 幕府と藩',
          pageId: 'p3',
          level: 2,
          source: TocEntry.sourceAi),
      TocEntry(
          id: 'c2',
          title: '第2章 明治維新',
          pageId: 'p6',
          source: TocEntry.sourceRule),
    ],
    outline: [OutlineEntry(id: 'b1', pageId: 'p5', title: '大事なページ')],
  );
}

void main() {
  late DocumentController ctrl;
  late List<int> opened;
  var closed = 0;

  Future<void> pumpPanel(WidgetTester tester) async {
    opened = [];
    closed = 0;
    ctrl = DocumentController(_Repo(), _doc());
    ctrl.pageIndex = 3; // 4ページ目 = 「1-1 幕府と藩」の中
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: 380,
            child: TocPanel(
              ctrl: ctrl,
              onOpenPage: opened.add,
              onAddCurrent: () {},
              onClose: () => closed++,
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 2)); // 保存の待ち(0.7秒)を流す

  Finder row(String id) => find.byKey(ValueKey('toc-$id'));

  Color? tintOf(WidgetTester tester, String id) => tester
      .widget<Container>(find
          .descendant(of: row(id), matching: find.byType(Container))
          .first)
      .color;

  testWidgets('章・節・しおりをページ順に並べ、ページと範囲を出す', (tester) async {
    await pumpPanel(tester);
    expect(find.text('第1章 江戸時代'), findsOneWidget);
    expect(find.text('幕藩体制のしくみ'), findsOneWidget);
    expect(find.text('1-1 幕府と藩'), findsOneWidget);
    expect(find.text('大事なページ'), findsOneWidget);
    expect(find.text('第2章 明治維新'), findsOneWidget);
    // 範囲: 第1章は p.2 から次の章の前(p.5)まで、節は次の章の前まで。
    expect(find.text('p.2–5'), findsOneWidget);
    expect(find.text('p.3–5'), findsOneWidget);
    expect(find.text('p.6–8'), findsOneWidget);
    expect(find.text('p.5'), findsOneWidget, reason: 'しおりは1ページ');
    expect(find.byIcon(Icons.bookmark), findsNothing);
    final ys = [
      for (final t in ['第1章 江戸時代', '1-1 幕府と藩', '大事なページ', '第2章 明治維新'])
        tester.getTopLeft(find.text(t)).dy,
    ];
    expect(ys, [...ys]..sort(), reason: 'ページ順');
    // 節は字下げ。
    expect(tester.getTopLeft(find.text('1-1 幕府と藩')).dx,
        greaterThan(tester.getTopLeft(find.text('第1章 江戸時代')).dx));
  });

  testWidgets('いまの章だけ強調する(ページが変わると移る)', (tester) async {
    await pumpPanel(tester);
    expect(tintOf(tester, 's1'), isNotNull);
    expect(tintOf(tester, 'c1'), isNull);
    expect(tintOf(tester, 'c2'), isNull);
    ctrl.pageIndex = 6;
    ctrl.notifyListeners();
    await tester.pump();
    expect(tintOf(tester, 'c2'), isNotNull);
    expect(tintOf(tester, 's1'), isNull);
    ctrl.pageIndex = 0;
    ctrl.notifyListeners();
    await tester.pump();
    for (final id in ['c1', 's1', 'c2']) {
      expect(tintOf(tester, id), isNull, reason: '最初の章より前では、どれも強調しない');
    }
  });

  testWidgets('タップでそのページへ移り、パネルを閉じる', (tester) async {
    await pumpPanel(tester);
    await tester.tap(find.text('第2章 明治維新'));
    expect(opened, [5]);
    expect(closed, 1);
    await tester.tap(find.text('大事なページ'));
    expect(opened, [5, 4]);
  });

  testWidgets('検索で章の題と要約を絞り込む', (tester) async {
    await pumpPanel(tester);
    await tester.enterText(find.byType(TextField), '明治');
    await tester.pump();
    expect(find.text('第2章 明治維新'), findsOneWidget);
    expect(find.text('第1章 江戸時代'), findsNothing);
    await tester.enterText(find.byType(TextField), '幕藩');
    await tester.pump();
    expect(find.text('第1章 江戸時代'), findsOneWidget, reason: '要約にも当たる');
    await tester.enterText(find.byType(TextField), 'ぜんぜん無い');
    await tester.pump();
    expect(find.textContaining('合う章はありません'), findsOneWidget);
  });

  testWidgets('長押しメニュー: 名前を変更(本人が直した章になる)', (tester) async {
    await pumpPanel(tester);
    await tester.longPress(row('c1'));
    await tester.pumpAndSettle();
    for (final label in ['名前を変更', 'ここで章を分ける', '下の章とまとめる', 'この章を消す']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('名前を変更'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '江戸の世');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final e = ctrl.doc.toc.firstWhere((t) => t.id == 'c1');
    expect(e.title, '江戸の世');
    expect(e.source, TocEntry.sourceUser);
    expect(find.text('江戸の世'), findsOneWidget);
    await settle(tester);
    await settle(tester);
    await settle(tester);
  });

  testWidgets('長押しメニュー: 消す → 元に戻す。消した章は記録される', (tester) async {
    await pumpPanel(tester);
    await tester.longPress(row('c2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('この章を消す'));
    await tester.pumpAndSettle();
    expect(ctrl.doc.toc.any((t) => t.id == 'c2'), isFalse);
    expect(find.text('第2章 明治維新'), findsNothing);
    expect(ctrl.doc.tocMeta!['dismissed'], ['c2']);
    await tester.tap(find.text('元に戻す'));
    await tester.pumpAndSettle();
    expect(ctrl.doc.toc.any((t) => t.id == 'c2'), isTrue);
    expect(find.text('第2章 明治維新'), findsOneWidget);
    expect(ctrl.doc.tocMeta!['dismissed'], isEmpty);
    await settle(tester);
  });

  testWidgets('長押しメニュー: ここで章を分ける(いまのページから新しい章)', (tester) async {
    await pumpPanel(tester);
    await tester.longPress(row('c1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ここで章を分ける'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '幕末');
    await tester.tap(find.text('分ける'));
    await tester.pumpAndSettle();
    final added = ctrl.doc.toc.firstWhere((t) => t.title == '幕末');
    expect(added.pageId, 'p4', reason: 'いま見ている4ページ目から');
    expect(added.source, TocEntry.sourceUser);
    expect(ctrl.currentToc!.title, '幕末');
    expect(find.text('幕末'), findsOneWidget);
    await settle(tester);
  });

  testWidgets('長押しメニュー: 下の章とまとめる', (tester) async {
    await pumpPanel(tester);
    await tester.longPress(row('c1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下の章とまとめる'));
    await tester.pumpAndSettle();
    // 同じ水準(章)の次=第2章が消え、第1章の範囲は最後まで広がる。
    expect(ctrl.doc.toc.map((t) => t.id), ['c1', 's1']);
    expect(find.text('p.2–8'), findsOneWidget);
    expect(ctrl.doc.toc.first.source, TocEntry.sourceUser);
    await settle(tester);
  });

  testWidgets('しおりの長押しは、名前の変更と削除', (tester) async {
    await pumpPanel(tester);
    await tester.longPress(row('b1'));
    await tester.pumpAndSettle();
    expect(find.text('名前を変更'), findsOneWidget);
    expect(find.text('削除'), findsOneWidget);
    expect(find.text('ここで章を分ける'), findsNothing);
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(ctrl.doc.outline, isEmpty);
    await settle(tester);
  });

  testWidgets('章がまだ無いときの案内', (tester) async {
    opened = [];
    ctrl = DocumentController(_Repo(), _doc()..toc.clear()..outline.clear());
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TocPanel(ctrl: ctrl, onOpenPage: opened.add, onAddCurrent: () {}),
      ),
    ));
    expect(find.textContaining('まだ章がありません'), findsOneWidget);
  });
}
