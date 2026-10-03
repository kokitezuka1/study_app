import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// 元画像のピクセル座標で指定した範囲を、UIスレッドを塞がずに切り出す。
Future<Uint8List> cropImageBytes(Uint8List bytes, Rect sourceRect) {
  return compute(_cropImage, <String, Object>{
    'bytes': bytes,
    'left': sourceRect.left,
    'top': sourceRect.top,
    'width': sourceRect.width,
    'height': sourceRect.height,
  });
}

Uint8List _cropImage(Map<String, Object> request) {
  final bytes = request['bytes']! as Uint8List;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('画像をデコードできません');
  final oriented = img.bakeOrientation(decoded);
  final left =
      (request['left']! as double).round().clamp(0, oriented.width - 1).toInt();
  final top =
      (request['top']! as double).round().clamp(0, oriented.height - 1).toInt();
  final width = (request['width']! as double)
      .round()
      .clamp(1, oriented.width - left)
      .toInt();
  final height = (request['height']! as double)
      .round()
      .clamp(1, oriented.height - top)
      .toInt();
  final cropped = img.copyCrop(
    oriented,
    x: left,
    y: top,
    width: width,
    height: height,
  );
  return Uint8List.fromList(img.encodeJpg(cropped, quality: 92));
}
