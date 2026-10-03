import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/ios_integration_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('study_app/ios_integration_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('共有受信箱DTOを欠損値の既定値を含めて復元する', () {
    final item = SharedInboxItem.tryParse({
      'id': ' item-1 ',
      'batchId': ' batch-1 ',
      'type': 'URL',
      'path': ' file:///tmp/item ',
      'url': ' https://example.com/article ',
      'text': ' 本文 ',
      'name': ' Example ',
      'mimeType': ' text/uri-list ',
      'destinationDocumentId': ' note-1 ',
      'destinationTitle': ' Inbox ',
    });

    expect(item, isNotNull);
    expect(item!.id, 'item-1');
    expect(item.batchId, 'batch-1');
    expect(item.type, SharedInboxItemType.url);
    expect(item.path, 'file:///tmp/item');
    expect(item.url, 'https://example.com/article');
    expect(item.text, '本文');
    expect(item.name, 'Example');
    expect(item.mimeType, 'text/uri-list');
    expect(item.destinationDocumentId, 'note-1');
    expect(item.destinationTitle, 'Inbox');

    final fallback = SharedInboxItem.tryParse({
      'id': 'legacy',
      'type': 'unknown-native-type',
    });
    expect(fallback!.batchId, 'legacy');
    expect(fallback.type, SharedInboxItemType.file);
    expect(SharedInboxItem.tryParse({'type': 'image'}), isNull);
    expect(SharedInboxItem.tryParse('not-a-map'), isNull);
  });

  test('共有項目はIDで重複排除し、成功IDだけをnativeへ完了通知する', () async {
    final methodCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methodCalls.add(call);
      if (call.method == IosIntegrationService.getPendingSharedItemsMethod) {
        return [
          {
            'id': 'shared-1',
            'batchId': 'batch',
            'type': 'image',
            'path': '/tmp/shared.png',
          },
          {
            'id': 'shared-1',
            'batchId': 'batch',
            'type': 'image',
            'path': '/tmp/shared.png',
          },
          {'type': 'text', 'text': 'IDなし'},
        ];
      }
      return null;
    });
    final service = IosIntegrationService(channel: channel);
    addTearDown(service.dispose);
    final emissions = <List<SharedInboxItem>>[];
    final subscription = service.sharedItems.listen(emissions.add);
    addTearDown(subscription.cancel);

    await service.refreshSharedItems();
    await service.refreshSharedItems();

    expect(emissions, hasLength(1));
    expect(emissions.single.map((item) => item.id), ['shared-1']);

    await service.completeSharedItems(['shared-1', 'shared-1']);
    final completion = methodCalls.singleWhere(
      (call) => call.method == IosIntegrationService.completeSharedItemsMethod,
    );
    expect(completion.arguments, {
      'ids': ['shared-1'],
    });

    // nativeから削除できた項目は、将来同じIDで再共有された場合に再処理できる。
    await service.refreshSharedItems();
    await pumpEventQueue();
    expect(emissions, hasLength(2));
  });

  test('cold/warmの同時再取得でもconsume済みQuick Actionを一度だけ流す', () async {
    var pendingAction = 'scan';
    var requestCount = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == IosIntegrationService.getPendingQuickActionMethod) {
        requestCount++;
        final result = pendingAction;
        pendingAction = '';
        return result;
      }
      return null;
    });
    final service = IosIntegrationService(channel: channel);
    addTearDown(service.dispose);
    final actions = <IosQuickAction>[];
    final subscription = service.quickActions.listen(actions.add);
    addTearDown(subscription.cancel);

    await Future.wait([
      service.refreshQuickAction(),
      service.refreshQuickAction(),
    ]);

    expect(requestCount, 2);
    expect(actions, [IosQuickAction.scan]);
    expect(IosQuickAction.tryParse({'action': 'lastNote'}),
        IosQuickAction.lastNote);
    expect(IosQuickAction.tryParse({'action': 'unknown'}), isNull);
  });

  test('Widgetスナップショットの全フィールドを送り、同一内容は再送しない', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    final service = IosIntegrationService(channel: channel);
    addTearDown(service.dispose);
    final snapshot = IosWidgetSnapshot(
      version: 3,
      totalNotes: 4,
      totalPages: 12,
      dueReviews: 7,
      streakDays: 5,
      lastNoteId: 'note-2',
      lastNoteTitle: '物理',
      updatedAt: DateTime.parse('2026-07-19T21:00:00+09:00'),
      recentNotes: const [
        IosRecentNoteSnapshot(
          id: 'note-2',
          title: '物理',
          subject: '理科',
        ),
        IosRecentNoteSnapshot(
          id: 'note-1',
          title: '英単語',
          subject: '英語',
        ),
      ],
    );

    await service.updateWidgetSnapshot(snapshot);
    await service.updateWidgetSnapshot(snapshot);

    expect(calls, hasLength(1));
    expect(
        calls.single.method, IosIntegrationService.updateWidgetSnapshotMethod);
    expect(calls.single.arguments, {
      'version': 3,
      'totalNotes': 4,
      'totalPages': 12,
      'dueReviews': 7,
      'streakDays': 5,
      'lastNoteId': 'note-2',
      'lastNoteTitle': '物理',
      'updatedAt': '2026-07-19T12:00:00.000Z',
      'recentNotes': [
        {'id': 'note-2', 'title': '物理', 'subject': '理科'},
        {'id': 'note-1', 'title': '英単語', 'subject': '英語'},
      ],
    });
  });

  test('Widget更新が失敗した内容は次回に再送する', () async {
    var attempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == IosIntegrationService.updateWidgetSnapshotMethod) {
        attempts++;
        if (attempts == 1) {
          throw PlatformException(code: 'write-failed');
        }
      }
      return null;
    });
    final service = IosIntegrationService(channel: channel);
    addTearDown(service.dispose);
    final snapshot = IosWidgetSnapshot(
      totalNotes: 1,
      totalPages: 1,
      dueReviews: 0,
      streakDays: 0,
      updatedAt: DateTime.utc(2026, 7, 19),
      recentNotes: const [],
    );

    await service.updateWidgetSnapshot(snapshot);
    await service.updateWidgetSnapshot(snapshot);
    await service.updateWidgetSnapshot(snapshot);

    expect(attempts, 2);
  });
}
