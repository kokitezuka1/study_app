import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/editor_canvas.dart';
import 'package:study_app/widgets/page_painter.dart';
import 'package:study_app/widgets/selection_frame.dart';

class _Repository extends StudyRepository {
  _Repository()
      : bytes = Uint8List.fromList(
          image.encodePng(image.Image(width: 300, height: 200)),
        );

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

Stroke _stroke(String id, double y) => Stroke(
      id: id,
      color: 0xFF000000,
      width: 4,
      isMarker: false,
      points: [Offset(20, y), Offset(120, y + 10), Offset(200, y)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Repository repo;
  late DocumentController ctrl;
  late StudyPage a;
  late StudyPage b;
  late int shellBuilds;

  Future<void> pump(WidgetTester tester) async {
    shellBuilds = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<StudyRepository>.value(value: repo),
          ChangeNotifierProvider<DocumentController>.value(value: ctrl),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                // ツールバー・タブなど「画面の枠」の代わり(本物の画面も ctrl.shell を聞く)。
                ListenableBuilder(
                  listenable: ctrl.shell,
                  builder: (context, _) {
                    shellBuilds++;
                    return Text('tool=${ctrl.tool.name} undo=${ctrl.canUndo}');
                  },
                ),
                Expanded(
                  child: Row(
                    children: [
                      for (final page in [a, b])
                        Expanded(
                          child: EditorCanvas(
                            key: ValueKey(page.id),
                            page: page,
                            onStickerTap: (_) {},
                            onImageNoteTap: (_) {},
                            onImageNoteCrop: (_) {},
                            onQuestionTap: (_) {},
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }

  setUp(() {
    repo = _Repository();
    a = StudyPage(id: 'a', imageKey: 'img', imageWidth: 300, imageHeight: 200);
    b = StudyPage(id: 'b', imageKey: 'img', imageWidth: 300, imageHeight: 200);
    final now = DateTime(2026, 11, 13);
    ctrl = DocumentController(
      repo,
      StudyDocument(
        id: 'd',
        title: 't',
        subject: '',
        createdAt: now,
        updatedAt: now,
        pages: [a, b],
      ),
    )..setTool(EditorTool.view);
    b.strokes.add(_stroke('b0', 50));
  });

  tearDown(() => ctrl.dispose());

  // 保存の待ち時間(タイマー)を消化してから終わる。
  Future<void> drain(WidgetTester tester) =>
      tester.pump(DocumentController.saveDelay * 2);

  testWidgets('線を書く・動かす・消すでは、枠も他のページのキャンバスも作り直さない', (tester) async {
    await pump(tester);
    final shell0 = shellBuilds;
    var canvas0 = editorCanvasBuilds;

    // 最初の1本は「元に戻す」ができるようになるので、枠は1回だけ更新される。
    ctrl.addStroke(a, _stroke('a0', 30));
    await tester.pump();
    expect(shellBuilds, shell0 + 1);
    expect(editorCanvasBuilds - canvas0, 1, reason: '書いたページだけ作り直す');
    canvas0 = editorCanvasBuilds;
    final shell1 = shellBuilds;

    // 2本目からは、枠は作り直さない。
    ctrl.addStroke(a, _stroke('a1', 60));
    await tester.pump();
    expect(shellBuilds, shell1);
    expect(editorCanvasBuilds - canvas0, 1);
    canvas0 = editorCanvasBuilds;

    // 選んだものの移動(確定)。
    final moving = a.strokes.first;
    ctrl.transformSelection(
      a,
      SelectionSet(strokes: [moving]),
      const FrameGeometry(Rect.fromLTWH(20, 30, 180, 10)),
      const FrameGeometry(Rect.fromLTWH(40, 50, 180, 10)),
    );
    await tester.pump();
    expect(shellBuilds, shell1);
    expect(editorCanvasBuilds - canvas0, 1);
    canvas0 = editorCanvasBuilds;

    // 消しゴム。
    ctrl.eraseAlong(a, const Offset(0, 60), const Offset(250, 60), 8);
    await tester.pump();
    expect(shellBuilds, shell1);
    expect(editorCanvasBuilds - canvas0, 1);
    expect(a.strokes.length, lessThan(2));
    expect(b.strokes.length, 1);
    await drain(tester);
  });

  testWidgets('ページごとの目印は、書いたページだけが進む', (tester) async {
    await pump(tester);
    final before = (ctrl.pageRevision('a'), ctrl.pageRevision('b'));
    ctrl.addStroke(a, _stroke('a0', 30));
    expect(ctrl.pageRevision('a'), greaterThan(before.$1));
    expect(ctrl.pageRevision('b'), before.$2);
    // ノート全体に関わる変更(元に戻す)は全ページが進む。
    final mid = (ctrl.pageRevision('a'), ctrl.pageRevision('b'));
    ctrl.undo();
    expect(ctrl.pageRevision('a'), greaterThan(mid.$1));
    expect(ctrl.pageRevision('b'), greaterThan(mid.$2));
    await drain(tester);
  });

  testWidgets('元に戻す・ツール変更は枠も全ページも作り直す(古い表示を残さない)', (tester) async {
    await pump(tester);
    ctrl.addStroke(a, _stroke('a0', 30));
    await tester.pump();
    final shell0 = shellBuilds;
    var canvas0 = editorCanvasBuilds;

    ctrl.undo();
    await tester.pump();
    expect(shellBuilds, shell0 + 1);
    expect(editorCanvasBuilds - canvas0, 2);
    expect(a.strokes, isEmpty);

    canvas0 = editorCanvasBuilds;
    ctrl.setTool(EditorTool.pen);
    await tester.pump();
    expect(shellBuilds, shell0 + 2);
    expect(editorCanvasBuilds - canvas0, 2);
    await drain(tester);
  });

  testWidgets('ツールを変えても確定済みの線の絵は作り直さない', (tester) async {
    await pump(tester);
    final builds = pagePainterPictureBuilds;
    ctrl.setTool(EditorTool.pen);
    await tester.pump();
    ctrl.setTool(EditorTool.eraser);
    await tester.pump();
    expect(pagePainterPictureBuilds, builds);
  });
}
