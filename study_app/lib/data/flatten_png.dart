import 'dart:typed_data';
import 'dart:ui' as ui;

import 'repository.dart';

/// 透明な背景のPNGを、白地に重ねて返す(手書き文字の読み取りは白地が前提)。
Future<Uint8List> pngOnWhite(Uint8List png, {double margin = 24}) async {
  final image = await decodeUiImage(png);
  final w = image.width + margin * 2;
  final h = image.height + margin * 2;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, w, h),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF));
  canvas.drawImage(image, ui.Offset(margin, margin), ui.Paint());
  final picture = recorder.endRecording();
  final out = await picture.toImage(w.round(), h.round());
  final data = await out.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  out.dispose();
  return data!.buffer.asUint8List();
}
