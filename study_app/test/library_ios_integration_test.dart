import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:provider/provider.dart';
import 'package:study_app/data/ios_integration_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/shared_content_import_service.dart';
import 'package:study_app/data/review_done_service.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/library_screen.dart';
import 'package:study_app/state/library_provider.dart';

class _LibraryRepository extends StudyRepository {
  _LibraryRepository(this.documents)
      : thumbnail = Uint8List.fromList(
          image.encodePng(image.Image(width: 3, height: 2)),
        );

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
}

class _RecordingSharedImporter extends SharedContentImportService {
  _RecordingSharedImporter({required super.repository});

  final List<List<SharedInboxItem>> batches = [];
  final List<StudyDocument?> destinations = [];
  final Completer<void> firstImport = Completer<void>();

  @override
  Future<SharedContentImportResult> importBatch(
    List<SharedInboxItem> items, {
    StudyDocument? destination,
  }) async {
    batches.add(List.of(items));
    destinations.add(destination);
    if (!firstImport.isCompleted) firstImport.complete();
    return SharedContentImportResult(
      document: destination,
      completedItemIds: [for (final item in items) item.id],
      addedPageCount: items.length,
    );
  }
}

StudyPage _page(String id, {List<Sticker>? stickers}) => StudyPage(
      id: id,
      imageKey: 'image-$id',
      imageWidth: 3,
      imageHeight: 2,
      stickers: stickers,
    );

StudyDocument _document({
  required String id,
  required String title,
  required String subject,
  required DateTime updatedAt,
  required List<StudyPage> pages,
}) =>
    StudyDocument(
      id: id,
      title: title,
      subject: subject,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: updatedAt,
      pages: pages,
    );

