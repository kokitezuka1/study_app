import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../state/note_clipboard.dart';
import '../widgets/page_painter.dart';
import 'repository.dart';

/// 選んだ手書き・画像・テキストだけを、外接矩形で切り取って透明背景のPNGにする
/// (システムのクリップボードと「画像として保存」で使う)。
/// [pageSize] は手書きの描画に使うページの画像サイズ。長辺は [maxSide] ピクセルまで。
Future<Uint8List?> renderSelectionPng(
  ClipboardContent content,
  StudyRepository repo, {
  required Size pageSize,
  double maxSide = 3000,
}) async {
  final bounds = content.bounds;
  if (content.isEmpty || bounds.width <= 0 || bounds.height <= 0) return null;
  final scale = math.min(2.0, maxSide / math.max(bounds.width, bounds.height));
  final width = math.max(1, (bounds.width * scale).ceil());
  final height = math.max(1, (bounds.height * scale).ceil());

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale);
  canvas.translate(-bounds.left, -bounds.top);

  for (final n in content.images) {
    final bytes = await repo.ensureImageBytes(n.imageKey);
    if (bytes == null) continue;
    final img = await decodeUiImage(bytes);
    canvas.save();
    if (n.rotation != 0) {
      final c = n.rect.center;
      canvas.translate(c.dx, c.dy);
      canvas.rotate(n.rotation * math.pi / 180);
      canvas.translate(-c.dx, -c.dy);
    }
    canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        n.rect,
        Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
    img.dispose();
  }
  for (final t in content.texts) {
    if (t.text.isEmpty) continue;
    TextPainter(
      text: TextSpan(
        text: t.text,
        style: TextStyle(color: Color(t.color), fontSize: t.fontSize),
      ),
      textDirection: TextDirection.ltr,
    )
      ..layout(maxWidth: t.rect.width)
      ..paint(canvas, t.rect.topLeft);
  }
  PagePainter.paintStrokesInImageSpace(canvas, content.strokes,
      imageSize: pageSize);

  final picture = recorder.endRecording();
  final rendered = await picture.toImage(width, height);
  final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
  picture.dispose();
  rendered.dispose();
  return data?.buffer.asUint8List();
}
