import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 裏で取ってもらう1つのファイル。
class BackgroundBlobItem {
  const BackgroundBlobItem(
      {required this.key, required this.url, required this.name});

  /// ノートの画像のキー。
  final String key;

  /// 取りに行く URL。
  final String url;

  /// 手元の置き場(Documents/study_app/images)でのファイル名。
  final String name;

  Map<String, String> toJson() => {'key': key, 'url': url, 'name': name};
}

/// iOS のバックグラウンドのダウンロードに、ノートの画像を頼む口。
///
/// アプリを閉じても iOS が Wi-Fi のときに取り続ける(モバイル通信では取らない)。
/// 取れたファイルは、Dart の画像の置き場に直接入る。
abstract class BackgroundBlobDownloads {
  /// この端末で使えるか(iOS だけ)。
  bool get available;

  /// 取ってもらう分を足す。すでに頼んでいるキーは足さない。足した数を返す。
  Future<int> enqueue(List<BackgroundBlobItem> items,
      {required Map<String, String> headers, required List<String> anchors});

  /// いま頼んでいる(待っている・取っている)キー。
  Future<Set<String>> queuedKeys();

  /// 頼んでいる分の数など(設定画面・秘書用)。
  Future<Map<String, dynamic>> status();

  /// 頼んでいる分をすべてやめる。
  Future<void> cancelAll();
}

class NativeBackgroundBlobDownloads implements BackgroundBlobDownloads {
  static const _channel = MethodChannel('study_app/blob_downloads');

  @override
  bool get available => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Future<int> enqueue(List<BackgroundBlobItem> items,
      {required Map<String, String> headers,
      required List<String> anchors}) async {
    final added = await _channel.invokeMethod<int>('enqueue', {
      'items': [for (final item in items) item.toJson()],
      'headers': headers,
      'anchors': anchors,
    });
    return added ?? 0;
  }

  @override
  Future<Set<String>> queuedKeys() async {
    final keys = await _channel.invokeListMethod<String>('queuedKeys');
    return {...?keys};
  }

  @override
  Future<Map<String, dynamic>> status() async {
    final status = await _channel.invokeMapMethod<String, dynamic>('status');
    return {...?status};
  }

  @override
  Future<void> cancelAll() => _channel.invokeMethod<void>('cancelAll');
}
