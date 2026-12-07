import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/ink/pen_case.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/pen_case_rail.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

DocumentController _controller() {
  final now = DateTime(2026, 12, 7);
  return DocumentController(
    _Repository(),
    StudyDocument(
      id: 'bar-doc',
      title: '道具のバー',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(id: 'p', imageKey: 'k', imageWidth: 300, imageHeight: 200),
      ],
    ),
  );
}

void main() {
  test('初期状態はペン2本・消しゴム・投げ縄の枠', () {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    expect(
      [for (final i in ctrl.barSlotIndices) ctrl.penCase[i].type],
      [PenType.pen, PenType.ball, PenType.eraser, PenType.lasso],
    );
    expect(ctrl.tool, EditorTool.pen);
    expect(ctrl.activeSlot!.id, 'pen');
  });

  test('ペンが3本以上・蛍光ペンがあっても、バーは先頭2本のペンだけ(設定は残る)', () {
    final saved = [
      PenSlot.defaults(PenType.highlighter, id: 'hl'),
      PenSlot.defaults(PenType.art, id: 'a', color: 0xFF111111),
      PenSlot.defaults(PenType.pencil, id: 'b'),
      PenSlot.defaults(PenType.ball, id: 'c'),
      PenSlot.defaults(PenType.laser, id: 'l'),
      PenSlot.defaults(PenType.eraser, id: 'e'),
      PenSlot.defaults(PenType.lasso, id: 'las'),
    ];
    final fixed = DocumentController.ensureBarSlots(saved);
    expect([for (final s in fixed) s.id], [for (final s in saved) s.id]);
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    ctrl.penCase
      ..clear()
      ..addAll(fixed);
    expect(
      [for (final i in ctrl.barSlotIndices) ctrl.penCase[i].id],
      ['a', 'b', 'e', 'las'],
    );
    expect(ctrl.penSlotIndex(0), 1);
    expect(ctrl.penSlotIndex(1), 2);
    expect(ctrl.penSlotIndex(2), isNull);
    expect(ctrl.penCase[3].id, 'c');
  });

  test('足りない枠は補い、すでにある設定は変えない', () {
    final fixed = DocumentController.ensureBarSlots([
      PenSlot.defaults(PenType.highlighter, id: 'hl'),
      PenSlot.defaults(PenType.pen, id: 'only', color: 0xFF123456),
    ]);
    expect(
      fixed.where((s) => DocumentController.isBarPenType(s.type)),
      hasLength(2),
    );
    expect(fixed.any((s) => s.type == PenType.eraser), isTrue);
    expect(fixed.any((s) => s.type == PenType.lasso), isTrue);
    expect(fixed[1].color, 0xFF123456);
  });

  test('外したペンの仲間はペン1に戻り、ペン以外の道具はそのまま', () {
    for (final tool in EditorTool.values) {
      final removed = DocumentController.removedTools.contains(tool);
      expect(DocumentController.sanitizeTool(tool),
          removed ? EditorTool.pen : tool,
          reason: tool.name);
    }
    expect(DocumentController.removedTools, {
      EditorTool.pencil,
      EditorTool.fountainPen,
      EditorTool.marker,
      EditorTool.laser,
    });
    for (final kept in [
      EditorTool.image,
      EditorTool.text,
      EditorTool.shape,
      EditorTool.ruler,
      EditorTool.question,
      EditorTool.sticker,
    ]) {
      expect(DocumentController.sanitizeTool(kept), kept);
    }
  });

  test('Pencilの消しゴム切り替えは、戻るとき直前のペンの枠を選び直す', () {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    ctrl.selectPenSlot(1);
    ctrl.toggleEraserTool();
    expect(ctrl.activeSlot!.type, PenType.eraser);
    ctrl.toggleEraserTool();
    expect(ctrl.tool, EditorTool.pen);
    expect(ctrl.activeSlotIndex, 1);
  });

  testWidgets('レール: ペンは2本だけ、ペンを追加は出ず、ペン以外の道具は残る', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    ctrl.addPenSlot(PenType.art);
    ctrl.addPenSlot(PenType.highlighter);
    ctrl.selectPenSlot(0);
    tester.view.physicalSize = const Size(1180, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.centerRight,
          child: PenCaseRail(ctrl: ctrl),
        ),
      ),
    ));
    expect(
      find.bySemanticsLabel(RegExp('^(ペン|ボールペン|消しゴム|なげなわツール)')),
      findsNWidgets(4),
    );
    expect(find.bySemanticsLabel(RegExp('アートペン|蛍光ペン|鉛筆|ラインペン')),
        findsNothing);
    expect(find.byTooltip('ペンを追加'), findsNothing);
    for (final tooltip in ['図形', '暗記マーカー', '写真・図', 'テキスト', 'あとで質問']) {
      expect(find.byTooltip(tooltip), findsOneWidget, reason: tooltip);
    }
    expect(tester.takeException(), isNull);
  });
}
