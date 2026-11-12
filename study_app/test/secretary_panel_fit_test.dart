import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/secretary_service.dart';
import 'package:study_app/widgets/secretary_flight.dart';

final _noon = DateTime.utc(2026, 11, 9, 3, 0);
const _date = '2026-11-09';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final svc = SecretaryService.instance;

  setUp(() {
    svc.resetForTest();
    svc.clock = () => _noon;
    svc.writer = (key, data) async {};
    svc.hasPending = (_) => false;
    svc.reader = (key) async => null;
    // 中身が多い状態(ログイン承認・報告の問題・やったこと・声かけ・会話)。
    svc.receive('approvals', {
      'approvals': [
        {
          'id': 'l1',
          'at': '2026-11-09T11:59:00+09:00',
          'kind': 'connector_login',
          'title': 'claude.ai からのログイン',
          'detail': '確認コード 4821',
          'status': 'pending'
        },
      ]
    });
    svc.receive('report:$_date', {
      'kind': 'morning',
      'sections': [
        {
          'key': 'study',
          'title': '勉強',
          'level': 'bad',
          'lines': ['x']
        },
        {
          'key': 'sys',
          'title': 'システムの具合とバックアップ',
          'level': 'bad',
          'lines': ['x']
        },
      ],
    });
    svc.receive('undo', {
      'items': [
        {
          'id': 'u1',
          'kind': 'calendar_add',
          'title': '阪大外国語の英語模試の予定を十月の第三土曜日にカレンダーへ追加しました',
          'at': '2026-11-09T11:00:00+09:00',
          'status': 'done',
        },
      ]
    });
    svc.receive('notes:$_date', {
      'notes': [
        for (var i = 0; i < 3; i++)
          {
            'id': 'n$i',
            'at': '2026-11-09T11:0$i:00+09:00',
            'title': '提出が近いです。英作文の課題を今夜中に終わらせましょう',
            'body': '詳しい内容がここに入ります。かなり長い説明文でも折り返して表示されます。',
            'level': 'warn',
          },
      ]
    });
    svc.receive('chat:$_date:secretary', {
      'messages': [
        for (var i = 0; i < 4; i++)
          {
            'id': 's$i',
            'at': '2026-11-09T11:1$i:00+09:00',
            'from': 'secretary',
            'text': '今日は英語の長文と数学の復習、学校の提出物があります。順番に片付けましょう。',
          },
      ]
    });
  });
  tearDown(svc.resetForTest);

  Future<Rect> openPanel(
    WidgetTester tester, {
    required Size size,
    EdgeInsets padding = EdgeInsets.zero,
    EdgeInsets viewInsets = EdgeInsets.zero,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: padding,
          viewPadding: padding,
          viewInsets: viewInsets,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: Stack(children: [
          Positioned(
            right: 16,
            bottom: padding.bottom + 16,
            child: SizedBox.square(key: key, dimension: 56),
          ),
        ]),
      ),
    ));
    final context = key.currentContext!;
    final box = context.findRenderObject() as RenderBox;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    // ignore: unawaited_futures
    SecretaryPanel.show(context, anchor: anchor);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    return tester.getRect(find.byType(SecretaryPanel));
  }

  testWidgets('iPhone SE(375x667): 幅も高さも画面の安全域に収まり、入力欄が見える', (tester) async {
    const size = Size(375, 667);
    const pad = EdgeInsets.only(top: 20);
    final panel = await openPanel(tester, size: size, padding: pad);
    expect(panel.left, greaterThanOrEqualTo(12));
    expect(panel.right, lessThanOrEqualTo(size.width - 12));
    expect(panel.top, greaterThanOrEqualTo(pad.top));
    // ボタン(下から16+56)の上に収まり、重ならない。
    expect(panel.bottom, lessThanOrEqualTo(size.height - 16 - 56));
    final input = tester.getRect(find.byKey(const ValueKey('secretary-input')));
    expect(input.bottom, lessThanOrEqualTo(panel.bottom));
    expect(input.top, greaterThanOrEqualTo(panel.top));
    expect(find.byKey(const ValueKey('secretary-open-all')), findsOneWidget);
  });

  testWidgets('とても狭い幅(320)でも左右の余白を保つ', (tester) async {
    final narrow = await openPanel(tester, size: const Size(320, 568));
    expect(narrow.width, lessThanOrEqualTo(320 - 24));
    expect(narrow.left, greaterThanOrEqualTo(12));
  });

  testWidgets('ノッチ付きの横向きでも安全域の内側に収まる', (tester) async {
    final land = await openPanel(
      tester,
      size: const Size(844, 390),
      padding: const EdgeInsets.only(left: 47, right: 47, bottom: 21),
    );
    expect(land.left, greaterThanOrEqualTo(47));
    expect(land.right, lessThanOrEqualTo(844 - 47));
    expect(land.bottom, lessThanOrEqualTo(390 - 21));
  });

  testWidgets('キーボードが出ているとき、パネルはキーボードとボタンの上に収まる', (tester) async {
    const size = Size(390, 844);
    final panel = await openPanel(
      tester,
      size: size,
      padding: const EdgeInsets.only(top: 47, bottom: 34),
      viewInsets: const EdgeInsets.only(bottom: 336),
    );
    expect(panel.bottom, lessThanOrEqualTo(size.height - 336 - 12 - 56));
    expect(panel.top, greaterThanOrEqualTo(47));
  });

  testWidgets('iPad(幅が十分): 幅は今まで通り340', (tester) async {
    final panel = await openPanel(tester, size: const Size(1024, 768));
    expect(panel.width, 340);
  });
}
