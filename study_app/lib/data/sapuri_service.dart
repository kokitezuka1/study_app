import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'agenda_service.dart';
import 'app_boxes.dart';
import 'home_sync_engine.dart';

/// 講座の1講の、スタサプで確認できた状態。
enum SapuriStatus {
  done,
  part,
  todo,
  unknown;

  static SapuriStatus parse(Object? v) => switch (v) {
        'done' => SapuriStatus.done,
        'part' => SapuriStatus.part,
        'todo' => SapuriStatus.todo,
        _ => SapuriStatus.unknown,
      };
}

@immutable
class SapuriLecture {
  const SapuriLecture(
      {required this.n,
      this.name = '',
      this.range = '',
      this.status = SapuriStatus.unknown});
  final int n;
  final String name;

  /// スタサプ以外の教材で、その回にやる範囲(「p9〜24」「1〜150語」など)。無ければ空。
  final String range;
  final SapuriStatus status;
}

@immutable
class SapuriCourse {
  const SapuriCourse({
    required this.key,
    this.label = '',
    this.title = '',
    this.url = '',
    this.missing = false,
    this.selfOnly = false,
    this.lectures = const [],
  });
  final String key;
  final String label;
  final String title;

  /// 非公開。ブラウザで開くとき以外には使わない(ログ・AI・他の保存先に出さない)。
  final String url;
  final bool missing;

  /// スタサプ以外の教材(本・単語帳など)。番号の「講」ではなく、範囲(ページ・番号)で出す。
  final bool selfOnly;
  final List<SapuriLecture> lectures;

  /// その回の呼び名。スタサプは「第3講」、ほかの教材はやる範囲(「p9〜24(動詞〜)」)。
  String lectureTitle(int n) {
    if (!selfOnly) return '第$n講';
    final l = lecture(n);
    final range = l?.range ?? '';
    return range.isNotEmpty ? range : '第$n回';
  }

  /// 呼び名に足す説明(スタサプの講義名)。範囲で出す教材は空。
  String lectureDetail(int n) => selfOnly ? '' : (lecture(n)?.name ?? '');

  String get displayLabel =>
      label.isNotEmpty ? label : (title.isNotEmpty ? title : key);

  bool get canOpen => url.isNotEmpty;

  SapuriLecture? lecture(int n) {
    for (final l in lectures) {
      if (l.n == n) return l;
    }
    return null;
  }
}

/// 週×講座の1マス。
@immutable
class SapuriCell {
  const SapuriCell({
    this.lectures = const [],
    this.status = const [],
    this.done = 0,
    this.part = 0,
    this.total = 0,
    this.ratio = 0,
  });
  final List<int> lectures;
  final List<SapuriStatus> status;
  final int done;
  final int part;
  final int total;
  final double ratio;

  static const empty = SapuriCell();

  SapuriStatus statusOf(int n) {
    final i = lectures.indexOf(n);
    return i >= 0 && i < status.length ? status[i] : SapuriStatus.unknown;
  }

  /// 過ぎた週の色分け用のまとめ。
  SapuriStatus get overall {
    if (total == 0) return SapuriStatus.unknown;
    if (done >= total) return SapuriStatus.done;
    if (done > 0 || part > 0) return SapuriStatus.part;
    if (status.isNotEmpty && status.every((s) => s == SapuriStatus.unknown)) {
      return SapuriStatus.unknown;
    }
    return SapuriStatus.todo;
  }
}

@immutable
class SapuriWeek {
  const SapuriWeek({
    required this.start,
    this.label = '',
    this.note = '',
    this.cells = const {},
  });

  /// 月曜の日付 YYYY-MM-DD。
  final String start;
  final String label;
  final String note;
  final Map<String, SapuriCell> cells;

  SapuriCell cell(String course) => cells[course] ?? SapuriCell.empty;

  /// 週の最終日(日曜)の日付キー。
  String get end {
    final d = DateTime.tryParse(start);
    if (d == null) return start;
    return AgendaService.dateKey(DateTime(d.year, d.month, d.day + 6));
  }
}

