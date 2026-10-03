import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/sync_identity.dart';
import 'package:study_app/widgets/sync_sheet.dart';

void main() {
  testWidgets('iPhone SE相当でキーボードを開いても端末連携シートがoverflowしない', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1;

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.3),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => SyncSheet(sync: SyncIdentity()),
                ),
                child: const Text('開く'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('開く'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.showKeyboard(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('このコードに連携'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
