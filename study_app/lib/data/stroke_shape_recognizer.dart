import 'dart:math' as math;
import 'dart:ui';

import '../models/models.dart';

/// 「描いて少し止める」で使う軽量な図形判定。
/// ネットワークや画像認識を使わず、点列の幾何だけで直線・楕円・四角を判定する。
class StrokeShapeRecognizer {
  const StrokeShapeRecognizer();

  Stroke? correct(Stroke source, {required double minimumLength}) {
    final points = source.points;
    if (points.length < 3) return null;
    final bounds = _bounds(points);
    final diagonal = bounds.size.longestSide;
    if (diagonal < minimumLength) return null;

    var pathLength = 0.0;
    for (var i = 1; i < points.length; i++) {
      pathLength += (points[i] - points[i - 1]).distance;
    }
    final direct = (points.last - points.first).distance;
    if (pathLength > 0 && direct / pathLength > 0.94) {
      return _shape(source, StrokeShape.line, [points.first, points.last]);
    }

    final closed = direct < diagonal * 0.24;
    if (!closed) return _arc(source, points, minimumLength);
    if (bounds.width < minimumLength * 0.35 ||
        bounds.height < minimumLength * 0.35) {
      return null;
    }

    // 角が3〜6個で、辺にきれいに沿っていれば多角形(四角ならそのまま四角)。
    final corners = _corners(points, diagonal * 0.035);
    if (corners.length >= 3 && corners.length <= 6) {
      final error = _polygonError(points, corners) / diagonal;
      if (error < 0.045) {
        if (corners.length == 4) {
          final rect = _rotatedRectangle(points);
          if (rect != null) return _rectangleShape(source, rect);
        }
        return _shape(source, StrokeShape.polygon, corners);
      }
    }

    final ellipseError = _ellipseError(points, bounds);
    final rectangleError = _rectangleError(points, bounds);
    final tilted = _rotatedEllipse(points);
    if (tilted != null && tilted.error < ellipseError * 0.8) {
      if (tilted.error < 0.24) {
        return _shape(source, StrokeShape.polygon, tilted.polyline);
      }
    } else if (ellipseError < 0.24 && ellipseError <= rectangleError * 1.15) {
      return _shape(
        source,
        StrokeShape.ellipse,
        [bounds.topLeft, bounds.bottomRight],
      );
    }
    if (rectangleError < 0.12) {
      return _shape(
        source,
        StrokeShape.rectangle,
        [bounds.topLeft, bounds.bottomRight],
      );
    }
    return null;
  }

  // ---- 開いた曲線(円弧) ----

  Stroke? _arc(Stroke source, List<Offset> points, double minimumLength) {
    final circle = _fitCircle(points);
    if (circle == null) return null;
    final (center, radius) = circle;
    if (radius < minimumLength * 0.3 || radius > minimumLength * 400) {
      return null;
    }
    var error = 0.0;
    for (final p in points) {
      error += ((p - center).distance - radius).abs();
    }
    if (error / points.length / radius > 0.05) return null;
    // 始点から終点まで、進んだ向きに偏角を足し上げる。
    var sweep = 0.0;
    var previous = math.atan2(
        points.first.dy - center.dy, points.first.dx - center.dx);
    final startAngle = previous;
    for (var i = 1; i < points.length; i++) {
      final angle =
          math.atan2(points[i].dy - center.dy, points[i].dx - center.dx);
      var delta = angle - previous;
      while (delta > math.pi) {
        delta -= math.pi * 2;
      }
      while (delta < -math.pi) {
        delta += math.pi * 2;
      }
      sweep += delta;
      previous = angle;
    }
    if (sweep.abs() < 0.6 || sweep.abs() > 5.4) return null;
    final steps = math.max(8, (sweep.abs() / (math.pi / 60)).ceil());
    return _shape(source, StrokeShape.curve, [
      for (var i = 0; i <= steps; i++)
        center +
            Offset(math.cos(startAngle + sweep * i / steps),
                    math.sin(startAngle + sweep * i / steps)) *
                radius,
    ]);
  }

