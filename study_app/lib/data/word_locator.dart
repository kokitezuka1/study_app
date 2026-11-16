import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 単語帳の語句がページ画像のどこにあるかを、端末の文字認識(Vision)で探す。
/// ネイティブの窓口(study_app/live_text)は、目次の文字集めと共通。
class WordLocator {
  WordLocator._();

  static const _channel = MethodChannel('study_app/live_text');

  static bool get isAvailablePlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// 画像内の語句の位置を、左上原点・0〜1の正規化矩形で返す。
  static Future<Rect?> locate(Uint8List imageBytes, String text) async {
    if (!isAvailablePlatform || text.trim().isEmpty) return null;
    final raw = await _channel.invokeMapMethod<String, dynamic>('locateText', {
      'image': imageBytes,
      'text': text.trim(),
    });
    if (raw == null) return null;
    final left = (raw['left'] as num?)?.toDouble();
    final top = (raw['top'] as num?)?.toDouble();
    final width = (raw['width'] as num?)?.toDouble();
    final height = (raw['height'] as num?)?.toDouble();
    if (left == null || top == null || width == null || height == null) {
      return null;
    }
    return Rect.fromLTWH(left, top, width, height);
  }
}
