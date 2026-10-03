import 'package:flutter/material.dart';

import '../data/theme_service.dart';

/// アプリのテーマ(システムに合わせる/ライト/ダーク)を選ぶシート。
/// 選択と同時に即反映されるため、保存ボタンは不要。
class ThemeSettingsSheet extends StatelessWidget {
  const ThemeSettingsSheet({super.key, required this.service});

  final ThemeService service;

  static const _options = [
    (ThemeMode.system, Icons.brightness_auto, 'システムに合わせる'),
    (ThemeMode.light, Icons.light_mode_outlined, 'ライト'),
    (ThemeMode.dark, Icons.dark_mode_outlined, 'ダーク'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('テーマ設定', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            ListenableBuilder(
              listenable: service,
              builder: (context, _) => RadioGroup<ThemeMode>(
                groupValue: service.themeMode,
                onChanged: (v) {
                  if (v != null) service.setThemeMode(v);
                },
                child: Column(
                  children: [
                    for (final (mode, icon, label) in _options)
                      RadioListTile<ThemeMode>(
                        contentPadding: EdgeInsets.zero,
                        secondary: Icon(icon),
                        title: Text(label),
                        value: mode,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
