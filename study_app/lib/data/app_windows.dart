import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iPadの複数ウィンドウ。
///
/// iPadでは、ウィンドウごとにFlutterの中身(Dartの実行環境)が別々に動く。
/// 保存データ(Hive)は同時に2つから書くと壊れるため、最初に開いたウィンドウ
/// (ホスト)だけが実際のファイルを開き、ほかのウィンドウはホストを通して
/// 読み書きする([AppBoxes])。ホストのウィンドウを閉じても、中身は裏で
/// 動き続け、次に開いたウィンドウでそのまま使われる(ios/Runner/WindowHub.swift)。
///
/// iPad以外(Mac・iPhone・テスト)では、いつも1つだけのホストとして動く。
class AppWindows {
  AppWindows._();

  static const _channel = MethodChannel('study_app/windows');
  static const _codec = StandardMessageCodec();

  /// 複数ウィンドウを使える(iPadで、ネイティブ側が対応している)。
  static bool supported = false;

  /// このウィンドウが保存データを持つホストか。
  static bool isHost = true;

  /// このウィンドウの番号(変更を送ったウィンドウ自身には知らせ直さないため)。
  static int windowId = 0;

  /// ほかに開いているウィンドウの数(ホストが変更を知らせるかどうかに使う)。
  static int otherWindows = 0;

  /// このウィンドウで最初に開くノート(「新しいウインドウで開く」)。
  static String? initialDocument;

  /// ホストが受け取る、ほかのウィンドウからの依頼。
  static Future<Object?> Function(int from, Object? request)? hostHandler;

  /// ホスト以外が受け取る、ホストからの変更の知らせ。
  static void Function(Object? change)? changeHandler;

  static final _openDocuments = StreamController<String>.broadcast();
  static final _parked = StreamController<void>.broadcast();

  /// ホストのウィンドウが閉じられ、裏で動き続けることになった。
  static Stream<void> get parked => _parked.stream;

  /// 開いているウィンドウで、このノートを開いてほしいという知らせ。
  static Stream<String> get openDocumentRequests => _openDocuments.stream;

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      final info = await _channel.invokeMapMethod<String, Object?>('info');
      if (info == null) return;
      supported = info['supported'] == true;
      isHost = info['host'] != false;
      windowId = (info['id'] as num?)?.toInt() ?? 0;
      otherWindows = (info['others'] as num?)?.toInt() ?? 0;
      initialDocument = info['document'] as String?;
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('Window info failed: $error');
      return;
    }
    _channel.setMethodCallHandler(_handle);
  }

  @visibleForTesting
  static void listenForTest() => _channel.setMethodCallHandler(_handle);

  static Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'request':
        final args = call.arguments as Map;
        final handler = hostHandler;
        if (handler == null) {
          throw PlatformException(code: 'not_ready', message: 'ホストの準備中です');
        }
        final from = (args['from'] as num).toInt();
        final reply = await handler(from, _decode(args['payload']));
        return _encode(reply);
      case 'changed':
        changeHandler?.call(_decode(call.arguments));
        return null;
      case 'windows':
        otherWindows = (call.arguments as num?)?.toInt() ?? 0;
        return null;
      case 'parked':
        _parked.add(null);
        return null;
      case 'openDocument':
        final id = call.arguments as String?;
        if (id != null && id.isNotEmpty) _openDocuments.add(id);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  /// ホストに依頼して、返事を待つ(ホスト以外のウィンドウから)。
  static Future<Object?> toHost(Object? request) async {
    final reply = await _channel
        .invokeMethod<Object?>('toHost', _encode(request))
        .timeout(const Duration(seconds: 60));
    return _decode(reply);
  }

  /// ほかのウィンドウへ変更を知らせる(ホストから)。
  static void broadcast(Object? change) {
    if (!supported || otherWindows <= 0) return;
    unawaited(_channel
        .invokeMethod<void>('broadcast', _encode(change))
        .catchError((Object error) {
      debugPrint('Window broadcast failed: $error');
    }));
  }

  /// 新しいウィンドウを開く。[documentId]があれば、そのノートを開く。
  static Future<void> openWindow({String? documentId}) async {
    if (!supported) return;
    await _channel.invokeMethod<void>('open', {'document': documentId});
  }

  // メッセージはまとめて1つのバイト列にする(ネイティブ側で中身を
  // 組み立て直さないので、大きなノートでも速い)。
  static Uint8List? _encode(Object? value) {
    if (value == null) return null;
    final data = _codec.encodeMessage(toWire(value));
    if (data == null) return null;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  static Object? _decode(Object? bytes) {
    if (bytes is! Uint8List) return null;
    return fromWire(_codec.decodeMessage(ByteData.sublistView(bytes)));
  }

  static const _dateTag = '\u0000date';

  /// Hiveに入る値を、ウィンドウ間で送れる形にする(日時だけ変換が要る)。
  @visibleForTesting
  static Object? toWire(Object? value) {
    if (value is DateTime) {
      return {_dateTag: value.microsecondsSinceEpoch, 'utc': value.isUtc};
    }
    if (value is Map) {
      return {for (final e in value.entries) toWire(e.key): toWire(e.value)};
    }
    if (value is List && value is! TypedData) {
      return [for (final v in value) toWire(v)];
    }
    return value;
  }

  @visibleForTesting
  static Object? fromWire(Object? value) {
    if (value is Map) {
      final micros = value[_dateTag];
      if (micros is int && value.length == 2) {
        return DateTime.fromMicrosecondsSinceEpoch(micros,
            isUtc: value['utc'] == true);
      }
      return <dynamic, dynamic>{
        for (final e in value.entries) fromWire(e.key): fromWire(e.value),
      };
    }
    if (value is List && value is! TypedData) {
      return <dynamic>[for (final v in value) fromWire(v)];
    }
    return value;
  }
}
