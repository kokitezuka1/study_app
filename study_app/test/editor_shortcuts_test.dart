import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/ink/pen_case.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/state/editor_shortcuts.dart';

class _Repo extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

void main() {
  late DocumentController ctrl;

  Future<void> pump(WidgetTester tester, {Widget? extra}) async {
    final now = DateTime(2026, 7, 20);
    final doc = StudyDocument(
      id: 'd',
      title: 't',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(id: 'p', imageKey: 'bg', imageWidth: 400, imageHeight: 600),
      ],
    );
    ctrl = DocumentController(_Repo(), doc);
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final focused = FocusManager.instance.primaryFocus?.context;
          if (focused != null &&
              focused.findAncestorWidgetOfExactType<EditableText>() != null) {
            return KeyEventResult.ignored;
          }
          return handleEditShortcut(ctrl, event.logicalKey) ??
              KeyEventResult.ignored;
        },
        child: Scaffold(body: extra ?? const SizedBox()),
      ),
    ));
    await tester.pump();
  }

  testWidgets('1文字キー: P=ペン1 2=ペン2 E=消しゴム V=なげなわ S=図形 T=テキスト R=定規 M=暗記マーカー Q=質問',
      (tester) async {
    await pump(tester);
    final keys = {
      LogicalKeyboardKey.keyE: EditorTool.eraser,
      LogicalKeyboardKey.keyV: EditorTool.lasso,
      LogicalKeyboardKey.keyT: EditorTool.text,
      LogicalKeyboardKey.keyS: EditorTool.shape,
      LogicalKeyboardKey.keyR: EditorTool.ruler,
      LogicalKeyboardKey.keyP: EditorTool.pen,
      LogicalKeyboardKey.keyM: EditorTool.sticker,
      LogicalKeyboardKey.keyQ: EditorTool.question,
    };
    for (final entry in keys.entries) {
      await tester.sendKeyEvent(entry.key);
      expect(ctrl.tool, entry.value, reason: entry.key.keyLabel);
    }
  });

  testWidgets('P と 2 はペン1・ペン2の枠を選び、E・V は消しゴム・投げ縄の枠を選ぶ', (tester) async {
    await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    expect(ctrl.tool, EditorTool.pen);
    expect(ctrl.activeSlotIndex, ctrl.penSlotIndex(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    expect(ctrl.activeSlotIndex, ctrl.penSlotIndex(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    expect(ctrl.activeSlot!.type, PenType.eraser);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    expect(ctrl.activeSlot!.type, PenType.lasso);
  });

  testWidgets('外したペンの仲間のキー(H=蛍光ペン・L=レーザー)は何もしない', (tester) async {
    await pump(tester);
    ctrl.setTool(EditorTool.shape);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    expect(ctrl.tool, EditorTool.shape);
  });

  testWidgets('⌘ や Shift つきの文字ではツールは変わらない', (tester) async {
    await pump(tester);
    ctrl.setTool(EditorTool.pen);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(ctrl.tool, EditorTool.pen);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(ctrl.tool, EditorTool.pen);
  });

  testWidgets('⌘Z で取り消し、⇧⌘Z でやり直し', (tester) async {
    await pump(tester);
    final page = ctrl.doc.pages.single;
    ctrl.addStroke(
      page,
      Stroke(
        id: 's',
        color: 0xFF000000,
        width: 2,
        isMarker: false,
        points: const [Offset(1, 1), Offset(5, 5)],
      ),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    expect(page.strokes, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(page.strokes.map((s) => s.id), ['s']);
    await ctrl.flush();
  });

  testWidgets('文字入力中(EditableText にフォーカス)は文字キーでツールが変わらない', (tester) async {
    await pump(tester,
        extra: const SizedBox(width: 200, child: TextField(autofocus: true)));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    ctrl.setTool(EditorTool.pen);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    expect(ctrl.tool, EditorTool.pen);
  });
}
