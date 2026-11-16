import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/eraser_settings.dart';

class _Repo extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

void main() {
  testWidgets('消しゴム設定: 種類・フィルタ・自動選択解除・ページを消去', (tester) async {
    final now = DateTime(2026, 11, 16);
    final page =
        StudyPage(id: 'p', imageKey: 'k', imageWidth: 400, imageHeight: 600);
    page.strokes.add(Stroke(
        id: 's',
        color: 1,
        width: 2,
        isMarker: false,
        points: const [Offset(1, 1), Offset(5, 5)]));
    final ctrl = DocumentController(
      _Repo(),
      StudyDocument(
        id: 'd',
        title: 't',
        subject: '',
        createdAt: now,
        updatedAt: now,
        pages: [page],
      ),
    );
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: EraserSettings(ctrl: ctrl))),
    ));
    expect(find.text('精密'), findsOneWidget);
    expect(find.text('標準'), findsOneWidget);
    expect(find.text('ストローク'), findsOneWidget);

    await tester.tap(find.text('精密'));
    await tester.pump();
    expect(ctrl.eraserType, EraserType.precise);

    await tester.tap(find.byKey(const ValueKey('erase-filter-highlighter')));
    await tester.pump();
    expect(ctrl.eraseFilterAllows(EraseKind.highlighter), isFalse);

    await tester.tap(find.byKey(const ValueKey('eraser-auto-deselect')));
    await tester.pump();
    expect(ctrl.eraserAutoDeselect, isTrue);

    await tester.tap(find.byKey(const ValueKey('clear-page')));
    await tester.pump();
    expect(page.strokes, isEmpty);
    ctrl.undo();
    expect(page.strokes, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
  });
}
