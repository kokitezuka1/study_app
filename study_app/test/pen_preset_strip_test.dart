import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/ink/pen_case.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/pen_preset_strip.dart';

import 'support/doc_screen_harness.dart';

void main() {
  setUpAll(initHarnessHive);

  testWidgets('色・太さのプリセットが常に出て、1タップで選んでいるペンに反映される', (tester) async {
    await pumpDocumentScreen(tester, harnessDoc());
    expect(find.byKey(const ValueKey('pen-preset-strip')), findsOneWidget);
    final colors = PenPresets.colors(PenType.ball);
    await tester.tap(find.byKey(const ValueKey('preset-color-1')));
    await tester.pump();
    final ctrl = DocumentController.inkFocus.value!;
    expect(ctrl.activeSlot!.color, colors[1]);
    await tester.tap(find.byKey(const ValueKey('preset-width-2')));
    await tester.pump();
    expect(ctrl.activeSlot!.size, PenPresets.widths(PenType.ball)[2]);
  });

  test('プリセットはペンの種類ごとに別々に保存される', () {
    PenPresets.setColor(PenType.highlighter, 0, 0xFF123456);
    expect(PenPresets.colors(PenType.highlighter)[0], 0xFF123456);
    expect(PenPresets.colors(PenType.ball)[0], isNot(0xFF123456));
    PenPresets.setWidth(PenType.ball, 2, 3.3);
    expect(PenPresets.widths(PenType.ball)[2], 3.3);
  });
}
