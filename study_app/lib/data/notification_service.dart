import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'agenda_service.dart';
import 'app_boxes.dart';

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

  /// 通知が押されたとき(中身の目印。予定の通知は 'agenda')。
  final StreamController<String> _taps = StreamController<String>.broadcast();
  Stream<String> get taps => _taps.stream;

  /// 通知を押してアプリが起動したときの目印(画面が受け取ったら消す)。
  String? launchPayload;
  late Box<dynamic> _box;

  bool enabled = false;
  int hour = 20;
  int minute = 0;

  /// 学習マネージャーの予定の、時間帯が始まるときの通知。
  bool agendaEnabled = false;

  /// 予定の通知に使うID(100〜199)。
  static const _agendaIdBase = 100;
  static const _agendaIdCount = 100;

  Future<void> init() async {
    _box = await AppBoxes.open(_boxName);
    final raw = _box.get(_key);
    if (raw is Map) {
      enabled = raw['enabled'] as bool? ?? false;
      hour = raw['hour'] as int? ?? 20;
      minute = raw['minute'] as int? ?? 0;
      agendaEnabled = raw['agenda'] as bool? ?? false;
    }

    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      // 取得できない場合はUTCのままにする(通知自体は動く)
    }

    await _plugin.initialize(
      settings: initializationSettings,
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload != null) _taps.add(payload);
      },
    );
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        launchPayload = launch!.notificationResponse?.payload;
      }
    } catch (_) {
      // 起動のしかたが分からなくても動く。
    }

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
      'agenda': agendaEnabled,
    });
  }

  // ---- 学習マネージャーの予定 ----

  /// 予定の通知のON/OFF。ONにするときは通知の許可を求める。
  Future<bool> setAgendaEnabled(bool value) async {
    if (value && !await _requestPermission()) {
      agendaEnabled = false;
      _persist();
      notifyListeners();
      return false;
    }
    agendaEnabled = value;
    _persist();
    await syncAgenda(AgendaService.instance);
    notifyListeners();
    return true;
  }

  String _lastAgendaSignature = '';

  /// 今日の予定の、これから始まる時間帯ごとに通知を予約し直す。
  /// 終わった(すべてチェックした)時間帯は通知しない。
  Future<void> syncAgenda(AgendaService service) async {
    final today = AgendaService.today;
    final agenda = service.agendaFor(today);
    final plans = <(int, tz.TZDateTime, String, String)>[];
    if (agendaEnabled && agenda != null) {
      final now = tz.TZDateTime.now(tz.local);
      var i = 0;
      for (final block in agenda.blocks) {
        final at = _parseTime(block.start, now);
        final left = [
          for (final item in block.items)
            if (!service.isChecked(today, item.id)) item,
        ];
        if (at == null || !at.isAfter(now) || left.isEmpty) continue;
        if (i >= _agendaIdCount) break;
        final body = left
            .map((item) => [
                  if (item.subject.isNotEmpty) item.subject,
                  item.task,
                  if (item.minutes > 0) '(${item.minutes}分)',
                ].join(' '))
            .join('\n');
        plans.add((_agendaIdBase + i++, at, block.slot, body));
      }
    }
    final signature =
        plans.map((p) => '${p.$1}|${p.$2}|${p.$3}|${p.$4}').join(';');
    if (signature == _lastAgendaSignature) return;
    _lastAgendaSignature = signature;
    for (var id = _agendaIdBase; id < _agendaIdBase + _agendaIdCount; id++) {
      await _plugin.cancel(id: id);
    }
    for (final (id, at, title, body) in plans) {
      await _plugin.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: at,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'agenda_blocks',
            '学習マネージャーの予定',
            channelDescription: '時間帯が始まるときに、やることを知らせる通知',
            importance: Importance.high,
          ),
          iOS: DarwinNotificationDetails(),
          macOS: DarwinNotificationDetails(),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: 'agenda',
      );
    }
  }

  /// 「06:30」を今日のその時刻にする(読めなければnull)。
  static tz.TZDateTime? _parseTime(String text, tz.TZDateTime now) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(text.trim());
    if (m == null) return null;
    final h = int.parse(m.group(1)!);
    final min = int.parse(m.group(2)!);
    if (h > 23 || min > 59) return null;
    return tz.TZDateTime(tz.local, now.year, now.month, now.day, h, min);
  }
}
