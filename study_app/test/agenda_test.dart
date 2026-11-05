import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/data/study_log.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/agenda_screen.dart';
import 'package:study_app/state/library_provider.dart';

const _sample = {
  'date': '2026-10-05',
  'summary': '提出物と小テストを落とさない。',
  'blocks': [
    {
      'id': 'b1',
      'slot': '朝(登校前)',
      'start': '06:30',
      'end': '07:20',
      'kind': 'morning',
      'items': [
        {
          'id': 'b1-1',
          'subject': '英語',
          'task': 'ターゲット1151-1250を赤シートで一周',
          'minutes': 25,
          'reason': '5限の小テスト',
          'due': '2026-10-05',
          'note_id': '',
          'assignment_id': '',
        },
      ],
    },
    {
      'slot': '3限 世界史(内職)',
      'kind': 'class',
      'items': [
        {
          'subject': '世界史',
          'task': '問題ノートを解く',
          'minutes': 45,
          'assignment_id': '2026-10-05_agenda_1',
          'problems': {'material': 'ウィニングコンパス', 'range': '中間範囲'},
        },
      ],
    },
  ],
  'deadlines': [
    {'date': '2026-10-05', 'title': '英CⅡ小テスト', 'subject': '英語'},
  ],
  'untilTest': {
    'title': 'GE中間Pテスト',
    'date': '2026-10-16',
    'days': [
      {'date': '2026-10-06', 'focus': 'Vintage p.250-257'},
    ],
  },
  'generatedAt': '2026-10-05T06:52:00+09:00',
  'source': 'morning',
};

class _Repository extends StudyRepository {
  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(const []);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agenda');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
  });

  tearDown(() async {
    // 画面テストの中で始まった保存は、テストの時間の中に閉じ込められて終わらない。
    // 閉じるのを長く待たない。
    await Hive.close()
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await dir.delete(recursive: true);
  });

  test('サーバーの予定を読む(足りないIDは補う)', () {
    final a = Agenda.fromJson(Map<String, dynamic>.from(_sample))!;
    expect(a.blocks.length, 2);
    expect(a.blocks.first.timeText, '06:30〜07:20');
    expect(a.blocks[1].id, 'b2');
    expect(a.blocks[1].items.single.id, 'b2-1');
    expect(a.blocks[1].items.single.assignmentId, '2026-10-05_agenda_1');
    expect(a.blocks[1].items.single.material, 'ウィニングコンパス');
    expect(a.items.length, 2);
    expect(a.deadlines.single.$2, '英CⅡ小テスト');
    expect(a.untilDays.single.$2, 'Vintage p.250-257');
    expect(Agenda.fromJson({'summary': 'blocksなし'}), isNull);
  });

  testWidgets('予定を時間帯ごとに出し、押すとチェックできる', (tester) async {
    final service = AgendaService.instance;
    final today = AgendaService.today;
    await tester.runAsync(() => Hive.box<dynamic>('settings').put(
        'agenda:$today',
        '{"blocks":${_jsonBlocks()},"summary":"提出物と小テストを落とさない。"}'));
    final repo = _Repository();
    final library = LibraryProvider(repo);
    addTearDown(library.dispose);

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StudyRepository>.value(value: repo),
        ChangeNotifierProvider<LibraryProvider>.value(value: library),
      ],
      child: const MaterialApp(home: AgendaScreen()),
    ));
    await tester.pump();

    expect(find.text('朝(登校前)'), findsOneWidget);
    expect(find.text('3限 世界史(内職)'), findsOneWidget);
    expect(find.text(' / 2 完了'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('問題'), findsOneWidget, reason: '問題ノートを開くボタン');

    await tester.tap(find.byKey(const ValueKey('agenda-item-b1-1')));
    await tester.pump();
    expect(service.isChecked(today, 'b1-1'), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1'), findsOneWidget);
    expect(find.text('25 / 70 分'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  test('ノートを開いている時間は数えず、過去のnotesの記録も合計から外す', () async {
    final log = StudyLog.instance;
    final doc = StudyDocument(
      id: 'n1',
      title: '英単語',
      subject: '英語',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    log.open(doc);
    log.activity();
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    log.close(doc);
    expect(log.secondsOn(DateTime.now()), 0);
    expect(log.todayMinutesBySubject(), isEmpty);
    final raw =
        Hive.box<dynamic>('settings').get('studyLog:${AgendaService.today}');
    expect(raw is Map ? raw['notes'] : null, isNull);

    // 過去に記録された notes は合計・一覧に入れない。cards・手入力は入れる。
    await Hive.box<dynamic>('settings').put('studyLog:2026-11-01', {
      'notes': {
        'n1': {'title': '英単語', 'subject': '英語', 'seconds': 1800},
      },
      'cards': {
        '単語帳': {'subject': '英語', 'seconds': 300},
      },
      'manual': [
        {'id': 'm', 'subject': '数学', 'title': '問題集', 'seconds': 600},
      ],
    });
    final d = DateTime(2026, 11, 1);
    expect(log.secondsOn(d), 900);
    expect(log.minutesBySubject(d), {'数学': 10, '英語': 5});
    expect(log.entriesOn(d, minSeconds: 0).any((e) => e.source == 'note'),
        isFalse);

    log.review(doc, correct: true);
    log.review(doc, correct: false);
    log.review(doc, correct: true);
    final after = Hive.box<dynamic>('settings')
        .get('studyLog:${AgendaService.today}') as Map;
    final review = (after['reviews'] as Map)['n1'] as Map;
    expect(review['correct'], 2);
    expect(review['wrong'], 1);
  });
}

String _jsonBlocks() {
  final blocks = _sample['blocks'];
  return const JsonEncoderForTest().convert(blocks);
}

class JsonEncoderForTest {
  const JsonEncoderForTest();
  String convert(Object? value) {
    if (value is Map) {
      return '{${value.entries.map((e) => '"${e.key}":${convert(e.value)}').join(',')}}';
    }
    if (value is List) return '[${value.map(convert).join(',')}]';
    if (value is String) return '"${value.replaceAll('"', '\\"')}"';
    return '$value';
  }
}
