import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 画像を時計回りに90°回転する(compute で別スレッドから呼ぶ)。
Uint8List rotateImageClockwise(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw StateError('ページ画像を読み込めませんでした');
  final rotated = img.copyRotate(decoded, angle: 90);
  return img.encodePng(rotated, level: 4);
}
