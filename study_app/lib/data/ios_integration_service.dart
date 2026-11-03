import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Share Extension、Home Screen Quick Actions、WidgetKitとFlutterを繋ぐ契約。
///
/// native側はApp Groupにpending状態を保存し、イベントは「再取得して」
/// という通知にのみ使う。実データは必ずgetPending*から取り出すため、
/// cold/warm起動で同じ操作を2回実行しない。
class IosIntegrationService {
  IosIntegrationService({
    MethodChannel channel = const MethodChannel(channelName),
  }) : _channel = channel;

  static const channelName = 'study_app/ios_integration';

  static const getPendingSharedItemsMethod = 'getPendingSharedItems';
  static const completeSharedItemsMethod = 'completeSharedItems';
  static const getPendingQuickActionMethod = 'getPendingQuickAction';
  static const updateWidgetSnapshotMethod = 'updateWidgetSnapshot';

  static const sharedItemsAvailableEvent = 'sharedItemsAvailable';
  static const quickActionEvent = 'quickAction';

  final MethodChannel _channel;
  final StreamController<List<SharedInboxItem>> _sharedItemsController =
      StreamController<List<SharedInboxItem>>.broadcast();
  final StreamController<IosQuickAction> _quickActionsController =
      StreamController<IosQuickAction>.broadcast();
  final Set<String> _inFlightSharedItemIds = {};

  bool _initialized = false;
  bool _disposed = false;
  bool _sharedRefreshRunning = false;
  bool _sharedRefreshRequested = false;
  bool _quickRefreshRunning = false;
  bool _quickRefreshRequested = false;
  Future<void> _widgetSnapshotWriteTail = Future<void>.value();
  String? _lastWidgetSnapshotJson;
  String? _lastQueuedWidgetSnapshotJson;

  bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Stream<List<SharedInboxItem>> get sharedItems =>
      _sharedItemsController.stream;

  Stream<IosQuickAction> get quickActions => _quickActionsController.stream;

