import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/secretary_service.dart';
import 'package:study_app/screens/secretary_screen.dart';
import 'package:study_app/widgets/secretary_dock.dart';
import 'package:study_app/widgets/secretary_flight.dart';

final _noon = DateTime.utc(2026, 11, 9, 3, 0);
const _date = '2026-11-09';

Map<String, dynamic> _note(String id, String title) => {
      'id': id,
      'at': '2026-11-09T11:00:00+09:00',
      'title': title,
      'level': 'info',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final svc = SecretaryService.instance;
  final dock = SecretaryDock.instance;
  final navKey = GlobalKey<NavigatorState>();

  setUp(() {
    svc.resetForTest();
    svc.clock = () => _noon;
    svc.writer = (key, data) async {};
    svc.hasPending = (_) => false;
    svc.reader = (key) async => null;
    dock.resetForTest();
  });
  tearDown(() {
    svc.resetForTest();
    dock.resetForTest();
  });

  final button = find.byTooltip('秘書');
  final badge = find.byKey(const ValueKey('secretary-badge'));

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = const Size(400, 800),
    EdgeInsets padding = EdgeInsets.zero,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.view.padding = FakeViewPadding(
        left: padding.left,
        top: padding.top,
        right: padding.right,
        bottom: padding.bottom);
    addTearDown(tester.view.resetPadding);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      navigatorObservers: [SecretaryDockRouteObserver()],
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          child ?? const SizedBox.shrink(),
          SecretaryDockOverlay(navigatorKey: navKey),
        ],
      ),
      home: const _Home(),
    ));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('ホーム・予定・カードなど、どの画面でも右下に1つだけ出る', (tester) async {
    await pumpApp(tester);
    expect(button, findsOneWidget);
    final r = tester.getRect(button);
    expect(r.right, closeTo(400 - 16, 0.5));
    expect(r.bottom, closeTo(800 - 16, 0.5));

    for (final page in ['agenda', 'cards']) {
      await tester.tap(find.byKey(ValueKey('go-$page')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('page-$page')), findsOneWidget);
      expect(button, findsOneWidget);
      expect(tester.getRect(button).right, closeTo(400 - 16, 0.5));
      await tester.tap(find.byKey(const ValueKey('back')));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('ノートでは右下の隅(ノートが空けた場所)に出て、二重にならない', (tester) async {
    await pumpApp(tester, size: const Size(900, 700));
    await tester.tap(find.byKey(const ValueKey('go-note')));
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);
    final s = tester.getRect(button);
    expect(s.right, closeTo(900 - 28, 0.5));
    expect(s.bottom, closeTo(700 - 20, 0.5));
    // ノートを出たら、また右下の角へ。
    await tester.tap(find.byKey(const ValueKey('back')));
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);
    expect(tester.getRect(button).right, closeTo(900 - 16, 0.5));
  });

  testWidgets('シート・ダイアログが開いている間は隠れ、閉じたら戻る(右下の「保存」を覆わない)',
      (tester) async {
    await pumpApp(tester);
    expect(button, findsOneWidget);
    final context = tester.element(find.byType(_Home));
    unawaited(showModalBottomSheet<void>(
        context: context, builder: (_) => const SizedBox(height: 200)));
    await tester.pumpAndSettle();
    expect(button, findsNothing);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);

    unawaited(showDialog<void>(
        context: context, builder: (_) => const AlertDialog(title: Text('x'))));
    await tester.pumpAndSettle();
    expect(button, findsNothing);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);
  });

  testWidgets('秘書の画面そのものでは出ない', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('go-secretary')));
    await tester.pumpAndSettle();
    expect(find.byType(SecretaryScreen), findsOneWidget);
    expect(button, findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);
  });

  testWidgets('画面を移っても同じボタンで、バッジが保たれる', (tester) async {
    svc.receive('notes:$_date', {
      'notes': [_note('n1', 'a'), _note('n2', 'b')]
    });
    await pumpApp(tester);
    final state = tester.state(find.byType(SecretaryFlightButton));
    expect(
        find.descendant(of: badge, matching: find.text('2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('go-agenda')));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(SecretaryFlightButton)), same(state));
    expect(
        find.descendant(of: badge, matching: find.text('2')), findsOneWidget);
  });

  testWidgets('キーボードが出たら、その上に逃げて隠れない', (tester) async {
    await pumpApp(tester);
    final before = tester.getRect(button);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    final after = tester.getRect(button);
    expect(after.bottom, lessThanOrEqualTo(800 - 300));
    expect(after.bottom, lessThan(before.bottom));
    expect(after.top, greaterThanOrEqualTo(0));
  });

  testWidgets('入力欄がボタンの場所に重なるなら、欄の上に出る', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('go-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field')));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final field = tester.getRect(find.byKey(const ValueKey('field')));
    final b = tester.getRect(button);
    expect(b.overlaps(field), isFalse);
  });

  testWidgets('iPhoneの下の安全領域(ホームバー)を避ける', (tester) async {
    await pumpApp(tester, padding: const EdgeInsets.only(bottom: 34));
    expect(tester.getRect(button).bottom, closeTo(800 - 34 - 16, 0.5));
  });

  testWidgets('下に操作バーがある画面では、その上に逃げて重ならない', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('go-bar')));
    await tester.pumpAndSettle();
    final bar = tester.getRect(find.byKey(const ValueKey('bottom-bar')));
    expect(tester.getRect(button).overlaps(bar), isFalse);
    // 戻ると角に戻る。
    await tester.tap(find.byKey(const ValueKey('back')));
    await tester.pumpAndSettle();
    expect(tester.getRect(button).bottom, closeTo(800 - 16, 0.5));
  });

  testWidgets('ログインの承認待ちは、秘書の画面を開かなくても右下にバッジと1行。5分で消える', (tester) async {
    svc.receive('approvals', {
      'items': [
        {
          'id': 'l1',
          'at': '2026-11-09T11:58:00+09:00',
          'kind': 'connector_login',
          'title': 'ログイン',
          'status': 'pending'
        }
      ]
    });
    await pumpApp(tester);
    expect(find.text('ログインの承認待ち'), findsOneWidget);
    expect(
        find.descendant(of: badge, matching: find.text('1')), findsOneWidget);
    // 5分を過ぎたら、出さない。
    svc.clock = () => _noon.add(const Duration(minutes: 4));
    svc.receive('status', {'at': '2026-11-09T12:03:00+09:00', 'alive': true});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('ログインの承認待ち'), findsNothing);
    expect(badge, findsNothing);
  });

  testWidgets('パネルでもログインの確認コードを大きく出し、音声の発言に印', (tester) async {
    svc.receive('approvals', {
      'items': [
        {
          'id': 'l1',
          'at': '2026-11-09T11:58:00+09:00',
          'kind': 'connector_login',
          'title': 'ログイン',
          'detail': '1234',
          'status': 'pending'
        }
      ]
    });
    svc.receive('chat:$_date:user', {
      'messages': [
        {
          'id': 'v1',
          'at': '2026-11-09T11:00:00+09:00',
          'from': 'voice',
          'text': '声で話した',
          'device': 'iphone',
        }
      ]
    });
    await pumpApp(tester);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('login-code-l1')), findsOneWidget);
    expect(find.text('1234'), findsOneWidget);
    expect(find.text('音声 ・ 声で話した'), findsOneWidget);
  });

  testWidgets('パネルに直近のやったことと「元に戻す」。押すと decisions に追記', (tester) async {
    final written = <(String, Map<String, dynamic>)>[];
    svc.writer = (key, data) async => written.add((key, data));
    svc.receive('undo', {
      'items': [
        {
          'id': 'u1',
          'kind': 'calendar_add',
          'title': '模試を追加',
          'at': '2026-11-09T11:00:00+09:00',
          'status': 'done',
        },
        {
          'id': 'u0',
          'kind': 'card_add',
          'title': '古い作業',
          'at': '2026-11-09T09:00:00+09:00',
          'status': 'done',
        },
      ]
    });
    await pumpApp(tester);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('panel-did')), findsOneWidget);
    expect(find.text('やったこと: 模試を追加'), findsOneWidget);
    expect(find.textContaining('古い作業'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('undo-button-u1')));
    await tester.pumpAndSettle();
    expect(find.text('「模試を追加」を元に戻しますか?'), findsOneWidget);
    await tester.tap(find.descendant(
        of: find.byType(CupertinoAlertDialog), matching: find.text('元に戻す')));
    await tester.pump();
    expect(written.single.$1, 'secretary:decisions');
    expect((written.single.$2['items'] as List).single,
        containsPair('decision', 'undo'));
    expect(find.text('戻しています…'), findsOneWidget);
  });

  testWidgets('設定の切り替えで、全画面から消える・戻る', (tester) async {
    await pumpApp(tester);
    expect(button, findsOneWidget);
    dock.enabled = false;
    await tester.pump();
    expect(button, findsNothing);
    await tester.tap(find.byKey(const ValueKey('go-agenda')));
    await tester.pumpAndSettle();
    expect(button, findsNothing);
    dock.enabled = true;
    await tester.pump();
    expect(button, findsOneWidget);
  });
}

