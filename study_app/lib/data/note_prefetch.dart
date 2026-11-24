import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'pen_style_store.dart';

/// 「ノートを前もって保存」(ページの画像と文字の配置を、先に手元へ入れておく)をいつするか。
/// 端末ごとの設定で、同期しない。
enum PrefetchMode {
  /// しない(開いたときに取ってくる)。
  off('off', 'しない'),

  /// Wi-Fi(有線も)につながっているとき。
  wifi('wifi', 'Wi-Fi のとき'),

  /// Wi-Fi につながっていて、充電しているとき。
  wifiCharging('wifiCharging', 'Wi-Fi で充電中のとき'),

  /// いつでも(モバイル通信でも)。
  always('always', 'いつでも');

  const PrefetchMode(this.id, this.label);

  final String id;
  final String label;

  static PrefetchMode? fromId(String? id) {
    for (final m in values) {
      if (m.id == id) return m;
    }
    return null;
  }
}

/// 前もって保存の設定(settings box。端末ごと・同期しない)。
class PrefetchSettings {
  PrefetchSettings._();

  static const key = 'prefetchMode';

  /// パソコンは いつでも、iPhone・iPad は Wi-Fi のとき。
  static PrefetchMode get defaultMode => isDesktop
      ? PrefetchMode.always
      : PrefetchMode.wifi;

  static bool get isDesktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  static PrefetchMode load() =>
      PrefetchMode.fromId(PenStyleStore.loadString(key)) ?? defaultMode;

  static void save(PrefetchMode mode) =>
      PenStyleStore.saveString(key, mode.id);
}

/// 今の通信・電源の状態(テストでは差し替える)。
abstract class PrefetchEnvironment {
  /// Wi-Fi か有線につながっているか。
  Future<bool> onWifi();

  /// 充電しているか。
  Future<bool> isCharging();

  /// 通信の種類が変わったとき(Wi-Fi に戻ったときに始め直す)。
  Stream<void> get changes;
}

/// connectivity_plus と battery_plus を使う、本物の環境。
class DevicePrefetchEnvironment implements PrefetchEnvironment {
  @override
  Future<bool> onWifi() async {
    try {
      return _wifiIn(await Connectivity().checkConnectivity());
    } catch (error) {
      // 調べられないときは、モバイル通信かもしれないので「Wi-Fi ではない」とする。
      debugPrint('Connectivity check failed: $error');
      return false;
    }
  }

  static bool _wifiIn(List<ConnectivityResult> results) =>
      results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet);

  @override
  Future<bool> isCharging() async {
    try {
      final state = await Battery().batteryState;
      return state == BatteryState.charging || state == BatteryState.full;
    } catch (error) {
      debugPrint('Battery check failed: $error');
      // 電池の無いパソコンなどは、電源につながっているとみなす。
      return PrefetchSettings.isDesktop;
    }
  }

  @override
  Stream<void> get changes {
    try {
      return Connectivity().onConnectivityChanged.map((_) {});
    } catch (_) {
      return const Stream.empty();
    }
  }
}

/// [mode] の条件を、いまの [env] が満たしているか。
Future<bool> prefetchAllowedBy(PrefetchMode mode, PrefetchEnvironment env) async {
  switch (mode) {
    case PrefetchMode.off:
      return false;
    case PrefetchMode.always:
      return true;
    case PrefetchMode.wifi:
      return env.onWifi();
    case PrefetchMode.wifiCharging:
      return await env.onWifi() && await env.isCharging();
  }
}

/// バイト数を「1.2GB」のように読みやすくする。
String formatBytes(int bytes) {
  const kb = 1024;
  if (bytes < kb) return '${bytes}B';
  if (bytes < kb * kb) return '${(bytes / kb).toStringAsFixed(0)}KB';
  if (bytes < kb * kb * kb) return '${(bytes / kb / kb).toStringAsFixed(1)}MB';
  return '${(bytes / kb / kb / kb).toStringAsFixed(1)}GB';
}
