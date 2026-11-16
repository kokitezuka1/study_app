import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/stroke_shape_recognizer.dart';
import 'package:study_app/models/models.dart';

Stroke _stroke(List<Offset> points) => Stroke(
      id: 'stroke',
      color: 0xFF123456,
      width: 5,
      isMarker: false,
      points: points,
    );

void main() {
  const recognizer = StrokeShapeRecognizer();

  test('ほぼ直線の手書きを直線へ補正する', () {
    final corrected = recognizer.correct(
      _stroke(const [
        Offset(0, 0),
        Offset(25, 1),
        Offset(50, -1),
        Offset(75, 1),
        Offset(100, 0),
      ]),
      minimumLength: 20,
    );

    expect(corrected?.shape, StrokeShape.line);
    expect(corrected?.points, const [Offset(0, 0), Offset(100, 0)]);
    expect(corrected?.color, 0xFF123456);
  });

  test('閉じた楕円を楕円図形へ補正する', () {
    final points = <Offset>[
      for (var i = 0; i <= 32; i++)
        Offset(
          100 + math.cos(i * math.pi / 16) * 80,
          100 + math.sin(i * math.pi / 16) * 45,
        ),
    ];
    final corrected = recognizer.correct(
      _stroke(points),
      minimumLength: 20,
    );

    expect(corrected?.shape, StrokeShape.ellipse);
    expect(corrected?.points.first, const Offset(20, 55));
    expect(corrected?.points.last, const Offset(180, 145));
  });

  test('小さすぎるストロークは補正しない', () {
    final corrected = recognizer.correct(
      _stroke(const [Offset(0, 0), Offset(2, 1), Offset(4, 0)]),
      minimumLength: 20,
    );
    expect(corrected, isNull);
  });

  test('蛍光ペン(マーカー)の描いて止めるも直線になり、マーカーのまま残る', () {
    final marker = Stroke(
      id: 'm',
      color: 0xFFFFEB3B,
      width: 20,
      isMarker: true,
      points: const [Offset(0, 0), Offset(40, 1), Offset(80, -1), Offset(120, 0)],
    );
    final corrected = recognizer.correct(marker, minimumLength: 20);
    expect(corrected?.shape, StrokeShape.line);
    expect(corrected?.isMarker, isTrue);
  });

  List<Offset> edge(Offset a, Offset b, [int n = 30]) => [
        for (var i = 0; i < n; i++) a + (b - a) * (i / n),
      ];
  List<Offset> loop(List<Offset> corners) => [
        for (var i = 0; i < corners.length; i++)
          ...edge(corners[i], corners[(i + 1) % corners.length]),
        corners.first + const Offset(1, 1),
      ];

  test('三角形を多角形(角3つ)にする', () {
    final tri = recognizer.correct(
      _stroke(loop(const [Offset(0, 100), Offset(100, 100), Offset(50, 10)])),
      minimumLength: 20,
    );
    expect(tri?.shape, StrokeShape.polygon);
    expect(tri?.points.length, 3);
  });

  test('五角形・六角形は角の数どおりの多角形になる', () {
    for (final n in [5, 6]) {
      final corners = [
        for (var i = 0; i < n; i++)
          Offset(100 + 80 * math.cos(i * 2 * math.pi / n - math.pi / 2),
              100 + 80 * math.sin(i * 2 * math.pi / n - math.pi / 2)),
      ];
      final shape =
          recognizer.correct(_stroke(loop(corners)), minimumLength: 20);
      expect(shape?.shape, StrokeShape.polygon, reason: '$n角形');
      expect(shape?.points.length, n, reason: '$n角形');
    }
  });

  test('斜めに描いた四角は傾いたまま(4頂点の多角形)になる', () {
    const a = 0.5;
    Offset rot(double x, double y) =>
        Offset(x * math.cos(a) - y * math.sin(a), x * math.sin(a) + y * math.cos(a));
    final shape = recognizer.correct(
      _stroke(loop([rot(0, 0), rot(160, 0), rot(160, 80), rot(0, 80)])),
      minimumLength: 20,
    );
    expect(shape?.shape, StrokeShape.polygon);
    expect(shape?.points.length, 4);
    final e = shape!.points[1] - shape.points[0];
    expect(math.atan2(e.dy, e.dx) % (math.pi / 2), closeTo(0.5, 0.1));
  });

  test('水平な四角は従来どおり傾きなしの四角', () {
    final shape = recognizer.correct(
      _stroke(loop(const [
        Offset(0, 0),
        Offset(160, 0),
        Offset(160, 80),
        Offset(0, 80),
      ])),
      minimumLength: 20,
    );
    expect(shape?.shape, StrokeShape.rectangle);
  });

  test('傾いた楕円は回転した楕円(折れ線)になる', () {
    const a = 0.6;
    final pts = [
      for (var i = 0; i <= 60; i++)
        Offset(
          200 + 100 * math.cos(i * math.pi / 30) * math.cos(a) -
              40 * math.sin(i * math.pi / 30) * math.sin(a),
          200 + 100 * math.cos(i * math.pi / 30) * math.sin(a) +
              40 * math.sin(i * math.pi / 30) * math.cos(a),
        ),
    ];
    final shape = recognizer.correct(_stroke(pts), minimumLength: 20);
    expect(shape?.shape, StrokeShape.polygon);
    expect(shape!.points.length, 72);
  });

  test('円弧は曲線(開いた折れ線)になり、始点と終点が保たれる', () {
    final pts = [
      for (var i = 0; i <= 40; i++)
        Offset(100 + 80 * math.cos(i * math.pi / 40),
            100 + 80 * math.sin(i * math.pi / 40)),
    ];
    final shape = recognizer.correct(_stroke(pts), minimumLength: 20);
    expect(shape?.shape, StrokeShape.curve);
    expect((shape!.points.first - pts.first).distance, lessThan(1));
    expect((shape.points.last - pts.last).distance, lessThan(1));
  });

  test('くねくねした線は図形にしない', () {
    final pts = [
      for (var i = 0; i <= 60; i++)
        Offset(i * 3.0, 30 * math.sin(i * math.pi / 10)),
    ];
    expect(recognizer.correct(_stroke(pts), minimumLength: 20), isNull);
  });

  test('始点を中心に拡大縮小・回転できる(回転で四角は多角形になる)', () {
    final rect = Stroke(
      id: 'r',
      color: 1,
      width: 2,
      isMarker: false,
      points: const [Offset(10, 10), Offset(110, 60)],
      shape: StrokeShape.rectangle,
    );
    final scaled = StrokeShapeGeometry.transformed(rect,
        anchor: const Offset(10, 10), scale: 2);
    expect(scaled.shape, StrokeShape.rectangle);
    expect(scaled.points.last, const Offset(210, 110));
    final rotated = StrokeShapeGeometry.transformed(rect,
        anchor: const Offset(10, 10), rotation: math.pi / 2);
    expect(rotated.shape, StrokeShape.polygon);
    expect(rotated.points.length, 4);
    expect(rotated.points[1].dx, closeTo(10, 1e-6));
    expect(rotated.points[1].dy, closeTo(110, 1e-6));
  });
}
