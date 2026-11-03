import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/ink/ink_geometry.dart';
import 'package:study_app/ink/pen_style.dart';
import 'package:study_app/models/models.dart';

double _signedArea(List<Offset> p) {
  var a = 0.0;
  for (var i = 0; i < p.length; i++) {
    final j = (i + 1) % p.length;
    a += p[i].dx * p[j].dy - p[j].dx * p[i].dy;
  }
  return a / 2;
}

/// 半径60の円を、決まった手ぶれ付きで描いた入力。
List<InkSample> _noisyCircle() {
  final random = math.Random(7);
  const n = 216;
  return [
    for (var i = 0; i <= n; i++)
      InkSample(
        100 +
            60 * math.cos(2 * math.pi * i / n) +
            random.nextDouble() * 2.4 -
            1.2,
        100 +
            60 * math.sin(2 * math.pi * i / n) +
            random.nextDouble() * 2.4 -
            1.2,
        0.5,
      ),
  ];
}

double _jaggedness(List<InkSample> c) {
  var sum = 0.0;
  for (var i = 1; i < c.length - 1; i++) {
    final dx = c[i - 1].x - 2 * c[i].x + c[i + 1].x;
    final dy = c[i - 1].y - 2 * c[i].y + c[i + 1].y;
    sum += math.sqrt(dx * dx + dy * dy);
  }
  return sum / (c.length - 2);
}

const _style = InkOutlineStyle(
  width: 3,
  sensitivity: 0.6,
  pressureGain: 1,
  sharpness: 0.5,
  pattern: InkPattern.solid,
  spacing: 0.75,
);

void main() {
  test('安定化を強くすると線のギザギザが減り、両端は入力どおりに残る', () {
    final raw = _noisyCircle();
    final weak = InkStabilizer(spacing: 0.75, sigma: 0);
    final strong = InkStabilizer(spacing: 0.75, sigma: 2.4);
    for (final s in raw) {
      weak.add(s);
      strong.add(s);
    }
    final weakLine = weak.centerline(finished: true);
    final strongLine = strong.centerline(finished: true);

    expect(_jaggedness(strongLine), lessThan(_jaggedness(weakLine) * 0.5));
    expect(strongLine.first.x, raw.first.x);
    expect(strongLine.first.y, raw.first.y);
    expect(strongLine.last.x, raw.last.x);
    expect(strongLine.last.y, raw.last.y);
  });

  test('描画中に確定した部分は、最終結果と同じ位置から動かない', () {
    final raw = _noisyCircle();
    final stabilizer = InkStabilizer(spacing: 0.75, sigma: 2.4);
    List<InkSample>? midway;
    for (var i = 0; i < raw.length; i++) {
      stabilizer.add(raw[i]);
      if (i == raw.length ~/ 2) midway = stabilizer.centerline(finished: false);
    }
    final finished = stabilizer.centerline(finished: true);
    for (var i = 0; i < midway!.length ~/ 2; i++) {
      expect(midway[i].x, finished[i].x);
      expect(midway[i].y, finished[i].y);
    }
  });

  test('ペン先は予測点まで伸び、予測点は保存用の線に残らない', () {
    final stabilizer = InkStabilizer(spacing: 0.75, sigma: 2.4);
    for (var i = 0; i < 20; i++) {
      stabilizer.add(InkSample(i * 2.0, 0, 0.5));
    }
    final live = stabilizer.centerline(
      predicted: const [InkSample(50, 0, 0.5)],
      finished: false,
    );
    expect(live.last.x, 50);
    expect(stabilizer.centerline(finished: true).last.x, 38);
  });

  test('推定値だった筆圧は、確定値が届いたら置き換わる', () {
    final stabilizer = InkStabilizer(spacing: 0.75, sigma: 2.4);
    for (var i = 0; i < 50; i++) {
      stabilizer.add(InkSample(i * 3.0, 0, 0.1), pressurePending: true);
    }
    for (var i = 0; i < 50; i++) {
      stabilizer.updatePressure(i, 0.9);
    }
    final line = stabilizer.centerline(finished: true);
    expect(line.map((s) => s.p).reduce(math.min), closeTo(0.9, 1e-9));
  });

  test('輪郭の多角形はすべて同じ向きで、折り返しや破線・点線でも崩れない', () {
    final raw = [
      for (var i = 0; i < 40; i++) InkSample(i.toDouble(), 0, 0.5),
      for (var i = 0; i < 40; i++) InkSample(39.0 - i, 0.3, 0.5),
    ];
    final stabilizer = InkStabilizer(spacing: 0.75, sigma: 0);
    raw.forEach(stabilizer.add);
    final line = stabilizer.centerline(finished: true);
    for (final pattern in InkPattern.values) {
      final polygons = inkOutline(
        line,
        InkOutlineStyle(
          width: 4,
          sensitivity: 0,
          pressureGain: 1,
          sharpness: 0,
          pattern: pattern,
          spacing: 0.75,
        ),
        finished: true,
      );
      expect(polygons, isNotEmpty, reason: pattern.name);
      expect(polygons.every((p) => _signedArea(p) < 0), isTrue,
          reason: pattern.name);
    }
  });

  test('筆圧感度0のボールペンは筆圧が変わっても太さが同じ', () {
    const ball = InkOutlineStyle(
      width: 4,
      sensitivity: 0,
      pressureGain: 1,
      sharpness: 0,
      pattern: InkPattern.solid,
      spacing: 0.75,
    );
    expect(inkPressureFactor(0, ball), 1);
    expect(inkPressureFactor(1, ball), 1);
    expect(
        inkPressureFactor(0, _style), lessThan(inkPressureFactor(1, _style)));
    expect(inkPressureFactor(0.5, _style), closeTo(1, 1e-9));
  });

  test('1点だけのタップは円になる', () {
    final polygons = inkOutline(
      const [InkSample(10, 10, 0.5)],
      _style,
      finished: true,
    );
    expect(polygons, hasLength(1));
    expect(_signedArea(polygons.single), lessThan(0));
  });

  test('インク付きストロークはJSONで設定ごと復元できる', () {
    final stroke = Stroke(
      id: 's',
      color: 0xFF000000,
      width: 3,
      isMarker: false,
      kind: 'fountain',
      points: const [Offset(1, 2), Offset(3, 4)],
      pressures: const [0.2, 0.8],
      ink: PenStyle.defaults(PenKind.fountain)
          .copyWith(pattern: InkPattern.dashed)
          .strokeStyle(0.5),
    );
    final restored = Stroke.fromJson(stroke.toJson());
    expect(restored.usesInkOutline, isTrue);
    expect(restored.ink!.pattern, InkPattern.dashed);
    expect(restored.ink!.sensitivity, 0.6);
    expect(restored.ink!.spacing, 0.5);
  });

  test('ペン設定はJSONで保存・復元でき、範囲外の値は丸める', () {
    final style = PenStyle.defaults(PenKind.brush).copyWith(stabilization: 0.7);
    final restored = PenStyle.fromJson(style.toJson(), PenKind.ball);
    expect(restored.kind, PenKind.brush);
    expect(restored.stabilization, 0.7);
    expect(restored.pressureGain, 1.5);
    final clamped =
        PenStyle.fromJson({'kind': 'ball', 'sensitivity': 3}, PenKind.ball);
    expect(clamped.sensitivity, 1);
  });
}
