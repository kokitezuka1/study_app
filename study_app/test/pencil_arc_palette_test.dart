import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/pencil_arc_palette.dart';

class _Repository extends StudyRepository {
  @override
  Future<ui.Image> uiImage(String key) async =>
      decodeUiImage(Uint8List.fromList(const []));

  @override
  Future<void> save(StudyDocument doc) async {}
}

DocumentController _controller() {
  final now = DateTime(2026, 10, 3);
  return DocumentController(
    _Repository(),
    StudyDocument(
      id: 'd',
      title: '弧のパレット',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(id: 'p', imageKey: 'k', imageWidth: 1000, imageHeight: 1400),
      ],
    ),
  );
}

class _Calls {
  int closed = 0;
  String? settingsFor;
}

Future<_Calls> _pump(WidgetTester tester, DocumentController ctrl) async {
  final calls = _Calls();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Center(
        child: PencilArcPalette(
          ctrl: ctrl,
          onClose: () => calls.closed++,
          onMore: (_) {},
          onPenSettings: (id, _) => calls.settingsFor = id,
        ),
      ),
    ),
  ));
  await tester.pump();
  return calls;
}

Finder _pen(String label) => find.byWidgetPredicate((w) =>
    w is Semantics &&
    w.properties.label == label &&
    w.properties.button == true);

void main() {
  testWidgets('色の列を押すと、選んでいるペンの色がワンタップで変わる', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final index = ctrl.penCase.indexWhere((s) => s.type.isInk);
    ctrl.selectPenSlot(index);
    final calls = await _pump(tester, ctrl);

    const red = 0xFFE53935;
    expect(ctrl.penCase[index].color, isNot(red));
    await tester.tap(find.byKey(const ValueKey('arc-color-$red')));
    await tester.pump();

    expect(ctrl.penCase[index].color, red);
    expect(ctrl.currentColor, red);
    expect(calls.closed, 1);
  });

  testWidgets('消しゴムなど色のないツールでは色の列を出さない', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final index = ctrl.penCase.indexWhere((s) => !s.type.hasColor);
    expect(index, isNonNegative);
    ctrl.selectPenSlot(index);
    await _pump(tester, ctrl);

    expect(find.byKey(const ValueKey('arc-color-${0xFFE53935}')), findsNothing);
  });

  testWidgets('選んでいるペンをもう一度押すと、ペンケースと同じ設定を開く', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final index = ctrl.penCase.indexWhere((s) => s.type.isInk);
    ctrl.selectPenSlot(index);
    final slot = ctrl.penCase[index];
    final calls = await _pump(tester, ctrl);

    final pen = _pen(slot.type.label).first;
    await tester.tap(pen, warnIfMissed: false);
    await tester.pump();

    expect(calls.settingsFor, slot.id);
    expect(calls.closed, 0);
  });

  testWidgets('ほかのペンを押すと、選んだペンが上がり、少し見せてから閉じる', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final inks = [
      for (var i = 0; i < ctrl.penCase.length; i++)
        if (ctrl.penCase[i].type.isInk) i,
    ];
    ctrl.selectPenSlot(inks.first);
    final calls = await _pump(tester, ctrl);
    final target = ctrl.penCase[inks[1]];

    final pen = find.byKey(ValueKey('arc-pen-${target.id}'));
    Offset penCenter() => tester.getCenter(
        find.descendant(of: pen, matching: find.byType(GestureDetector)).first);
    final before = penCenter();
    await tester.tapAt(before);
    await tester.pump();
    expect(ctrl.activeSlotIndex, inks[1]);
    expect(calls.closed, 0, reason: 'すぐには閉じない');

    await tester.pump(const Duration(milliseconds: 400));
    final after = penCenter();
    final center = tester.getTopLeft(find.byType(PencilArcPalette)) +
        PencilArcPalette.center;
    expect(
        (after - center).distance, greaterThan((before - center).distance + 5),
        reason: '選んだペンは外側へ上がる');

    await tester.pump(PencilArcPalette.closeDelay);
    expect(calls.closed, 1);
  });

  testWidgets('Pencilのタップで先が少し横にぶれても、スクロールせずにペンを選ぶ', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final inks = [
      for (var i = 0; i < ctrl.penCase.length; i++)
        if (ctrl.penCase[i].type.isInk) i,
    ];
    ctrl.selectPenSlot(inks.first);
    await _pump(tester, ctrl);
    final target = ctrl.penCase[inks[1]];
    final pen = find.byKey(ValueKey('arc-pen-${target.id}'));
    final at = tester.getCenter(
        find.descendant(of: pen, matching: find.byType(GestureDetector)).first);
    final g = await tester.startGesture(at, kind: ui.PointerDeviceKind.stylus);
    await g.moveBy(const Offset(12, 0));
    await g.moveBy(const Offset(10, 2));
    await g.up();
    await tester.pump();
    expect(ctrl.activeSlotIndex, inks[1]);
    await tester.pump(PencilArcPalette.closeDelay);
  });
}
