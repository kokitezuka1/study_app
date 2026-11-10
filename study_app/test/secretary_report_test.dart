import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/secretary_service.dart';
import 'package:study_app/screens/secretary_screen.dart';
import 'package:study_app/widgets/secretary_flight.dart';

final _noon = DateTime.utc(2026, 11, 10, 3, 0);

Map<String, dynamic> _report({String kind = 'evening', List? earlier}) => {
      'date': '2026-11-10',
      'kind': kind,
      'at': '2026-11-10T19:27:06+09:00',
      'sections': [
        {
          'key': 'study',
          'title': '勉強',
          'level': 'bad',
          'lines': ['今日: 最優先 0/6', '詳細の行'],
        },
        {
          'key': 'systems',
          'title': 'システムの具合',
          'level': 'ok',
          'lines': ['異常なし'],
        },
      ],
      if (earlier != null) 'earlier': earlier,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final svc = SecretaryService.instance;

  setUp(() {
    svc.resetForTest();
    svc.clock = () => _noon;
  });
  tearDown(svc.resetForTest);

  group('パース', () {
    test('正常', () {
      final r = SecretaryReport.fromJson(_report())!;
      expect(r.heading, '夜の報告・19:27');
      expect(r.sections.length, 2);
      expect(r.sections.first.summary, '今日: 最優先 0/6');
      expect(r.badSections.single.title, '勉強');
    });

    test('欠け・未知の key でも落ちない', () {
      final r = SecretaryReport.fromJson({
        'kind': 'weird',
        'sections': [
          {'key': 'systems', 'lines': 'x'},
          {
            'key': 'zzz',
            'title': '新しい節',
            'level': '???',
            'lines': ['a']
          },
          {'key': 'empty'},
          5,
          null,
        ],
      })!;
      expect(r.heading, '報告');
      expect(r.sections.map((s) => s.title), ['システムの具合', '新しい節', 'empty']);
      expect(r.sections[1].isBad, isFalse);
      expect(SecretaryReport.fromJson(null), isNull);
      expect(SecretaryReport.fromJson('x'), isNull);
      expect(SecretaryReport.fromJson({'sections': []}), isNull);
    });

    test('{"items"} の包みも読める', () {
      final r = SecretaryReport.fromJson({'items': _report()})!;
      expect(r.sections.length, 2);
      final r2 = SecretaryReport.fromJson({
        'kind': 'morning',
        'sections': {
          'items': [
            {
              'key': 'study',
              'title': '勉強',
              'lines': ['a']
            },
          ],
        },
      })!;
      expect(r2.sections.single.title, '勉強');
    });

    test('earlier', () {
      final r = SecretaryReport.fromJson(
        _report(earlier: [
          _report(kind: 'morning')['sections'] == null
              ? {}
              : _report(kind: 'morning')
        ]),
      )!;
      expect(r.earlier.single.kindLabel, '朝');
    });

    test('今日が無ければ昨日の報告', () {
      svc.receive('report:2026-11-09', _report());
      expect(svc.report()?.date, '2026-11-10');
      svc.receive('report:2026-11-10', _report(kind: 'morning'));
      expect(svc.report()?.kindLabel, '朝');
      svc.resetForTest();
      svc.clock = () => _noon;
      expect(svc.report(), isNull);
    });
  });

  group('画面', () {
    Future<void> pump(WidgetTester tester, Widget w) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: w)));
      await tester.pump();
    }

    testWidgets('報告が無ければカードを出さない', (tester) async {
      await pump(tester, SecretaryReportCard(service: svc));
      expect(find.byKey(const ValueKey('secretary-report-card')), findsNothing);
    });

    testWidgets('要約だけ出て、タップで全行・朝の報告に切り替え', (tester) async {
      svc.receive(
          'report:2026-11-10', _report(earlier: [_report(kind: 'morning')]));
      await pump(tester, SecretaryReportCard(service: svc));
      expect(find.text('秘書の報告 夜の報告・19:27'), findsOneWidget);
      expect(find.text('今日: 最優先 0/6'), findsOneWidget);
      expect(find.text('詳細の行'), findsNothing);
      await tester.tap(find.text('勉強'));
      await tester.pump();
      expect(find.text('詳細の行'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('secretary-report-earlier')));
      await tester.pump();
      expect(find.text('秘書の報告 朝の報告・19:27'), findsOneWidget);
      expect(find.text('詳細の行'), findsNothing);
      // 全体を畳む
      await tester.tap(find.byKey(const ValueKey('secretary-report-toggle')));
      await tester.pump();
      expect(find.text('勉強'), findsNothing);
    });

    testWidgets('右下の秘書パネル: bad の節があるときだけ注意を出し、タップで開く', (tester) async {
      var opened = 0;
      svc.receive('report:2026-11-10', _report());
      await pump(
          tester, SecretaryPanel(service: svc, onOpenAll: () => opened++));
      expect(find.text('報告: 勉強 に問題'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('panel-report-alert')));
      expect(opened, 1);
      svc.receive('report:2026-11-10', {
        'sections': [
          {
            'key': 'study',
            'title': '勉強',
            'level': 'ok',
            'lines': ['a']
          },
        ],
      });
      await tester.pump();
      expect(find.byKey(const ValueKey('panel-report-alert')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
