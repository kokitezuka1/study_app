import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/widgets.dart';

/// 電池を節約するべきときか(低電力モードで、しかも電源につながっていないとき)。
///
/// 裏の重い処理(文字起こし・前もって保存・目次の文字集め・数式グラフの手書き認識)と、
/// 通信の間隔の長さを決めるために使う。書き味・画面の描画には使わない。
/// 電源につながった・低電力モードが切れたときは [changes] で知らせるので、
/// 止めていた処理はそこから再開する(取りこぼさない)。
///
/// iOS は低電力モードの切り替えを通知する仕組みが battery_plus に無いので、
/// 前面に戻ったとき・充電の状態が変わったとき・処理を始める直前に調べ直す。
class PowerSaver with WidgetsBindingObserver {
  PowerSaver({
    Future<bool> Function()? lowPower,
    Future<bool> Function()? charging,
    Stream<void> Function()? batteryChanges,
    Duration cacheFor = const Duration(seconds: 20),
    DateTime Function()? now,
  })  : _lowPower = lowPower ?? _deviceLowPower,
        _charging = charging ?? _deviceCharging,
        _batteryChanges = batteryChanges ?? _deviceBatteryChanges,
        _cacheFor = cacheFor,
        _now = now ?? DateTime.now;

  /// アプリ全体で使うもの(テストでは差し替える)。
  static PowerSaver instance = PowerSaver();

  final Future<bool> Function() _lowPower;
  final Future<bool> Function() _charging;
  final Stream<void> Function() _batteryChanges;
  final Duration _cacheFor;
  final DateTime Function() _now;

  final StreamController<bool> _changes = StreamController<bool>.broadcast();
  StreamSubscription<void>? _batterySub;
  bool _started = false;
  bool _saving = false;
  DateTime? _checkedAt;
  Future<bool>? _inFlight;

  /// 節約するべきかが変わったとき(true: 節約に入った、false: 抜けた)。
  Stream<bool> get changes => _changes.stream;

  /// 最後に調べた結果(調べる前は false)。画面の処理や通信の間隔の判断に、待たずに使う。
  bool get saving => _saving;

  /// 見張りを始める(アプリの起動時に1回)。
  void start() {
    if (_started) return;
    _started = true;
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {
      // Flutter の土台が無い環境(一部のテスト)では、前面の判定をしない。
    }
    try {
      _batterySub = _batteryChanges().listen((_) => unawaited(refresh()),
          onError: (Object _) {});
    } catch (_) {}
    unawaited(refresh());
  }

  void stop() {
    if (!_started) return;
    _started = false;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    unawaited(_batterySub?.cancel());
    _batterySub = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  /// いま節約するべきか。短い間(既定20秒)は前に調べた結果を使う。
  Future<bool> shouldDefer() {
    final at = _checkedAt;
    if (at != null && _now().difference(at) < _cacheFor) {
      return Future.value(_saving);
    }
    return refresh();
  }

  /// 調べ直す。結果が変わったら [changes] に流す。
  Future<bool> refresh() => _inFlight ??= _probe().whenComplete(() {
        _inFlight = null;
      });

  Future<bool> _probe() async {
    var saving = false;
    try {
      // 低電力モードでも、電源につながっていれば節約しない(充電中にまとめてやる)。
      saving = await _lowPower() && !await _charging();
    } catch (error) {
      debugPrint('PowerSaver check failed: $error');
    }
    _checkedAt = _now();
    if (saving != _saving) {
      _saving = saving;
      _changes.add(saving);
    }
    return saving;
  }

  static Future<bool> _deviceLowPower() async {
    try {
      return await Battery().isInBatterySaveMode;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _deviceCharging() async {
    try {
      final state = await Battery().batteryState;
      return state == BatteryState.charging || state == BatteryState.full;
    } catch (_) {
      return false;
    }
  }

  static Stream<void> _deviceBatteryChanges() {
    try {
      return Battery().onBatteryStateChanged.map((_) {});
    } catch (_) {
      return const Stream.empty();
    }
  }
}
