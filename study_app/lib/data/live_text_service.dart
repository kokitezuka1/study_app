import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iOSのVisionKitを使い、画像を標準のLive Text画面で開く。
class LiveTextService {
  LiveTextService._();

  static const _channel = MethodChannel('study_app/live_text');

  static bool get isAvailablePlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static Future<String?> open(
    Uint8List imageBytes, {
    required String title,
  }) async {
    if (!isAvailablePlatform) {
      throw UnsupportedError('Live TextはiOSでのみ利用できます');
    }
    return _channel.invokeMethod<String>('open', {
      'image': imageBytes,
      'title': title,
    });
  }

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