  Future<void> initialize() async {
    if (_initialized || _disposed || !isAvailable) return;
    _initialized = true;
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case sharedItemsAvailableEvent:
        unawaited(refreshSharedItems());
      case quickActionEvent:
        // eventの引数は実行しない。App Groupに保存されたpendingを
        // getPendingQuickActionで1回だけconsumeする。
        unawaited(refreshQuickAction());
    }
    return null;
  }

  /// 起動直後の取りこぼしを含め、共有受信箱とQuick Actionを再確認する。
  Future<void> refreshPending() async {
    if (!isAvailable || _disposed) return;
    await Future.wait([refreshSharedItems(), refreshQuickAction()]);
  }

  Future<void> refreshSharedItems() async {
    if (!isAvailable || _disposed) return;
    _sharedRefreshRequested = true;
    if (_sharedRefreshRunning) return;
    _sharedRefreshRunning = true;
    try {
      while (_sharedRefreshRequested && !_disposed) {
        _sharedRefreshRequested = false;
        final raw = await _channel.invokeMethod<dynamic>(
          getPendingSharedItemsMethod,
        );
        final values = raw is List ? raw : const [];
        final items = <SharedInboxItem>[];
        for (final value in values) {
          final item = SharedInboxItem.tryParse(value);
          if (item == null || !_inFlightSharedItemIds.add(item.id)) continue;
          items.add(item);
        }
        if (items.isNotEmpty && !_sharedItemsController.isClosed) {
          _sharedItemsController.add(items);
        }
      }
    } on MissingPluginException catch (error) {
      debugPrint('iOS integration is not installed: $error');
    } on PlatformException catch (error) {
      debugPrint('Could not read the shared inbox: $error');
    } finally {
      _sharedRefreshRunning = false;
    }
  }

  Future<void> refreshQuickAction() async {
    if (!isAvailable || _disposed) return;
    _quickRefreshRequested = true;
    if (_quickRefreshRunning) return;
    _quickRefreshRunning = true;
    try {
      while (_quickRefreshRequested && !_disposed) {
        _quickRefreshRequested = false;
        final raw = await _channel.invokeMethod<dynamic>(
          getPendingQuickActionMethod,
        );
        final action = IosQuickAction.tryParse(raw);
        if (action != null && !_quickActionsController.isClosed) {
          _quickActionsController.add(action);
        }
      }
    } on MissingPluginException catch (error) {
      debugPrint('iOS integration is not installed: $error');
    } on PlatformException catch (error) {
      debugPrint('Could not read the pending quick action: $error');
    } finally {
      _quickRefreshRunning = false;
    }
  }

  /// Flutter側の保存が成功したitemだけをShare Extensionの受信箱から削除する。
  Future<void> completeSharedItems(Iterable<String> itemIds) async {
    final ids = itemIds.toSet().toList(growable: false);
    if (ids.isEmpty) return;
    if (!isAvailable || _disposed) {
      _inFlightSharedItemIds.removeAll(ids);
      return;
    }
    try {
      await _channel.invokeMethod<void>(
        completeSharedItemsMethod,
        {'ids': ids},
      );
      _inFlightSharedItemIds.removeAll(ids);
    } catch (_) {
      // native側で未完了なのにFlutter側だけが完了扱いしない。
      rethrow;
    }
  }

  /// 変換不可などで保存しなかったitemを、次回の再取得対象に戻す。
  void releaseSharedItems(Iterable<String> itemIds) {
    _inFlightSharedItemIds.removeAll(itemIds);
  }

  /// WidgetKitとShare Extensionの保存先一覧に使う軽量スナップショットを更新する。
  Future<void> updateWidgetSnapshot(IosWidgetSnapshot snapshot) async {
    if (!isAvailable || _disposed) return;
    final value = snapshot.toMap();
    final encoded = jsonEncode(value);
    if (_lastWidgetSnapshotJson == encoded ||
        _lastQueuedWidgetSnapshotJson == encoded) {
      return;
    }
    _lastQueuedWidgetSnapshotJson = encoded;
    final write = _widgetSnapshotWriteTail.then((_) async {
      if (_disposed || _lastWidgetSnapshotJson == encoded) return;
      try {
        await _channel.invokeMethod<void>(updateWidgetSnapshotMethod, value);
        _lastWidgetSnapshotJson = encoded;
      } on MissingPluginException catch (error) {
        debugPrint('iOS integration is not installed: $error');
      } on PlatformException catch (error) {
        debugPrint('Could not update the widget snapshot: $error');
      }
    }).whenComplete(() {
      if (_lastQueuedWidgetSnapshotJson == encoded) {
        _lastQueuedWidgetSnapshotJson = null;
      }
    });
    // buildが連続してもMethodChannel書き込みを並列化せず、
    // 後から完了した古いsnapshotで最新値を巻き戻さない。
    _widgetSnapshotWriteTail = write;
    await write;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_initialized && isAvailable) {
      _channel.setMethodCallHandler(null);
    }
    await _sharedItemsController.close();
    await _quickActionsController.close();
  }
}

enum SharedInboxItemType { image, pdf, url, text, file }

@immutable
class SharedInboxItem {
  const SharedInboxItem({
    required this.id,
    required this.batchId,
    required this.type,
    this.path,
    this.url,
    this.text,
    this.name,
    this.mimeType,
    this.destinationDocumentId,
    this.destinationTitle,
  });

  final String id;
  final String batchId;
  final SharedInboxItemType type;
  final String? path;
  final String? url;
  final String? text;
  final String? name;
  final String? mimeType;
  final String? destinationDocumentId;
  final String? destinationTitle;

  static SharedInboxItem? tryParse(dynamic value) {
    if (value is! Map) return null;
    final map = value.map(
      (key, value) => MapEntry(key.toString(), value),
    );
    String? stringValue(String key) {
      final value = map[key];
      if (value == null) return null;
      final text = value.toString().trim();
      return text.isEmpty ? null : text;
    }

    final id = stringValue('id');
    if (id == null) return null;
    final rawType = stringValue('type')?.toLowerCase();
    final type = SharedInboxItemType.values.firstWhere(
      (candidate) => candidate.name == rawType,
      orElse: () => SharedInboxItemType.file,
    );
    return SharedInboxItem(
      id: id,
      batchId: stringValue('batchId') ?? id,
      type: type,
      path: stringValue('path'),
      url: stringValue('url'),
      text: stringValue('text'),
      name: stringValue('name'),
      mimeType: stringValue('mimeType'),
      destinationDocumentId: stringValue('destinationDocumentId'),
      destinationTitle: stringValue('destinationTitle'),
    );
  }
}

