import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  test('右とじはノートと一緒に保存され、左とじに戻すと欄が消える', () {
    final doc = harnessDoc()..rightToLeft = true;
    final json = doc.toJson();
    expect(json['rtl'], true);
    expect(StudyDocument.fromJson(json).rightToLeft, isTrue);
    doc.rightToLeft = false;
    expect(doc.toJson().containsKey('rtl'), isFalse);
    expect(StudyDocument.fromJson(doc.toJson()).rightToLeft, isFalse);
  });

  testWidgets('右とじのノートは、ページの並びが右から左(PageView が逆向き)で、← で次のページへ',
      (tester) async {
    final doc = harnessDoc(pages: 3)..rightToLeft = true;
    await pumpDocumentScreen(tester, doc);
    final view = tester.widget<PageView>(find.byKey(const ValueKey('pages')));
    expect(view.reverse, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final controller = view.controller!;
    expect(controller.page!.round(), 1, reason: '右とじでは ← が次のページ');
  });

  testWidgets('左とじ(既定)は今までどおり', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc(pages: 3));
    final view = tester.widget<PageView>(find.byKey(const ValueKey('pages')));
    expect(view.reverse, isFalse);
  });
}
