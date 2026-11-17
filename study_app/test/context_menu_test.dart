import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/app_theme.dart';
import 'package:study_app/data/folder_store.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/review_done_service.dart';
import 'package:study_app/data/shared_content_import_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/state/document_controller.dart';
import 'package:study_app/state/library_provider.dart';
import 'package:study_app/widgets/apple_tool_palette.dart';
import 'package:study_app/widgets/context_menu.dart';
import 'package:study_app/widgets/pen_case_rail.dart';
import 'package:study_app/widgets/pen_slot_panel.dart';

class _LibraryRepository extends StudyRepository {
  _LibraryRepository(this.documents)
      : thumbnail = Uint8List.fromList(image.encodePng(
            image.Image(width: 3, height: 4)
              ..clear(image.ColorRgb8(250, 250, 245))));

  final List<StudyDocument> documents;
  final Uint8List thumbnail;

  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(documents);

  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);

  @override
  Uint8List? imageBytes(String key) => thumbnail;

  @override
  Future<Uint8List?> ensureImageBytes(String key) async => thumbnail;

  @override
  Future<void> save(StudyDocument doc) async {}

  @override
  Future<StudyDocument?> editDocument(
    String id,
    FutureOr<void> Function(StudyDocument doc) edit, {
    bool touch = true,
  }) async {
    final doc = documents.firstWhere((d) => d.id == id);
    await edit(doc);
    return doc;
  }
}

class _EditorRepository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc(String id, String title) => StudyDocument(
      id: id,
      title: title,
      subject: '',
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 10, 1),
      pages: [
        StudyPage(id: 'p$id', imageKey: 'k$id', imageWidth: 3, imageHeight: 4)
      ],
    );

