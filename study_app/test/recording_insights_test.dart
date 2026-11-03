import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/note_recorder.dart';
import 'package:study_app/data/recording_insights.dart';

/// 録音ファイルが手元にある状態にする(中身は使わない)。
Future<void> _touch(Directory dir, String name) async {
  final folder = Directory('${dir.path}/recordings');
  await folder.create(recursive: true);
  await File('${folder.path}/$name').writeAsBytes(const [0]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('文字起こしを「[時刻] 内容」の形にしてAIへ渡す', () {
    final insight = RecordingInsight.fromMap({
      'segments': [
        {'s': 5000, 'e': 9000, 't': '今日は光合成をやります。'},
        {'s': 65000, 'e': 70000, 't': 'ここはテストに出ます。'},
        {'s': 3725000, 'e': 3730000, 't': '  '},
        'こわれたデータ',
      ],
      'summary': '## 要点',
      'transcribedAt': 1,
    });
    expect(insight.segments.length, 2, reason: '空や壊れた行は捨てる');
    expect(insight.timedText, '[00:05] 今日は光合成をやります。\n[01:05] ここはテストに出ます。');
    expect(insight.plainText, '今日は光合成をやります。\nここはテストに出ます。');
    expect(insight.hasTranscript, isTrue);
    expect(insight.hasSummary, isTrue);
    expect(
        RecordingInsight.clock(
            const Duration(hours: 1, minutes: 2, seconds: 5)),
        '1:02:05');

    final back = RecordingInsight.fromMap(insight.toMap());
    expect(back.segments.last.start, const Duration(seconds: 65));
    expect(back.summary, '## 要点');
  });

  test('長いまとまりを文に分け、時刻を文字数で割り振る', () {
    final split = splitIntoSentences(const [
      TranscriptSegment(
        start: Duration(seconds: 10),
        end: Duration(seconds: 25),
        text: 'ああああ。いいいい？うううう！',
      ),
      TranscriptSegment(
          start: Duration(seconds: 25),
          end: Duration(seconds: 27),
          text: '一文だけ'),
    ]);
    expect(split.map((s) => s.text), ['ああああ。', 'いいいい？', 'うううう！', '一文だけ']);
    expect([for (final s in split) s.start.inSeconds], [10, 15, 20, 25]);
    expect(split[2].end, const Duration(seconds: 25));
  });

  test('要約のMarkdownを、ページに書ける文章にする', () {
    expect(
      plainFromMarkdown('## 要点\n- **光合成**は葉緑体で行う\n  * 二酸化炭素を使う\n普通の文'),
      '【要点】\n・光合成は葉緑体で行う\n  ・二酸化炭素を使う\n普通の文',
    );
  });

  group('端末での文字起こし', () {
    late Directory dir;
    const speech = MethodChannel('study_app/speech');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('insights');
      Hive.init(dir.path);
      await Hive.openBox<dynamic>('settings');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (_) async => dir.path);
    });

    tearDown(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(speech, null);
      messenger.setMockMethodCallHandler(pathProvider, null);
      await RecordingInsights.instance.delete('r1');
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('ネイティブの結果を保存し、録音ファイルのパスを渡す', () async {
      MethodCall? received;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(speech, (call) async {
        received = call;
        return {
          'engine': 'speechAnalyzer',
          'segments': [
            {'start': 0, 'end': 2400, 'text': 'はじめます'},
            {'start': 2400, 'end': 5000, 'text': '教科書の32ページ'},
          ],
        };
      });
      final recording = NoteRecording(
        id: 'r1',
        docId: 'd',
        fileName: 'd_1.m4a',
        startedAt: DateTime(2026, 10, 3),
        duration: const Duration(seconds: 5),
        pageIndex: 0,
      );
      final insights = RecordingInsights.instance;

      await _touch(dir, 'd_1.m4a');
      await insights.transcribe(recording);

      expect(received?.method, 'transcribe');
      final args = received!.arguments as Map;
      expect(args['id'], 'r1');
      expect(args['locale'], 'ja-JP');
      expect(args['path'], endsWith('recordings/d_1.m4a'));
      final saved = await insights.load('r1');
      expect(saved.segments.map((s) => s.text), ['はじめます', '教科書の32ページ']);
      expect(saved.segments.last.start, const Duration(milliseconds: 2400));
      expect(insights.errorOf('r1'), isNull);
      expect(insights.stageOf('r1'), InsightStage.idle);
    });

    test('ネイティブが失敗したら、その理由を見せる', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(speech, (call) async {
        throw PlatformException(
            code: 'transcribe_failed', message: '音声認識が許可されていません');
      });
      final recording = NoteRecording(
        id: 'r1',
        docId: 'd',
        fileName: 'd_2.m4a',
        startedAt: DateTime(2026, 10, 3),
        duration: const Duration(seconds: 5),
        pageIndex: 0,
      );
      await _touch(dir, 'd_2.m4a');
      await RecordingInsights.instance.transcribe(recording);
      expect(RecordingInsights.instance.errorOf('r1'), '音声認識が許可されていません');
      expect(
          (await RecordingInsights.instance.load('r1')).hasTranscript, isFalse);
    });
  });

  test('文字起こしのSwiftは、iOSとmacOSで同じものを使う', () {
    final ios =
        File('ios/Runner/SpeechTranscriptionBridge.swift').readAsStringSync();
    final mac =
        File('macos/Runner/SpeechTranscriptionBridge.swift').readAsStringSync();
    expect(mac, ios);
  });
}
