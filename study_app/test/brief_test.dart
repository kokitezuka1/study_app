import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/brief_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/screens/agenda_screen.dart';
import 'package:study_app/widgets/brief_card.dart';

class _Repository extends StudyRepository {}

Map<String, dynamic> _brief(String date) => {
      'date': date,
      'headline': '今日も最優先から始めよう',
      'praise': ['昨日 最優先 6/6 完了', '3日連続', 'c', 'd'],
      'warnings': ['就寝 23:40(目標22:30)'],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final today = AgendaService.today;
  final svc = BriefService.instance;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('brief_test');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    svc.resetForTest();
  });

  tearDown(() async {
    await Hive.close()
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await dir.delete(recursive: true);
  });

  test('ブリーフと知らせを読み取る', () {
    final b = DailyBrief.fromJson(_brief('2026-11-05'))!;
    expect(b.headline, '今日も最優先から始めよう');
    expect(b.praise.length, 4);
    expect(b.warnings, ['就寝 23:40(目標22:30)']);
    expect(DailyBrief.fromJson({'headline': 'x'}), isNull);
    expect(
        DailyBrief.fromJson({
          'date': 'd',
          'praise': [1, null]
        })!
            .isEmpty,
        isTrue);
    final c = BriefChange.fromJson(
        {'reason': '小テストが前倒し', 'at': '2026-11-05T10:00:00Z'})!;
    expect(c.reason, '小テストが前倒し');
    expect(c.at.toUtc().hour, 10);
    expect(BriefChange.fromJson({'reason': '', 'at': 1}), isNull);
    expect(
        BriefChange.fromJson({'reason': 'x', 'at': 1762300000000})!.at.year,
        2025);
  });

  Future<void> pumpCard(WidgetTester tester, VoidCallback onRebuild) =>
      tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: BriefCard(onOpen: () {}, onRebuild: onRebuild),
        ),
      ));

  testWidgets('今日のブリーフがあれば出し、なければ隠す。最大3件', (tester) async {
    await pumpCard(tester, () {});
    expect(find.byKey(const ValueKey('brief-card')), findsNothing);
    await tester.runAsync(() async => svc.receiveBrief(today, _brief(today)));
    await tester.pump();
    expect(find.byKey(const ValueKey('brief-card')), findsOneWidget);
    expect(find.text('今日も最優先から始めよう'), findsOneWidget);
    expect(find.text('c'), findsOneWidget);
    expect(find.text('d'), findsNothing);
    expect(find.text('就寝 23:40(目標22:30)'), findsOneWidget);
    await tester.runAsync(() async {
      svc.receiveBrief(today, null);
      svc.receiveBrief('2000-01-01', _brief('2000-01-01'));
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('brief-card')), findsNothing);
  });

  testWidgets('知らせを出し、予定を作り直す・閉じる', (tester) async {
    var rebuilt = 0;
    await pumpCard(tester, () => rebuilt++);
    await tester.runAsync(() async => svc.receiveChange(today, {
          'reason': '小テストが前倒し',
          'at': DateTime.now().toUtc().toIso8601String(),
        }));
    await tester.pump();
    expect(find.textContaining('学校からの連絡で予定に影響がありそうです: 小テストが前倒し'),
        findsOneWidget);
    await tester.tap(find.text('予定を作り直す'));
    expect(rebuilt, 1);
    await tester.tap(find.text('閉じる'));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(find.byKey(const ValueKey('brief-change-banner')), findsNothing);
    expect(svc.pendingChange(), isNull);
    await tester.runAsync(() async => svc.receiveChange(today, {
          'reason': '提出が明日に',
          'at': DateTime.now()
              .add(const Duration(minutes: 5))
              .toUtc()
              .toIso8601String(),
        }));
    await tester.pump();
    expect(find.textContaining('提出が明日に'), findsOneWidget);
  });

  testWidgets('予定を作った後より古い知らせは出さない', (tester) async {
    final at = DateTime.now().subtract(const Duration(hours: 2));
    await tester.runAsync(() async {
      await Hive.box<dynamic>('settings').put(
          'agenda:$today',
          jsonEncode({
            'date': today,
            'blocks': [],
            'generatedAt': DateTime.now().toUtc().toIso8601String(),
          }));
      svc.receiveChange(
          today, {'reason': '古い', 'at': at.toUtc().toIso8601String()});
    });
    expect(svc.pendingChange(), isNull);
  });

  testWidgets('予定の画面の知らせから、既存の作り直しが開く', (tester) async {
    await tester.runAsync(() async => svc.receiveChange(today, {
          'reason': '時間割変更',
          'at': DateTime.now().toUtc().toIso8601String(),
        }));
    await tester.pumpWidget(Provider<StudyRepository>.value(
      value: _Repository(),
      child: const MaterialApp(home: AgendaScreen()),
    ));
    await tester.pump();
    expect(find.textContaining('時間割変更'), findsOneWidget);
    await tester.tap(find.text('予定を作り直す'));
    await tester.pumpAndSettle();
    expect(find.text('今日の予定を作り直す'), findsOneWidget);
    expect(find.text('作る'), findsOneWidget);
  });
}
