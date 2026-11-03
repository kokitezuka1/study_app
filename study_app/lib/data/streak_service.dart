import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'app_boxes.dart';

String _dateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _today() => _dateStr(DateTime.now());

String _yesterdayOf(String dateStr) =>
    _dateStr(DateTime.parse(dateStr).subtract(const Duration(days: 1)));

/// Duolingo風の学習ストリーク管理。暗記モード/AIクイズ画面を操作していた
/// 時間を積算し、1日合計5分を超えたらその日の目標達成とみなしてストリークを更新する。
/// 端末ローカル保存(Hive)のみで、クラウド同期はしない。
class StreakService extends ChangeNotifier {
  static const _boxName = 'app_meta';
  static const _key = 'streak';
  static const thresholdSeconds = 5 * 60;

  late Box<dynamic> _box;

  int current = 0;
  int longest = 0;
  int todaySeconds = 0;
  bool todayReviewDone = false;
  String _todayDate = '';
  String? _lastStudyDate;

  bool get todayGoalMet => todaySeconds >= thresholdSeconds;
  double get todayProgress => (todaySeconds / thresholdSeconds).clamp(0.0, 1.0);

  Future<void> init() async {
    _box = await AppBoxes.open(_boxName);
    _read();
    // ほかのウィンドウで積んだ勉強時間を読み直し、こちらの書き込みで消さないようにする。
    AppBoxes.watchExternal(_boxName, (key) {
      if (key != _key) return;
      _read();
      notifyListeners();
    });
    _rolloverIfNeeded();
  }

  void _read() {
    final raw = _box.get(_key);
    if (raw is Map) {
      current = raw['current'] as int? ?? 0;
      longest = raw['longest'] as int? ?? 0;
      todaySeconds = raw['todaySeconds'] as int? ?? 0;
      todayReviewDone = raw['todayReviewDone'] as bool? ?? false;
      _todayDate = raw['todayDate'] as String? ?? '';
      _lastStudyDate = raw['lastStudyDate'] as String?;
    }
  }

  /// 日付が変わっていたら、今日分の積算をリセットする。
  /// 「最後に目標達成した日」が昨日でなければストリークは途切れる。
  void _rolloverIfNeeded() {
    final today = _today();
    if (_todayDate == today) return;
    if (_todayDate.isNotEmpty && _lastStudyDate != _yesterdayOf(today)) {
      current = 0;
    }
    _todayDate = today;
    todaySeconds = 0;
    todayReviewDone = false;
    _persist();
    notifyListeners();
  }

  /// 暗記モード/AIクイズ画面を操作していた秒数を積算する。
  void addStudySeconds(int seconds) {
    _rolloverIfNeeded();
    final wasMet = todayGoalMet;
    todaySeconds += seconds;
    if (!wasMet && todayGoalMet) {
      _markTodayAchieved();
    }
    _persist();
    notifyListeners();
  }

  void _markTodayAchieved() {
    if (_lastStudyDate == _todayDate) return;
    if (_lastStudyDate == _yesterdayOf(_todayDate)) {
      current += 1;
    } else {
      current = 1;
    }
    if (current > longest) longest = current;
    _lastStudyDate = _todayDate;
  }

  /// 「今日の復習」セッションを完了した時に呼ぶ(ホーム画面のカード表示用)。
  void markReviewDone() {
    _rolloverIfNeeded();
    todayReviewDone = true;
    _persist();
    notifyListeners();
  }

  void _persist() {
    _box.put(_key, {
      'current': current,
      'longest': longest,
      'todaySeconds': todaySeconds,
      'todayReviewDone': todayReviewDone,
      'todayDate': _todayDate,
      'lastStudyDate': _lastStudyDate,
    });
  }
}
