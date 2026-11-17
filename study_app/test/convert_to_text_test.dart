import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/selection_frame.dart';

import 'support/doc_screen_harness.dart';

Stroke _s(String id) => Stroke(
      id: id,
      color: 0xFF1A73E8,
      width: 3,
      isMarker: false,
      points: const [Offset(100, 100), Offset(200, 110), Offset(300, 120)],
    );

void main() {
  setUpAll(initHarnessHive);

  testWidgets('手書きをテキストに変換: 手書きが消えて同じ場所に文字が入り、1回の取り消しで戻る',
      (tester) async {
    final doc = harnessDoc(pages: 1);
    final ctrl = DocumentController(HarnessRepo(), doc);
    addTearDown(ctrl.dispose);
    final page = doc.pages.first;
    final a = _s('a');
    final b = _s('b');
    page.strokes.addAll([a, b]);

    final note = await tester.runAsync(() => ctrl.convertSelectionToText(
          page,
          SelectionSet(strokes: [a, b]),
          (png) async {
            expect(png.isNotEmpty, isTrue);
            return '光合成';
          },
        ));
    expect(note, isNotNull);
    expect(page.strokes, isEmpty);
    expect(page.textNotes.single.text, '光合成');
    expect(page.textNotes.single.rect.left, closeTo(100, 6));
    expect(page.textNotes.single.color, 0xFF1A73E8);

    ctrl.undo();
    expect(page.textNotes, isEmpty);
    expect(page.strokes, [a, b]);
    await tester.runAsync(ctrl.flush);
  });

  testWidgets('読み取れなかったら何も変えない', (tester) async {
    final doc = harnessDoc(pages: 1);
    final ctrl = DocumentController(HarnessRepo(), doc);
    addTearDown(ctrl.dispose);
    final page = doc.pages.first;
    final a = _s('a');
    page.strokes.add(a);
    final note = await tester.runAsync(() => ctrl.convertSelectionToText(
        page, SelectionSet(strokes: [a]), (_) async => null));
    expect(note, isNull);
    expect(page.strokes, [a]);
    expect(page.textNotes, isEmpty);
  });
}