enum IosQuickAction {
  scan,
  blank,
  lastNote,
  agenda,
  studyTime,
  addStudy,
  goals,
  morningAudio;

  static IosQuickAction? tryParse(dynamic value) {
    final raw = switch (value) {
      String value => value,
      Map value => value['action']?.toString(),
      _ => null,
    };
    if (raw == null) return null;
    for (final action in values) {
      if (action.name == raw) return action;
    }
    return null;
  }
}

@immutable
class IosRecentNoteSnapshot {
  const IosRecentNoteSnapshot({
    required this.id,
    required this.title,
    required this.subject,
  });

  final String id;
  final String title;
  final String subject;

  Map<String, dynamic> toMap() => {
        'id': id,
        'title': title,
        'subject': subject,
      };
}

/// ウィジェットに出す、学習マネージャーの「次にやること」。
@immutable
class IosAgendaSnapshot {
  const IosAgendaSnapshot({
    required this.slot,
    required this.subject,
    required this.task,
    required this.time,
    required this.done,
    required this.total,
  });

  final String slot;
  final String subject;
  final String task;
  final String time;
  final int done;
  final int total;

  Map<String, dynamic> toMap() => {
        'slot': slot,
        'subject': subject,
        'task': task,
        'time': time,
        'done': done,
        'total': total,
      };
}

@immutable
class IosWidgetSnapshot {
  const IosWidgetSnapshot({
    this.version = 1,
    required this.totalNotes,
    required this.totalPages,
    required this.dueReviews,
    required this.streakDays,
    required this.updatedAt,
    required this.recentNotes,
    this.lastNoteId,
    this.lastNoteTitle,
    this.agenda,
    this.goal,
    this.study,
  });

  final IosAgendaSnapshot? agenda;
  final IosGoalSnapshot? goal;
  final IosStudySnapshot? study;
  final int version;
  final int totalNotes;
  final int totalPages;
  final int dueReviews;
  final int streakDays;
  final DateTime updatedAt;
  final String? lastNoteId;
  final String? lastNoteTitle;
  final List<IosRecentNoteSnapshot> recentNotes;

  Map<String, dynamic> toMap() => {
        'version': version,
        'totalNotes': totalNotes,
        'totalPages': totalPages,
        'dueReviews': dueReviews,
        'streakDays': streakDays,
        'lastNoteId': lastNoteId,
        'lastNoteTitle': lastNoteTitle,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'recentNotes': [for (final note in recentNotes) note.toMap()],
        if (agenda != null) 'agenda': agenda!.toMap(),
        if (goal != null) 'goal': goal!.toMap(),
        if (study != null) 'study': study!.toMap(),
      };
}

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// ウィジェットの「目標の日まであと何日」。日数はウィジェットが日付から数える。
@immutable
class IosGoalSnapshot {
  const IosGoalSnapshot({required this.title, required this.date});

  final String title;
  final DateTime date;

  Map<String, dynamic> toMap() => {'title': title, 'date': _isoDate(date)};
}

/// ウィジェットの「今日の勉強時間」。日付が変わったらウィジェットが 0 に戻す。
@immutable
class IosStudySnapshot {
  const IosStudySnapshot({
    required this.date,
    required this.minutes,
    required this.week,
    required this.subjects,
    this.timerBase,
    this.timerElapsedMinutes,
    this.timerSubject,
  });

  final DateTime date;
  final int minutes;

  /// 直近7日の分(古い順、最後が今日)。
  final List<int> week;

  /// 今日の教科ごとの分(多い順)。
  final List<MapEntry<String, int>> subjects;

  /// 進んでいるタイマーが 0 から始まったとみなせる時刻(ウィジェットで秒を数える)。
  final DateTime? timerBase;

  /// 止めているタイマーの分。
  final int? timerElapsedMinutes;
  final String? timerSubject;

  Map<String, dynamic> toMap() => {
        'date': _isoDate(date),
        'minutes': minutes,
        'week': week,
        'subjects': [
          for (final e in subjects) {'name': e.key, 'minutes': e.value},
        ],
        if (timerBase != null)
          'timerBase': timerBase!.toUtc().toIso8601String(),
        if (timerElapsedMinutes != null) 'timerMinutes': timerElapsedMinutes,
        if (timerSubject != null) 'timerSubject': timerSubject,
      };
}
