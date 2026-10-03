import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../ink/pen_case.dart';
import '../ink/pen_style.dart';

/// ツールごとのペン設定を、端末の設定ボックスへ保存する。
///
/// 設定ボックスはアプリ起動時に開かれる('settings')。テストなどで
/// 開かれていない場合は既定値だけで動き、保存はしない。
class PenStyleStore {
  static const _boxName = 'settings';
  static const _key = 'penStyles';

  static Map<String, PenStyle> load(Map<String, PenKind> defaults) {
    final result = {
      for (final entry in defaults.entries)
        entry.key: PenStyle.defaults(entry.value),
    };
    if (!Hive.isBoxOpen(_boxName)) return result;
    final saved = Hive.box<dynamic>(_boxName).get(_key);
    if (saved is! Map) return result;
    for (final entry in defaults.entries) {
      final json = saved[entry.key];
      if (json is Map) result[entry.key] = PenStyle.fromJson(json, entry.value);
    }
    return result;
  }

  static void save(Map<String, PenStyle> styles) {
    if (!Hive.isBoxOpen(_boxName)) return;
    unawaited(Hive.box<dynamic>(_boxName).put(_key, {
      for (final entry in styles.entries) entry.key: entry.value.toJson(),
    }).catchError((Object error) {
      debugPrint('Could not save pen styles: $error');
    }));
  }

  static const _penCaseKey = 'penCase';
  static const _customColorsKey = 'penCustomColors';
  static const _writingKey = 'writingSettings';

  static Box<dynamic>? get _box =>
      Hive.isBoxOpen(_boxName) ? Hive.box<dynamic>(_boxName) : null;

  static void _put(String key, Object value) {
    final box = _box;
    if (box == null) return;
    unawaited(box.put(key, value).catchError((Object error) {
      debugPrint('Could not save $key: $error');
    }));
  }

  /// ペンケース(並び順どおり)。保存がなければ標準のペンケース。
  static List<PenSlot> loadPenCase() {
    final saved = _box?.get(_penCaseKey);
    if (saved is! List || saved.isEmpty) return defaultPenCase();
    return [
      for (final json in saved)
        if (json is Map) PenSlot.fromJson(json),
    ];
  }

  static void savePenCase(List<PenSlot> slots) =>
      _put(_penCaseKey, [for (final slot in slots) slot.toJson()]);

  /// カラーピッカーで追加した色。
  static List<int> loadCustomColors() {
    final saved = _box?.get(_customColorsKey);
    if (saved is! List) return [];
    return [
      for (final c in saved)
        if (c is int) c
    ];
  }

  static void saveCustomColors(List<int> colors) =>
      _put(_customColorsKey, List.of(colors));

  /// 書き込み設定(こすって消去など)。
  static Map<String, bool> loadWritingSettings() {
    final saved = _box?.get(_writingKey);
    if (saved is! Map) return {};
    return {
      for (final entry in saved.entries)
        if (entry.key is String && entry.value is bool)
          entry.key as String: entry.value as bool,
    };
  }

  static void saveWritingSettings(Map<String, bool> settings) =>
      _put(_writingKey, Map.of(settings));

  static const _pageTurnKey = 'pageTurnDefault';

  /// 新しく開くノートのページのめくり方(保存名)。
  static String? loadDefaultPageTurn() => _box?.get(_pageTurnKey) as String?;

  static void saveDefaultPageTurn(String name) => _put(_pageTurnKey, name);

  /// 文字列の設定(文書の言語・定規の単位など)。
  static String? loadString(String key) => _box?.get(key) as String?;

  static void saveString(String key, String value) => _put(key, value);
}
