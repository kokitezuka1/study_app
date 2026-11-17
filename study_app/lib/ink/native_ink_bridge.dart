import 'dart:async';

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
    this.snapped = false,
  });

  final String id;

  /// ネイティブ側で描き終えるまでに図形へ補正されていたか。
  /// 補正されていないのに、Dart側が覚えていた図形で置き換えてはいけない
  /// (ペンを離したあとに届いた判定で、手書きの線が図形になってしまう)。
  final bool snapped;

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
    this.blend = 'normal',
    this.exclusions = const [],
  });

  /// 蛍光ペンの重ね方('multiply' / 'screen' / 'normal')。確定後の描画と同じにする。
  final String blend;

  /// ネイティブ描画を受け付けない範囲(ビュー座標)。ツールバーやポップオーバーなど。
  final List<Rect> exclusions;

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
        'exclusions': [
          for (final r in exclusions) [r.left, r.top, r.width, r.height],
        ],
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
        'blend': blend,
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
      other.blend == blend &&
      listEquals(other.exclusions, exclusions) &&
      other.style.kind == style.kind &&
      other.style.sensitivity == style.sensitivity &&
      other.style.pressureGain == style.pressureGain &&
      other.style.sharpness == style.sharpness &&
      other.style.stabilization == style.stabilization &&
      other.style.pattern == style.pattern &&
      other.style.opacity == style.opacity;

  @override
  int get hashCode =>
      Object.hash(origin, scale, clip, board, color, width, blend);
}

/// 書き始めの時点のペン設定。確定するときに、書き終わり時点の設定ではなく
/// こちらを使う(書いている途中でツールや色が変わっても線を失わない)。
@immutable
class NativeStrokeStart {
  const NativeStrokeStart({
    required this.color,
    required this.style,
    required this.isMarker,
  });

  final int color;
  final PenStyle style;
  final bool isMarker;
}

class _TouchNote {
  _TouchNote(this.time, this.id, this.reason);
  final Duration time;

  /// 受け付けたなら線のid。断った場合はnull。
  final String? id;
  final String? reason;
  final DateTime at = DateTime.now();
}

class _TouchWaiter {
  _TouchWaiter(this.time);
  final Duration time;
  final Completer<String?> completer = Completer<String?>();
  Timer? timer;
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

  /// ネイティブ側で書いている最中のid(began〜strokeEnded/cancelled)。
  String? _activeId;
  DateTime? _activeSince;

  /// 書いている途中に来た設定変更。ペンを離してから順に反映する
  /// (途中で担当や表示位置を切り替えると、描きかけの線が消える)。
  final List<Future<void> Function()> _deferred = [];

  final List<_TouchNote> _notes = [];
  final List<_TouchWaiter> _waiters = [];
  final List<Duration> _abandoned = [];
  final Map<String, NativeStrokeStart> _starts = {};

  /// Pencilで書いている最中か。
  bool get strokeActive {
    final since = _activeSince;
    if (_activeId != null &&
        since != null &&
        DateTime.now().difference(since) > const Duration(seconds: 60)) {
      // 終了通知が失われたときの保険。
      _activeId = null;
    }
    return _activeId != null;
  }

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

  /// Pencilが触れたとき、ネイティブ側が受け付けたかを待つ。
  /// 受け付けたら線のid、断られた・時間内に返事がなければnull
  /// (その場合、呼び出し側はFlutterの描画に切り替える)。
  Future<String?> awaitTouch(Duration time,
      {Duration timeout = const Duration(milliseconds: 40)}) {
    _pruneNotes();
    for (final note in _notes) {
      if ((note.time - time).inMicroseconds.abs() < 50000) {
        _notes.remove(note);
        return Future.value(note.id);
      }
    }
    final waiter = _TouchWaiter(time);
    _waiters.add(waiter);
    waiter.timer = Timer(timeout, () {
      if (_waiters.remove(waiter)) {
        _abandoned.add(time);
        if (_abandoned.length > 8) _abandoned.removeAt(0);
        waiter.completer.complete(null);
      }
    });
    return waiter.completer.future;
  }

  void _pruneNotes() {
    final now = DateTime.now();
    _notes.removeWhere(
        (n) => now.difference(n.at) > const Duration(seconds: 2));
    if (_notes.length > 16) _notes.removeRange(0, _notes.length - 16);
  }

