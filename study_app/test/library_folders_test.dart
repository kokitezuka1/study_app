import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/folder_store.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/shared_content_import_service.dart';
import 'package:study_app/data/review_done_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/state/library_provider.dart';

class _Repository extends StudyRepository {
  _Repository(this.documents)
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

StudyDocument _doc(String id, String title, String group) => StudyDocument(
      id: id,
      title: title,
      subject: '',
      group: group,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 10, 1),
      pages: [
        StudyPage(id: 'p$id', imageKey: 'k$id', imageWidth: 3, imageHeight: 4)
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('study_app/library_folders_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == IosIntegrationService.getPendingSharedItemsMethod) {
        return const [];
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('フォルダを開き、ノートをドラッグしてフォルダへ移す', (tester) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final docs = [
      _doc('a', '単語テスト 10/2', '英語'),
      _doc('b', '文法プリント', '英語/文法'),
      _doc('c', '光合成', '理科'),
      _doc('d', 'メモ', ''),
    ];
    final repository = _Repository(docs);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);
    addTearDown(integration.dispose);
    final key = GlobalKey();

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        ChangeNotifierProvider<LibraryProvider>.value(value: library),
        ChangeNotifierProvider<ReviewDoneService>.value(value: reviewDone),
        Provider<IosIntegrationService>.value(value: integration),
        Provider<SharedContentImportService>.value(
            value: SharedContentImportService(repository: repository)),
      ],
      child: RepaintBoundary(
          key: key, child: const MaterialApp(home: LibraryScreen())),
    ));
    await tester.pump();
    await tester.pump();

    // いちばん上: フォルダ「英語」「理科」と、フォルダなしのノート「メモ」。
    expect(find.byKey(const ValueKey('folder-card-英語')), findsOneWidget);
    expect(find.byKey(const ValueKey('folder-card-理科')), findsOneWidget);
    expect(find.byKey(const ValueKey('folder-card-英語/文法')), findsNothing);
    expect(find.byKey(const ValueKey('document-card-d')), findsOneWidget);
    // 「すべて」は、フォルダの中のノートも含めた全部(フォルダなしだけは「未分類」)。
    expect(find.byKey(const ValueKey('document-card-a')), findsOneWidget);

    if (Platform.environment['RENDER_LIBRARY'] != null) {
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await boundary.toImage();
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        File(Platform.environment['RENDER_LIBRARY']!)
            .writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    // 「メモ」を長押しして「理科」へドラッグすると、移る。
    final from =
        tester.getCenter(find.byKey(const ValueKey('document-card-d')));
    final to = tester.getCenter(find.byKey(const ValueKey('folder-card-理科')));
    final gesture = await tester.startGesture(from);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.moveTo(from + const Offset(10, -10));
    await tester.pump();
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(docs[3].group, '理科');

    // 「英語」を開くと、中のフォルダ「文法」とノートが出る。
    await tester.tap(find.byKey(const ValueKey('folder-card-英語')));
    await tester.pump();
    expect(find.byKey(const ValueKey('folder-card-英語/文法')), findsOneWidget);
    expect(find.byKey(const ValueKey('document-card-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('document-card-c')), findsNothing);

    // 戻る。
    await tester.tap(find.widgetWithText(TextButton, 'すべて'));
    await tester.pump();
    expect(find.byKey(const ValueKey('folder-card-英語')), findsOneWidget);

    // サイドメニューの「ゴミ箱」へドラッグすると、ゴミ箱に入る。
    expect(docs[3].group, '理科');
    await tester.tap(find.byKey(const ValueKey('folder-card-理科')));
    await tester.pump();
    final memo =
        tester.getCenter(find.byKey(const ValueKey('document-card-d')));
    final trashRow = tester.getCenter(find.text('ゴミ箱').first);
    final drag = await tester.startGesture(memo);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await drag.moveTo(memo + const Offset(10, 0));
    await tester.pump();
    await drag.moveTo(trashRow);
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(docs[3].trashed, isTrue);
    expect(library.trash.single.id, 'd');

    // ゴミ箱を開くと入っていて、押すと元に戻せる。
    await tester.tap(find.text('ゴミ箱').first);
    await tester.pump();
    expect(find.text('ゴミ箱を空にする'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(LibraryScreen)))
        .hideCurrentSnackBar();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('document-card-d')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('元に戻す').last);
    await tester.pumpAndSettle();
    expect(docs[3].trashed, isFalse);
    FolderStore.instance.load();
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('並び替えと、複数選択でまとめてフォルダへ移す', (tester) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    StudyDocument dated(String id, String title, int day) => StudyDocument(
          id: id,
          title: title,
          subject: '',
          createdAt: DateTime.utc(2026, 9, day),
          updatedAt: DateTime.utc(2026, 9, day),
          pages: [
            StudyPage(
                id: 'p$id', imageKey: 'k$id', imageWidth: 3, imageHeight: 4)
          ],
        );
    final docs = [
      dated('b', 'Bノート', 3),
      dated('a', 'Aノート', 1),
      dated('c', 'Cノート', 2),
    ];
    final repository = _Repository(docs);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);
    addTearDown(integration.dispose);
    FolderStore.instance.create('', '英語');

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

    List<String> order() {
      final cards = ['a', 'b', 'c']
          .map((id) => (
                id,
                tester.getTopLeft(find.byKey(ValueKey('document-card-$id')))
              ))
          .toList()
        ..sort((x, y) => x.$2.dx.compareTo(y.$2.dx));
      return [for (final c in cards) c.$1];
    }

    expect(order(), ['b', 'c', 'a'], reason: '最初は更新日の新しい順');
    await tester.tap(find.byTooltip('並び替え'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('名前順'));
    await tester.pumpAndSettle();
    expect(order(), ['a', 'b', 'c']);

    // 選択して、まとめて「英語」へ移す。
    await tester.tap(find.byTooltip('選択'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('select-a')));
    await tester.tap(find.byKey(const ValueKey('select-c')));
    await tester.pump();
    expect(find.text('2件を選択中'), findsOneWidget);
    await tester.tap(find.text('フォルダに移動'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '英語'));
    await tester.pumpAndSettle();
    expect(docs.map((d) => '${d.id}:${d.group}'), ['b:', 'a:英語', 'c:英語']);
    expect(find.text('2件を選択中'), findsNothing, reason: '移したら選択を終える');

    // 選択して、まとめてゴミ箱へ。
    await tester.tap(find.byTooltip('選択'));
    await tester.pump();
    await tester.tap(find.text('すべて選択'));
    await tester.pump();
    await tester.tap(find.text('ゴミ箱に入れる'));
    await tester.pumpAndSettle();
    expect(docs.firstWhere((d) => d.id == 'b').trashed, isTrue);
    FolderStore.instance.remove('英語');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('700ptからサイドメニューが出て「学習」「ライブラリ」に分かれ、戻る操作でフォルダを一つ上がる',
      (tester) async {
    tester.view.physicalSize = const Size(760, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final docs = [_doc('a', '単語', '英語/文法'), _doc('b', 'メモ', '')];
    final repository = _Repository(docs);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);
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
    expect(find.text('学習'), findsOneWidget);
    expect(find.text('ライブラリ'), findsOneWidget);
    // 「すべて」は、フォルダの中も含めた全部。
    expect(find.byKey(const ValueKey('document-card-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('document-card-b')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('folder-card-英語')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('folder-card-英語/文法')));
    await tester.pump();
    expect(find.byKey(const ValueKey('folder-breadcrumb')), findsOneWidget);
    // 戻る操作で、一つ上のフォルダ → すべて、の順に上がる。
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const ValueKey('folder-card-英語/文法')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const ValueKey('folder-breadcrumb')), findsNothing);
    FolderStore.instance.remove('英語');
    debugDefaultTargetPlatformOverride = null;
  });
}
