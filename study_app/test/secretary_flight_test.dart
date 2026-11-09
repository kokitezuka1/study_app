import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/secretary_service.dart';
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
  late List<(String, Map<String, dynamic>)> written;
  late List<String> reads;

  setUp(() {
    svc.resetForTest();
    svc.clock = () => _noon;
    written = [];
    reads = [];
    svc.writer = (key, data) async => written.add((key, data));
    svc.hasPending = (_) => false;
    svc.reader = (key) async {
      reads.add(key);
      return null;
    };
  });
  tearDown(svc.resetForTest);

  /// ノート画面と同じく、キャンバス(下)の上に右下のドックを重ねる。
  Future<List<PointerEvent>> pumpNote(
    WidgetTester tester, {
    bool showTimer = true,
    bool showSecretary = true,
  }) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final canvasEvents = <PointerEvent>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: Listener(
                key: const ValueKey('canvas'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: canvasEvents.add,
                onPointerMove: canvasEvents.add,
                onPointerUp: canvasEvents.add,
                child: const SizedBox.expand(),
              ),
            ),
            Positioned(
              bottom: 20,
              right: 28,
              child: FlightDock(
                  showTimer: showTimer, showSecretary: showSecretary),
            ),
          ],
        ),
      ),
    ));
    await tester.pump();
    return canvasEvents;
  }

  final button = find.byTooltip('秘書');
  final badge = find.byKey(const ValueKey('secretary-badge'));
  final openAll = find.byKey(const ValueKey('secretary-open-all'));

  testWidgets('右下に出て、タイマーの左に並んで重ならない', (tester) async {
    await pumpNote(tester);
    expect(button, findsOneWidget);
    final s = tester.getRect(button);
    final t = tester.getRect(find.byTooltip('タイマー'));
    expect(s.right, lessThan(t.left));
    expect(t.right, closeTo(900 - 28, 0.5));
    expect(t.bottom, closeTo(700 - 20, 0.5));
    expect(s.bottom, closeTo(t.bottom, 0.5));
    // 手書きの邪魔にならない大きさ。
    expect(s.width, lessThanOrEqualTo(60));
  });

  testWidgets('切り替えで消え、タイマーの位置は動かない', (tester) async {
    await pumpNote(tester);
    final before = tester.getRect(find.byTooltip('タイマー'));
    await pumpNote(tester, showSecretary: false);
    expect(button, findsNothing);
    expect(tester.getRect(find.byTooltip('タイマー')), before);
    await pumpNote(tester, showTimer: false);
    expect(button, findsOneWidget);
    expect(find.byTooltip('タイマー'), findsNothing);
  });

  testWidgets('バッジは未読の声かけ + 承認待ちの数', (tester) async {
    svc.receive('notes:$_date', {
      'notes': [_note('n1', 'a'), _note('n2', 'b')]
    });
    svc.receive('approvals', {
      'approvals': [
        {
          'id': 'a1',
          'at': '2026-11-09T08:00:00+09:00',
          'title': 'x',
          'status': 'pending'
        }
      ]
    });
    await pumpNote(tester);
    expect(
        find.descendant(of: badge, matching: find.text('3')), findsOneWidget);
    svc.markNotesSeen();
    await tester.pump();
    expect(
        find.descendant(of: badge, matching: find.text('1')), findsOneWidget);
  });

  testWidgets('新しい声かけは横に1行だけ数秒出て消える(最初からある分は出さない)', (tester) async {
    svc.receive('notes:$_date', {
      'notes': [_note('old', '前からある声かけ')]
    });
    await pumpNote(tester);
    expect(find.text('前からある声かけ'), findsNothing);
    svc.receive('notes:$_date', {
      'notes': [_note('old', '前からある声かけ'), _note('new', '提出が近いです')]
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('提出が近いです'), findsOneWidget);
    // 1行はボタンの左側(タイマーとは反対)。
    expect(tester.getRect(find.text('提出が近いです')).right,
        lessThan(tester.getRect(button).left));
    await tester.pump(SecretaryFlightButton.bannerDuration);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('提出が近いです'), findsNothing);
  });

  testWidgets('考え中のあいだだけ、アイコンが控えめに動く', (tester) async {
    await pumpNote(tester);
    double opacity() => tester
        .widget<Opacity>(find.byKey(const ValueKey('secretary-icon')))
        .opacity;
    expect(opacity(), 1);
    await svc.send('こんにちは', device: 'mac');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(opacity(), lessThan(1));
    expect(opacity(), greaterThan(0.5)); // 控えめ
    // 秘書が返事をしたら止まる。
    svc.receive('chat:$_date:secretary', {
      'messages': [
        {
          'id': 's1',
          'at': '2026-11-09T12:00:10+09:00',
          'from': 'secretary',
          'text': 'はい',
        }
      ]
    });
    await tester.pump();
    expect(opacity(), 1);
  });

  testWidgets('タップでパネルが開き、送ると考え中になる。開いている間だけ10秒ごとに読み直す', (tester) async {
    svc.receive('notes:$_date', {
      'notes': [_note('n1', '睡眠不足です')]
    });
    await pumpNote(tester);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('睡眠不足です'), findsOneWidget);
    expect(openAll, findsOneWidget);
    // 開くと見たことになり、印は消える。
    expect(badge, findsNothing);

    await tester.enterText(
        find.byKey(const ValueKey('secretary-input')), '数学は何時から?');
    await tester.tap(find.byKey(const ValueKey('secretary-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(written.where((w) => w.$1.endsWith(':user')), isNotEmpty);
    expect(find.text('数学は何時から?'), findsOneWidget);
    expect(find.byKey(const ValueKey('secretary-thinking')), findsOneWidget);

    // 開いている間は10秒ごとに読み直す。
    reads.clear();
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    expect(reads, isNotEmpty);
    expect(svc.watching, isTrue);

    // 閉じたら止まる。
    await tester.tapAt(const Offset(20, 20));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(svc.watching, isFalse);
    reads.clear();
    await tester.pump(const Duration(seconds: 30));
    expect(reads, isEmpty);
  });

  group('キャンバスのペン入力を奪わない', () {
    testWidgets('ボタン上のタップはキャンバスに届かない', (tester) async {
      final canvas = await pumpNote(tester);
      await tester.tap(button);
      await tester.pump();
      expect(canvas, isEmpty);
    });

    testWidgets('キャンバスで始めたペンの線が、ボタンの上を通っても途切れず、パネルも開かない',
        (tester) async {
      final canvas = await pumpNote(tester);
      final target = tester.getCenter(button);
      final pen = await tester.startGesture(const Offset(300, 300),
          kind: PointerDeviceKind.stylus);
      await pen.moveTo(target);
      await pen.moveTo(target + const Offset(-200, -100));
      await pen.up();
      await tester.pump();
      expect(canvas.whereType<PointerMoveEvent>().length, 2);
      expect(canvas.whereType<PointerUpEvent>().length, 1);
      expect(openAll, findsNothing);
    });

    testWidgets('ペンを下ろしている最中に手のひらがボタンに触れても反応しない', (tester) async {
      await pumpNote(tester);
      final pen = await tester.startGesture(const Offset(300, 300),
          kind: PointerDeviceKind.stylus);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(openAll, findsNothing);
      await pen.up();
      await tester.pump();
      // ペンを上げれば開く。
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(openAll, findsOneWidget);
    });
  });
}