  /// 最小二乗の円あてはめ。点が一直線に近いと null。
  (Offset, double)? _fitCircle(List<Offset> points) {
    var mx = 0.0, my = 0.0;
    for (final p in points) {
      mx += p.dx;
      my += p.dy;
    }
    mx /= points.length;
    my /= points.length;
    var suu = 0.0, svv = 0.0, suv = 0.0, suuu = 0.0, svvv = 0.0;
    var suvv = 0.0, svuu = 0.0;
    for (final p in points) {
      final u = p.dx - mx, v = p.dy - my;
      suu += u * u;
      svv += v * v;
      suv += u * v;
      suuu += u * u * u;
      svvv += v * v * v;
      suvv += u * v * v;
      svuu += v * u * u;
    }
    final det = suu * svv - suv * suv;
    if (det.abs() < 1e-9) return null;
    final rhs1 = (suuu + suvv) / 2;
    final rhs2 = (svvv + svuu) / 2;
    final uc = (rhs1 * svv - rhs2 * suv) / det;
    final vc = (suu * rhs2 - suv * rhs1) / det;
    final radius = math.sqrt(uc * uc + vc * vc + (suu + svv) / points.length);
    if (!radius.isFinite) return null;
    return (Offset(mx + uc, my + vc), radius);
  }

  // ---- 角の検出 ----

  /// 閉じた線の角(頂点)を求める。Ramer-Douglas-Peucker で折れ線にし、
  /// ほぼ真っすぐに続く頂点(始点が辺の途中にあるときなど)は取り除く。
  List<Offset> _corners(List<Offset> points, double epsilon) {
    final path = [...points, points.first];
    final simplified = _rdp(path, epsilon)..removeLast();
    var changed = true;
    while (changed && simplified.length > 3) {
      changed = false;
      final n = simplified.length;
      for (var i = 0; i < n; i++) {
        final prev = simplified[(i + n - 1) % n];
        final cur = simplified[i];
        final next = simplified[(i + 1) % n];
        final a = cur - prev;
        final b = next - cur;
        if (a.distance == 0 || b.distance == 0) {
          simplified.removeAt(i);
          changed = true;
          break;
        }
        final cross = a.dx * b.dy - a.dy * b.dx;
        final dot = a.dx * b.dx + a.dy * b.dy;
        if (math.atan2(cross, dot).abs() < 0.44) {
          simplified.removeAt(i);
          changed = true;
          break;
        }
      }
    }
    return simplified;
  }

  List<Offset> _rdp(List<Offset> pts, double epsilon) {
    if (pts.length < 3) return List.of(pts);
    var maxDist = 0.0;
    var index = 0;
    for (var i = 1; i < pts.length - 1; i++) {
      final d = _distanceToSegment(pts[i], pts.first, pts.last);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }
    if (maxDist <= epsilon) return [pts.first, pts.last];
    final left = _rdp(pts.sublist(0, index + 1), epsilon);
    final right = _rdp(pts.sublist(index), epsilon);
    return [...left.sublist(0, left.length - 1), ...right];
  }

