import 'dart:typed_data';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/app_boxes.dart';
import 'package:study_app/data/app_windows.dart';
import 'package:study_app/data/flashcards.dart';
import 'package:study_app/data/fsrs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('study_app/windows');
  const codec = StandardMessageCodec();

  Object? decode(Object? bytes) => bytes is Uint8List
      ? AppWindows.fromWire(codec.decodeMessage(ByteData.sublistView(bytes)))
      : null;
  Uint8List? encode(Object? value) {
    final data = codec.encodeMessage(AppWindows.toWire(value));
    return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  tearDown(() {
    AppWindows.isHost = true;
    AppWindows.supported = false;
    AppBoxes.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('日時や入れ子の値もウィンドウ間で送れる', () {
    final value = {
      'at': DateTime.utc(2026, 10, 6, 9, 30),
      'pages': [
        {
          'id': 'p1',
          'points': Float64List.fromList([1, 2.5])
        },
      ],
      'bytes': Uint8List.fromList([1, 2, 3]),
      7: null,
    };
    final back = AppWindows.fromWire(
            codec.decodeMessage(codec.encodeMessage(AppWindows.toWire(value))))
        as Map;
    expect(back['at'], DateTime.utc(2026, 10, 6, 9, 30));
    expect((back['pages'] as List).single['points'], [1, 2.5]);
    expect(back['bytes'], [1, 2, 3]);
    expect(back.containsKey(7), isTrue);
  });

  test('ホスト以外のウィンドウは、ホストを通して読み書きする', () async {
    final host = <String, Map<dynamic, dynamic>>{
      'settings': {'theme': 'dark'},
      'images': {
        'img1': Uint8List.fromList([9, 9])
      },
    };
    final requests = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'toHost');
      final request = decode(call.arguments) as Map;
      requests.add(request);
      final box = host[request['box']]!;
      switch (request['op']) {
        case 'open':
          return encode({
            'keys': box.keys.toList(),
            if (request['box'] != 'images') 'values': box,
          });
        case 'get':
          return encode({'value': box[request['key']]});
        case 'put':
          box[request['key']] = request['value'];
          return null;
        case 'delete':
          box.remove(request['key']);
          return null;
      }
      return null;
    });
    AppWindows.isHost = false;
    AppWindows.supported = true;
    AppWindows.windowId = 2;
    AppWindows.listenForTest();
    AppBoxes.start();

    final settings = await AppBoxes.open('settings');
    expect(settings, isA<MirrorBox>());
    expect(AppBoxes.maybe('settings'), same(settings));
    expect(settings.get('theme'), 'dark');

    final events = <Object?>[];
    settings.watch().listen((e) => events.add(e.key));
    await settings.put('tabs', ['a', 'b']);
    expect(host['settings']!['tabs'], ['a', 'b']);
    expect(settings.get('tabs'), ['a', 'b']);

    // ほかのウィンドウ(ホスト)の変更が届く。自分が送った変更は無視する。
    final external = <Object?>[];
    final sub = AppBoxes.externalChanges.listen((c) => external.add(c.$2));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'study_app/windows',
      const StandardMethodCodec().encodeMethodCall(MethodCall(
          'changed',
          encode({
            'box': 'settings',
            'key': 'theme',
            'value': 'light',
            'deleted': false,
            'origin': 0
          }))),
      (_) {},
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'study_app/windows',
      const StandardMethodCodec().encodeMethodCall(MethodCall(
          'changed',
          encode({
            'box': 'settings',
            'key': 'tabs',
            'value': ['x'],
            'deleted': false,
            'origin': 2
          }))),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(settings.get('theme'), 'light');
    expect(settings.get('tabs'), ['a', 'b']);
    expect(external, ['theme']);
    expect(events, ['tabs', 'theme']);
    await sub.cancel();

    // 画像は中身を写さず、使うときに取りに行く。
    final images = await AppBoxes.open('images') as MirrorBox;
    expect(images.containsKey('img1'), isTrue);
    expect(images.get('img1'), isNull);
    expect(await images.ensure('img1'), [9, 9]);
    expect(images.get('img1'), [9, 9]);
    expect(requests.where((r) => r['op'] == 'get'), hasLength(1));
  });

  test('ホストは頼まれた書き込みを保存し、ほかのウィンドウに知らせる', () async {
    final dir = await Directory.systemTemp.createTemp('app_windows_test');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    final broadcasts = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'broadcast')
        broadcasts.add(decode(call.arguments) as Map);
      return null;
    });
    AppWindows.isHost = true;
    AppWindows.supported = true;
    AppWindows.otherWindows = 1;
    AppWindows.listenForTest();
    AppBoxes.start();
    final docs = await AppBoxes.open('documents');
    expect(docs, isNot(isA<MirrorBox>()));

    final external = <Object?>[];
    final sub = AppBoxes.externalChanges.listen((c) => external.add(c.$2));
    Object? reply;
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'study_app/windows',
      const StandardMethodCodec().encodeMethodCall(MethodCall('request', {
        'from': 2,
        'payload': encode({
          'op': 'put',
          'box': 'documents',
          'key': 'n1',
          'value': {'title': 'A'},
        }),
      })),
      (data) => reply = data,
    );
    await docs.put('n2', {'title': 'B'});
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(reply, isNotNull);
    expect(docs.get('n1'), {'title': 'A'});
    expect(external, ['n1']);
    expect(broadcasts, [
      {
        'box': 'documents',
        'key': 'n1',
        'deleted': false,
        'value': {'title': 'A'},
        'origin': 2
      },
      {
        'box': 'documents',
        'key': 'n2',
        'deleted': false,
        'value': {'title': 'B'},
        'origin': 0
      },
    ]);
    await sub.cancel();
  });

  test('ほかのウィンドウで答えたカードを読み直し、こちらの答えと合わせる', () async {
    final dir = await Directory.systemTemp.createTemp('app_windows_cards');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
    AppWindows.isHost = true;
    AppWindows.supported = true;
    AppWindows.otherWindows = 1;
    AppWindows.listenForTest();
    AppBoxes.start();
    final store = FlashcardStore.instance;
    await store.debugReset();
    await store.load();
    // こちら(ホスト)で1枚答える。
    store.answer('vintage', 'vintage:1', ReviewGrade.good);
    final mine = store.stateOf('vintage', 'vintage:1');

    // ほかのウィンドウが、同じ端末の覚え具合として別のカードを書いた。
    final later = DateTime.now().millisecondsSinceEpoch + 1000;
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'study_app/windows',
      const StandardMethodCodec().encodeMethodCall(MethodCall('request', {
        'from': 2,
        'payload': encode({
          'op': 'put',
          'box': 'flashcards',
          'key': 'progress:vintage:local',
          'value':
              '{"cards":{"vintage:2":{"st":3.0,"df":5.0,"ph":2,"due":$later,"last":$later,"t":$later,"n":1,"w":0}}}',
        }),
      })),
      (_) {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(store.stateOf('vintage', 'vintage:2').isNew, isFalse,
        reason: 'ほかのウィンドウで答えたカード');
    expect(store.stateOf('vintage', 'vintage:1').touched, mine.touched,
        reason: 'こちらで答えたカードは消えない');
    await store.debugReset();
  });
}
