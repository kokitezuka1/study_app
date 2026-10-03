import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/widgets/page_painter.dart';

Future<Uint8List> _renderStroke(List<double> pressures) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final stroke = Stroke(
    id: 'stroke',
    color: Colors.black.toARGB32(),
    width: 10,
    isMarker: false,
    points: const [
      Offset(15, 30),
      Offset(35, 45),
      Offset(60, 40),
      Offset(85, 65),
      Offset(105, 55),
    ],
    pressures: pressures,
  );
  PagePainter(
    imageSize: const Size(120, 90),
    strokes: [stroke],
    drawImage: false,
  ).paint(canvas, const Size(120, 90));
  final image = await recorder.endRecording().toImage(120, 90);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  testWidgets('保存済みの筆圧データが異なっても同じ太さで描画する', (tester) async {
    late Uint8List lightToHeavy;
    late Uint8List heavyToLight;
    await tester.runAsync(() async {
      lightToHeavy = await _renderStroke(const [0, 0.1, 0.5, 0.9, 1]);
      heavyToLight = await _renderStroke(const [1, 0.9, 0.5, 0.1, 0]);
    });

    expect(lightToHeavy, orderedEquals(heavyToLight));
  });
}