@immutable
class SapuriSchedule {
  const SapuriSchedule({
    this.updated = '',
    this.source = '',
    this.legend = const {},
    this.courses = const [],
    this.weeks = const [],
  });
  final String updated;
  final String source;
  final Map<String, String> legend;
  final List<SapuriCourse> courses;
  final List<SapuriWeek> weeks;

  static const defaultLegend = {
    'done': '完了(スタサプで確認済み)',
    'part': '途中',
    'todo': '未',
    'unknown': '不明',
  };

  String legendOf(SapuriStatus s) => legend[s.name] ?? defaultLegend[s.name]!;

  SapuriCourse? course(String key) {
    for (final c in courses) {
      if (c.key == key) return c;
    }
    return null;
  }

  /// 欠けた項目があっても読めるところだけ読む。形が違えば null。
  static SapuriSchedule? parse(Object? raw) {
    if (raw is! Map) return null;
    String str(Object? v) => v is String ? v : '';
    int integer(Object? v) => v is num ? v.toInt() : 0;
    final courses = <SapuriCourse>[];
    final rawCourses = raw['courses'];
    if (rawCourses is Map) {
      for (final e in rawCourses.entries) {
        final c = e.value;
        if (c is! Map) continue;
        final lectures = <SapuriLecture>[];
        if (c['lectures'] is List) {
          for (final l in c['lectures'] as List) {
            if (l is! Map || l['n'] is! num) continue;
            final name = str(l['name']);
            lectures.add(SapuriLecture(
              n: (l['n'] as num).toInt(),
              name: name,
              // 範囲が別に無ければ、名前の「11/30週: 」を除いた残りを範囲とみなす。
              range: str(l['range']).isNotEmpty
                  ? str(l['range'])
                  : name.replaceFirst(RegExp(r'^\d{1,2}/\d{1,2}週[:：]\s*'), ''),
              status: SapuriStatus.parse(l['status']),
            ));
          }
        }
        courses.add(SapuriCourse(
          key: '${e.key}',
          label: str(c['label']),
          title: str(c['title']),
          url: str(c['url']),
          missing: c['missing'] == true,
          selfOnly: c['self_only'] == true,
          lectures: lectures,
        ));
      }
    }
    final weeks = <SapuriWeek>[];
    if (raw['weeks'] is List) {
      for (final w in raw['weeks'] as List) {
        if (w is! Map) continue;
        final start = str(w['start']);
        if (DateTime.tryParse(start) == null) continue;
        final cells = <String, SapuriCell>{};
        if (w['cells'] is Map) {
          for (final e in (w['cells'] as Map).entries) {
            final c = e.value;
            if (c is! Map) continue;
            final lectures = [
              if (c['lectures'] is List)
                for (final n in c['lectures'] as List)
                  if (n is num) n.toInt(),
            ];
            final status = [
              if (c['status'] is List)
                for (final s in c['status'] as List) SapuriStatus.parse(s),
            ];
            final total =
                c['total'] is num ? integer(c['total']) : lectures.length;
            final done = c['done'] is num
                ? integer(c['done'])
                : status.where((s) => s == SapuriStatus.done).length;
            final part = c['part'] is num
                ? integer(c['part'])
                : status.where((s) => s == SapuriStatus.part).length;
            final ratio = c['ratio'] is num
                ? (c['ratio'] as num).toDouble()
                : (total == 0 ? 0.0 : done / total);
            cells['${e.key}'] = SapuriCell(
              lectures: lectures,
              status: status,
              done: done,
              part: part,
              total: total,
              ratio: ratio.clamp(0.0, 1.0),
            );
          }
        }
        weeks.add(SapuriWeek(
            start: start,
            label: str(w['label']),
            note: str(w['note']),
            cells: cells));
      }
    }
    return SapuriSchedule(
      updated: str(raw['updated']),
      source: str(raw['source']),
      legend: {
        if (raw['legend'] is Map)
          for (final e in (raw['legend'] as Map).entries)
            if (e.value is String) '${e.key}': e.value as String,
      },
      courses: courses,
      weeks: weeks,
    );
  }

