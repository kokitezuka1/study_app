import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'app_boxes.dart';

/// アプリのテーマ(ライト/ダーク/システムに合わせる)を管理する。
class ThemeService extends ChangeNotifier {
  static const _boxName = 'app_meta';
  static const _key = 'theme_mode';

  late Box<dynamic> _box;

  ThemeMode themeMode = ThemeMode.system;

  Future<void> init() async {
    _box = await AppBoxes.open(_boxName);
    final raw = _box.get(_key) as String?;
    themeMode = switch (raw) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  void setThemeMode(ThemeMode mode) {
    if (themeMode == mode) return;
    themeMode = mode;
    _box.put(
        _key,
        switch (mode) {
          ThemeMode.light => 'light',
          ThemeMode.dark => 'dark',
          ThemeMode.system => 'system',
        });
    notifyListeners();
  }
}
