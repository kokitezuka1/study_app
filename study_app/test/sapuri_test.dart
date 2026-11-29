import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/sapuri_service.dart';
import 'package:study_app/screens/sapuri_screen.dart';
import 'package:study_app/widgets/sapuri_agenda_section.dart';

const secretUrl = 'https://private.example/secret-course-token-123';

Map<String, dynamic> sample() => {
      'updated': '2026-11-17T06:30:00+09:00',
      'source': 'server',
      'legend': {
        'done': '完了(スタサプで確認済み)',
        'part': '途中',
        'todo': '未',
        'unknown': '不明',
      },
      'courses': {
        'eng': {
          'label': '英語',
          'title': '英語長文',
          'url': secretUrl,
          'missing': false,
          'lectures': [
            {'n': 1, 'name': '第一講', 'status': 'done'},
            {'n': 2, 'name': '第二講', 'status': 'todo'},
            {'n': 3, 'name': '第三講', 'status': 'weird'},
          ],
        },
        'book': {
          'label': '漢字',
          'title': '漢字',
          'url': '',
          'missing': false,
          'self_only': true,
          'lectures': [
            {'n': 1, 'name': '11/16週: p1〜14', 'status': 'todo'},
          ],
        },
        'math': {
          'label': '数学',
          'title': '数学',
          'url': '',
          'missing': true,
          'lectures': [],
        },
      },
      'weeks': [
        {
          'start': '2026-11-09',
          'label': '11/9',
          'note': '',
          'cells': {
            'eng': {
              'lectures': [1],
              'status': ['done'],
              'done': 1,
              'part': 0,
              'total': 1,
              'ratio': 1.0,
            },
          },
        },
        {
          'start': '2026-11-16',
          'label': '11/16',
          'note': '今週はテスト前',
          'cells': {
            'book': {
              'lectures': [1],
              'status': ['todo'],
              'done': 0,
              'part': 0,
              'total': 1,
              'ratio': 0.0,
            },
            'eng': {
              'lectures': [1, 2],
              'status': ['done', 'todo'],
              'done': 1,
              'part': 0,
              'total': 2,
              'ratio': 0.5,
            },
          },
        },
        {
          'start': '2026-11-23',
          'label': '11/23',
          'cells': {
            'eng': {
              'lectures': [3],
              'status': ['unknown'],
              'done': 0,
              'part': 0,
              'total': 1,
              'ratio': 0,
            },
          },
        },
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final launched = <Uri>[];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sapuri');
    Hive.init(dir.path);
    final box = await Hive.openBox<dynamic>('settings');
    await box.put(SapuriService.scheduleKey, jsonEncode(sample()));
    SapuriService.instance.reload();
    launched.clear();
    SapuriService.launcher = (u) async {
      launched.add(u);
      return true;
    };
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  group('読み取り', () {
    test('欠けた項目と知らない状態でも読める', () {
      final s = SapuriSchedule.parse({
        'courses': {
          'a': {
            'lectures': [
              {'n': 1, 'status': 'xyz'},
              {'name': 'nNなし'},
            ]
          },
          'b': 5,
        },
        'weeks': [
          {'start': 'bad'},
          {
            'start': '2026-11-16',
            'cells': {
              'a': {
                'lectures': [1, 2],
                'status': ['done']
              }
            }
          },
          7,
        ],
      })!;
      expect(s.courses.map((c) => c.key), ['a']);
      expect(s.courses.single.lectures.single.status, SapuriStatus.unknown);
      expect(s.courses.single.displayLabel, 'a');
      expect(s.weeks.length, 1);
      final cell = s.weeks.single.cell('a');
      expect(cell.total, 2);
      expect(cell.done, 1);
      expect(cell.ratio, 0.5);
      expect(s.weeks.single.cell('none').lectures, isEmpty);
      expect(s.legendOf(SapuriStatus.todo), '未');
      expect(SapuriSchedule.parse('x'), isNull);
      expect(SapuriSchedule.parse({})!.weeks, isEmpty);
    });

    test('今週は日本時間・月曜はじまりで決まる', () {
      // UTC の日曜 15:00 = 日本の月曜 0:00
      expect(SapuriSchedule.mondayKey(DateTime.utc(2026, 11, 15, 14, 59)),
          '2026-11-09');
      expect(SapuriSchedule.mondayKey(DateTime.utc(2026, 11, 15, 15)),
          '2026-11-16');
      expect(SapuriSchedule.mondayKey(DateTime.utc(2026, 11, 22, 14, 59)),
          '2026-11-16');
      expect(SapuriSchedule.mondayKey(DateTime.utc(2026, 11, 22, 15)),
          '2026-11-23');
      final s = SapuriSchedule.parse(sample())!;
      expect(s.currentWeekIndex(DateTime.utc(2026, 11, 17)), 1);
      expect(s.currentWeekIndex(DateTime.utc(2026, 12, 20)), isNull);
      expect(s.weekOfDate('2026-11-22')!.start, '2026-11-16');
    });

    test('講義番号の表示', () {
      expect(sapuriLectureText([3, 4, 5, 8]), '第3〜5・8講');
      expect(sapuriLectureText([1, 2]), '第1・2講');
    });
  });

  // Hive への書き込みは本物の非同期で終わらせる(FakeAsync のままだと閉じるときに止まる)。
  Future<void> selfReport(WidgetTester tester, String c, int n, bool on) async {
    await tester.runAsync(() async {
      SapuriService.instance.setSelfReported(c, n, on);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
  }

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: SapuriScreen(now: DateTime.utc(2026, 11, 17, 3)),
    ));
    await tester.pumpAndSettle();
  }

  group('受講予定表の画面', () {
    testWidgets('今週のマスは進み具合の棒と「1/2講」を出し、今週へスクロールする', (tester) async {
      await pump(tester);
      expect(find.text('1/2講'), findsOneWidget);
      expect(find.text('今週'), findsOneWidget);
      final track =
          tester.getSize(find.byKey(const ValueKey('sapuri-bar-track')).first);
      final fill =
          tester.getSize(find.byKey(const ValueKey('sapuri-bar-fill-eng')));
      expect(fill.width, closeTo(track.width * 0.5, 0.01));
      // 過去の週は完了、未来の週は予定の番号だけ。
      expect(find.text('完了 1/1'), findsOneWidget);
      expect(find.text('第3講'), findsOneWidget);
      expect(find.text('完了(スタサプで確認済み)'), findsOneWidget);
      expect(find.text('講座情報なし'), findsOneWidget);
    });

    testWidgets('マスと講座名をタップすると URL を外部で開く', (tester) async {
      await pump(tester);
      await tester
          .tap(find.byKey(const ValueKey('sapuri-cell-eng-2026-11-16')));
      await tester.pump();
      expect(launched.single.toString(), secretUrl);
      launched.clear();
      await tester.tap(find.byKey(const ValueKey('sapuri-course-eng')));
      await tester.pump();
      expect(launched.length, 1);
      // URL の無い講座は開かない。
      launched.clear();
      await tester.tap(find.byKey(const ValueKey('sapuri-course-math')));
      await tester.pump();
      expect(launched, isEmpty);
    });

    testWidgets('長押しで「講座を開く」と講義の状態が出る', (tester) async {
      await pump(tester);
      await tester
          .longPress(find.byKey(const ValueKey('sapuri-cell-eng-2026-11-16')));
      await tester.pumpAndSettle();
      expect(find.text('講座を開く'), findsOneWidget);
      expect(find.textContaining('完了  第1講'), findsOneWidget);
      expect(find.textContaining('未  第2講'), findsOneWidget);
      await tester.tap(find.text('講座を開く'));
      await tester.pumpAndSettle();
      expect(launched.length, 1);
    });

    testWidgets('右クリックのメニューで講を押すと、自分で完了にできる・取り消せる', (tester) async {
      await pump(tester);
      final cell = find.byKey(const ValueKey('sapuri-cell-eng-2026-11-16'));
      // メニューを本物の非同期の中で開く(押したあとの Hive への保存が、閉じるときに止まらないように)。
      Future<void> openMenu() async {
        await tester.runAsync(() => tester.tap(cell,
            kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton));
        await tester.pumpAndSettle();
      }

      Future<void> pick(String text) async {
        await tester.tap(find.textContaining(text));
        await tester.pumpAndSettle();
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pumpAndSettle();
      }

      await openMenu();
      expect(find.textContaining('未  第2講'), findsOneWidget);
      await pick('未  第2講');
      expect(SapuriService.instance.isSelfReported('eng', 2), isTrue);
      expect(find.text('1/2講・自分で+1'), findsOneWidget);

      await openMenu();
      expect(find.textContaining('完了(自分で)  第2講'), findsOneWidget);
      // スタサプで確認済みの講は押しても変わらない。
      await pick('完了  第1講');
      expect(SapuriService.instance.isSelfReported('eng', 1), isFalse);
      // 押すとメニューは閉じるので、もう一度開く。
      await openMenu();
      await pick('完了(自分で)  第2講');
      expect(SapuriService.instance.isSelfReported('eng', 2), isFalse);
      expect(find.text('1/2講'), findsOneWidget);
    });

    testWidgets('自己申告しても、表の進み具合は変わらない', (tester) async {
      await pump(tester);
      await selfReport(tester, 'eng', 2, true);
      await tester.pumpAndSettle();
      expect(SapuriService.instance.isSelfReported('eng', 2), isTrue);
      // 数と色はそのまま。自分で完了にした分は別に出す。
      expect(find.text('1/2講・自分で+1'), findsOneWidget);
      expect(find.byKey(const ValueKey('sapuri-bar-self-eng')), findsOneWidget);
      final track =
          tester.getSize(find.byKey(const ValueKey('sapuri-bar-track')).first);
      final fill =
          tester.getSize(find.byKey(const ValueKey('sapuri-bar-fill-eng')));
      expect(fill.width, closeTo(track.width * 0.5, 0.01));
      final s = SapuriService.instance.schedule!;
      expect(s.weeks[1].cell('eng').done, 1);
      expect(s.course('eng')!.lecture(2)!.status, SapuriStatus.todo);
    });

    testWidgets('スタサプ以外の教材は「第1講」ではなく範囲(ページ)で出し、自分で完了にすると完了になる', (tester) async {
      await pump(tester);
      expect(find.text('p1〜14'), findsOneWidget);
      expect(find.text('未'), findsWidgets);
      final cell = find.byKey(const ValueKey('sapuri-cell-book-2026-11-16'));
      await tester.runAsync(() => tester.tap(cell,
          kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton));
      await tester.pumpAndSettle();
      expect(find.textContaining('未  p1〜14'), findsOneWidget);
      // メニューの項目(「状態  呼び名」)に「第1講」は出ない。
      expect(find.textContaining('  第1講'), findsNothing);
      await tester.tap(find.textContaining('未  p1〜14'));
      await tester.pumpAndSettle();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pumpAndSettle();
      expect(SapuriService.instance.isSelfReported('book', 1), isTrue);
      // 確かめる手段が無い教材なので、自分で完了にしたら完了として出す。
      expect(find.text('完了'), findsOneWidget);
      expect(find.byKey(const ValueKey('sapuri-bar-self-book')), findsNothing);
    });

    testWidgets('データが無ければ案内を出す', (tester) async {
      await tester.runAsync(
          () => Hive.box('settings').delete(SapuriService.scheduleKey));
      SapuriService.instance.reload();
      await pump(tester);
      expect(find.text('受講予定表はまだありません'), findsOneWidget);
    });
  });

  group('日々の予定の「今週の受講」', () {
    Future<void> pumpSection(WidgetTester tester, String date) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SapuriAgendaSection(
                date: date, now: DateTime.utc(2026, 11, 17, 3)),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('まだ確認済みでない講義を出し、自己申告と確認済みを区別する', (tester) async {
      await pumpSection(tester, '2026-11-17');
      expect(find.text('英語 第2講'), findsOneWidget);
      expect(find.text('スタサプで確認済み'), findsOneWidget); // 第1講
      expect(find.text('自己申告済み'), findsNothing);
      await selfReport(tester, 'eng', 2, true);
      await tester.pumpAndSettle();
      expect(find.text('自己申告済み'), findsOneWidget);
      expect(find.text('スタサプで確認済み'), findsOneWidget);
      // 取り消し。
      await selfReport(tester, 'eng', 2, false);
      await tester.pumpAndSettle();
      expect(find.text('自己申告済み'), findsNothing);
    });

    testWidgets('過ぎた週と予定表に無い週は出さない', (tester) async {
      await pumpSection(tester, '2026-11-10');
      expect(find.byKey(const ValueKey('sapuri-agenda')), findsNothing);
      await pumpSection(tester, '2027-03-01');
      expect(find.byKey(const ValueKey('sapuri-agenda')), findsNothing);
    });
  });
}
