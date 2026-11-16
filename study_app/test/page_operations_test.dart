import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Repository extends StudyRepository {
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

StudyDocument _document() => StudyDocument(
      id: 'doc',
      title: 'ノート',
      subject: '',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      pages: [
        StudyPage(id: 'p1', imageKey: 'a', imageWidth: 100, imageHeight: 200),
        StudyPage(id: 'p2', imageKey: 'b', imageWidth: 100, imageHeight: 200),
      ],
    );

Stroke _stroke(String id, List<Offset> points) => Stroke(
      id: id,
      color: 0xFF000000,
      width: 2,
      isMarker: false,
      points: points,
    );

void main() {
  test('元に戻した操作をやり直せる。新しく書くとやり直しは消える', () async {
    final ctrl = DocumentController(_Repository(), _document());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    ctrl.addStroke(page, _stroke('a', const [Offset(1, 1), Offset(5, 5)]));
    ctrl.addStroke(page, _stroke('b', const [Offset(2, 2), Offset(6, 6)]));
    expect(ctrl.canRedo, isFalse);

    ctrl.undo();
    expect(page.strokes.map((s) => s.id), ['a']);
    expect(ctrl.canRedo, isTrue);

    ctrl.redo();
    expect(page.strokes.map((s) => s.id), ['a', 'b']);
    expect(ctrl.canRedo, isFalse);

    // やり直した操作も、もう一度元に戻せる。
    ctrl.undo();
    expect(page.strokes.map((s) => s.id), ['a']);
    ctrl.addStroke(page, _stroke('c', const [Offset(3, 3)]));
    expect(ctrl.canRedo, isFalse);
    await ctrl.flush();
  });

  test('ページをコピーすると、別IDの複製が直後に入る', () async {
    final repo = _Repository();
    final ctrl = DocumentController(repo, _document());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    ctrl.addStroke(page, _stroke('a', const [Offset(1, 1)]));
    ctrl.addMarkerStickerForRect(page, const Rect.fromLTWH(10, 10, 40, 10));

    final copy = await ctrl.duplicateCurrentPage();
    expect(copy, isNotNull);
    expect(ctrl.doc.pages.map((p) => p.id).toList()[1], copy!.id);
    expect(ctrl.pageIndex, 1);
    expect(copy.id, isNot(page.id));
    expect(copy.imageKey, isNot(page.imageKey));
    expect(copy.strokes.single.id, isNot('a'));
    expect(copy.strokes.single.points, page.strokes.single.points);
    expect(copy.stickers.single.id, isNot(page.stickers.single.id));
    ctrl.undo();
    expect(ctrl.doc.pages, hasLength(2));
    await ctrl.flush();
  });

  test('ページを回転すると、書き込みと暗記マーカーも一緒に回る', () async {
    final ctrl = DocumentController(_Repository(), _document());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    ctrl.addStroke(page, _stroke('a', const [Offset(10, 20), Offset(30, 20)]));
    final sticker =
        ctrl.addMarkerStickerForRect(page, const Rect.fromLTWH(10, 50, 60, 10));
    final rectBefore = sticker.rect;
    final maskBefore = [
      for (final p in sticker.maskPoints!) p + sticker.rect.topLeft,
    ];

    await ctrl.rotateCurrentPage(rotatedImage: Uint8List.fromList([9]));
    final rotated = ctrl.currentPage;
    expect(rotated.imageWidth, 200);
    expect(rotated.imageHeight, 100);
    // (x, y) → (元の高さ − y, x)
    expect(rotated.strokes.single.points,
        const [Offset(180, 10), Offset(180, 30)]);
    final turned = rotated.stickers.single;
    expect(
      turned.rect,
      Rect.fromLTWH(200 - rectBefore.bottom, rectBefore.left, rectBefore.height,
          rectBefore.width),
    );
    final maskAfter = [
      for (final p in turned.maskPoints!) p + turned.rect.topLeft,
    ];
    for (var i = 0; i < maskBefore.length; i++) {
      expect(maskAfter[i].dx, closeTo(200 - maskBefore[i].dy, 1e-9));
      expect(maskAfter[i].dy, closeTo(maskBefore[i].dx, 1e-9));
    }

    ctrl.undo();
    expect(identical(ctrl.currentPage, page), isTrue);
    await ctrl.flush();
  });

  test('ページ一覧からの複製・回転: 指定したページに効き、見ているページは動かない', () async {
    final ctrl = DocumentController(_Repository(), _document());
    addTearDown(ctrl.dispose);
    ctrl.setPageIndex(1); // p2 を見ている
    final copy = await ctrl.duplicatePageAt(0, select: false);
    expect(copy, isNotNull);
    expect(ctrl.doc.pages.map((p) => p.id).toList()[1], copy!.id,
        reason: 'p1 の直後に入る');
    expect(ctrl.currentPage.id, 'p2', reason: '見ているページはそのまま');
    ctrl.undo();
    expect(ctrl.doc.pages, hasLength(2));
    expect(ctrl.currentPage.id, 'p2');

    await ctrl.rotatePageAt(0, rotatedImage: Uint8List.fromList([9]));
    expect(ctrl.doc.pages[0].imageWidth, 200);
    expect(ctrl.doc.pages[1].imageWidth, 100, reason: '別のページは回さない');
    await ctrl.flush();
  });

  test('しおり: ページに付ける・外す', () async {
    final ctrl = DocumentController(_Repository(), _document());
    addTearDown(ctrl.dispose);
    final page = ctrl.doc.pages[1];
    expect(ctrl.isBookmarked(page), isFalse);
    expect(ctrl.toggleBookmark(page), isTrue);
    expect(ctrl.isBookmarked(page), isTrue);
    expect(ctrl.doc.outline.single.pageId, 'p2');
    expect(ctrl.toggleBookmark(page), isFalse);
    expect(ctrl.doc.outline, isEmpty);
    await ctrl.flush();
  });
}
