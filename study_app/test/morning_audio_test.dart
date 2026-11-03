import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/morning_audio.dart';
import 'package:study_app/widgets/morning_audio_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final audio = MorningAudio.instance;
  final morning = DateTime.now().copyWith(hour: 7, minute: 30);
  final today = AgendaService.dateKey(morning);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('morning_audio');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    audio.info = MorningAudioInfo(
        date: today, key: MorningAudioInfo.keyFor(today), size: 10717247);
  });

  tearDown(() async {
    // 画面テストの中で始まった保存は終わらないことがあるので、閉じるのを長く待たない。
    await Hive.close()
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await dir.delete(recursive: true);
  });

  test('サーバーの kv を読む', () {
    final info = MorningAudioInfo.fromJson({
      'date': '2026-10-28',
      'key': 'morning-audio/2026-10-28.m4a',
      'title': '10/28の連絡',
      'size': 10717247,
      'history': ['2026-10-27', '2026-10-28'],
    })!;
    expect(info.date, '2026-10-28');
    expect(info.history, ['2026-10-27', '2026-10-28']);
    expect(MorningAudioInfo.fromJson({'date': '2026-10-28'}), isNull);
  });

  test('朝の今日の音声なら提案する。昼以降・前の日の音声なら出さない', () {
    expect(audio.shouldPrompt(morning), isTrue);
    expect(audio.shouldPrompt(morning.copyWith(hour: 3)), isFalse);
    expect(audio.shouldPrompt(morning.copyWith(hour: 12)), isFalse);
    audio.info = const MorningAudioInfo(
        date: '2000-01-01', key: 'morning-audio/2000-01-01.m4a');
    expect(audio.shouldPrompt(morning), isFalse);
  });

  test('「あとで」は3回まで、「聞く」「今日はいい」はその日は出さない', () async {
    for (var i = 0; i < MorningAudio.maxPrompts; i++) {
      expect(audio.shouldPrompt(morning), isTrue);
      await audio.markShown();
    }
    expect(audio.shouldPrompt(morning), isFalse);

    await Hive.box<dynamic>('settings').delete('morningAudioPrompt');
    await audio.markShown();
    await audio.choose('skip');
    expect(audio.shouldPrompt(morning), isFalse);

    // 前の日に選んだものは、今日には効かない。
    await Hive.box<dynamic>('settings').put('morningAudioPrompt',
        {'date': '2000-01-01', 'shown': 3, 'choice': 'skip'});
    expect(audio.shouldPrompt(morning), isTrue);
  });

  test('選べる日付は新しい順', () {
    audio.info = MorningAudioInfo(
        date: '2026-10-28',
        key: 'k',
        history: const ['2026-10-26', '2026-10-28', '2026-10-27']);
    expect(audio.dates, ['2026-10-28', '2026-10-27', '2026-10-26']);
  });

  testWidgets('提案のダイアログ:長さの目安(256kbps)を出し、「今日はいい」を覚える', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showMorningAudioPrompt(context, null),
          child: const Text('open'),
        ),
      ),
    ));
    // Hive の保存は本物の時間で進める(画面テストの時間の中では終わらない)。
    await tester.tap(find.text('open'));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.textContaining('約6分'), findsOneWidget);
    await tester.tap(find.text('今日はいい'));
    await tester.pumpAndSettle();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    final p = Hive.box<dynamic>('settings').get('morningAudioPrompt') as Map;
    expect(p['choice'], 'skip');
    expect(p['shown'], 1);
  });
}
