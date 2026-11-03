import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/closed_stroke.dart';

List<Offset> _arc(double fromDeg, double toDeg, {double r = 50, int n = 40}) {
  return [
    for (var i = 0; i <= n; i++)
      Offset(
        100 +
            r * math.cos((fromDeg + (toDeg - fromDeg) * i / n) * math.pi / 180),
        100 +
            r * math.sin((fromDeg + (toDeg - fromDeg) * i / n) * math.pi / 180),
      ),
  ];
}

void main() {
  test('ほぼ閉じた丸は閉じている', () {
    expect(isClosedStroke(_arc(0, 350)), isTrue);
    expect(isClosedStroke(_arc(0, 360)), isTrue);
  });

  test('始点と終点が短辺の20%より離れていると閉じていない', () {
    expect(isClosedStroke(_arc(0, 300)), isFalse);
  });

  test('行って戻るだけの線・細長い線・小さすぎる線は対象外', () {
    final out = [for (var x = 0.0; x <= 100; x += 5) Offset(x, 0)];
    expect(isClosedStroke([...out, ...out.reversed]), isFalse);
    expect(
        isClosedStroke([
          for (var x = 0.0; x <= 100; x += 5) Offset(x, 0),
          for (var x = 100.0; x >= 0; x -= 5) Offset(x, 2),
        ]),
        isFalse);
    expect(isClosedStroke(_arc(0, 360, r: 3), minSize: 10), isFalse);
    expect(isClosedStroke(const [Offset(0, 0), Offset(1, 1)]), isFalse);
  });

  test('四角に近い閉じた線も閉じている', () {
    final box = [
      for (var i = 0; i <= 10; i++) Offset(i * 10.0, 0),
      for (var i = 1; i <= 10; i++) Offset(100, i * 10.0),
      for (var i = 1; i <= 10; i++) Offset(100 - i * 10.0, 100),
      for (var i = 1; i <= 9; i++) Offset(0, 100 - i * 10.0),
    ];
    expect(isClosedStroke(box), isTrue);
  });

  test('distanceToPolyline: 線分への最短距離', () {
    const line = [Offset(0, 0), Offset(10, 0)];
    expect(distanceToPolyline(const Offset(5, 3), line), closeTo(3, 1e-9));
    expect(distanceToPolyline(const Offset(13, 4), line), closeTo(5, 1e-9));
    expect(distanceToPolyline(const Offset(1, 1), const []), double.infinity);
  });
}