  void _touchNote(Duration time, String? id, String? reason) {
    // 待ちきれず、すでにFlutterで描き始めたあとに届いた受け付けは取り消す
    // (両方で描くと二重になる)。
    final late =
        _abandoned.indexWhere((t) => (t - time).inMicroseconds.abs() < 50000);
    if (late >= 0) {
      _abandoned.removeAt(late);
      if (id != null) {
        if (_activeId == id) _activeId = null;
        reject(id);
      }
      return;
    }
    for (final waiter in _waiters) {
      if ((waiter.time - time).inMicroseconds.abs() < 50000) {
        _waiters.remove(waiter);
        waiter.timer?.cancel();
        waiter.completer.complete(id);
        return;
      }
    }
    _notes.add(_TouchNote(time, id, reason));
    _pruneNotes();
  }

  void registerStart(String id, NativeStrokeStart start) {
    _starts[id] = start;
    if (_starts.length > 32) _starts.remove(_starts.keys.first);
  }

  NativeStrokeStart? takeStart(String id) => _starts.remove(id);

  bool hasStart(String id) => _starts.containsKey(id);

  /// ネイティブ側が、[client]のためにPencil入力を描画できる状態か。
  bool readyFor(NativeInkClient client) =>
      _enabled && identical(_owner, client);

  /// [client]の表示位置・ペン設定を送る。nullなら描画を止める。
  Future<void> configure(
      NativeInkClient client, NativeInkConfig? config) async {
    if (!supported || _unavailable) return;
    if (strokeActive) {
      _deferred.add(() => configure(client, config));
      return;
    }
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
    if (identical(_owner, client) &&
        identical(_lastConfig, config) &&
        !_suspended) {
      _enabled = ok == true;
    }
    if (PerfLog.enabled) {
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

  void showShape(String id, List<Offset> points,
      {required bool closed, double? alpha}) {
    _invoke('showShape', {
      'id': id,
      'points': Float64List.fromList([
        for (final p in points) ...[p.dx, p.dy],
      ]),
      'closed': closed,
      if (alpha != null) 'alpha': alpha,
    });
  }

  /// 受け付け・終了の通知を受け取る(テストでも使える)。
  @visibleForTesting
  Future<void> handleCallForTest(String method, Map<String, Object?> args) =>
      _handle(MethodCall(method, args));

  void _strokeFinished() {
    _activeId = null;
    _activeSince = null;
    if (_deferred.isEmpty) return;
    final calls = List.of(_deferred);
    _deferred.clear();
    scheduleMicrotask(() async {
      for (final call in calls) {
        await call();
      }
    });
  }

  @visibleForTesting
  void resetForTest() {
    _owner = null;
    _lastConfig = null;
    _enabled = false;
    _suspended = false;
    _activeId = null;
    _deferred.clear();
    _notes.clear();
    _waiters.clear();
    _abandoned.clear();
    _starts.clear();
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
      case 'began':
        final id = args['id'] as String;
        _activeId = id;
        _activeSince = DateTime.now();
        _touchNote(_seconds(args['t']), id, null);
      case 'declined':
        _touchNote(_seconds(args['t']), null, args['reason'] as String?);
      case 'cancelled':
        _starts.remove(args['id']);
        if (_activeId == args['id']) _strokeFinished();
      case 'strokeEnded':
        final id = args['id'] as String;
        if (_activeId == id) _activeId = null;
        final flat = _doubles(args['points']);
        final pressures = _doubles(args['pressures']);
        if (owner == null) {
          _starts.remove(id);
          reject(id);
          _strokeFinished();
          return;
        }
        owner.onNativeStrokeEnded(NativeInkStroke(
          snapped: args['snapped'] == true,
          id: id,
          began: _seconds(args['began']),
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
        _strokeFinished();
      case 'hold':
        final id = args['id'] as String;
        final flat = _doubles(args['points']);
        owner?.onNativeHold(id, [
          for (var i = 0; i + 1 < flat.length; i += 2)
            Offset(flat[i], flat[i + 1]),
        ]);
    }
  }

  static Duration _seconds(Object? v) =>
      Duration(microseconds: (((v as num?) ?? 0) * 1e6).round());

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
