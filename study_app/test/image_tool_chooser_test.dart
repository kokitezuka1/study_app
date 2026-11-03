import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/app_theme.dart';
import 'package:study_app/data/notebook_template.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/widgets/apple_tool_palette.dart';
import 'package:study_app/widgets/image_source_menu.dart';
import 'package:study_app/widgets/import_sheet.dart';
import 'package:study_app/widgets/pen_case_rail.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

DocumentController _controller() {
  final now = DateTime(2026, 11, 3);
  return DocumentController(
    _Repository(),
    StudyDocument(
      id: 'doc',
      title: 't',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(id: 'p', imageKey: 'k', imageWidth: 1170, imageHeight: 2532),
      ],
    ),
  );
}

void _size(WidgetTester tester, Size size) {
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
}

void main() {
  testWidgets('レールの「写真・図」を押すとすぐ入れ方を開く(選択中に押し直しても開く)', (tester) async {
    _size(tester, const Size(1024, 768));
    final ctrl = _controller()..setTool(EditorTool.pen);
    addTearDown(ctrl.dispose);
    final anchors = <Rect>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.centerRight,
          child: PenCaseRail(ctrl: ctrl, onPickImage: anchors.add),
        ),
      ),
    ));
    await tester.tap(find.byTooltip('写真・図'));
    await tester.pump();
    expect(ctrl.tool, EditorTool.image);
    expect(anchors, hasLength(1));
    expect(anchors.single.isEmpty, isFalse, reason: 'ボタンの位置が渡る');

    await tester.tap(find.byTooltip('写真・図'));
    await tester.pump();
    expect(anchors, hasLength(2), reason: '選択中でも押し直すと、もう1枚入れられる');
  });

  testWidgets('パレット(iPad)の「ページに挿入」から写真・図を選ぶとすぐ入れ方を開き、帯に入れるボタンは出ない',
      (tester) async {
    _size(tester, const Size(1024, 768));
    final ctrl = _controller()..setTool(EditorTool.view);
    addTearDown(ctrl.dispose);
    final anchors = <Rect>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: AnimatedBuilder(
          animation: ctrl,
          builder: (context, _) => Align(
            alignment: Alignment.bottomCenter,
            child: AppleToolPalette(
              ctrl: ctrl,
              onPrevPage: () {},
              onNextPage: () {},
              onPickImage: anchors.add,
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byTooltip('ページに挿入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('写真・図'));
    await tester.pumpAndSettle();
    expect(ctrl.tool, EditorTool.image);
    expect(anchors, hasLength(1));
    expect(find.text('写真を入れる'), findsNothing);
    expect(find.byKey(const ValueKey('insert-image-photos')), findsNothing);
  });

  testWidgets('iPhoneのその他シートで写真・図を選ぶと入れ方を開く', (tester) async {
    _size(tester, const Size(390, 844));
    final ctrl = _controller()..setTool(EditorTool.view);
    addTearDown(ctrl.dispose);
    final anchors = <Rect>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: AnimatedBuilder(
          animation: ctrl,
          builder: (context, _) => Align(
            alignment: Alignment.bottomCenter,
            child: AppleToolPalette(
              ctrl: ctrl,
              onPrevPage: () {},
              onNextPage: () {},
              onPickImage: anchors.add,
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byTooltip('その他のツールと操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('写真・図'));
    await tester.pumpAndSettle();
    expect(ctrl.tool, EditorTool.image);
    expect(anchors, hasLength(1));
  });

  for (final (name, size) in [
    ('iPad(ポップオーバー)', const Size(1024, 768)),
    ('iPhone(下のシート)', const Size(390, 844)),
  ]) {
    testWidgets('入れ方のメニュー: $name に項目が並び、選ぶと値が返る', (tester) async {
      _size(tester, size);
      String? result;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  result = await ImageSourceMenu.show(
                    context,
                    anchor: const Rect.fromLTWH(900, 300, 44, 44),
                    cameraAvailable: true,
                    hasClipboardImage: true,
                    hasCopiedNote: false,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      // Goodnotesと同じ形: 見出し「イメージ」、右上にカメラ、「次から挿入…」。
      expect(find.text('イメージ'), findsOneWidget);
      expect(find.byKey(const ValueKey('image-source-camera')), findsOneWidget);
      expect(find.text('次から挿入…'), findsOneWidget);
      expect(find.text('写真'), findsNothing, reason: '開くまでは隠れている');
      expect(find.text('コピーした画像を貼り付け'), findsNothing);
      await tester.tap(find.text('次から挿入…'));
      await tester.pumpAndSettle();
      expect(find.text('写真'), findsOneWidget);
      expect(find.text('ファイル'), findsOneWidget);
      expect(find.text('ペースト'), findsOneWidget);
      await tester.tap(find.text('写真'));
      await tester.pumpAndSettle();
      expect(result, 'photos');

      // カメラは右上のボタンで返る。
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('image-source-camera')));
      await tester.pumpAndSettle();
      expect(result, 'camera');
    });
  }

  testWidgets('カメラが無い端末では右上のカメラは出ず、ペーストも画像が無ければ出ない', (tester) async {
    _size(tester, const Size(1024, 768));
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => ImageSourceMenu.show(
              context,
              anchor: const Rect.fromLTWH(900, 300, 44, 44),
              cameraAvailable: false,
              hasClipboardImage: false,
              hasCopiedNote: false,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-source-camera')), findsNothing);
    await tester.tap(find.text('次から挿入…'));
    await tester.pumpAndSettle();
    expect(find.text('ファイル'), findsOneWidget);
    expect(find.text('ペースト'), findsNothing);
  });

  testWidgets('iPad 11インチ縦(834x1194)で「ノートページを作成」は中央のフォームで、✓(作成)が見えて押せる',
      (tester) async {
    _size(tester, const Size(834, 1194));
    NotebookPageTemplate? result;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async =>
                  result = await showNotebookTemplateSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // iPad幅は画面中央のフォームシート: 左上に×、右上に✓(作成)。
    expect(find.text('1ページ追加'), findsNothing);
    final close = find.byTooltip('閉じる');
    final button = find.byTooltip('作成');
    expect(close, findsOneWidget);
    expect(button, findsOneWidget);
    expect(tester.getCenter(close).dx, lessThan(tester.getCenter(button).dx));
    final rect = tester.getRect(button);
    expect(rect.bottom, lessThanOrEqualTo(1194));
    expect(rect.top, greaterThanOrEqualTo(0));
    await tester.tap(button); // 画面外ならここで警告・失敗する
    await tester.pumpAndSettle();
    expect(result, isNotNull);
  });

  testWidgets('小さい画面(375x600)でもボタンは画面内に固定される', (tester) async {
    _size(tester, const Size(375, 600));
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showNotebookTemplateSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('1ページ追加')).bottom, lessThanOrEqualTo(600));
    expect(tester.takeException(), isNull);
  });
}
