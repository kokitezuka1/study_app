import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/stroke_shape_recognizer.dart';
import 'package:study_app/ink/ink_geometry.dart';
import 'package:study_app/ink/pen_case.dart';
import 'package:study_app/ink/pen_style.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/pen_case_rail.dart';

class _Repository extends StudyRepository {
  @override
  Future<ui.Image> uiImage(String key) async =>
      decodeUiImage(Uint8List.fromList(const []));

  @override
  Future<void> save(StudyDocument doc) async {}
}

DocumentController _controller() {
  final now = DateTime(2026, 10, 2);
  return DocumentController(
    _Repository(),
    StudyDocument(
      id: 'd',
      title: 'ペンケース',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(id: 'p', imageKey: 'k', imageWidth: 1000, imageHeight: 1400),
      ],
    ),
  );
}

void main() {
  test('ペンを選ぶと、そのペンの色・太さ・書き味で描く', () {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    final index = ctrl.penCase.indexWhere((s) => s.id == 'ball-red');
    ctrl.selectPenSlot(index);

    expect(ctrl.tool, EditorTool.pen);
    expect(ctrl.currentColor, 0xFFD93025);
    expect(ctrl.strokeWidth(page), closeTo(1000 * 1.4 / 500, 1e-9));
    expect(ctrl.currentPenStyle.kind, PenKind.ball);

    ctrl.updatePenSlot(
      index,
      ctrl.penCase[index].copyWith(size: 3, stability: 8, color: 0xFF00FF00),
    );
    expect(ctrl.strokeWidth(page), closeTo(6, 1e-9));
    expect(ctrl.currentPenStyle.stabilization, closeTo(0.8, 1e-9));
    expect(ctrl.currentColor, 0xFF00FF00);

    // 別のツールに切り替えると、ペンケースの設定は使わない。
    ctrl.setTool(EditorTool.sticker);
    expect(ctrl.activeSlot, isNull);
  });

  test('種類に応じたツールになる(蛍光ペン・消しゴム・なげなわ・レーザー)', () {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    for (final (type, tool) in [
      (PenType.highlighter, EditorTool.marker),
      (PenType.eraser, EditorTool.eraser),
      (PenType.lasso, EditorTool.lasso),
      (PenType.laser, EditorTool.laser),
      (PenType.pen, EditorTool.pen),
    ]) {
      ctrl.selectPenSlot(ctrl.penCase.indexWhere((s) => s.type == type));
      expect(ctrl.tool, tool, reason: type.label);
    }
    final eraser = ctrl.penCase.indexWhere((s) => s.type == PenType.eraser);
    ctrl.selectPenSlot(eraser);
    expect(ctrl.eraserRadius(ctrl.currentPage), closeTo(1000 * 7 / 500, 1e-9));
  });

  test('ペンの追加・並べ替え・取り除くで、選択中のペンを見失わない', () {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    final before = ctrl.penCase.length;
    ctrl.addPenSlot(PenType.art);
    expect(ctrl.penCase, hasLength(before + 1));
    expect(ctrl.activeSlot!.type, PenType.art);

    final id = ctrl.activeSlot!.id;
    ctrl.movePenSlot(ctrl.penCase.length - 1, 0);
    expect(ctrl.penCase.first.id, id);
    expect(ctrl.activeSlot!.id, id);

    ctrl.removePenSlot(0);
    expect(ctrl.penCase, hasLength(before));
    expect(ctrl.activeSlot, isNull);
    expect(ctrl.tool, EditorTool.view);
  });

  test('ペンの設定はJSONで保存でき、範囲外の値は丸める', () {
    final slot = PenSlot.defaults(PenType.ball, id: 'x')
        .copyWith(size: 7.7, stability: 3, pattern: InkPattern.dotted);
    final restored = PenSlot.fromJson(slot.toJson());
    expect(restored.type, PenType.ball);
    expect(restored.size, 7.7);
    expect(restored.stability, 3);
    expect(restored.pattern, InkPattern.dotted);

    // 以前のフローペンは、色と太さを引き継いだ普通のペンになる。
    final migrated = PenSlot.fromJson(
        {'id': 'old', 'type': 'flow', 'color': 0xFF1A73E8, 'size': 4.2});
    expect(migrated.type, PenType.pen);
    expect(migrated.color, 0xFF1A73E8);
    expect(migrated.size, 4.2);

    final clamped = PenSlot.fromJson(
        {'type': 'ball', 'size': 99, 'stability': 30, 'opacity': 0});
    expect(clamped.size, PenSlot.maxSize);
    expect(clamped.stability, 10);
    expect(clamped.opacity, 0.1);
  });

  testWidgets('レールで選択中のペンをもう一度タップすると設定パネルが開く', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    tester.view.physicalSize = const Size(1180, 820);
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

    // 起動時はペンケースの最初のペン(普通のペン)が選ばれている。
    expect(ctrl.activeSlot!.type, PenType.pen);

    // 別のペンを選んでからペンに戻すと、1回目は選択だけ。
    await tester.tap(find.bySemanticsLabel(RegExp('^ボールペン')).first);
    await tester.pump();
    expect(ctrl.activeSlot!.type, PenType.ball);
    await tester.tap(find.bySemanticsLabel(RegExp('^ペン')).first);
    await tester.pump();
    expect(ctrl.activeSlot!.type, PenType.pen);
    expect(find.text('取り除く'), findsNothing);

    await tester.tap(find.bySemanticsLabel(RegExp('^ペン')).first);
    await tester.pumpAndSettle();
    for (final label in [
      'リセット',
      '高度な設定',
      '安定性',
      '先端',
      '感度',
      'サイズ',
      '濃度',
      '色',
      '取り除く'
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    // サイズの+ボタンで0.1ずつ太くなる。
    final before = ctrl.activeSlot!.size;
    await tester.tap(find.byIcon(LucideIcons.plus300).first);
    await tester.pump();
    expect(ctrl.activeSlot!.size, closeTo(before + 0.1, 1e-9));
    expect(tester.takeException(), isNull);
  });

  testWidgets('ペン追加メニューに全タイプと「選択中のペン」が並ぶ', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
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
    final before = ctrl.penCase.length;
    await tester.tap(find.byTooltip('ペンを追加'));
    await tester.pumpAndSettle();
    for (final type in PenType.selectable) {
      expect(find.text(type.label), findsOneWidget, reason: type.label);
    }
    expect(find.text('フローペン'), findsNothing);
    expect(find.text('選択中のペン'), findsOneWidget);

    await tester.tap(find.text('アートペン'));
    await tester.pumpAndSettle();
    expect(ctrl.penCase, hasLength(before + 1));
    expect(ctrl.activeSlot!.type, PenType.art);
  });

  testWidgets('レールで選択中の投げ縄をもう一度タップすると、形と選ぶものの設定が開く', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    tester.view.physicalSize = const Size(1180, 820);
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

    // 1回目は選ぶだけ。
    await tester.tap(find.bySemanticsLabel(RegExp('^なげなわ')).first);
    await tester.pump();
    expect(ctrl.tool, EditorTool.lasso);
    expect(find.text('選ぶもの'), findsNothing);

    // 2回目で設定が開く。初期は自由線、手書き・画像・テキストが全部オン。
    await tester.tap(find.bySemanticsLabel(RegExp('^なげなわ')).first);
    await tester.pumpAndSettle();
    expect(find.text('選ぶもの'), findsOneWidget);
    expect(ctrl.lassoRect, isFalse);
    expect(ctrl.lassoPicksImages, isTrue);

    await tester.tap(find.text('四角'));
    await tester.tap(find.text('画像'));
    await tester.pump();
    expect(ctrl.lassoRect, isTrue);
    expect(ctrl.lassoPicksImages, isFalse);
    expect(ctrl.lassoPicksStrokes, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('蛍光ペンの「直線で引く」は保存され、描き終えた線が直線になる', () {
    final slot = PenSlot.defaults(PenType.highlighter, id: 'h')
        .copyWith(straightLine: true);
    final back = PenSlot.fromJson(slot.toJson());
    expect(back.straightLine, isTrue);
    expect(back.penStyle.straightLine, isTrue);
    expect(back.penStyle.holdToShape, isTrue);
    // 蛍光ペン以外では効かない
    final pen = PenSlot.defaults(PenType.pen, id: 'p')
        .copyWith(straightLine: true);
    expect(pen.penStyle.straightLine, isFalse);

    final line = StrokeShapeRecognizer.straightLine(Stroke(
      id: 's',
      color: 0xFFFFEB3B,
      width: 10,
      isMarker: true,
      points: const [Offset(0, 0), Offset(30, 20), Offset(50, -10), Offset(100, 40)],
    ));
    expect(line?.shape, StrokeShape.line);
    expect(line?.points, const [Offset(0, 0), Offset(100, 40)]);
    expect(line?.isMarker, isTrue);
  });

  testWidgets('レールに「図形補正」のON/OFFボタンはない(設定はペン設定の描いて止める)', (tester) async {
    final ctrl = _controller();
    addTearDown(ctrl.dispose);
    tester.view.physicalSize = const Size(1180, 820);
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
    expect(find.byIcon(LucideIcons.wandSparkles300), findsNothing);
    expect(find.byTooltip(RegExp('図形補正')), findsNothing);
    // 表示モード(旧「描画モード」ボタン)は、上部バーの「読み取り専用」に置き換えた。
    expect(find.byTooltip(RegExp('描画モード|表示モード')), findsNothing);
  });
}
