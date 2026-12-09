import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/erase_bitmap.dart';

Stroke _line(String id, Offset a, Offset b,
        {double width = 4, bool marker = false}) =>
    Stroke(
      id: id,
      color: 0xFF1B2230,
      width: width,
      isMarker: marker,
      points: [
        for (var i = 0; i <= 20; i++) Offset.lerp(a, b, i / 20)!,
      ],
    );

Rect _bounds(Stroke s) {
  var r = Rect.fromPoints(s.points.first, s.points.first);
  for (final p in s.points) {
    r = r.expandToInclude(Rect.fromPoints(p, p));
  }
  return r;
}

Future<List<int>> _bytes(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();

void main() {
  const imageSize = Size(400, 600);
  const insets = EdgeInsets.fromLTRB(20, 10, 20, 30);
  const size = Size(220, 320);

  testWidgets('消した部分だけ描き直した画像は、全部を描き直した画像と同じ見た目になる', (tester) async {
    final rnd = math.Random(3);
    final strokes = <Stroke>[
      for (var i = 0; i < 60; i++)
        _line(
          's$i',
          Offset(rnd.nextDouble() * 400, rnd.nextDouble() * 600),
          Offset(rnd.nextDouble() * 400, rnd.nextDouble() * 600),
          width: 2 + rnd.nextDouble() * 6,
        ),
      _line('m1', const Offset(30, 300), const Offset(370, 310),
          width: 18, marker: true),
    ];
    final ratio = EraseBitmap.ratioFor(size, 2);
    await tester.runAsync(() async {
      var bitmap = EraseBitmap.build(
          strokes: strokes,
          size: size,
          imageSize: imageSize,
          insets: insets,
          ratio: ratio);
      // 3回に分けて、何本かずつ消す(最後に蛍光ペンも)。
      for (final ids in [
        ['s3', 's10', 's17'],
        ['s20', 's21', 's40', 's41'],
        ['m1', 's59'],
      ]) {
        final removed = strokes.where((s) => ids.contains(s.id)).toList();
        strokes.removeWhere(removed.contains);
        var damage = _bounds(removed.first).inflate(removed.first.width);
        for (final s in removed.skip(1)) {
          damage = damage.expandToInclude(_bounds(s).inflate(s.width));
        }
        bitmap = bitmap.patched(
            strokes: strokes,
            damage: damage,
            boundsOf: _bounds,
            imageSize: imageSize,
            insets: insets);
        final full = EraseBitmap.build(
            strokes: strokes,
            size: size,
            imageSize: imageSize,
            insets: insets,
            ratio: ratio);
        final a = await _bytes(bitmap.image);
        final b = await _bytes(full.image);
        expect(a.length, b.length);
        // 描き直した範囲の縁では、線の縁の濃さが最大で数%だけずれることがある
        // (クリップ付きの描画の丸め)。それ以外は一致する。
        var different = 0;
        var maxDiff = 0;
        for (var i = 0; i < a.length; i++) {
          final d = (a[i] - b[i]).abs();
          maxDiff = math.max(maxDiff, d);
          if (d > 24) different++;
        }
        // 縁の1ピクセルがずれる程度(全体で数十値以下)。形・位置・色は一致する。
        expect(different, lessThan(60),
            reason: '${ids.join(',')} を消した後の画像がほぼ一致する(最大差 $maxDiff)');
        full.dispose();
      }
      bitmap.dispose();
    });
  });

  testWidgets('見えている範囲だけの画像も、消した部分だけ描き直して全部を描き直した画像と同じになる', (tester) async {
    final rnd = math.Random(5);
    final strokes = <Stroke>[
      for (var i = 0; i < 80; i++)
        _line(
          's$i',
          Offset(rnd.nextDouble() * 400, rnd.nextDouble() * 600),
          Offset(rnd.nextDouble() * 400, rnd.nextDouble() * 600),
          width: 2 + rnd.nextDouble() * 6,
        ),
    ];
    const region = Rect.fromLTWH(40, 80, 120, 150);
    final ratio = EraseBitmap.ratioFor(region.size, 2);
    await tester.runAsync(() async {
      var bitmap = EraseBitmap.build(
          strokes: strokes,
          size: size,
          imageSize: imageSize,
          insets: insets,
          ratio: ratio,
          region: region);
      expect(bitmap.image.width, (region.width * ratio).ceil());
      expect(bitmap.image.height, (region.height * ratio).ceil());
      // 範囲の外(画像の外)の線を消しても、何も壊れない。
      final removed = strokes.where((s) => ['s1', 's2', 's3'].contains(s.id));
      final gone = removed.toList();
      strokes.removeWhere(gone.contains);
      var damage = _bounds(gone.first).inflate(10);
      for (final s in gone.skip(1)) {
        damage = damage.expandToInclude(_bounds(s).inflate(10));
      }
      bitmap = bitmap.patched(
          strokes: strokes,
          damage: damage,
          boundsOf: _bounds,
          imageSize: imageSize,
          insets: insets);
      final full = EraseBitmap.build(
          strokes: strokes,
          size: size,
          imageSize: imageSize,
          insets: insets,
          ratio: ratio,
          region: region);
      final a = await _bytes(bitmap.image);
      final b = await _bytes(full.image);
      var different = 0;
      for (var i = 0; i < a.length; i++) {
        if ((a[i] - b[i]).abs() > 24) different++;
      }
      expect(different, lessThan(60));
      full.dispose();
      bitmap.dispose();
    });
  });

  test('縦つなぎで幅いっぱいに大きく表示したページでも、画像は画面の大きさで済む', () {
    // 横向きのiPad(1376x1032)で、幅いっぱいのA4(1376x1946)を、2倍の細かさで。
    const pageSize = Size(1376, 1946);
    const screen = Size(1376, 1032);
    final region = (Offset.zero & screen)
        .inflate(1376 * 0.25)
        .intersect(Offset.zero & pageSize);
    final whole = EraseBitmap.ratioFor(pageSize, 2);
    final part = EraseBitmap.ratioFor(region.size, 2);
    double pixels(Size s, double r) => s.width * r * s.height * r;
    expect(part, 2, reason: '見えている範囲だけなら、画面の細かさのまま作れる');
    expect(
        pixels(region.size, part), lessThan(pixels(pageSize, whole) * 1.0 + 1));
    expect(pixels(region.size, part), lessThan(4096.0 * 4096 * 0.6));
    // 拡大しても(ページ全体は4096pxを超える)、見えている範囲は同じ大きさ。
    final zoomed = Size(pageSize.width * 3, pageSize.height * 3);
    expect(EraseBitmap.ratioFor(zoomed, 2), lessThan(2 * 0.9),
        reason: 'ページ全体では作れなくなる');
    expect(EraseBitmap.ratioFor(region.size, 2), 2);
  });

  test('画像の大きさは、最大の辺を超えない倍率になる', () {
    expect(EraseBitmap.ratioFor(const Size(1000, 1400), 3),
        closeTo(4096 / 1400, 1e-9));
    expect(EraseBitmap.ratioFor(const Size(500, 700), 2), 2);
  });
}
