import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/selection_frame.dart';

class _Repo extends StudyRepository {
  int saved = 0;
  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async =>
      'image-${++saved}';
  @override
  Future<Uint8List?> ensureImageBytes(String key) async =>
      Uint8List.fromList([1, 2, 3]);
  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc() => StudyDocument(
      id: 'doc',
      title: 'ノート',
      subject: '',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      pages: [
        for (var i = 1; i <= 3; i++)
          StudyPage(
              id: 'p$i', imageKey: 'k$i', imageWidth: 100, imageHeight: 200),
      ],
    );

Stroke _stroke(String id, List<Offset> points) =>
    Stroke(id: id, color: 0xFF000000, width: 2, isMarker: false, points: points);

void main() {
  test('回転 → 元に戻す → やり直す で、ページの大きさ・中身が壊れない', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    ctrl.addStroke(page, _stroke('a', const [Offset(10, 20), Offset(30, 20)]));
    await ctrl.rotateCurrentPage(rotatedImage: Uint8List.fromList([9]));
    expect(ctrl.currentPage.imageWidth, 200);

    ctrl.undo();
    expect(ctrl.currentPage.imageWidth, 100);
    expect(ctrl.currentPage.strokes.single.points,
        const [Offset(10, 20), Offset(30, 20)]);

    ctrl.redo();
    final rotated = ctrl.currentPage;
    expect(rotated.imageWidth, 200);
    expect(rotated.imageHeight, 100);
    expect(rotated.strokes.single.points,
        const [Offset(180, 10), Offset(180, 30)]);

    ctrl.undo();
    expect(ctrl.currentPage.imageWidth, 100);
    expect(ctrl.currentPage.imageHeight, 200);
    expect(identical(ctrl.currentPage, page), isTrue);
    await ctrl.flush();
  });

