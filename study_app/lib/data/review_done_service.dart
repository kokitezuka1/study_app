import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'app_boxes.dart';

String _today() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// 「今日の復習」(暗記マーカー)を済ませたかどうか。ホーム画面のカード表示用で、
/// 日付が変わると戻る。端末ローカル保存(Hive)のみで、クラウド同期はしない。
///
/// 以前の勉強時間・連続記録の保存(`app_meta` の `streak`)は、読むだけで書き換えない
/// (端末に残っている過去のデータは消さない)。
class ReviewDoneService extends ChangeNotifier {
  static const _boxName = 'app_meta';
  static const _key = 'reviewDone';
  static const _legacyKey = 'streak';

  late Box<dynamic> _box;

  bool todayReviewDone = false;
  String _todayDate = '';

  Future<void> init() async {
    _box = await AppBoxes.open(_boxName);
    _read();
    // ほかのウィンドウで済ませた分を読み直す。
    AppBoxes.watchExternal(_boxName, (key) {
      if (key != _key) return;
      _read();
      notifyListeners();
    });
    _rolloverIfNeeded();
  }

  void _read() {
    // 新しい保存がまだなら、旧い保存の「今日の復習」の印だけを引き継ぐ(読むだけ)。
    final raw = _box.get(_key) ?? _box.get(_legacyKey);
    if (raw is Map) {
      todayReviewDone = raw['todayReviewDone'] as bool? ?? false;
      _todayDate = raw['todayDate'] as String? ?? '';
    }
  }

  /// 日付が変わっていたら、「今日の復習」の印を戻す。
  void _rolloverIfNeeded() {
    final today = _today();
    if (_todayDate == today) return;
    _todayDate = today;
    todayReviewDone = false;
    _persist();
    notifyListeners();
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
      'todayReviewDone': todayReviewDone,
      'todayDate': _todayDate,
    });
  }
}
