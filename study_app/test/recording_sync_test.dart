import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/home_sync_engine.dart';
import 'package:study_app/data/note_recorder.dart';
import 'package:study_app/data/recording_insights.dart';
import 'package:study_app/data/recording_sync.dart';

class _NoLocal implements HomeSyncLocal {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 家のサーバーの代わり。送ったものを覚え、届いたことにできる。
class _FakeEngine extends HomeSyncEngine {
  _FakeEngine() : super(_NoLocal());

  final Map<String, Uint8List> blobs = {};
  final Map<String, Map<String, dynamic>?> kv = {};
  final Map<String, KvHandler> handlers = {};
  final List<Future<void> Function()> after = [];
  bool online = true;

  @override
  bool get enabled => true;

  @override
  void onKv(String prefix, KvHandler handler) => handlers[prefix] = handler;

  @override
  void afterPull(Future<void> Function() callback) => after.add(callback);

  @override
  Future<void> putKv(String key, Map<String, dynamic>? data) async =>
      kv[key] = data;

  @override
  Future<bool> putBlob(String key, Uint8List bytes) async {
    if (!online) return false;
    blobs[key] = bytes;
    return true;
  }

  @override
  Future<void> removeBlob(String key) async => blobs.remove(key);

  @override
  Future<Uint8List?> downloadImage(String key) async => blobs[key];

  Future<void> deliver(String key, Map<String, dynamic>? value,
      {int edited = 0}) async {
    final prefix = handlers.keys.firstWhere(key.startsWith);
    await handlers[prefix]!(key.substring(prefix.length), value,
        {'key': key, 'edited': edited, 'device': 'other'});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _FakeEngine engine;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recsync');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => dir.path);
    engine = _FakeEngine();
  });

  tearDown(() async {
    RecordingSync.instance.detachForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('録音を保存すると、音声と情報を送る。消すと、サーバーからも消す', () async {
    await RecordingSync.instance.attach(engine);
    final saved = await NoteRecorder.addExternal(
      docId: 'doc1',
      bytes: Uint8List.fromList(List.filled(1000, 7)),
      extension: 'm4a',
      title: '授業',
      duration: const Duration(minutes: 3),
    );
    await pumpEventQueue();

    final key = RecordingSync.blobKey(saved);
    expect(engine.blobs[key]?.length, 1000);
    expect(engine.kv['recording:${saved.id}']?['title'], '授業');
    expect(engine.kv['recording:${saved.id}']?['doc'], 'doc1');

    await NoteRecorder.delete(saved);
    await pumpEventQueue();
    expect(engine.kv.containsKey('recording:${saved.id}'), isTrue);
    expect(engine.kv['recording:${saved.id}'], isNull);
    expect(engine.blobs.containsKey(key), isFalse);
  });

  test('つながらなかった録音は、次の受信のあとに送り直す', () async {
    engine.online = false;
    await RecordingSync.instance.attach(engine);
    final saved = await NoteRecorder.addExternal(
      docId: 'doc1',
      bytes: Uint8List.fromList([1, 2, 3]),
      extension: 'm4a',
      title: 'オフライン',
      duration: const Duration(seconds: 3),
    );
    await pumpEventQueue();
    expect(engine.kv['recording:${saved.id}'], isNull);

    engine.online = true;
    for (final callback in engine.after) {
      await callback();
    }
    expect(engine.blobs[RecordingSync.blobKey(saved)], [1, 2, 3]);
    expect(engine.kv['recording:${saved.id}']?['title'], 'オフライン');
  });

  test('他の端末の録音が届き、再生するときに音声を取りに行く。文字起こしも届く', () async {
    await RecordingSync.instance.attach(engine);
    final remote = NoteRecording(
      id: 'r-ipad',
      docId: 'doc1',
      fileName: 'doc1_99.m4a',
      startedAt: DateTime(2026, 10, 3, 9),
      duration: const Duration(minutes: 50),
      pageIndex: 2,
    );
    engine.blobs[RecordingSync.blobKey(remote)] = Uint8List.fromList([9, 9]);

    await engine.deliver('recording:r-ipad', remote.toMap());
    final list = await NoteRecorder.recordings('doc1');
    expect(list.single.id, 'r-ipad');
    expect(list.single.pageIndex, 2);
    expect(await NoteRecorder.hasFile(remote), isFalse, reason: '先にはダウンロードしない');

    final path = await NoteRecorder.ensureLocalFile(remote);
    expect(await File(path).readAsBytes(), [9, 9]);

    final insight = RecordingInsight(
      segments: const [
        TranscriptSegment(
            start: Duration.zero, end: Duration(seconds: 2), text: 'はじめます'),
      ],
      summary: '## 要点',
      transcribedAt: DateTime(2026, 10, 3, 10),
      summarizedAt: DateTime(2026, 10, 3, 10, 1),
    );
    await engine.deliver('recordingInsight:r-ipad', insight.toMap(),
        edited: DateTime(2026, 10, 3, 10, 1).millisecondsSinceEpoch);
    final got = await RecordingInsights.instance.load('r-ipad');
    expect(got.summary, '## 要点');
    expect(got.segments.single.text, 'はじめます');
    // 届いたものを送り返さない。
    expect(engine.kv.containsKey('recordingInsight:r-ipad'), isFalse);

    await engine.deliver('recording:r-ipad', null);
    expect(await NoteRecorder.recordings('doc1'), isEmpty);
    expect(File(path).existsSync(), isFalse);
    expect((await RecordingInsights.instance.load('r-ipad')).hasTranscript,
        isFalse);
  });

  test('前からあった録音と文字起こしも、最初に一度だけ送る', () async {
    final old = await NoteRecorder.addExternal(
      docId: 'doc2',
      bytes: Uint8List.fromList([5]),
      extension: 'm4a',
      title: '前の録音',
      duration: const Duration(seconds: 1),
    );
    await RecordingInsights.instance.putRemote(
      old.id,
      RecordingInsight(
        segments: const [
          TranscriptSegment(
              start: Duration.zero, end: Duration(seconds: 1), text: 'あ'),
        ],
        transcribedAt: DateTime(2026, 10, 1),
      ),
    );

    await RecordingSync.instance.attach(engine);
    await pumpEventQueue();
    expect(engine.blobs[RecordingSync.blobKey(old)], [5]);
    expect(engine.kv['recording:${old.id}']?['title'], '前の録音');
    expect(engine.kv['recordingInsight:${old.id}']?['segments'], isNotEmpty);
  });
}