  /// 日本時間で今日を含む週(月曜はじまり)の月曜の日付キー。
  static String mondayKey(DateTime now) {
    final jst = now.toUtc().add(const Duration(hours: 9));
    final day = DateTime.utc(jst.year, jst.month, jst.day);
    final monday = day.subtract(Duration(days: day.weekday - DateTime.monday));
    String two(int v) => v.toString().padLeft(2, '0');
    return '${monday.year}-${two(monday.month)}-${two(monday.day)}';
  }

  /// 今週の列の番号(予定表に今週が無ければ null)。
  int? currentWeekIndex(DateTime now) {
    final key = mondayKey(now);
    final i = weeks.indexWhere((w) => w.start == key);
    return i < 0 ? null : i;
  }

  /// その日(YYYY-MM-DD)を含む週。
  SapuriWeek? weekOfDate(String date) {
    for (final w in weeks) {
      if (date.compareTo(w.start) >= 0 && date.compareTo(w.end) <= 0) return w;
    }
    return null;
  }
}

/// スタディサプリの受講予定表。サーバーが作る kv `sapuri:schedule`(確認済みの状態)を読み、
/// 自己申告のチェックだけを kv `sapuri:selfReport` に書く。自己申告は表の色には影響しない。
class SapuriService extends ChangeNotifier {
  SapuriService._();

  static final instance = SapuriService._();

  static const scheduleKey = 'sapuri:schedule';
  static const selfReportKey = 'sapuri:selfReport';

  /// 講座の URL を開く口(テストで差し替える)。
  @visibleForTesting
  static Future<bool> Function(Uri url) launcher =
      (url) => launchUrl(url, mode: LaunchMode.externalApplication);

