import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  testWidgets('既定のツールバー: 共有としおりが並ぶ', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc());
    expect(find.byKey(const ValueKey('toolbar-share')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-bookmark')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar-more')), findsOneWidget);
  });
}
