import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/agenda_screen.dart';
import 'package:study_app/state/library_provider.dart';
import 'package:study_app/widgets/apple_design.dart';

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

  test('予定のチェックは項目ごとに合わせる(片方で付けた分を消さず、外した記録は時刻で勝つ)', () {
    final merged = AgendaService.mergeChecks(
      // 手元: a を付けた(まだ送っていない)。c は新しく外した。
      localChecked: {'a': '2026-10-05T09:00:00', 'c': '2026-10-05T07:00:00'},
      localUnchecked: {'c': '2026-10-05T10:00:00'},
      // 相手: b を付けた。c は古い時刻のまま付いている。d は後から外された記録。
      remoteChecked: {'b': '2026-10-05T08:00:00', 'c': '2026-10-05T07:00:00'},
      remoteUnchecked: {'d': '2026-10-05T11:00:00'},
    );
    expect(merged.checked.keys.toSet(), {'a', 'b'},
        reason: 'a(手元)とb(相手)は両方残り、c は外した方が新しいので外れたまま');
    expect(merged.unchecked.keys.toSet(), {'c', 'd'});

    // 外したあとにもう一度付けたら、付けた時刻の方が新しいので付く。
    final again = AgendaService.mergeChecks(
      localChecked: {'c': '2026-10-05T12:00:00'},
      localUnchecked: const {},
      remoteChecked: const {},
      remoteUnchecked: {'c': '2026-10-05T10:00:00'},
    );
    expect(again.checked.keys, ['c']);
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

  test('削除した項目は予定から外れ、元に戻すと戻る(空になった時間帯は出さない)', () {
    final a = Agenda.fromJson(Map<String, dynamic>.from(_sample))!;
    final cut = a.withoutItems({'b1-1'});
    expect(cut.blocks.length, 1);
    expect(cut.items.single.id, 'b2-1');
    expect(identical(a.withoutItems({}), a), isTrue);

    final service = AgendaService.instance;
    const date = '2026-10-05';
    service.hide(date, 'b1-1');
    expect(service.hiddenFor(date).keys, ['b1-1']);
    service.unhide(date, 'b1-1');
    expect(service.hiddenFor(date), isEmpty);
    expect(service.unhiddenFor(date).keys, ['b1-1']);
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

    // 行のタップは詳細を開くだけで、完了にはならない。丸を押すと完了になる。
    await tester.tap(find.byKey(const ValueKey('agenda-item-b1-1')));
    await tester.pumpAndSettle();
    expect(service.isChecked(today, 'b1-1'), isFalse);
    expect(find.text('完了にする'), findsOneWidget, reason: '詳細のシートが開く');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('agenda-item-b1-1')),
        matching: find.byType(CheckCircle)));
    await tester.pump();
    expect(service.isChecked(today, 'b1-1'), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1'), findsOneWidget);
    expect(find.text('25 / 70 分'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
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
