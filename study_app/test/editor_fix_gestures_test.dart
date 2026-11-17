import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';

class _Repo extends StudyRepository {
  _Repo()
      : bytes = Uint8List.fromList(
            image.encodePng(image.Image(width: 300, height: 200)));
  final Uint8List bytes;
  @override
  Future<ui.Image> uiImage(String key) => decodeUiImage(bytes);
  @override
  Future<void> save(StudyDocument doc) async {}
  @override
  Uint8List? imageBytes(String key) => bytes;
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => bytes;
}

StudyDocument _doc(int pages) {
  final now = DateTime(2026, 11, 16);
  return StudyDocument(
    id: 'fix',
    title: '修正',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      for (var i = 0; i < pages; i++)
        StudyPage(
            id: 'p$i',
            imageKey: 'background',
            imageWidth: 300,
            imageHeight: 200),
    ],
  );
}

Future<DocumentController> _pump(
  WidgetTester tester, {
  EditorTool tool = EditorTool.view,
  void Function(Offset)? onPanBy,
  void Function(Offset)? onPanEnd,
  ValueNotifier<Offset>? shift,
  bool pencil = true,
}) async {
  final repo = _Repo();
  final controller = DocumentController(repo, _doc(2),
      pencilInput: PencilInputService.inMemory(pencilDetected: pencil));
  addTearDown(controller.dispose);
  controller.setTool(tool);
  Widget canvas = EditorCanvas(
    page: controller.currentPage,
    onStickerTap: (_) {},
    onImageNoteTap: (_) {},
    onImageNoteCrop: (_) {},
    onQuestionTap: (_) {},
    onPanBy: onPanBy,
    onPanEnd: onPanEnd,
  );
  if (shift != null) {
    canvas = ValueListenableBuilder<Offset>(
      valueListenable: shift,
      builder: (_, o, child) => Transform.translate(offset: o, child: child),
      child: canvas,
    );
  }
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<StudyRepository>.value(value: repo),
      ChangeNotifierProvider<DocumentController>.value(value: controller),
    ],
    child: MaterialApp(
      home: Scaffold(body: SizedBox.expand(child: canvas)),
    ),
  ));
  await tester.pump();
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
  await tester.pump();
  return controller;
}

void main() {
  group('表示ツール(読み取り専用)の指の移動', () {
    testWidgets('指で横になぞると、ページ送りの経路(onPanBy/onPanEnd)に渡る', (tester) async {
      final pans = <Offset>[];
      Offset? ended;
      await _pump(tester,
          onPanBy: pans.add, onPanEnd: (v) => ended = v);
      final center = tester.getCenter(find.byType(EditorCanvas));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(center);
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(center + Offset(-12.0 * i, 0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await g.up();
      await tester.pump();
      final total = pans.fold(Offset.zero, (a, b) => a + b);
      expect(total.dx, lessThan(-60));
      expect(ended, isNotNull);
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('拡大中は、ページの中を動かす(二重に動かさない)', (tester) async {
      final pans = <Offset>[];
      final c = await _pump(tester, onPanBy: pans.add, onPanEnd: (_) {});
      c.pageView.value = Matrix4.diagonal3Values(2, 2, 1)
        ..setTranslationRaw(-100, 0, 0);
      await tester.pump();
      final center = tester.getCenter(find.byType(EditorCanvas));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(center);
      await g.moveBy(const Offset(30, 0));
      await tester.pump();
      expect(c.pageView.value.storage[12], closeTo(-70, 1));
      expect(pans, isEmpty);
      await g.up();
      await tester.pump(const Duration(milliseconds: 400));
    });
  });

  group('長押しの判定は画面上の距離で測る', () {
    testWidgets('中身が指についてくる(localが動かない)ゆっくりしたドラッグでは、長押しメニューが出ない',
        (tester) async {
      final shift = ValueNotifier(Offset.zero);
      addTearDown(shift.dispose);
      final c = await _pump(tester,
          tool: EditorTool.pen, shift: shift, pencil: false);
      final center = tester.getCenter(find.byType(EditorCanvas));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(center);
      // 指と中身が同じだけ動く: local座標は変わらないが、画面上では動いている。
      for (var i = 1; i <= 10; i++) {
        shift.value = Offset(0, 6.0 * i);
        await g.moveTo(center + Offset(0, 6.0 * i));
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('page-long-press-menu')), findsNothing);
      await g.up();
      await tester.pump();
      await c.flush();
      await tester.pump(const Duration(milliseconds: 600));
    });

    testWidgets('その場で押し続けると、これまでどおり長押しメニューが出る', (tester) async {
      await _pump(tester, tool: EditorTool.pen, pencil: false);
      final center = tester.getCenter(find.byType(EditorCanvas));
      final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
      await g.down(center);
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const ValueKey('page-long-press-menu')),
          findsOneWidget);
      await g.up();
      await tester.pump();
    });
  });

  testWidgets('読み取り専用では、長押ししてもページのメニュー(ペースト・写真)は出ない', (tester) async {
    final c = await _pump(tester, tool: EditorTool.pen, pencil: false);
    c.setReadOnly(true);
    await tester.pump();
    final center = tester.getCenter(find.byType(EditorCanvas));
    final g = await tester.createGesture(kind: ui.PointerDeviceKind.touch);
    await g.down(center);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.byKey(const ValueKey('page-long-press-menu')), findsNothing);
    await g.up();
    await tester.pump();
  });
}
