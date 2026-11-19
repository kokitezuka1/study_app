import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/screens/document_screen.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);
  final original = DocumentScreen.opensReadOnly;
  tearDown(() => DocumentScreen.opensReadOnly = original);

  testWidgets('iPhone では見るだけの状態で開き、鉛筆のボタンで書く状態になる(Goodnotes)',
      (tester) async {
    DocumentScreen.opensReadOnly = () => true;
    await pumpDocumentScreen(tester, harnessDoc());
    expect(find.byKey(const ValueKey('read-only-label')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('read-only-toggle')));
    await tester.pump();
    expect(find.byKey(const ValueKey('read-only-label')), findsNothing);
  });

  testWidgets('iPad・Mac では書く状態で開く', (tester) async {
    DocumentScreen.opensReadOnly = () => false;
    await pumpDocumentScreen(tester, harnessDoc());
    expect(find.byKey(const ValueKey('read-only-label')), findsNothing);
  });
}
