import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'app_boxes.dart';

enum PencilGesture { doubleTap, squeeze }

/// iPadOSから届くApple Pencil本体ジェスチャー。
@immutable
class PencilInteractionEvent {
  const PencilInteractionEvent({
    required this.gesture,
    required this.preferredAction,
    this.hoverLocation,
  });

  final PencilGesture gesture;
  final String preferredAction;
  final Offset? hoverLocation;

  static PencilInteractionEvent? fromMethodCall(MethodCall call) {
    if (call.method != 'interaction' || call.arguments is! Map) return null;
    final arguments = Map<Object?, Object?>.from(call.arguments as Map);
    final gesture = switch (arguments['gesture']) {
      'doubleTap' => PencilGesture.doubleTap,
      'squeeze' => PencilGesture.squeeze,
      _ => null,
    };
    if (gesture == null) return null;
    final x = arguments['x'];
    final y = arguments['y'];
    return PencilInteractionEvent(
      gesture: gesture,
      preferredAction: arguments['preferredAction'] as String? ?? 'default',
      hoverLocation:
          x is num && y is num ? Offset(x.toDouble(), y.toDouble()) : null,
    );
  }
}

/// Apple Pencilの利用状態と、手のひら誤操作防止の設定を管理する。
///
/// Pencilを一度検出した端末では次回起動時から指入力を描画に使わないため、
/// Pencilより先に手のひらが画面へ触れても線が入らない。
class PencilInputService with WidgetsBindingObserver {
  PencilInputService();

  PencilInputService.inMemory({
    bool pencilDetected = false,
    bool palmRejectionEnabled = true,
  })  : _pencilDetected = pencilDetected,
        _palmRejectionEnabled = palmRejectionEnabled;

  static const _channel = MethodChannel('study_app/pencil_input');
  static const _detectedKey = 'applePencilDetected';
  static const _enabledKey = 'palmRejectionEnabled';

  Box<dynamic>? _settings;
  bool _pencilDetected = false;
  bool _palmRejectionEnabled = true;
  final StreamController<PencilInteractionEvent> _interactions =
      StreamController<PencilInteractionEvent>.broadcast();

  bool get pencilDetected => _pencilDetected;
  bool get palmRejectionEnabled => _palmRejectionEnabled;
  bool get palmRejectionActive => _palmRejectionEnabled && _pencilDetected;
  Stream<PencilInteractionEvent> get interactions => _interactions.stream;

  Future<void> init() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      _channel.setMethodCallHandler(_handleMethodCall);
    }
    _settings = await AppBoxes.open('settings');
    _pencilDetected = _settings?.get(_detectedKey) == true;
    _palmRejectionEnabled =
        _settings?.get(_enabledKey, defaultValue: true) != false;

    // iPadOSの「Apple Pencilのみで描画」がONなら、初回の接触前から
    // 手のひら除外を有効にする。設定アプリで変えられるので、アプリに戻るたびに読み直す。
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      WidgetsBinding.instance.addObserver(this);
      await refreshSystemPreference();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refreshSystemPreference();
  }

  /// iPadOSの「Apple Pencilのみで描画」を読み直す。ONなら手のひら除外を有効にする
  /// (アプリ内で手のひら除外を自分で切り替えていれば、そちらを優先する)。
  /// 状態が変わった場合だけtrueを返す。
  Future<bool> refreshSystemPreference() async {
    if (_pencilDetected || (_settings?.containsKey(_enabledKey) ?? false)) {
      return false;
    }
    try {
      final preferred =
          await _channel.invokeMethod<bool>('prefersPencilOnlyDrawing');
      if (preferred == true && !_pencilDetected) {
        _pencilDetected = true;
        await _settings?.put(_detectedKey, true);
        return true;
      }
    } on MissingPluginException {
      // iOS以外やテスト環境ではネイティブ連携なしで動作する。
    } on PlatformException catch (error) {
      debugPrint('Could not read Apple Pencil preference: $error');
    }
    return false;
  }

  /// テスト用: ペン本体の操作が届いたことにする。
  @visibleForTesting
  void debugEmit(PencilInteractionEvent event) => _interactions.add(event);

  Future<void> _handleMethodCall(MethodCall call) async {
    final event = PencilInteractionEvent.fromMethodCall(call);
    if (event == null) return;
    recordPencilInput();
    _interactions.add(event);
  }

  /// Pencil入力を検出し、次回起動時にも手のひら除外を事前に有効化する。
  /// 状態が変わった場合だけtrueを返す。
  bool recordPencilInput() {
    if (_pencilDetected) return false;
    _pencilDetected = true;
    _persist(_detectedKey, true);
    return true;
  }

  /// 設定を変更し、状態が変わった場合だけtrueを返す。
  bool setPalmRejectionEnabled(bool enabled) {
    if (_palmRejectionEnabled == enabled) return false;
    _palmRejectionEnabled = enabled;
    _persist(_enabledKey, enabled);
    return true;
  }

  bool shouldRejectPointer(
    PointerDeviceKind kind, {
    required bool isFreehandTool,
  }) {
    return palmRejectionActive &&
        isFreehandTool &&
        kind == PointerDeviceKind.touch;
  }

  void _persist(String key, Object value) {
    final settings = _settings;
    if (settings == null) return;
    unawaited(settings.put(key, value).catchError(
      (Object error, StackTrace stackTrace) {
        debugPrint('Could not save Apple Pencil setting: $error\n$stackTrace');
      },
    ));
  }
}