  HomeSyncEngine? _engine;
  SapuriSchedule? _schedule;
  bool _scheduleLoaded = false;
  Map<String, String>? _checked;
  Map<String, String>? _unchecked;
  StreamSubscription<void>? _external;

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key == scheduleKey) {
        _scheduleLoaded = false;
      } else if (key.startsWith(selfReportKey)) {
        _checked = null;
        _unchecked = null;
      } else {
        return;
      }
      notifyListeners();
    });
  }

  /// サーバーの表を受け取る(新しいものだけ。null は消えたとき)。
  @visibleForTesting
  Future<void> receiveSchedule(Map<String, dynamic>? value) async {
    if (value == null) {
      await _box?.delete(scheduleKey);
    } else {
      final mineRaw = _box?.get(scheduleKey);
      var mine = '';
      if (mineRaw is String) {
        try {
          mine = (jsonDecode(mineRaw) as Map)['updated'] as String? ?? '';
        } catch (_) {}
      }
      final theirs = value['updated'] as String? ?? '';
      if (theirs.compareTo(mine) < 0) return;
      await _box?.put(scheduleKey, jsonEncode(value));
    }
    _scheduleLoaded = false;
    notifyListeners();
  }

  Future<void> _fetchSchedule(HomeSyncEngine engine) async {
    final api = engine.api;
    if (api == null) return;
    try {
      final rows = await api.list('kv',
          filter: 'key = "$scheduleKey" && deleted = false', limit: 1);
      if (rows.isEmpty) return;
      final data = rows.first['data'];
      if (data is Map) await receiveSchedule(data.cast<String, dynamic>());
    } catch (error) {
      debugPrint('Sapuri schedule fetch failed: $error');
    }
  }

  /// 読み込み済みの内容を捨てて、箱から読み直す(テスト・別ウィンドウ用)。
  void reload() {
    _scheduleLoaded = false;
    _checked = null;
    _unchecked = null;
    notifyListeners();
  }

  SapuriSchedule? get schedule {
    if (_scheduleLoaded) return _schedule;
    final raw = _box?.get(scheduleKey);
    Object? json;
    if (raw is String) {
      try {
        json = jsonDecode(raw);
      } catch (_) {}
    }
    _schedule = SapuriSchedule.parse(json);
    _scheduleLoaded = true;
    return _schedule;
  }

  void attach(HomeSyncEngine engine) {
    if (_engine != null) return;
    _engine = engine;
    engine.onKv(scheduleKey, (id, value, record) async {
      if (id.isNotEmpty) return;
      await receiveSchedule(value);
    });
    // 受け口が付く前の版(0.5.80〜0.5.82)では、届いた表を受け取れずに受信の位置だけ進んでいた。
    // 手元に表が無ければ、サーバーから直接読み直す。
    if (schedule == null) unawaited(_fetchSchedule(engine));
    engine.onKv(selfReportKey, (id, value, record) async {
      if (id.isNotEmpty) return;
      final remoteChecked = _stringMap(value?['checked']);
      final remoteUnchecked = _stringMap(value?['unchecked']);
      final merged = AgendaService.mergeChecks(
        localChecked: checked,
        localUnchecked: unchecked,
        remoteChecked: remoteChecked,
        remoteUnchecked: remoteUnchecked,
      );
      _checked = merged.checked;
      _unchecked = merged.unchecked;
      _persist();
      final differs = merged.checked.length != remoteChecked.length ||
          merged.checked.entries.any((e) => remoteChecked[e.key] != e.value) ||
          merged.unchecked.length != remoteUnchecked.length;
      if (differs) unawaited(_engine?.putKv(selfReportKey, _payload()));
      notifyListeners();
    });
  }

  static Map<String, String> _stringMap(Object? raw) => {
        if (raw is Map)
          for (final e in raw.entries) '${e.key}': '${e.value}',
      };

  Map<String, String> get checked =>
      _checked ??= _stringMap((_box?.get('$selfReportKey:checked')));
  Map<String, String> get unchecked =>
      _unchecked ??= _stringMap((_box?.get('$selfReportKey:unchecked')));

  void _persist() {
    unawaited(_box?.put('$selfReportKey:checked', checked));
    unawaited(_box?.put('$selfReportKey:unchecked', unchecked));
  }

  Map<String, dynamic> _payload() => {
        'checked': checked,
        if (unchecked.isNotEmpty) 'unchecked': unchecked,
      };

  static String lectureId(String course, int n) => '$course#$n';

  bool isSelfReported(String course, int n) =>
      checked.containsKey(lectureId(course, n));

  /// 自己申告の印を「付いている / 付いていない」にする(2回実行しても同じ)。
  /// 表の色(サーバーが確認した状態)は変えない。
  void setSelfReported(String course, int n, bool done) {
    if (isSelfReported(course, n) == done) return;
    final id = lectureId(course, n);
    final now = DateTime.now().toIso8601String();
    if (done) {
      checked[id] = now;
      unchecked.remove(id);
    } else {
      checked.remove(id);
      unchecked[id] = now;
    }
    _persist();
    unawaited(_engine?.putKv(selfReportKey, _payload()));
    notifyListeners();
  }

  /// 講座のページを外部のブラウザで開く。URLはここ以外には出さない。
  Future<bool> openCourse(String courseKey) async {
    final course = schedule?.course(courseKey);
    if (course == null || !course.canOpen) return false;
    final uri = Uri.tryParse(course.url);
    if (uri == null) return false;
    try {
      return await launcher(uri);
    } catch (_) {
      return false;
    }
  }

  /// 今週(その日を含む週)の、まだ確認済みでない講義。
  List<SapuriPending> pendingFor(String date) {
    final s = schedule;
    final week = s?.weekOfDate(date);
    if (s == null || week == null) return const [];
    final out = <SapuriPending>[];
    for (final c in s.courses) {
      final cell = week.cell(c.key);
      for (final n in cell.lectures) {
        out.add(SapuriPending(
          course: c,
          n: n,
          name: c.lecture(n)?.name ?? '',
          status: cell.statusOf(n),
          selfReported: isSelfReported(c.key, n),
        ));
      }
    }
    return out;
  }
}

/// 日々の予定に出す、今週の講義1つ。
@immutable
class SapuriPending {
  const SapuriPending({
    required this.course,
    required this.n,
    required this.name,
    required this.status,
    required this.selfReported,
  });
  final SapuriCourse course;
  final int n;
  final String name;
  final SapuriStatus status;
  final bool selfReported;

  bool get verified => status == SapuriStatus.done;
}