class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) {
    void go(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    return Scaffold(
      body: ListView(children: [
        for (final p in ['agenda', 'cards'])
          TextButton(
              key: ValueKey('go-$p'),
              onPressed: () => go(_Page(p)),
              child: Text(p)),
        TextButton(
            key: const ValueKey('go-note'),
            onPressed: () => go(const _Note()),
            child: const Text('note')),
        TextButton(
            key: const ValueKey('go-secretary'),
            onPressed: () => go(const SecretaryScreen()),
            child: const Text('secretary')),
        TextButton(
            key: const ValueKey('go-field'),
            onPressed: () => go(const _FieldPage()),
            child: const Text('field')),
        TextButton(
            key: const ValueKey('go-bar'),
            onPressed: () => go(const _BarPage()),
            child: const Text('bar')),
      ]),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page(this.name);
  final String name;

  @override
  Widget build(BuildContext context) => Scaffold(
        key: ValueKey('page-$name'),
        appBar: AppBar(leading: BackButton(key: const ValueKey('back'))),
        body: const SizedBox.expand(),
      );
}

class _Note extends StatelessWidget {
  const _Note();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(leading: BackButton(key: const ValueKey('back'))),
        body: const Stack(children: [
          Positioned(
            bottom: 20,
            right: 28,
            child: FlightDock(
                showSecretary: true, secretarySlot: true),
          ),
        ]),
      );
}

class _FieldPage extends StatelessWidget {
  const _FieldPage();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: const Column(children: [
          Spacer(),
          Padding(
            padding: EdgeInsets.all(12),
            child: TextField(key: ValueKey('field')),
          ),
        ]),
      );
}

class _BarPage extends StatelessWidget {
  const _BarPage();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(leading: BackButton(key: const ValueKey('back'))),
        body: const Column(children: [
          Spacer(),
          SecretaryLift(
            child: SizedBox(
              key: ValueKey('bottom-bar'),
              height: 70,
              width: double.infinity,
              child: ColoredBox(color: Colors.blue),
            ),
          ),
        ]),
      );
}
