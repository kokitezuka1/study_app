import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ink_geometry.dart';
import 'pen_style.dart';
import '../data/perf_log.dart';

/// ネイティブ側で描き終えたストローク。座標は画像座標。
class NativeInkStroke {
  const NativeInkStroke({
    required this.id,
    required this.began,
    required this.points,
    required this.pressures,
    required this.width,
    required this.spacing,
    this.viewOrigin,
    this.viewScale,
  });

  final String id;

  /// 描いたときの、画像座標(0,0)の画面上の位置と倍率(画像→画面の対応)。
  final Offset? viewOrigin;
  final double? viewScale;

  /// 書き始めの時刻。FlutterのPointerEvent.timeStampと同じ時計。
  final Duration began;
  final List<Offset> points;
  final List<double> pressures;

  /// 描画に使った線幅と点間隔(確定後も同じ形で描くため)。
  final double width;
  final double spacing;
}

/// ネイティブ描画の受け取り手(表示中のキャンバス)。
abstract interface class NativeInkClient {
  void onNativeStrokeEnded(NativeInkStroke stroke);
  void onNativeHold(String id, List<Offset> points);
}

/// ネイティブ描画に渡す、表示位置とペン設定。
@immutable
class NativeInkConfig {
  const NativeInkConfig({
    required this.origin,
    required this.scale,
    required this.clip,
    required this.board,
    required this.color,
    required this.width,
    required this.style,
    required this.holdToShape,
  });

  /// 画像座標(0,0)の、Flutterビュー上の位置(論理ピクセル)。
  final Offset origin;

  /// 画像1単位あたりの論理ピクセル。
  final double scale;

  /// 入力を受け付けるビュー上の範囲。
  final Rect clip;

  /// 書き込める範囲(画像座標)。
  final Rect board;
  final int color;
  final double width;
  final PenStyle style;
  final bool holdToShape;

  Map<String, Object?> toArguments() {
    final alpha = (((color >> 24) & 0xFF) * style.opacity).round();
    return {
      'enabled': true,
      'viewport': {
        'originX': origin.dx,
        'originY': origin.dy,
        'scale': scale,
        'clip': [clip.left, clip.top, clip.width, clip.height],
        'board': [board.left, board.top, board.right, board.bottom],
      },
      'pen': {
        'color': (alpha << 24) | (color & 0x00FFFFFF),
        'width': width,
        'sensitivity': style.sensitivity,
        'pressureGain': style.pressureGain,
        'sharpness': style.sharpness,
        'stabilization': style.stabilization,
        'pattern': style.pattern.name,
        'holdToShape': holdToShape,
      },
    };
  }

  @override
  bool operator ==(Object other) =>
      other is NativeInkConfig &&
      other.origin == origin &&
      other.scale == scale &&
      other.clip == clip &&
      other.board == board &&
      other.color == color &&
      other.width == width &&
      other.holdToShape == holdToShape &&
      other.style.kind == style.kind &&
      other.style.sensitivity == style.sensitivity &&
      other.style.sharpness == style.sharpness &&
      other.style.stabilization == style.stabilization &&
      other.style.pattern == style.pattern &&
      other.style.opacity == style.opacity;

  @override
  int get hashCode => Object.hash(origin, scale, clip, board, color, width);
}

/// iOSのApple Pencil用ネイティブ描画(ios/Runner/InkOverlay.swift)との通信。
///
/// Pencilの入力はネイティブ側で直接描き、Flutterには確定した線だけが届く。
/// ネイティブ側が使えない環境(テスト・iOS以外)では[ready]がfalseのままで、
/// キャンバスは従来どおりFlutterのポインタイベントで描く。
class NativeInkBridge {
  NativeInkBridge._() {
    if (supported) _channel.setMethodCallHandler(_handle);
  }

  static final NativeInkBridge instance = NativeInkBridge._();

  static const _channel = MethodChannel('study_app/ink');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  bool _unavailable = false;
  NativeInkClient? _owner;
  NativeInkConfig? _lastConfig;
  bool _enabled = false;
  bool _suspended = false;
  bool _perfSent = false;

  /// ツールパレットなどの上でPencilを使う間、ネイティブ側の描画を止める
  /// (パレットをなぞってスクロールしても、ページに線が描かれないように)。
  Future<void> setSuspended(bool value) async {
    if (_suspended == value) return;
    _suspended = value;
    if (!supported || _unavailable) return;
    if (value) {
      _enabled = false;
      await _invoke('configure', const {'enabled': false});
      return;
    }
    final owner = _owner;
    final config = _lastConfig;
    if (owner != null && config != null) {
      _lastConfig = null;
      await configure(owner, config);
    }
  }

