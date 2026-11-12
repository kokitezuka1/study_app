import 'package:flutter/widgets.dart';

import '../models/models.dart';

/// 設定の「フリーボード」で四方へ同じだけ広げる幅(画像座標)。
double freeboardMargin(StudyPage page) =>
    page.imageWidth * page.freeboardExpansion.clamp(0.0, 1.0).toDouble();

/// ページの外に確保する編集領域(左・上・右・下)。
/// 四方へ同じだけの広がりに、無限フリーボードで広がった分を足す。
EdgeInsets freeboardInsets(StudyPage page) {
  final margin = freeboardMargin(page);
  return EdgeInsets.fromLTRB(
    margin + page.boardLeft,
    margin + page.boardTop,
    margin + page.boardRight,
    margin + page.boardBottom,
  );
}

/// ページ左上を(0, 0)としたまま表す、ページ外を含む編集可能範囲。
Rect freeboardBounds(StudyPage page) {
  final insets = freeboardInsets(page);
  return Rect.fromLTRB(
    -insets.left,
    -insets.top,
    page.imageWidth + insets.right,
    page.imageHeight + insets.bottom,
  );
}

/// 無限フリーボードで、書いたものが端からこの距離に入ったら広げる(画像座標)。
double boardGrowThreshold(StudyPage page) => page.imageWidth * 0.3;

/// 一度に広げる量(画像座標)。
double boardGrowStep(StudyPage page) => page.imageWidth * 0.8;

/// [content] が端に近ければ、その向きへ広げる。広げたらtrue。
bool growBoardFor(StudyPage page, Rect content) {
  if (!page.infiniteBoard) return false;
  final threshold = boardGrowThreshold(page);
  final step = boardGrowStep(page);
  var grew = false;
  var bounds = freeboardBounds(page);
  while (content.left < bounds.left + threshold) {
    page.boardLeft += step;
    bounds = freeboardBounds(page);
    grew = true;
  }
  while (content.top < bounds.top + threshold) {
    page.boardTop += step;
    bounds = freeboardBounds(page);
    grew = true;
  }
  while (content.right > bounds.right - threshold) {
    page.boardRight += step;
    bounds = freeboardBounds(page);
    grew = true;
  }
  while (content.bottom > bounds.bottom - threshold) {
    page.boardBottom += step;
    bounds = freeboardBounds(page);
    grew = true;
  }
  return grew;
}

/// ページに書いたもの全体の範囲(画像座標)。何も無ければnull。
Rect? pageContentBounds(StudyPage page) {
  Rect? out;
  void add(Rect r) => out = out == null ? r : out!.expandToInclude(r);
  for (final stroke in page.strokes) {
    if (stroke.points.isEmpty) continue;
    add(_strokeBounds(stroke));
  }
  for (final s in page.stickers) {
    add(s.rect);
  }
  for (final t in page.textNotes) {
    add(t.rect);
  }
  for (final i in page.imageNotes) {
    add(i.rect);
  }
  for (final q in page.questionMarkers) {
    add(q.rect);
  }
  return out;
}

/// 線ごとの範囲(太さ込み)。書くたびに全部の線の全部の点を数え直さないよう、
/// 点の数・端点・太さが同じ間は使い回す(投げ縄で動かすと端点が変わるので作り直す)。
final Expando<((int, Offset, Offset, Offset, double), Rect)>
    _strokeBoundsCache = Expando('strokeBounds');

Rect _strokeBounds(Stroke stroke) {
  final pts = stroke.points;
  final key = (
    pts.length,
    pts.first,
    pts[pts.length ~/ 2],
    pts.last,
    stroke.width,
  );
  final cached = _strokeBoundsCache[stroke];
  if (cached != null && cached.$1 == key) return cached.$2;
  var minX = pts.first.dx, maxX = minX;
  var minY = pts.first.dy, maxY = minY;
  for (final p in pts) {
    if (p.dx < minX) minX = p.dx;
    if (p.dx > maxX) maxX = p.dx;
    if (p.dy < minY) minY = p.dy;
    if (p.dy > maxY) maxY = p.dy;
  }
  final rect = Rect.fromLTRB(minX, minY, maxX, maxY).inflate(stroke.width);
  _strokeBoundsCache[stroke] = (key, rect);
  return rect;
}
