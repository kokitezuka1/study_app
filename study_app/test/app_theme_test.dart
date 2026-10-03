import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/app_theme.dart';

void main() {
  for (final (name, theme) in [
    ('light', AppTheme.light()),
    ('dark', AppTheme.dark()),
  ]) {
    testWidgets('$nameテーマを描画できる', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          builder: (context, child) => CupertinoTheme(
            data: CupertinoThemeData(
              brightness: Theme.of(context).brightness,
              primaryColor: Theme.of(context).colorScheme.primary,
              scaffoldBackgroundColor:
                  Theme.of(context).scaffoldBackgroundColor,
            ),
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(
            appBar: AppBar(title: const Text('プリントノート')),
            body: const Card(child: ListTile(title: Text('テスト'))),
          ),
        ),
      );

      expect(find.text('プリントノート'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
