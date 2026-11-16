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
    if (!closed ||
        bounds.width < minimumLength * 0.35 ||
        bounds.height < minimumLength * 0.35) {
      return null;
    }

    final ellipseError = _ellipseError(points, bounds);
    final rectangleError = _rectangleError(points, bounds);
    if (ellipseError < 0.24 && ellipseError <= rectangleError * 1.15) {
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