  /// ネイティブ側が、[client]のためにPencil入力を描画できる状態か。
  bool readyFor(NativeInkClient client) =>
      _enabled && identical(_owner, client);

  /// [client]の表示位置・ペン設定を送る。nullなら描画を止める。
  Future<void> configure(
      NativeInkClient client, NativeInkConfig? config) async {
    if (!supported || _unavailable) return;
    if (config == null) {
      // 別のキャンバスが使用中なら、そちらの設定を消さない。
      if (_owner != null && !identical(_owner, client)) return;
      if (!_enabled && _lastConfig == null) return;
      _owner = null;
      _lastConfig = null;
      _enabled = false;
      await _invoke('configure', const {'enabled': false});
      return;
    }
    if (identical(_owner, client) && _lastConfig == config && _enabled) return;
    _owner = client;
    _lastConfig = config;
    // 止めている間は設定だけ覚えておき、再開したときに送る。
    if (_suspended) return;
    final ok = await _invoke('configure', config.toArguments());
    // 応答待ちの間に別の設定へ変わっていたら、そちらの結果を優先する。
    if (identical(_owner, client) && identical(_lastConfig, config)) {
      _enabled = ok == true;
    }
    if (const bool.fromEnvironment('PERF_LOG')) {
      PerfLog.add('PERF native ink configure ok=$ok enabled=$_enabled');
      if (!_perfSent) {
        _perfSent = true;
        await _invoke('perf', const {'enabled': true});
      }
    }
  }

  /// [client]が使用をやめる(画面を離れた・破棄された)。
  void release(NativeInkClient client) {
    if (identical(_owner, client)) configure(client, null);
  }

  void commit(String id) => _invoke('commit', {'id': id});

  void reject(String id) => _invoke('reject', {'id': id});

  void showShape(String id, List<Offset> points, {required bool closed}) {
    _invoke('showShape', {
      'id': id,
      'points': Float64List.fromList([
        for (final p in points) ...[p.dx, p.dy],
      ]),
      'closed': closed,
    });
  }

  Future<Object?> _invoke(String method, Object? arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      _unavailable = true;
      _enabled = false;
    } on PlatformException catch (error) {
      debugPrint('Native ink $method failed: $error');
    }
    return null;
  }

  Future<void> _handle(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    final owner = _owner;
    switch (call.method) {
      case 'strokeEnded':
        final id = args['id'] as String;
        final flat = _doubles(args['points']);
        final pressures = _doubles(args['pressures']);
        if (owner == null) {
          reject(id);
          return;
        }
        owner.onNativeStrokeEnded(NativeInkStroke(
          id: id,
          began: Duration(
            microseconds: ((args['began'] as num) * 1e6).round(),
          ),
          points: [
            for (var i = 0; i + 1 < flat.length; i += 2)
              Offset(flat[i], flat[i + 1]),
          ],
          pressures: pressures,
          width: (args['width'] as num).toDouble(),
          spacing: (args['spacing'] as num).toDouble(),
          viewOrigin: args['scale'] is num && (args['scale'] as num) > 0
              ? Offset((args['originX'] as num).toDouble(),
                  (args['originY'] as num).toDouble())
              : null,
          viewScale: args['scale'] is num && (args['scale'] as num) > 0
              ? (args['scale'] as num).toDouble()
              : null,
        ));
      case 'hold':
        final id = args['id'] as String;
        final flat = _doubles(args['points']);
        owner?.onNativeHold(id, [
          for (var i = 0; i + 1 < flat.length; i += 2)
            Offset(flat[i], flat[i + 1]),
        ]);
    }
  }

  static List<double> _doubles(Object? value) {
    if (value is Float64List) return value;
    if (value is List) return [for (final v in value) (v as num).toDouble()];
    return const [];
  }
}

/// ペンの筆圧値(PointerEvent)を0...1に正規化する。
/// ネイティブ側と同じく、最大筆圧の半分を「強く押した」とみなす。
double normalizedPenPressure(double pressure, double min, double max) {
  final range = max - min;
  if (range <= 0) return 0.5;
  return ((pressure - min) / (range * 0.5)).clamp(0.0, 1.0).toDouble();
}

/// 共有エンジンの点列をOffsetへ。
List<Offset> inkSamplePoints(List<InkSample> samples) =>
    [for (final s in samples) Offset(s.x, s.y)];
