import 'package:flutter/gestures.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/page_sidebar.dart';

class _Repo extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => null;
  @override
  Uint8List? imageBytes(String key) => null;
}

DocumentController _ctrl(int pages, {int current = 0}) {
  final now = DateTime(2026, 11, 16);
  final c = DocumentController(
    _Repo(),
    StudyDocument(
      id: 'd',
      title: 't',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        for (var i = 0; i < pages; i++)
          StudyPage(
              id: 'p$i', imageKey: 'k$i', imageWidth: 400, imageHeight: 560),
      ],
    ),
  );
  c.setPageIndex(current);
  return c;
}

Future<void> _pump(
  WidgetTester tester,
  DocumentController ctrl, {
  void Function(int)? onOpen,
  void Function(int)? onInsert,
}) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(Provider<StudyRepository>.value(
    value: _Repo(),
    child: MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 216,
          child: PageSidebar(
            ctrl: ctrl,
            onOpenPage: onOpen ?? (_) {},
            onInsertBlankPage: (at) async => onInsert?.call(at),
            onRotatePage: (_) async {},
            onAddPage: (_) {},
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('開いたとき、いまのページへスクロールしている', (tester) async {
    final ctrl = _ctrl(30, current: 20);
    addTearDown(ctrl.dispose);
    await _pump(tester, ctrl);
    expect(find.byKey(const ValueKey('sidebar-page-p20')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-page-p0')), findsNothing);
  });

  testWidgets('サムネイルをタップするとそのページを開く。「長押しで並べ替え」の案内文は出さない', (tester) async {
    final ctrl = _ctrl(3);
    addTearDown(ctrl.dispose);
    int? opened;
    await _pump(tester, ctrl, onOpen: (i) => opened = i);
    await tester.tap(find.byKey(const ValueKey('sidebar-page-p1')));
    expect(opened, 1);
    expect(find.textContaining('長押しドラッグ'), findsNothing);
    expect(find.text('ページを追加'), findsOneWidget);
  });

  testWidgets('「…」メニュー: 前・後ろに追加、複製、しおり、削除(元に戻せる)', (tester) async {
    final ctrl = _ctrl(3);
    addTearDown(ctrl.dispose);
    final inserted = <int>[];
    await _pump(tester, ctrl, onInsert: inserted.add);

    Future<void> openMenu(String id) async {
      await tester.tap(find.byKey(ValueKey('sidebar-more-$id')));
      await tester.pumpAndSettle();
    }

    await openMenu('p1');
    await tester.tap(find.text('前にページを追加'));
    await tester.pumpAndSettle();
    await openMenu('p1');
    await tester.tap(find.text('後ろにページを追加'));
    await tester.pumpAndSettle();
    expect(inserted, [1, 2]);

    await openMenu('p0');
    await tester.tap(find.text('しおりを付ける'));
    await tester.pumpAndSettle();
    expect(ctrl.isBookmarked(ctrl.doc.pages[0]), isTrue);

    await openMenu('p2');
    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(ctrl.doc.pages.map((p) => p.id), ['p0', 'p1']);
    expect(find.text('元に戻す'), findsOneWidget);
    await tester.tap(find.text('元に戻す'));
    await tester.pumpAndSettle();
    expect(ctrl.doc.pages.map((p) => p.id), ['p0', 'p1', 'p2']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('右クリックでも同じメニューが出る', (tester) async {
    final ctrl = _ctrl(2);
    addTearDown(ctrl.dispose);
    await _pump(tester, ctrl);
    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('sidebar-page-p0'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    expect(find.text('複製'), findsOneWidget);
    expect(find.text('回転'), findsOneWidget);
  });

  testWidgets('しおり付きだけに絞れる', (tester) async {
    final ctrl = _ctrl(4);
    addTearDown(ctrl.dispose);
    ctrl.toggleBookmark(ctrl.doc.pages[2]);
    await _pump(tester, ctrl);
    await tester.tap(find.byKey(const ValueKey('sidebar-bookmark-filter')));
    await tester.pump();
    expect(find.byKey(const ValueKey('sidebar-page-p2')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-page-p0')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sidebar-bookmark-filter')));
    await tester.pump();
    expect(find.byKey(const ValueKey('sidebar-page-p0')), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('選択モード: 複数選んでまとめて削除・複製', (tester) async {
    final ctrl = _ctrl(4);
    addTearDown(ctrl.dispose);
    await _pump(tester, ctrl);
    await tester.tap(find.byKey(const ValueKey('sidebar-select-toggle')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sidebar-page-p0')));
    await tester.tap(find.byKey(const ValueKey('sidebar-page-p1')));
    await tester.pump();
    expect(find.text('削除(2)'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('sidebar-duplicate-selected')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(ctrl.doc.pages.length, 4, reason: '画像が読めないテスト用の画面では複製できない(落ちない)');
    expect(find.byKey(const ValueKey('sidebar-delete-selected')), findsNothing,
        reason: '複製したら選択モードは終わる');
    await tester.tap(find.byKey(const ValueKey('sidebar-select-toggle')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sidebar-page-p0')));
    await tester.tap(find.byKey(const ValueKey('sidebar-page-p1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sidebar-delete-selected')));
    await tester.pump();
    expect(ctrl.doc.pages.map((p) => p.id), ['p2', 'p3']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('長押ししてドラッグすると、ページの間に差し込まれる(入れ替えではない)', (tester) async {
    final ctrl = _ctrl(4);
    addTearDown(ctrl.dispose);
    await _pump(tester, ctrl);
    final start =
        tester.getCenter(find.byKey(const ValueKey('sidebar-page-p0')));
    final g = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(0, 220));
    await tester.pump();
    await g.moveBy(const Offset(0, 120));
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p0', 'p3'],
        reason: 'p0 が p2 の後ろへ差し込まれ、ほかは順番を保つ');
    ctrl.undo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p0', 'p1', 'p2', 'p3']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('読み取り専用: 追加ボタンを出さず、メニューにはしおりだけ、並べ替えもできない', (tester) async {
    final ctrl = _ctrl(3);
    addTearDown(ctrl.dispose);
    ctrl.setReadOnly(true);
    await _pump(tester, ctrl);
    expect(find.text('ページを追加'), findsNothing);
    expect(find.byType(ReorderableListView), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sidebar-more-p1')));
    await tester.pumpAndSettle();
    expect(find.text('しおりを付ける'), findsOneWidget);
    expect(find.text('複製'), findsNothing);
    expect(find.text('削除'), findsNothing);
    expect(find.text('回転'), findsNothing);
  });

  testWidgets('手書きの1画ごとには作り直さない(ページの並びが変わったときだけ)', (tester) async {
    final ctrl = _ctrl(3);
    addTearDown(ctrl.dispose);
    await _pump(tester, ctrl);
    Stroke stroke(String id) => Stroke(
        id: id,
        color: 0xFF000000,
        width: 2,
        isMarker: false,
        points: const [Offset(1, 1), Offset(5, 5)]);
    // 最初の1画は「元に戻せる」状態が変わるので、枠も作り直される。
    ctrl.addStroke(ctrl.currentPage, stroke('first'));
    await tester.pump();
    final before = tester.widget<Column>(find.descendant(
        of: find.byType(PageSidebar), matching: find.byType(Column).first));
    ctrl.addStroke(
        ctrl.currentPage,
        Stroke(
            id: 's',
            color: 0xFF000000,
            width: 2,
            isMarker: false,
            points: const [Offset(1, 1), Offset(5, 5)]));
    await tester.pump();
    final after = tester.widget<Column>(find.descendant(
        of: find.byType(PageSidebar), matching: find.byType(Column).first));
    expect(identical(before, after), isTrue, reason: '枠は作り直さない');
    ctrl.setPageIndex(2);
    await tester.pump();
    final moved = tester.widget<Column>(find.descendant(
        of: find.byType(PageSidebar), matching: find.byType(Column).first));
    expect(identical(before, moved), isFalse);
    await ctrl.flush();
  });
}