  double _distanceToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    if (len2 == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  /// 点から、閉じた多角形の辺までの距離の平均。
  double _polygonError(List<Offset> points, List<Offset> polygon) {
    var total = 0.0;
    for (final p in points) {
      var best = double.infinity;
      for (var i = 0; i < polygon.length; i++) {
        best = math.min(
            best, _distanceToSegment(p, polygon[i], polygon[(i + 1) % polygon.length]));
      }
      total += best;
    }
    return total / points.length;
  }

  // ---- 回転した四角・楕円 ----

  /// 点を角度[angle]だけ戻した座標系での範囲。
  Rect _frameBounds(List<Offset> points, double angle) {
    final c = math.cos(-angle), s = math.sin(-angle);
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    for (final p in points) {
      final x = p.dx * c - p.dy * s;
      final y = p.dx * s + p.dy * c;
      left = math.min(left, x);
      right = math.max(right, x);
      top = math.min(top, y);
      bottom = math.max(bottom, y);
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  Offset _fromFrame(Offset q, double angle) => Offset(
        q.dx * math.cos(angle) - q.dy * math.sin(angle),
        q.dx * math.sin(angle) + q.dy * math.cos(angle),
      );

  /// 面積が最小になる向きの外接四角形(各辺の向きを試す)。四角らしくなければ null。
  ({double angle, Rect frame})? _rotatedRectangle(List<Offset> points) {
    ({double angle, Rect frame})? best;
    var bestArea = double.infinity;
    final hull = _corners(points, 0.0001 + _bounds(points).size.longestSide * 0.035);
    for (var i = 0; i < hull.length; i++) {
      final edge = hull[(i + 1) % hull.length] - hull[i];
      if (edge.distance == 0) continue;
      final angle = math.atan2(edge.dy, edge.dx);
      final frame = _frameBounds(points, angle);
      final area = frame.width * frame.height;
      if (area < bestArea) {
        bestArea = area;
        best = (angle: angle, frame: frame);
      }
    }
    if (best == null) return null;
    final frame = best.frame;
    final normalizer = math.max(1.0, math.min(frame.width, frame.height));
    final c = math.cos(-best.angle), s = math.sin(-best.angle);
    var error = 0.0;
    for (final p in points) {
      final x = p.dx * c - p.dy * s;
      final y = p.dx * s + p.dy * c;
      error += math.min(
            math.min((x - frame.left).abs(), (x - frame.right).abs()),
            math.min((y - frame.top).abs(), (y - frame.bottom).abs()),
          ) /
          normalizer;
    }
    return error / points.length < 0.12 ? best : null;
  }

  Stroke _rectangleShape(Stroke source, ({double angle, Rect frame}) rect) {
    // 辺の向きを90度ずつに丸めた傾き。ほぼ水平・垂直なら傾きなしの四角にする。
    var tilt = rect.angle % (math.pi / 2);
    if (tilt > math.pi / 4) tilt -= math.pi / 2;
    if (tilt.abs() < 0.09) {
      final b = _bounds(source.points);
      return _shape(source, StrokeShape.rectangle, [b.topLeft, b.bottomRight]);
    }
    final f = rect.frame;
    return _shape(source, StrokeShape.polygon, [
      for (final q in [f.topLeft, f.topRight, f.bottomRight, f.bottomLeft])
        _fromFrame(q, rect.angle),
    ]);
  }

  /// 主軸に沿った楕円のあてはめ。結果は72点の閉じた折れ線。
  ({double error, List<Offset> polyline})? _rotatedEllipse(
      List<Offset> points) {
    var mx = 0.0, my = 0.0;
    for (final p in points) {
      mx += p.dx;
      my += p.dy;
    }
    mx /= points.length;
    my /= points.length;
    var sxx = 0.0, syy = 0.0, sxy = 0.0;
    for (final p in points) {
      final dx = p.dx - mx, dy = p.dy - my;
      sxx += dx * dx;
      syy += dy * dy;
      sxy += dx * dy;
    }
    final angle = 0.5 * math.atan2(2 * sxy, sxx - syy);
    final frame = _frameBounds(points, angle);
    final rx = frame.width / 2, ry = frame.height / 2;
    if (rx <= 0 || ry <= 0) return null;
    final center = frame.center;
    final c = math.cos(-angle), s = math.sin(-angle);
    var error = 0.0;
    for (final p in points) {
      final x = (p.dx * c - p.dy * s - center.dx) / rx;
      final y = (p.dx * s + p.dy * c - center.dy) / ry;
      error += ((x * x + y * y) - 1).abs();
    }
    return (
      error: error / points.length,
      polyline: [
        for (var i = 0; i < 72; i++)
          _fromFrame(
            center +
                Offset(rx * math.cos(i * math.pi / 36),
                    ry * math.sin(i * math.pi / 36)),
            angle,
          ),
      ],
    );
  }

  /// 蛍光ペンの「直線で引く」: 始点と終点を結ぶ直線にする(マーカーのまま)。
  /// 2点未満・始点と終点が同じ位置なら null。
  static Stroke? straightLine(Stroke source) {
    final points = source.points;
    if (points.length < 2) return null;
    if ((points.last - points.first).distance < 0.5) return null;
    return Stroke(
      id: source.id,
      color: source.color,
      width: source.width,
      isMarker: source.isMarker,
      points: [points.first, points.last],
      shape: StrokeShape.line,
    );
  }

  Stroke _shape(Stroke source, StrokeShape shape, List<Offset> points) =>
      Stroke(
        id: source.id,
        color: source.color,
        width: source.width,
        isMarker: source.isMarker,
        points: points,
        shape: shape,
      );

  Rect _bounds(List<Offset> points) {
    var left = double.infinity;
    var top = double.infinity;
    var right = -double.infinity;
    var bottom = -double.infinity;
    for (final point in points) {
      left = math.min(left, point.dx);
      top = math.min(top, point.dy);
      right = math.max(right, point.dx);
      bottom = math.max(bottom, point.dy);
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  double _ellipseError(List<Offset> points, Rect bounds) {
    final rx = bounds.width / 2;
    final ry = bounds.height / 2;
    if (rx <= 0 || ry <= 0) return double.infinity;
    final center = bounds.center;
    var error = 0.0;
    for (final point in points) {
      final x = (point.dx - center.dx) / rx;
      final y = (point.dy - center.dy) / ry;
      error += ((x * x + y * y) - 1).abs();
    }
    return error / points.length;
  }

  double _rectangleError(List<Offset> points, Rect bounds) {
    final normalizer = math.max(1.0, math.min(bounds.width, bounds.height));
    var error = 0.0;
    for (final point in points) {
      final edgeDistance = math.min(
        math.min(
            (point.dx - bounds.left).abs(), (point.dx - bounds.right).abs()),
        math.min(
            (point.dy - bounds.top).abs(), (point.dy - bounds.bottom).abs()),
      );
      error += edgeDistance / normalizer;
    }
    return error / points.length;
  }
}

/// 図形ストロークを折れ線にしたり、始点を中心に拡大縮小・回転したりする。
/// 描いて止めたあと、ペンを動かして図形の大きさと向きを調整するのに使う。
class StrokeShapeGeometry {
  const StrokeShapeGeometry._();

  /// 図形の輪郭の折れ線と、閉じているか。
  static (List<Offset>, bool) polyline(Stroke shape) {
    final pts = shape.points;
    if (pts.length < 2) return (List.of(pts), false);
    final rect = Rect.fromPoints(pts.first, pts.last);
    switch (shape.shape) {
      case StrokeShape.rectangle:
        return (
          [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft],
          true
        );
      case StrokeShape.ellipse:
        return (
          [
            for (var i = 0; i < 72; i++)
              Offset(
                rect.center.dx + rect.width / 2 * math.cos(i * math.pi / 36),
                rect.center.dy + rect.height / 2 * math.sin(i * math.pi / 36),
              ),
          ],
          true,
        );
      case StrokeShape.polygon:
        return (List.of(pts), true);
      case StrokeShape.curve:
        return (List.of(pts), false);
      default:
        return ([pts.first, pts.last], false);
    }
  }

  /// [anchor]を中心に[scale]倍して[rotation]ラジアン回す。
  /// 回転が加わる四角・楕円は、多角形(折れ線)に直す。
  static Stroke transformed(
    Stroke shape, {
    required Offset anchor,
    double scale = 1,
    double rotation = 0,
  }) {
    final rotates = rotation.abs() > 1e-9;
    var kind = shape.shape;
    var source = shape.points;
    if (rotates &&
        (kind == StrokeShape.rectangle || kind == StrokeShape.ellipse)) {
      source = polyline(shape).$1;
      kind = StrokeShape.polygon;
    }
    final c = math.cos(rotation), s = math.sin(rotation);
    Offset map(Offset p) {
      final d = (p - anchor) * scale;
      return anchor + Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c);
    }

    return Stroke(
      id: shape.id,
      color: shape.color,
      width: shape.width,
      isMarker: shape.isMarker,
      points: [for (final p in source) map(p)],
      shape: kind,
    );
  }
}
