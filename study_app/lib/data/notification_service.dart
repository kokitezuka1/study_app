import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// 「今日の復習」の毎日リマインダー通知を管理する。
/// 端末ローカルの通知のみで、サーバー側の予約は行わない。
class NotificationService extends ChangeNotifier {
  static const _boxName = 'app_meta';
  static const _key = 'notification_settings';
  static const _reminderNotificationId = 1;

  /// 起動時は通知権限を求めず、設定画面で通知をONにした時だけ
  /// [_requestPermission] からシステムダイアログを表示する。
  @visibleForTesting
  static const initializationSettings = InitializationSettings(
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    iOS: DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    ),
    macOS: DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    ),
  );

  final _plugin = FlutterLocalNotificationsPlugin();
  late Box<dynamic> _box;

  bool enabled = false;
  int hour = 20;
  int minute = 0;

  Future<void> init() async {
    _box = await Hive.openBox<dynamic>(_boxName);
    final raw = _box.get(_key);
    if (raw is Map) {
      enabled = raw['enabled'] as bool? ?? false;
      hour = raw['hour'] as int? ?? 20;
      minute = raw['minute'] as int? ?? 0;
    }

    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      // 取得できない場合はUTCのままにする(通知自体は動く)
    }

    await _plugin.initialize(settings: initializationSettings);

    if (enabled) {
      await _schedule();
    }
  }

  Future<bool> _requestPermission() async {
    final ios = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();
    if (ios != null) {
      return await ios.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          false;
    }
    final macos = _plugin.resolvePlatformSpecificImplementation<
        MacOSFlutterLocalNotificationsPlugin>();
    if (macos != null) {
      return await macos.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          false;
    }
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? true;
    }
    return true;
  }

  /// 通知のON/OFFと時刻を更新し、永続化する。
  Future<bool> updateSettings(
      {required bool enabled, required int hour, required int minute}) async {
    if (enabled) {
      final granted = await _requestPermission();
      if (!granted) {
        this.enabled = false;
        await _cancel();
        _persist();
        notifyListeners();
        return false;
      }
    }
    this.enabled = enabled;
    this.hour = hour;
    this.minute = minute;
    _persist();
    if (enabled) {
      await _schedule();
    } else {
      await _cancel();
    }
    notifyListeners();
    return true;
  }

  Future<void> _schedule() async {
    await _plugin.zonedSchedule(
      id: _reminderNotificationId,
      title: '今日の復習の時間です',
      body: 'プリントノートを開いて、間違えた問題を復習しましょう',
      scheduledDate: _nextInstanceOfTime(hour, minute),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'daily_review_reminder',
          '今日の復習リマインダー',
          channelDescription: '毎日決まった時間に復習を促す通知',
          importance: Importance.defaultImportance,
        ),
        iOS: DarwinNotificationDetails(),
        macOS: DarwinNotificationDetails(),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }

  Future<void> _cancel() async {
    await _plugin.cancel(id: _reminderNotificationId);
  }

  tz.TZDateTime _nextInstanceOfTime(int hour, int minute) {
    final now = tz.TZDateTime.now(tz.local);
    var scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);
    if (scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }

  void _persist() {
    _box.put(_key, {
      'enabled': enabled,
      'hour': hour,
      'minute': minute,
    });
  }
}
