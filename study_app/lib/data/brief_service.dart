import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'agenda_service.dart';
import 'app_boxes.dart';
import 'home_sync_engine.dart';

/// 今日のブリーフ(家のサーバーが毎朝 kv `brief:{日付}` に書く)のうち、ホームに出す部分。
@immutable
class DailyBrief {
  const DailyBrief({
    required this.date,
    this.headline = '',
    this.praise = const [],
    this.warnings = const [],
  });

  final String date;
  final String headline;
  final List<String> praise;
  final List<String> warnings;

  /// 出すものが何もないか。
  bool get isEmpty => headline.isEmpty && praise.isEmpty && warnings.isEmpty;

  static DailyBrief? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final date = raw['date'];
    if (date is! String || date.isEmpty) return null;
    List<String> list(Object? v) => [
          if (v is List)
            for (final e in v)
              if (e is String && e.trim().isNotEmpty) e.trim(),
        ];
    final headline = raw['headline'];
    return DailyBrief(
      date: date,
      headline: headline is String ? headline.trim() : '',
      praise: list(raw['praise']),
      warnings: list(raw['warnings']),
    );
  }
}

/// 日中に学校の重要な変更が見つかったときの知らせ(kv `briefChange:{日付}`)。
@immutable
class BriefChange {
  const BriefChange({required this.reason, required this.at, this.raw});

  final String reason;
  final DateTime at;

  /// 閉じたことを覚えるための元の値。
  final Object? raw;

  static BriefChange? fromJson(Object? json) {
    if (json is! Map) return null;
    final reason = json['reason'];
    if (reason is! String || reason.trim().isEmpty) return null;
    final at = parseAt(json['at']);
    if (at == null) return null;
    return BriefChange(reason: reason.trim(), at: at, raw: json['at']);
  }

  /// ISO文字列、またはエポックのミリ秒・秒。
  static DateTime? parseAt(Object? v) {
    if (v is String) return DateTime.tryParse(v);
    if (v is num) {
      final n = v.toInt();
      return DateTime.fromMillisecondsSinceEpoch(
          n < 100000000000 ? n * 1000 : n);
    }
    return null;
  }
}

/// 今日のブリーフと、予定への影響の知らせ。
class BriefService extends ChangeNotifier {
  BriefService._();

  static final instance = BriefService._();

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  final Map<String, DailyBrief?> _briefs = {};
  final Map<String, BriefChange?> _changes = {};
  StreamSubscription<void>? _external;
  HomeSyncEngine? _engine;

  /// テスト用: キャッシュを捨てる。
  @visibleForTesting
  void resetForTest() {
    _briefs.clear();
    _changes.clear();
    notifyListeners();
  }

  void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    engine.onKv('brief:', (date, value, _) async => receiveBrief(date, value));
    engine.onKv(
        'briefChange:', (date, value, _) async => receiveChange(date, value));
  }

  /// ほかのウィンドウで届いたもの・閉じたものを読み直す。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key.startsWith('briefChangeDismissed:')) {
        notifyListeners();
      } else if (key.startsWith('briefChange:')) {
        _changes.remove(key.substring('briefChange:'.length));
        notifyListeners();
      } else if (key.startsWith('brief:')) {
        _briefs.remove(key.substring('brief:'.length));
        notifyListeners();
      }
    });
  }

  void receiveBrief(String date, Map<String, dynamic>? value) {
    final brief = DailyBrief.fromJson(value);
    if (brief == null) {
      _briefs[date] = null;
      unawaited(_box?.delete('brief:$date'));
    } else {
      _briefs[date] = brief;
      unawaited(_box?.put('brief:$date', jsonEncode(value)));
    }
    _prune();
    notifyListeners();
  }

  void receiveChange(String date, Map<String, dynamic>? value) {
    final change = BriefChange.fromJson(value);
    if (change == null) {
      _changes[date] = null;
      unawaited(_box?.delete('briefChange:$date'));
    } else {
      _changes[date] = change;
      unawaited(_box?.put('briefChange:$date', jsonEncode(value)));
    }
    notifyListeners();
  }

  /// 8日より古いものを端末から消す。
  void _prune() {
    final box = _box;
    if (box == null) return;
    final limit =
        AgendaService.dateKey(DateTime.now().subtract(const Duration(days: 8)));
    for (final key in box.keys.toList()) {
      if (key is! String) continue;
      for (final prefix in const [
        'brief:',
        'briefChange:',
        'briefChangeDismissed:'
      ]) {
        if (key.startsWith(prefix) &&
            key.substring(prefix.length).compareTo(limit) < 0) {
          unawaited(box.delete(key));
        }
      }
    }
  }

  DailyBrief? briefFor(String date) {
    if (_briefs.containsKey(date)) return _briefs[date];
    final raw = _box?.get('brief:$date');
    DailyBrief? brief;
    if (raw is String) {
      try {
        brief = DailyBrief.fromJson(jsonDecode(raw));
      } catch (_) {}
    }
    return _briefs[date] = brief;
  }

  /// 今日のブリーフ(なければnull)。
  DailyBrief? get today {
    final b = briefFor(AgendaService.today);
    return b == null || b.isEmpty ? null : b;
  }

  BriefChange? changeFor(String date) {
    if (_changes.containsKey(date)) return _changes[date];
    final raw = _box?.get('briefChange:$date');
    BriefChange? change;
    if (raw is String) {
      try {
        change = BriefChange.fromJson(jsonDecode(raw));
      } catch (_) {}
    }
    return _changes[date] = change;
  }

  bool _dismissed(String date, BriefChange change) {
    final v = BriefChange.parseAt(_box?.get('briefChangeDismissed:$date'));
    return v != null && !change.at.isAfter(v);
  }

  /// 予定への影響の知らせを出すか。今日の知らせがあり、いまの予定を作った後のもので、
  /// 閉じていないとき。出すならその知らせ、出さないならnull。
  BriefChange? pendingChange([String? date]) {
    date ??= AgendaService.today;
    final change = changeFor(date);
    if (change == null || _dismissed(date, change)) return null;
    final generated = AgendaService.instance.agendaFor(date)?.generatedAt;
    if (generated != null && !change.at.isAfter(generated)) return null;
    return change;
  }

  /// 知らせを閉じる(その日の、その知らせまで。あとから新しい知らせが来れば、また出す)。
  Future<void> dismiss([String? date]) async {
    date ??= AgendaService.today;
    final change = changeFor(date);
    if (change == null) return;
    await _box?.put(
        'briefChangeDismissed:$date', change.at.toUtc().toIso8601String());
    notifyListeners();
  }
}
