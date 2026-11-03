import 'dart:convert';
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

Map<String, dynamic> _agenda() => {
      'date': AgendaService.today,
      'summary': '阪大合格に向けて、最優先から。',
      'diaryUpdatedAt': 1,
      'diary': {
        'read': [AgendaService.today],
        'mood': '普通',
        'adjust': '日記の反映テキスト',
      },
      'blocks': [
        {
          'id': 'p1',
          'slot': '最優先(今日中に必ず)',
          'kind': 'must',
          'items': [
            {'id': 'p1-1', 'subject': '英語', 'task': '英作文を1題', 'minutes': 30},
            {'id': 'p1-2', 'subject': '数学', 'task': '微分の復習', 'minutes': 20},
          ],
        },
        {
          'id': 'p2',
          'slot': 'できれば今日',
          'kind': 'should',
          'items': [
            {'id': 'p2-1', 'subject': '国語', 'task': '古文単語', 'minutes': 15},
          ],
        },
        {
          'id': 'p3',
          'slot': '余裕があれば',
          'kind': 'extra',
          'items': [
            {'id': 'p3-1', 'subject': '理科', 'task': '化学の読み物', 'minutes': 10},
          ],
        },
      ],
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
    dir = await Directory.systemTemp.createTemp('agenda_now');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
  });

  tearDown(() async {
    await Hive.close()
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await dir.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester) async {
    final today = AgendaService.today;
    // シングルトンに前のテストのチェックが残らないようにする。
    AgendaService.instance.checksFor(today).clear();
    await tester.runAsync(() => Hive.box<dynamic>('settings')
        .put('agenda:$today', jsonEncode(_agenda())));
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    await tester.pump(const Duration(seconds: 1));
  }

  String nowTask(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('agenda-now-task'))).data!;

  Future<void> checkNow(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('agenda-now-check')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('いまやること: 最優先の最初の未完了を出し、チェックで次へ進み、p2・p3を経て完了になる', (tester) async {
    final service = AgendaService.instance;
    final today = AgendaService.today;
    await open(tester);

    expect(nowTask(tester), '英作文を1題');
    expect(find.byKey(const ValueKey('agenda-now-moved')), findsNothing);

    await checkNow(tester);
    expect(service.isChecked(today, 'p1-1'), isTrue);
    expect(nowTask(tester), '微分の復習');

    await checkNow(tester);
    expect(nowTask(tester), '古文単語');
    expect(find.byKey(const ValueKey('agenda-now-moved')), findsOneWidget);

    await checkNow(tester);
    expect(nowTask(tester), '化学の読み物');

    await checkNow(tester);
    expect(find.byKey(const ValueKey('agenda-now-done')), findsOneWidget);
    expect(find.text('今日の予定はすべて終わりました'), findsOneWidget);
    expect(find.byKey(const ValueKey('agenda-now-task')), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('日記と授業の質問は、優先度のまとまりより下に出る', (tester) async {
    await open(tester);
    double top(Finder f) => tester.getTopLeft(f).dy;

    final now = top(find.byKey(const ValueKey('agenda-now')));
    final p3 = top(find.text('余裕があれば'));
    final diary = top(find.byKey(const ValueKey('agenda-diary')));
    final question = top(find.byKey(const ValueKey('class-question-add')));
    expect(now, lessThan(top(find.text('最優先(今日中に必ず)').last)));
    expect(diary, greaterThan(p3));
    expect(question, greaterThan(diary));
    await tester.pump(const Duration(seconds: 1));
  });
}
