import 'dart:math' as math;
import 'dart:ui';

/// 閉じた丸(投げ縄にできる線)かどうかの判定。丸で囲んで選ぶ(Circle to Lasso)で使う。
///
/// 始点と終点の距離が外接矩形の短辺の20%以下で、外接矩形の短辺が [minSize] 以上、
/// 線の長さが外接矩形の周り(幅+高さ)の1.4倍以上、囲んだ面積が外接矩形の3割以上なら閉じているとみなす。
/// (行って戻るだけの線や、細長いつぶれた線は除く。)
bool isClosedStroke(List<Offset> points, {double minSize = 0}) {
  if (points.length < 8) return false;
  var left = points.first.dx, right = left;
  var top = points.first.dy, bottom = top;
  var length = 0.0;
  for (var i = 0; i < points.length; i++) {
    final p = points[i];
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
    if (i > 0) length += (p - points[i - 1]).distance;
  }
  final w = right - left, h = bottom - top;
  final shortSide = math.min(w, h);
  if (shortSide <= 0 || shortSide < minSize) return false;
  if ((points.last - points.first).distance > shortSide * 0.2) return false;
  if (length < (w + h) * 1.4) return false;
  var twice = 0.0;
  for (var i = 0; i < points.length; i++) {
    final a = points[i];
    final b = points[(i + 1) % points.length];
    twice += a.dx * b.dy - b.dx * a.dy;
  }
  return twice.abs() / 2 >= w * h * 0.3;
}

/// [p] から折れ線 [points] までの最短距離。
double distanceToPolyline(Offset p, List<Offset> points) {
  if (points.isEmpty) return double.infinity;
  if (points.length == 1) return (p - points.first).distance;
  var best = double.infinity;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    final t = len2 == 0
        ? 0.0
        : (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    final d = (p - (a + ab * t)).distance;
    if (d < best) best = d;
  }
  return best;
}