Future<void> _pumpLibrary(
  WidgetTester tester, {
  required StudyRepository repository,
  required LibraryProvider library,
  required ReviewDoneService reviewDone,
  required IosIntegrationService integration,
  required SharedContentImportService sharedImporter,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repository),
        ChangeNotifierProvider<LibraryProvider>.value(value: library),
        ChangeNotifierProvider<ReviewDoneService>.value(value: reviewDone),
        Provider<IosIntegrationService>.value(value: integration),
        Provider<SharedContentImportService>.value(value: sharedImporter),
      ],
      child: const MaterialApp(home: LibraryScreen()),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('条件が成立しませんでした', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('study_app/library_ios_integration_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('一覧・復習期限からWidgetスナップショットを構築する', (tester) async {
    final due = Sticker(
      id: 'due',
      rect: const Rect.fromLTWH(0, 0, 10, 10),
      color: 0xFFFFFF00,
      nextReviewAt: DateTime.utc(2000),
    );
    final notDue = Sticker(
      id: 'not-due',
      rect: const Rect.fromLTWH(0, 0, 10, 10),
      color: 0xFFFFFF00,
      nextReviewAt: DateTime.utc(2999),
    );
    final recent = _document(
      id: 'recent',
      title: '物理',
      subject: '理科',
      updatedAt: DateTime.utc(2026, 7, 19, 12),
      pages: [
        _page('recent-1', stickers: [due, notDue]),
        _page('recent-2'),
      ],
    );
    final older = _document(
      id: 'older',
      title: '英単語',
      subject: '英語',
      updatedAt: DateTime.utc(2026, 7, 18, 8),
      pages: [_page('older-1')],
    );
    final repository = _LibraryRepository([recent, older]);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    final importer = _RecordingSharedImporter(repository: repository);
    final snapshots = <Map<String, dynamic>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case IosIntegrationService.getPendingSharedItemsMethod:
          return const [];
        case IosIntegrationService.getPendingQuickActionMethod:
          return null;
        case IosIntegrationService.updateWidgetSnapshotMethod:
          snapshots.add(Map<String, dynamic>.from(call.arguments as Map));
      }
      return null;
    });
    integration.initialize();
    addTearDown(integration.dispose);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);

    await _pumpLibrary(
      tester,
      repository: repository,
      library: library,
      reviewDone: reviewDone,
      integration: integration,
      sharedImporter: importer,
    );
    await tester.runAsync(
      () => _waitUntil(
        () => snapshots.any((snapshot) => snapshot['totalNotes'] == 2),
      ),
    );

    final snapshot = Map<String, dynamic>.of(
        snapshots.lastWhere((value) => value['totalNotes'] == 2));
    // 勉強時間はウィジェットに出さない。
    expect(snapshot.containsKey('study'), isFalse);
    expect(snapshot.containsKey('streakDays'), isFalse);
    expect(snapshot, {
      'version': 1,
      'totalNotes': 2,
      'totalPages': 3,
      'dueReviews': 1,
      'lastNoteId': 'recent',
      'lastNoteTitle': '物理',
      'updatedAt': '2026-07-19T12:00:00.000Z',
      'recentNotes': [
        {'id': 'recent', 'title': '物理', 'subject': '理科'},
        {'id': 'older', 'title': '英単語', 'subject': '英語'},
      ],
    });
    final exception = tester.takeException();
    debugDefaultTargetPlatformOverride = null;
    expect(exception, isNull);
  });

  testWidgets('共有イベントを指定先付きで取り込み、成功IDだけをnativeへ完了通知する', (tester) async {
    final destination = _document(
      id: 'destination',
      title: '共有先',
      subject: '',
      updatedAt: DateTime.utc(2026, 7, 19),
      pages: const [],
    );
    final repository = _LibraryRepository([destination]);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    final importer = _RecordingSharedImporter(repository: repository);
    final completions = <Map<String, dynamic>>[];
    var firstInboxRead = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case IosIntegrationService.getPendingSharedItemsMethod:
          if (!firstInboxRead) return const [];
          firstInboxRead = false;
          return const [
            {
              'id': 'shared-1',
              'batchId': 'batch-1',
              'type': 'text',
              'text': '共有本文',
              'destinationDocumentId': 'destination',
            },
          ];
        case IosIntegrationService.getPendingQuickActionMethod:
          return null;
        case IosIntegrationService.completeSharedItemsMethod:
          completions.add(Map<String, dynamic>.from(call.arguments as Map));
        case IosIntegrationService.updateWidgetSnapshotMethod:
          return null;
      }
      return null;
    });
    integration.initialize();
    addTearDown(integration.dispose);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);

    await _pumpLibrary(
      tester,
      repository: repository,
      library: library,
      reviewDone: reviewDone,
      integration: integration,
      sharedImporter: importer,
    );
    await tester.runAsync(() async {
      await importer.firstImport.future.timeout(const Duration(seconds: 5));
      await _waitUntil(() => completions.isNotEmpty);
    });
    await tester.pump();

    expect(importer.batches, hasLength(1));
    expect(importer.batches.single.map((item) => item.id), ['shared-1']);
    expect(importer.destinations.single, same(destination));
    expect(completions, [
      {
        'ids': ['shared-1'],
      },
    ]);
    expect(find.text('「共有先」に1ページ追加しました'), findsOneWidget);
    final exception = tester.takeException();
    debugDefaultTargetPlatformOverride = null;
    expect(exception, isNull);
  });

  testWidgets('同じQuick Actionの連続通知は2秒以内なら一度だけ実行する', (tester) async {
    final repository = _LibraryRepository(const []);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    final importer = _RecordingSharedImporter(repository: repository);
    var returnLastNote = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case IosIntegrationService.getPendingSharedItemsMethod:
          return const [];
        case IosIntegrationService.getPendingQuickActionMethod:
          return returnLastNote ? 'lastNote' : null;
        case IosIntegrationService.updateWidgetSnapshotMethod:
          return null;
      }
      return null;
    });
    integration.initialize();
    addTearDown(integration.dispose);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);

    await _pumpLibrary(
      tester,
      repository: repository,
      library: library,
      reviewDone: reviewDone,
      integration: integration,
      sharedImporter: importer,
    );
    returnLastNote = true;
    await integration.refreshQuickAction();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('まだノートがありません'), findsOneWidget);
    final firstSnackBar = tester.widget<SnackBar>(find.byType(SnackBar));

    await integration.refreshQuickAction();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final currentSnackBar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(currentSnackBar, same(firstSnackBar));
    final exception = tester.takeException();
    debugDefaultTargetPlatformOverride = null;
    expect(exception, isNull);
  });

  testWidgets('Share Extensionから前面復帰したらpendingを再取得する', (tester) async {
    final repository = _LibraryRepository(const []);
    final library = LibraryProvider(repository);
    final reviewDone = ReviewDoneService();
    final integration = IosIntegrationService(channel: channel);
    final importer = _RecordingSharedImporter(repository: repository);
    var inboxReads = 0;
    var quickActionReads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case IosIntegrationService.getPendingSharedItemsMethod:
          inboxReads++;
          return const [];
        case IosIntegrationService.getPendingQuickActionMethod:
          quickActionReads++;
          return null;
        case IosIntegrationService.updateWidgetSnapshotMethod:
          return null;
      }
      return null;
    });
    integration.initialize();
    addTearDown(integration.dispose);
    addTearDown(library.dispose);
    addTearDown(reviewDone.dispose);

    await _pumpLibrary(
      tester,
      repository: repository,
      library: library,
      reviewDone: reviewDone,
      integration: integration,
      sharedImporter: importer,
    );
    await tester.runAsync(
      () => _waitUntil(() => inboxReads > 0 && quickActionReads > 0),
    );
    final initialInboxReads = inboxReads;
    final initialQuickActionReads = quickActionReads;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.runAsync(
      () => _waitUntil(
        () =>
            inboxReads > initialInboxReads &&
            quickActionReads > initialQuickActionReads,
      ),
    );

    final exception = tester.takeException();
    debugDefaultTargetPlatformOverride = null;
    expect(exception, isNull);
  });
}