  test('ページを複製 → 元に戻す → やり直す で、複製が戻る(やり直しが空振りしない)', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    final copy = await ctrl.duplicateCurrentPage();
    expect(ctrl.doc.pages, hasLength(4));
    ctrl.undo();
    expect(ctrl.doc.pages, hasLength(3));
    expect(ctrl.canRedo, isTrue);
    ctrl.redo();
    expect(ctrl.doc.pages, hasLength(4));
    expect(ctrl.doc.pages[1], same(copy));
    expect(ctrl.pageIndex, 1);
    ctrl.undo();
    expect(ctrl.doc.pages, hasLength(3));
    await ctrl.flush();
  });

  test('ページ追加(元に戻せる) → undo → redo', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    // 画像のデコードはテスト環境では行えないので、insertPageAt で追加する。
    final extra =
        StudyPage(id: 'x', imageKey: 'kx', imageWidth: 100, imageHeight: 200);
    ctrl.insertPageAt(1, extra);
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'x', 'p2', 'p3']);
    ctrl.undo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
    ctrl.redo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'x', 'p2', 'p3']);
    expect(ctrl.currentPage.id, 'x');
    ctrl.undo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
    await ctrl.flush();
  });

  test('ページの移動・削除(元に戻せる)も undo/redo できる', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    ctrl.movePage(0, 2, undoable: true);
    expect(ctrl.doc.pages.map((p) => p.id), ['p2', 'p3', 'p1']);
    ctrl.undo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
    ctrl.redo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p2', 'p3', 'p1']);
    ctrl.undo();

    expect(ctrl.removePageUndoable(ctrl.doc.pages[1]), isTrue);
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p3']);
    ctrl.undo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
    ctrl.redo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p3']);
    await ctrl.flush();
  });

  test('投げ縄で動かした線も、消しゴムで消せる(外接矩形の古いキャッシュを使わない)', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    final s = _stroke('s', const [Offset(20, 20), Offset(40, 20), Offset(60, 20)]);
    ctrl.addStroke(page, s);
    // 消しゴムの判定でキャッシュを作る。
    ctrl.eraseAlong(page, const Offset(150, 150), const Offset(151, 150), 4);
    expect(page.strokes, hasLength(1));
    final from = FrameGeometry(const Rect.fromLTWH(20, 20, 40, 1));
    final to = FrameGeometry(const Rect.fromLTWH(20, 120, 40, 1));
    ctrl.transformSelection(page, SelectionSet(strokes: [s]), from, to);
    expect(s.points.first.dy, closeTo(120, 1e-6));
    ctrl.eraseAlong(page, const Offset(10, 120), const Offset(70, 120), 6);
    expect(page.strokes, isEmpty, reason: '動かした先で消せる');
    await ctrl.flush();
  });

  group('読み取り専用では、ページ・画像を変える操作は何もしない', () {
    test('複製・回転・移動・削除・全消去・画像・ページ追加', () async {
      final ctrl = DocumentController(_Repo(), _doc());
      addTearDown(ctrl.dispose);
      final page = ctrl.currentPage;
      ctrl.addStroke(page, _stroke('a', const [Offset(1, 1), Offset(5, 5)]));
      ctrl.setReadOnly(true);
      expect(await ctrl.duplicatePageAt(0), isNull);
      await ctrl.rotatePageAt(0, rotatedImage: Uint8List.fromList([9]));
      expect(ctrl.doc.pages.first.imageWidth, 100);
      ctrl.movePage(0, 2, undoable: true);
      expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
      expect(ctrl.removePageUndoable(ctrl.doc.pages[1]), isFalse);
      await ctrl.deleteCurrentPage();
      ctrl.clearPageInk(page);
      expect(page.strokes, hasLength(1));
      expect(
          await ctrl.addImageNote(
              page, const Rect.fromLTWH(0, 0, 10, 10), Uint8List.fromList([1])),
          isNull);
      expect(page.imageNotes, isEmpty);
      ctrl.insertPageAt(
          0,
          StudyPage(
              id: 'x', imageKey: 'x', imageWidth: 1, imageHeight: 1));
      expect(ctrl.doc.pages, hasLength(3));
      await ctrl.addPages([Uint8List.fromList([1])]);
      expect(ctrl.doc.pages, hasLength(3));
      // 読み取り専用を外せば、また使える。
      ctrl.setReadOnly(false);
      ctrl.clearPageInk(page);
      expect(page.strokes, isEmpty);
      await ctrl.flush();
    });
  });

  test('見ているページより前を消したら同じページを見続ける。見ているページを消したら次のページ', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    ctrl.setPageIndex(2);
    expect(ctrl.removePageUndoable(ctrl.doc.pages[0]), isTrue);
    expect(ctrl.currentPage.id, 'p3');
    expect(ctrl.pageIndex, 1);
    ctrl.undo();
    expect(ctrl.doc.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
    ctrl.setPageIndex(1);
    expect(ctrl.removePageUndoable(ctrl.doc.pages[1]), isTrue);
    expect(ctrl.currentPage.id, 'p3');
    await ctrl.flush();
  });

  test('別のページを編集したあと、いまのページが変わっても、取り消し/やり直しはその編集に効く', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    ctrl.setPageIndex(1);
    final b = ctrl.currentPage;
    ctrl.addStroke(b, _stroke('b1', const [Offset(1, 1), Offset(9, 9)]));
    ctrl.setPageIndex(0); // 縦つなぎで、別のページに触れた
    ctrl.undo();
    expect(b.strokes, isEmpty);
    ctrl.redo();
    expect(b.strokes.map((s) => s.id), ['b1']);
    ctrl.undo();
    expect(b.strokes, isEmpty);
    await ctrl.flush();
  });

  test('別のページの変更では、このページの版(選択枠を作り直す目印)が変わらない。取り消しでは変わる', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    final p1 = ctrl.doc.pages[0];
    final p2 = ctrl.doc.pages[1];
    final s2 = _stroke('x', const [Offset(1, 1), Offset(5, 5)]);
    ctrl.addStroke(p2, s2);
    final before = ctrl.pageRevision(p1.id);
    ctrl.discardStroke(p2, s2);
    expect(ctrl.pageRevision(p1.id), before);
    expect(ctrl.pageRevision(p2.id), isNot(before));
    ctrl.addStroke(p1, _stroke('y', const [Offset(1, 1), Offset(5, 5)]));
    final beforeUndo = ctrl.pageRevision(p1.id);
    ctrl.undo();
    expect(ctrl.pageRevision(p1.id), isNot(beforeUndo));
    await ctrl.flush();
  });

  test('消しゴムの取り消し/やり直しは、間に取り込んだ別の端末の線を消さない', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    page.strokes
      ..add(_stroke('a', const [Offset(20, 100), Offset(40, 100)]))
      ..add(_stroke('b', const [Offset(120, 100), Offset(140, 100)]));
    ctrl.eraseAlong(page, const Offset(15, 100), const Offset(45, 100), 6);
    expect(page.strokes.map((s) => s.id), ['b']);
    // 消したあとに、ほかの端末で書かれた線が入ってくる。
    page.strokes.add(_stroke('remote', const [Offset(200, 10), Offset(220, 10)]));

    ctrl.undo();
    expect(page.strokes.map((s) => s.id).toSet(), {'a', 'b', 'remote'});
    ctrl.redo();
    expect(page.strokes.map((s) => s.id).toSet(), {'b', 'remote'});
    ctrl.undo();
    expect(page.strokes.map((s) => s.id).toSet(), {'a', 'b', 'remote'});
    await ctrl.flush();
  });

  test('標準消しゴム(線を切る): 取り消しで元の線に戻り、やり直しで切れ端に戻る', () async {
    final ctrl = DocumentController(_Repo(), _doc());
    addTearDown(ctrl.dispose);
    ctrl.setEraserType(EraserType.standard);
    final page = ctrl.currentPage;
    final whole = _stroke('w', [
      for (var x = 0; x <= 100; x += 5) Offset(x.toDouble(), 50),
    ]);
    page.strokes.add(whole);
    ctrl.eraseAlong(page, const Offset(50, 50), const Offset(50, 50), 6);
    final pieces = page.strokes.length;
    expect(pieces, greaterThan(1));
    ctrl.undo();
    expect(page.strokes, [whole]);
    ctrl.redo();
    expect(page.strokes.length, pieces);
    expect(page.strokes.contains(whole), isFalse);
    await ctrl.flush();
  });
}
