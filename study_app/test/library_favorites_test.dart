import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/folder_store.dart';
import 'package:study_app/data/hlc.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/review_done_service.dart';
import 'package:study_app/data/shared_content_import_service.dart';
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
  int saved = 0;

  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(documents);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
  @override
  Uint8List? imageBytes(String key) => thumbnail;
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => thumbnail;
  @override
  Future<void> save(StudyDocument doc) async => saved++;
  @override
  Future<StudyDocument?> editDocument(
    String id,
    FutureOr<void> Function(StudyDocument doc) edit, {
    bool touch = true,
  }) async {
    final doc = documents.firstWhere((d) => d.id == id);
    await edit(doc);
    saved++;
    return doc;
  }
}

StudyDocument _doc(String id, String title, String group,
        {bool favorite = false}) =>
    StudyDocument(
      id: id,
      title: title,
      subject: '',
      group: group,
      favorite: favorite,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 10, 1),
      pages: [
        StudyPage(id: 'p$id', imageKey: 'k$id', imageWidth: 3, imageHeight: 4)
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ノートのお気に入りはJSONに保存され、外すと欄ごと消える', () {
    final doc = _doc('a', 'A', '', favorite: true);
    expect(doc.toJson()['favorite'], true);
    expect(StudyDocument.fromJson(doc.toJson()).favorite, isTrue);
    doc.favorite = false;
    expect(doc.toJson().containsKey('favorite'), isFalse);
    expect(StudyDocument.fromJson(doc.toJson()).favorite, isFalse);
  });

  test('お気に入りはノートの情報として同期される(付けた・外したが他の端末へ届く)', () {
    final base = <String, dynamic>{
      'id': 'd',
      'title': 't',
      'pages': <Object>[],
      'created': '2026-01-01T00:00:00.000Z',
      'updated': '2026-01-01T00:00:00.000Z',
    };
    final withFav = {...base, 'favorite': true};
    final stampedOn = DocCrdt.stamp(withFav, base, Hlc(device: 'a'));
    final merged = DocCrdt.mergeDoc(stampedOn, base);
    expect(merged['favorite'], true);
    // もう一方の端末が、その後に外す。
    final stampedOff = DocCrdt.stamp({...base}, merged, Hlc(device: 'b'));
    final merged2 = DocCrdt.mergeDoc(merged, stampedOff);
    expect(merged2['favorite'], isNot(true), reason: '外したことも届く');
  });

  group('フォルダのお気に入り', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('fav_folders');
      Hive.init(dir.path);
      await Hive.openBox<dynamic>('settings');
      FolderStore.instance.load();
    });
    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('付ける・外す・名前を変えてもついていく・消すと消える', () {
      final s = FolderStore.instance;
      s.create('', '英語');
      s.create('英語', '単語');
      s.setFavorite('英語/単語', true);
      expect(s.isFavorite('英語/単語'), isTrue);
      s.rename('英語', '外国語');
      expect(s.isFavorite('外国語/単語'), isTrue);
      expect(s.isFavorite('英語/単語'), isFalse);
      // 保存して読み直しても残る。
      s.load();
      expect(s.favoritePaths, ['外国語/単語']);
      s.remove('外国語');
      expect(s.favoritePaths, isEmpty);
    });
  });

  group('ライブラリの「お気に入り」', () {
    const channel = MethodChannel('study_app/library_favorites_test');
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
      FolderStore.instance.setFavorite('理科', false);
    });

    testWidgets('サイドメニューの「お気に入り」に、星を付けたノートとフォルダが並ぶ。メニューで付け外しできる',
        (tester) async {
      tester.view.physicalSize = const Size(1180, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final docs = [
        _doc('a', '単語テスト', '英語'),
        _doc('b', '文法プリント', '英語', favorite: true),
        _doc('c', '光合成', '理科'),
      ];
      FolderStore.instance.setFavorite('理科', true);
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

      await tester.tap(find.text('お気に入り').first);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('document-card-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('document-card-a')), findsNothing);
      // お気に入りのノートのカードには、星が付く。
      expect(find.byKey(const ValueKey('favorite-star-b')), findsOneWidget);
      expect(find.descendant(
              of: find.byKey(const ValueKey('favorite-folders')),
              matching: find.text('理科')),
          findsOneWidget);

      // ノートの右クリックメニューから、お気に入りを外す。
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('document-card-b'))),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      await tester.tap(find.text('お気に入りから外す'));
      await tester.pumpAndSettle();
      expect(docs[1].favorite, isFalse);
      expect(repository.saved, 1, reason: '保存される(同期される)');
      expect(find.byKey(const ValueKey('document-card-b')), findsNothing);
      debugDefaultTargetPlatformOverride = null;
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
