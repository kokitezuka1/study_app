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
}
