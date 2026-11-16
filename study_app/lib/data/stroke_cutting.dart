import 'dart:math' as math;
import 'dart:ui';

import '../models/models.dart';
import 'stroke_shape_recognizer.dart';

/// 精密消しゴム用: ストロークを、中心[center]・半径[radius]の円で切り、
/// 円の外に残る部分を新しいストロークの列で返す。円に触れていなければ null。
/// 切り口は円の縁ぴったり(線分と円の交点)。図形は折れ線にして切る。
/// 残りが無ければ空のリスト。
List<Stroke>? cutStrokeByCircle(Stroke s, Offset center, double radius) {
  var pts = s.points;
  var pressures = s.pressures != null && s.pressures!.length == pts.length
      ? s.pressures
      : null;
  if (s.shape != null && pts.length >= 2) {
    final (poly, closed) = StrokeShapeGeometry.polyline(s);
    pts = closed ? [...poly, poly.first] : poly;
    pressures = null;
  }
  if (pts.isEmpty) return null;
  final r2 = radius * radius;
  bool inside(Offset q) => (q - center).distanceSquared <= r2;

  if (pts.length == 1) return inside(pts.first) ? const [] : null;

  final pieces = <List<(Offset, double)>>[];
  var current = <(Offset, double)>[];
  var cut = false;
  double pr(int i) => pressures?[i] ?? 1.0;

  if (inside(pts.first)) {
    cut = true;
  } else {
    current.add((pts.first, pr(0)));
  }
  for (var i = 0; i + 1 < pts.length; i++) {
    final a = pts[i], b = pts[i + 1];
    final d = b - a;
    final qa = d.dx * d.dx + d.dy * d.dy;
    final f = a - center;
    final qb = 2 * (f.dx * d.dx + f.dy * d.dy);
    final qc = f.dx * f.dx + f.dy * f.dy - r2;
    double? t0, t1;
    if (qa > 1e-12) {
      final disc = qb * qb - 4 * qa * qc;
      if (disc > 0) {
        final root = math.sqrt(disc);
        t0 = (-qb - root) / (2 * qa);
        t1 = (-qb + root) / (2 * qa);
      }
    }
    if (t0 == null || t1 == null || t1 <= 0 || t0 >= 1) {
      // この線分は円の外(円に触れない)。
      current.add((b, pr(i + 1)));
      continue;
    }
    cut = true;
    (Offset, double) at(double t) =>
        (a + d * t, pr(i) + (pr(i + 1) - pr(i)) * t);
    if (t0 > 0) current.add(at(t0));
    if (current.length >= 2) pieces.add(current);
    current = <(Offset, double)>[];
    if (t1 < 1) current = [at(t1), (b, pr(i + 1))];
  }
  if (current.length >= 2) pieces.add(current);
  if (!cut) return null;

  return [
    for (final piece in pieces)
      Stroke(
        id: newId(),
        color: s.color,
        width: s.width,
        isMarker: s.isMarker,
        kind: s.kind,
        points: [for (final p in piece) p.$1],
        pressures: pressures == null ? null : [for (final p in piece) p.$2],
        ink: pressures == null ? null : s.ink,
      ),
  ];
}