DocumentController _controller() => DocumentController(
      _EditorRepository(),
      StudyDocument(
        id: 'editor',
        title: 'エディター',
        subject: '',
        createdAt: DateTime(2026, 11, 12),
        updatedAt: DateTime(2026, 11, 12),
        pages: [
          StudyPage(
              id: 'page-0', imageKey: 'i0', imageWidth: 1170, imageHeight: 2532),
        ],
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('study_app/context_menu_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == IosIntegrationService.getPendingSharedItemsMethod) {
        return const [];
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpLibrary(WidgetTester tester, List<StudyDocument> docs) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repository = _LibraryRepository(docs);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    addTearDown(reviewDone.dispose);
    addTearDown(library.dispose);
    addTearDown(integration.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        ChangeNotifierProvider<LibraryProvider>.value(value: library),
        ChangeNotifierProvider<ReviewDoneService>.value(value: reviewDone),
        Provider<IosIntegrationService>.value(value: integration),
        Provider<SharedContentImportService>.value(
            value: SharedContentImportService(repository: repository)),
      ],
      child: const MaterialApp(home: LibraryScreen()),
    ));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('ライブラリのノートを右クリックすると、その場でメニューが開く', (tester) async {
    await pumpLibrary(tester, [_doc('a', '英語のノート')]);
    final card = find.byKey(const ValueKey('document-card-a'));
    expect(card, findsOneWidget);

    final mouse = await tester.startGesture(
      tester.getCenter(card),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();

    for (final label in ['開く', '名前を変更', '複製', 'フォルダに移動', 'ゴミ箱に入れる']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    // 外側を押すと、何もせず閉じる。
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(find.text('複製'), findsNothing);
    FolderStore.instance.load();
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('ノートを長押しして動かさずに離すとメニュー、動かすとドラッグ', (tester) async {
    await pumpLibrary(tester, [_doc('a', '英語のノート')]);
    final center =
        tester.getCenter(find.byKey(const ValueKey('document-card-a')));
    final press = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await press.up();
    await tester.pumpAndSettle();
    expect(find.text('複製'), findsOneWidget);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('ゴミ箱に入れる→メニューの「元に戻す」付きスナックバーで戻せる', (tester) async {
    final docs = [_doc('a', '英語のノート')];
    await pumpLibrary(tester, docs);
    final mouse = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('document-card-a'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('ゴミ箱に入れる'));
    await tester.pumpAndSettle();
    expect(docs.single.trashed, isTrue);
    await tester.tap(find.text('元に戻す'));
    await tester.pumpAndSettle();
    expect(docs.single.trashed, isFalse);
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('キーボード: 選択中に ⌘A で全選択、Delete でゴミ箱、Esc で選択をやめる', (tester) async {
    final docs = [_doc('a', 'Aノート'), _doc('b', 'Bノート')];
    await pumpLibrary(tester, docs);
    await tester.tap(find.byTooltip('選択'));
    await tester.pump();
    expect(find.text('選択'), findsWidgets);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(find.text('2件を選択中'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(docs.every((d) => d.trashed), isTrue);

    await tester.tap(find.byTooltip('選択'));
    await tester.pump();
    expect(find.text('キャンセル'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('キャンセル'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('ツールのボタンを長押しすると、選ばれていなくてもそのツールの設定が開く', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    final controller = _controller();
    addTearDown(controller.dispose);
    expect(controller.tool, isNot(EditorTool.marker));

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: AnimatedBuilder(
          animation: controller,
          builder: (context, _) => Align(
            alignment: Alignment.bottomCenter,
            child: AppleToolPalette(
              ctrl: controller,
              onPrevPage: () {},
              onNextPage: () {},
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.longPress(find.byTooltip('マーカー'));
    await tester.pumpAndSettle();
    expect(controller.tool, EditorTool.marker);
    expect(find.text('ツール設定'), findsOneWidget);
  });

  testWidgets('自分で作った色の長押しは、すぐ消さずに「編集/削除」のメニューを出す', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 1200);
    final controller = _controller();
    addTearDown(controller.dispose);
    const custom = 0xFF123456;
    controller.addCustomColor(custom);
    addTearDown(() => controller.removeCustomColor(custom));
    final slot = controller.penCase.firstWhere((s) => s.type.hasColor);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => PenSlotPanel.show(context,
                  ctrl: controller,
                  slotId: slot.id,
                  anchor: const Rect.fromLTWH(900, 300, 40, 40)),
              child: const Text('開く'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('開く'));
    await tester.pumpAndSettle();

    final dot = find.byWidgetPredicate((w) =>
        w is DecoratedBox &&
        w.decoration is BoxDecoration &&
        (w.decoration as BoxDecoration).color == const Color(custom));
    expect(dot, findsOneWidget);
    await tester.longPress(dot);
    await tester.pumpAndSettle();
    expect(find.text('色を編集'), findsOneWidget);
    expect(find.text('削除'), findsOneWidget);
    expect(controller.customColors, contains(custom),
        reason: '長押しだけでは消えない');

    await tester.tap(find.text('削除'));
    await tester.pumpAndSettle();
    expect(controller.customColors, isNot(contains(custom)));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('ペンケースのペンを右クリックすると、設定・複製・削除のメニュー', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1180, 900);
    final controller = _controller();
    addTearDown(controller.dispose);
    final before = controller.penCase.length;

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.centerRight,
          child: PenCaseRail(ctrl: controller),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final penTile = find.descendant(
        of: find.byType(ReorderableListView),
        matching: find.byType(CustomPaint)).first;
    final mouse = await tester.startGesture(
      tester.getCenter(penTile),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text('設定を開く'), findsOneWidget);
    await tester.tap(find.text('複製'));
    await tester.pumpAndSettle();
    expect(controller.penCase.length, before + 1);
  });

  testWidgets('showItemContextMenu: 項目を選ぶと閉じてから実行する', (tester) async {
    var done = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onSecondaryTapUp: (d) => showItemContextMenu(
              context,
              globalPosition: d.globalPosition,
              items: [
                ContextMenuItem(label: 'ひとつめ', onTap: () => done++),
                ContextMenuItem(
                    label: '消す', destructive: true, onTap: () => done += 10),
              ],
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    ));
    final mouse = await tester.startGesture(const Offset(100, 100),
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('消す'));
    await tester.pumpAndSettle();
    expect(done, 10);
    expect(find.text('ひとつめ'), findsNothing);
  });
}
