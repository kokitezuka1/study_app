import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/page_painter.dart';

Stroke _stroke(String id, double y) => Stroke(
      id: id,
      color: Colors.black.toARGB32(),
      width: 6,
      isMarker: false,
      points: [Offset(10, y), Offset(60, y + 5), Offset(100, y)],
    );

Future<Uint8List> _paint(List<Stroke> strokes, {int revision = 0}) async {
  final recorder = ui.PictureRecorder();
  PagePainter(
    imageSize: const Size(120, 90),
    strokes: strokes,
    drawImage: false,
    revision: revision,
  ).paint(Canvas(recorder), const Size(120, 90));
  final image = await recorder.endRecording().toImage(120, 90);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('確定済みの線の絵は、線が変わらない間は作り直さず、足す・消すで作り直す', () async {
    final strokes = [_stroke('a', 20)];
    final base = pagePainterPictureBuilds;
    final first = await _paint(strokes);
    final again = await _paint(strokes);
    expect(pagePainterPictureBuilds - base, 1);
    expect(again, first);

    final b = _stroke('b', 50);
    strokes.add(b); // 線を足す(元に戻す・消しゴムも同じく、リストの中身が変わる)
    final withB = await _paint(strokes);
    expect(pagePainterPictureBuilds - base, 2);
    expect(withB, isNot(first));

    strokes.remove(b); // 元に戻す
    final undone = await _paint(strokes);
    expect(pagePainterPictureBuilds - base, 3);
    expect(undone, first);

    // 中身が書き換わっても(色)、世代番号が同じでも見た目が古いままにならない。
    strokes.first.color = Colors.red.toARGB32();
    final recolored = await _paint(strokes);
    expect(recolored, isNot(first));

    // 世代番号が進んだら作り直す。
    final builds = pagePainterPictureBuilds;
    await _paint(strokes, revision: 5);
    expect(pagePainterPictureBuilds, builds + 1);
  });
}
