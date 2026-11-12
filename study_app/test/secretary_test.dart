import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/secretary_service.dart';
import 'package:study_app/screens/secretary_screen.dart';

/// 2026-11-09 12:00(日本時間)。
final _noon = DateTime.utc(2026, 11, 9, 3, 0);
const _date = '2026-11-09';

Map<String, dynamic> _msg(String id, String at, String from, String text,
        {String? replyTo, String? via}) =>
    {
      'id': id,
      'at': at,
      'from': from,
      'text': text,
      if (from == 'user') 'device': 'iphone',
      if (replyTo != null) 'replyTo': replyTo,
      if (via != null) 'via': via,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final svc = SecretaryService.instance;
  late DateTime now;
  late List<(String, Map<String, dynamic>)> written;
  late Map<String, Object?> remote;
  late List<String> reads;

  setUp(() {
    svc.resetForTest();
    now = _noon;
    svc.clock = () => now;
    written = [];
    remote = {};
    reads = [];
    svc.writer = (key, data) async => written.add((key, data));
    svc.hasPending = (_) => false;
    svc.reader = (key) async {
      reads.add(key);
      return remote[key];
    };
  });

  tearDown(svc.resetForTest);

  group('サーバーに無いキーを読みに行き続けない', () {
    test('404(null)だったキーは、同期で届くまで読み直さない。TTL が切れたら読み直す', () async {
      await svc.refresh();
      final first = List.of(reads);
      expect(first, isNotEmpty);
      reads.clear();
      await svc.refresh();
      expect(reads, isEmpty, reason: '全部無かったので、2回目は1件も読まない');

      // そのキーが同期で届いたら、次は読む。
      svc.receive('status', {'state': 'idle'});
      await svc.refresh();
      expect(reads, ['${SecretaryService.prefix}status']);

      // TTL が切れたら、また確かめる。
      reads.clear();
      now = now.add(SecretaryService.missingTtl + const Duration(seconds: 1));
      await svc.refresh();
      expect(reads, isNotEmpty);
    });

    test('サーバーにあるキーは、毎回読む(秘書の返事を早く見るため)', () async {
      remote['${SecretaryService.prefix}status'] = {'state': 'idle'};
      await svc.refresh(full: false);
      reads.clear();
      await svc.refresh(full: false);
      expect(reads, ['${SecretaryService.prefix}status']);
    });
  });

  group('会話の混ぜ方', () {
    test('自分と秘書の発言を時刻順に1本にし、同じ id は1通だけ出す', () {
      svc.receive('chat:$_date:user', {
        'messages': [
          _msg('u2', '2026-11-09T10:05:00+09:00', 'user', 'あとで'),
          _msg('u1', '2026-11-09T10:00:00+09:00', 'user', 'おはよう'),
          // 同じ id の重複
          _msg('u1', '2026-11-09T10:00:00+09:00', 'user', 'おはよう'),
        ],
      });
      svc.receive('chat:$_date:secretary', {
        'messages': [
          _msg('s1', '2026-11-09T10:01:00+09:00', 'secretary', 'おはよう。今日は…',
              replyTo: 'u1'),
          _msg('c1', '2026-11-09T09:59:00+09:00', 'claude-code', '進み具合を教えて'),
        ],
      });
      final all = svc.conversation();
      expect(all.map((m) => m.id), ['c1', 'u1', 's1', 'u2']);
    });

    test('壊れた形は無視する', () {
      svc.receive('chat:$_date:secretary', {
        'messages': [
          'ただの文字列',
          42,
          null,
          {
            'text': 'idなし',
            'at': '2026-11-09T10:00:00+09:00',
            'from': 'secretary'
          },
          {'id': 'a', 'text': 'atなし', 'from': 'secretary'},
          {'id': 'b', 'text': 'atが変', 'at': 'きのう', 'from': 'secretary'},
          {
            'id': 'c',
            'text': '',
            'at': '2026-11-09T10:00:00+09:00',
            'from': 'secretary'
          },
          {
            'id': 'd',
            'text': '知らない人',
            'at': '2026-11-09T10:00:00+09:00',
            'from': 'bot'
          },
          _msg('ok', '2026-11-09T10:02:00+09:00', 'secretary', 'これだけ'),
        ],
      });
      svc.receive('chat:$_date:user', {'messages': 'こわれている'});
      expect(svc.conversation().map((m) => m.id), ['ok']);
    });

    test('日付をさかのぼって、7日分まで読める', () {
      for (var i = 0; i < 9; i++) {
        final d = svc.dateBack(i);
        svc.receive('chat:$d:secretary', {
          'messages': [_msg('s$i', '${d}T10:00:00+09:00', 'secretary', '$i日前')],
        });
      }
      expect(svc.conversation().map((m) => m.id), ['s0']);
      expect(
          svc.conversation(daysBack: 3).map((m) => m.id), ['s2', 's1', 's0']);
      expect(svc.conversation(daysBack: 20).length, 7);
    });

    test('Claude Code の頼みごとと答えを見分ける', () {
      svc.receive('chat:$_date:secretary', {
        'messages': [
          _msg('c1', '2026-11-09T09:00:00+09:00', 'claude-code', '状況は?'),
          _msg('s1', '2026-11-09T09:01:00+09:00', 'secretary', '順調です',
              replyTo: 'c1'),
          _msg('s2', '2026-11-09T09:02:00+09:00', 'secretary', '別の話'),
        ],
      });
      final all = svc.conversation();
      bool via(String id) =>
          svc.viaClaudeCode(all.firstWhere((m) => m.id == id), all);
      expect(via('c1'), isTrue);
      expect(via('s1'), isTrue);
      expect(via('s2'), isFalse);
    });

    test('声かけ・承認待ちは配列でも {items: []} でも読み、壊れたものは捨てる', () {
      svc.receive('notes:$_date', {
        'items': [
          {
            'id': 'n1',
            'at': '2026-11-09T08:00:00+09:00',
            'title': '朝',
            'level': 'praise'
          },
          {
            'id': 'n2',
            'at': '2026-11-09T09:00:00+09:00',
            'title': '昼',
            'level': 'へんな値'
          },
          {'id': 'n3', 'title': 'atなし'},
          'x',
        ],
      });
      final notes = svc.notesToday();
      expect(notes.map((n) => n.id), ['n2', 'n1']);
      expect(notes.first.level, 'info');
      svc.receive('approvals', {
        'items': [
          {
            'id': 'a1',
            'at': '2026-11-09T08:00:00+09:00',
            'title': '予定を追加',
            'status': 'pending'
          },
          {
            'id': 'a2',
            'at': '2026-11-09T08:00:00+09:00',
            'title': '済み',
            'status': 'done'
          },
        ],
      });
      expect(svc.pendingApprovals().map((a) => a.id), ['a1']);
    });
  });

  group('送る・決める', () {
    test('送ると、自分の kv(今日の :user)だけに書く', () async {
      final m = await svc.send('  数学がわからない  ', device: 'ipad');
      expect(m, isNotNull);
      expect(written.length, 1);
      expect(written.single.$1, 'secretary:chat:$_date:user');
      final sent = (written.single.$2['messages'] as List).single as Map;
      expect(sent['from'], 'user');
      expect(sent['device'], 'ipad');
      expect(sent['text'], '数学がわからない');
      expect(sent['at'], '2026-11-09T12:00:00+09:00');
      expect(sent['id'], startsWith('ipad-'));
      // 空の送信は何もしない。
      expect(await svc.send('   '), isNull);
      expect(written.length, 1);
    });

    test('送ったものは追記される。ほかの端末が先に書いた分も消さない', () async {
      remote['secretary:chat:$_date:user'] = {
        'messages': [
          _msg('mac-1', '2026-11-09T11:00:00+09:00', 'user', 'Macから')
        ],
      };
      await svc.send('一通目');
      now = now.add(const Duration(minutes: 1));
      await svc.send('二通目');
      final texts = svc.conversation().map((m) => m.text).toList();
      expect(texts, ['Macから', '一通目', '二通目']);
      final last = written.last.$2['messages'] as List;
      expect(last.length, 3);
    });

    test('秘書側の kv は絶対に書かない(受け取っても、決めても、送っても)', () async {
      svc.receive('chat:$_date:secretary', {
        'messages': [
          _msg('s1', '2026-11-09T10:00:00+09:00', 'secretary', 'こんにちは')
        ]
      });
      svc.receive('notes:$_date', {'items': []});
      svc.receive('approvals', {
        'items': [
          {
            'id': 'a1',
            'at': '2026-11-09T08:00:00+09:00',
            'title': 'x',
            'status': 'pending'
          },
        ],
      });
      svc.receive('status', {'at': '2026-11-09T11:59:00+09:00', 'alive': true});
      await svc.send('はい');
      await svc.decide('a1', ok: true);
      expect(written.map((w) => w.$1).toSet(),
          {'secretary:chat:$_date:user', 'secretary:decisions'});
      expect(written.every((w) => !w.$1.endsWith(':secretary')), isTrue);
    });

    test('OK / やめる は decisions に追記し、承認待ちから消える', () async {
      svc.receive('approvals', {
        'items': [
          {
            'id': 'a1',
            'at': '2026-11-09T08:00:00+09:00',
            'title': 'カレンダーに追加',
            'status': 'pending'
          },
          {
            'id': 'a2',
            'at': '2026-11-09T08:30:00+09:00',
            'title': '下書き',
            'status': 'pending'
          },
        ],
      });
      expect(svc.pendingApprovals().length, 2);
      await svc.decide('a1', ok: true);
      await svc.decide('a2', ok: false);
      expect(svc.pendingApprovals(), isEmpty);
      final items = written.last.$2['items'] as List;
      expect(items.map((e) => (e as Map)['id']), unorderedEquals(['a1', 'a2']));
      expect(items.map((e) => (e as Map)['decision']),
          unorderedEquals(['ok', 'no']));
    });

    test('ほかの端末から届いた自分の会話に足りない分があれば、混ぜて書き直す', () async {
      await svc.send('Macで書いた');
      written.clear();
      // 別の端末の古い写しが届いた(自分の1通が入っていない)。
      svc.receive('chat:$_date:user', {
        'messages': [
          _msg('iphone-1', '2026-11-09T11:00:00+09:00', 'user', '別の端末')
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.conversation().map((m) => m.text), ['別の端末', 'Macで書いた']);
      expect(written.map((w) => w.$1), ['secretary:chat:$_date:user']);
    });

    test('サーバーに届かなくても、手元には残る', () async {
      svc.writer = (_, __) async => throw Exception('offline');
      svc.reader = (_) async => throw Exception('offline');
      await svc.send('オフラインで書く');
      expect(svc.conversation().map((m) => m.text), ['オフラインで書く']);
      expect(svc.lastError, isNotNull);
    });
  });

  group('返事待ちと秘書の状態', () {
    test('送った直後は考え中、90秒たつと返事なし、返事が来れば消える', () async {
      final m = (await svc.send('こんにちは'))!;
      SecretaryDelivery state() => svc.deliveryOf(m, all: svc.conversation());
      expect(state(), SecretaryDelivery.thinking);
      now = now.add(const Duration(seconds: 89));
      expect(state(), SecretaryDelivery.thinking);
      now = now.add(const Duration(seconds: 2));
      expect(state(), SecretaryDelivery.noReply);
      svc.receive('chat:$_date:secretary', {
        'messages': [
          _msg('s1', '2026-11-09T12:01:40+09:00', 'secretary', 'はい',
              replyTo: m.id),
        ],
      });
      expect(state(), SecretaryDelivery.replied);
    });

    test('サーバーに送れていないあいだは「未送信」', () async {
      svc.hasPending = (_) => true;
      final m = (await svc.send('届いてない'))!;
      expect(
          svc.deliveryOf(m, all: svc.conversation()), SecretaryDelivery.unsent);
    });

    test('status が10分以上古い、または alive でなければ止まっている', () {
      expect(svc.stalled, isFalse); // 情報がなければ警告しない
      svc.receive('status', {'at': '2026-11-09T11:55:00+09:00', 'alive': true});
      expect(svc.stalled, isFalse);
      svc.receive('status', {'at': '2026-11-09T11:49:00+09:00', 'alive': true});
      expect(svc.stalled, isTrue);
      svc.receive(
          'status', {'at': '2026-11-09T11:59:00+09:00', 'alive': false});
      expect(svc.stalled, isTrue);
    });

    test('見ていない声かけと承認待ちの数が、印の数になる', () {
      svc.receive('notes:$_date', {
        'items': [
          {'id': 'n1', 'at': '2026-11-09T08:00:00+09:00', 'title': 'a'},
          {'id': 'n2', 'at': '2026-11-09T09:00:00+09:00', 'title': 'b'},
        ],
      });
      svc.receive('approvals', {
        'items': [
          {
            'id': 'a1',
            'at': '2026-11-09T08:00:00+09:00',
            'title': 'x',
            'status': 'pending'
          },
        ],
      });
      expect(svc.badgeCount, 3);
      svc.markNotesSeen();
      expect(svc.badgeCount, 1);
    });

    test('読み直しは、今日の秘書の会話と status を毎回読む', () async {
      remote['secretary:chat:$_date:secretary'] = {
        'messages': [
          _msg('s1', '2026-11-09T10:00:00+09:00', 'secretary', 'やあ')
        ],
      };
      remote['secretary:notes:$_date'] = [
        {'id': 'n1', 'at': '2026-11-09T08:00:00+09:00', 'title': '声'},
      ];
      await svc.refresh(full: false);
      expect(reads, ['secretary:chat:$_date:secretary', 'secretary:status']);
      expect(svc.conversation().single.text, 'やあ');
      await svc.refresh();
      // 配列で書かれた声かけも読める。
      expect(svc.notesToday().single.title, '声');
    });
  });

  group('画面', () {
    Future<void> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: SecretaryScreen()));
      await tester.pump();
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
    }

    void seed() {
      remote['secretary:chat:$_date:user'] = {
        'messages': [
          _msg('u1', '2026-11-09T11:00:00+09:00', 'user', '数学の予定は?')
        ],
      };
      remote['secretary:chat:$_date:secretary'] = {
        'messages': [
          _msg('s1', '2026-11-09T11:00:30+09:00', 'secretary', '17時からです',
              replyTo: 'u1'),
          _msg('c1', '2026-11-09T11:30:00+09:00', 'claude-code', '今日の進み具合を教えて'),
          _msg('s2', '2026-11-09T11:30:20+09:00', 'secretary', '6割終わっています',
              replyTo: 'c1'),
        ],
      };
      remote['secretary:notes:$_date'] = [
        {
          'id': 'n1',
          'at': '2026-11-09T08:00:00+09:00',
          'title': '3日連続です',
          'body': 'いい調子',
          'level': 'praise'
        },
        {
          'id': 'n2',
          'at': '2026-11-09T09:00:00+09:00',
          'title': '提出が近い',
          'level': 'warn'
        },
        {
          'id': 'n3',
          'at': '2026-11-09T10:00:00+09:00',
          'title': '睡眠不足',
          'level': 'alert'
        },
        {
          'id': 'n4',
          'at': '2026-11-09T10:30:00+09:00',
          'title': 'お知らせ',
          'level': 'info'
        },
      ];
      remote['secretary:approvals'] = [
        {
          'id': 'a1',
          'at': '2026-11-09T08:00:00+09:00',
          'kind': 'calendar',
          'title': '模試を追加',
          'detail': '11/20 9:00',
          'status': 'pending'
        },
        {
          'id': 'a2',
          'at': '2026-11-09T08:10:00+09:00',
          'title': '先生への連絡',
          'status': 'pending'
        },
      ];
      remote['secretary:status'] = {
        'at': '2026-11-09T11:58:00+09:00',
        'alive': true
      };
    }

    testWidgets('声かけ・承認待ち・会話が出る', (tester) async {
      seed();
      await pump(tester);
      // 声かけ(新しい順・level の色)
      expect(find.text('今日の声かけ 4件'), findsOneWidget);
      final titles = ['お知らせ', '睡眠不足', '提出が近い', '3日連続です'];
      final ys = [for (final t in titles) tester.getTopLeft(find.text(t)).dy];
      expect(ys, orderedEquals([...ys]..sort()));
      Color colorOf(String level) => (tester
          .widget<Container>(find.byKey(ValueKey('note-color-$level')))
          .color)!;
      expect(colorOf('alert'), const Color(0xFFC25E68));
      expect(colorOf('warn'), const Color(0xFFC8935A));
      expect(colorOf('praise'), isNot(colorOf('info')));
      // 承認待ちのカード
      expect(find.text('承認待ち 2件'), findsOneWidget);
      // 会話: 自分は右、秘書は左、Claude Code の印
      expect(find.text('数学の予定は?'), findsOneWidget);
      expect(find.text('17時からです'), findsOneWidget);
      expect(find.text('Claude Code'), findsNWidgets(2));
      final mine = tester.getTopRight(find.text('数学の予定は?')).dx;
      final theirs = tester.getTopLeft(find.text('17時からです')).dx;
      expect(mine, greaterThan(theirs));
      // 秘書は動いている: 警告は出ない
      expect(find.byKey(const ValueKey('secretary-stalled')), findsNothing);
      // 声かけは見たことになる
      expect(svc.unreadNotes, isEmpty);
      await close(tester);
    });

    testWidgets('承認待ちを開いて、確認のあと OK / やめる を付ける', (tester) async {
      seed();
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('secretary-approvals-card')));
      await tester.pumpAndSettle();
      expect(find.text('模試を追加'), findsOneWidget);
      expect(find.text('先生への連絡'), findsOneWidget);

      // キャンセルすれば何も書かない。
      await tester.tap(find.byKey(const ValueKey('approval-ok-a1')));
      await tester.pumpAndSettle();
      expect(find.text('OKにしますか?'), findsOneWidget);
      await tester.tap(find.text('キャンセル'));
      await tester.pumpAndSettle();
      expect(written, isEmpty);

      await tester.tap(find.byKey(const ValueKey('approval-ok-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(CupertinoAlertDialog), matching: find.text('OK')));
      await tester.pumpAndSettle();
      expect(written.single.$1, 'secretary:decisions');
      expect(find.text('模試を追加'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('approval-no-a2')));
      await tester.pumpAndSettle();
      expect(find.text('やめますか?'), findsOneWidget);
      await tester.tap(find.descendant(
          of: find.byType(CupertinoAlertDialog), matching: find.text('やめる')));
      await tester.pumpAndSettle();
      expect(svc.pendingApprovals(), isEmpty);
      await close(tester);
    });

    testWidgets('送ると「送信済み・考え中」になり、90秒で返事なしと出る', (tester) async {
      seed();
      await pump(tester);
      await tester.enterText(
          find.byKey(const ValueKey('secretary-input')), 'ありがとう');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('secretary-send')));
      await tester.pump();
      await tester.pump();
      expect(find.text('ありがとう'), findsOneWidget);
      expect(find.text('送信済み・考え中…'), findsOneWidget);
      expect(written.map((w) => w.$1), ['secretary:chat:$_date:user']);

      now = now.add(const Duration(seconds: 95));
      await tester.pump(SecretaryService.pollInterval);
      await tester.pump();
      expect(find.textContaining('秘書が返事をしていません'), findsOneWidget);
      expect(find.text('送信済み・考え中…'), findsNothing);

      // 秘書が返事をしたら消える(10秒ごとの読み直しで届く)。
      final sent = svc.conversation().firstWhere((m) => m.text == 'ありがとう');
      remote['secretary:chat:$_date:secretary'] = {
        'messages': [
          ...((remote['secretary:chat:$_date:secretary'] as Map)['messages']
              as List),
          _msg('s9', '2026-11-09T12:01:00+09:00', 'secretary', 'どういたしまして',
              replyTo: sent.id),
        ],
      };
      await tester.pump(SecretaryService.pollInterval);
      await tester.pump();
      expect(find.text('どういたしまして'), findsOneWidget);
      expect(find.textContaining('秘書が返事をしていません'), findsNothing);
      await close(tester);
    });

    testWidgets('Enter で送り、Shift+Enter では送らない', (tester) async {
      seed();
      await pump(tester);
      final input = find.byKey(const ValueKey('secretary-input'));
      await tester.tap(input);
      await tester.enterText(input, 'こんにちは');
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(written, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(written.map((w) => w.$1), ['secretary:chat:$_date:user']);
      expect(find.text('こんにちは'), findsOneWidget);
      await close(tester);
    });

    testWidgets('秘書の状態が10分以上古ければ「止まっています」と上に出す', (tester) async {
      seed();
      remote['secretary:status'] = {
        'at': '2026-11-09T11:30:00+09:00',
        'alive': true
      };
      await pump(tester);
      expect(find.textContaining('秘書が止まっています'), findsOneWidget);
      await close(tester);
    });

    testWidgets('長押しでメニューが開き、コピーできる', (tester) async {
      seed();
      String? copied;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      await pump(tester);
      await tester.longPress(find.text('17時からです'));
      await tester.pumpAndSettle();
      expect(find.text('文字を選ぶ'), findsOneWidget);
      await tester.tap(find.text('コピー'));
      await tester.pumpAndSettle();
      expect(copied, '17時からです');
      await tester.pump(const Duration(seconds: 2));
      await close(tester);
    });

    testWidgets('閉じると、読み直しの見張りが止まる', (tester) async {
      seed();
      await pump(tester);
      expect(svc.watching, isTrue);
      await close(tester);
      expect(svc.watching, isFalse);
      reads.clear();
      await tester.pump(const Duration(seconds: 30));
      expect(reads, isEmpty);
    });
  });

  group('通知の受け取り(ntfy)', () {
    test('kv があれば読める(server が無ければ ntfy.sh)', () async {
      remote['secretary:ntfy'] = {'topic': 'abc-123'};
      final n = await svc.loadNtfy();
      expect(n, isNotNull);
      expect(n!.appUri.toString(), 'ntfy://ntfy.sh/abc-123');
      expect(n.subscribeUrl, 'https://ntfy.sh/abc-123');
      remote['secretary:ntfy'] = {
        'topic': 'x_y',
        'server': 'https://ntfy.example.com'
      };
      expect((await svc.loadNtfy())!.appUri.toString(),
          'ntfy://ntfy.example.com/x_y');
    });

    test('kv が無い・壊れた形・読めないときは null', () async {
      expect(await svc.loadNtfy(), isNull);
      for (final bad in <Object?>[
        'text',
        [1, 2],
        {'topic': ''},
        {'topic': 5},
        {'topic': 'a/b'},
        {'topic': 'ok', 'server': 'ftp://x'},
      ]) {
        remote['secretary:ntfy'] = bad;
        expect(await svc.loadNtfy(), isNull, reason: '$bad');
      }
      svc.reader = (_) async => throw Exception('offline');
      expect(await svc.loadNtfy(), isNull);
    });

    test('printnote://secretary だけを秘書のリンクとみなす', () {
      expect(isSecretaryLink(Uri.parse('printnote://secretary')), isTrue);
      expect(isSecretaryLink(Uri.parse('printnote:///secretary')), isTrue);
      expect(isSecretaryLink(Uri.parse('printnote://other')), isFalse);
      expect(isSecretaryLink(Uri.parse('https://secretary')), isFalse);
    });

    Future<void> openMenu(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: SecretaryScreen()));
      await tester.pump();
      await tester.tap(find.byTooltip('メニュー'));
      await tester.pumpAndSettle();
      expect(find.text('通知を受け取る(ntfy)'), findsOneWidget);
      await tester.tap(find.text('通知を受け取る(ntfy)'));
      await tester.pumpAndSettle();
    }

    Future<void> closeAll(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('メニューからシートが出て、購読とコピーができる(トピックは画面に出さない)', (tester) async {
      remote['secretary:ntfy'] = {'topic': 'secret-topic'};
      final launched = <Uri>[];
      secretaryLaunch = (u) async {
        launched.add(u);
        return true;
      };
      addTearDown(
          () => secretaryLaunch = (u) => throw StateError('テストで差し替え忘れ'));
      String? copied;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      await openMenu(tester);
      expect(find.text('iPhone に ntfy アプリを入れて、下のボタンで購読します'), findsOneWidget);
      expect(find.textContaining('secret-topic'), findsNothing);
      await tester.tap(find.text('ntfy で購読する'));
      await tester.pump();
      expect(
          launched.map((u) => u.toString()), ['ntfy://ntfy.sh/secret-topic']);
      await tester.tap(find.text('購読先をコピー'));
      await tester.pump();
      expect(copied, 'https://ntfy.sh/secret-topic');
      await tester.pump(const Duration(seconds: 3));
      await closeAll(tester);
    });

    testWidgets('ntfy を開けなければ App Store のページを開く', (tester) async {
      remote['secretary:ntfy'] = {'topic': 'abc'};
      final launched = <Uri>[];
      secretaryLaunch = (u) async {
        launched.add(u);
        return u.scheme != 'ntfy';
      };
      addTearDown(
          () => secretaryLaunch = (u) => throw StateError('テストで差し替え忘れ'));
      await openMenu(tester);
      await tester.tap(find.text('ntfy で購読する'));
      await tester.pump();
      expect(launched.last, ntfyAppStoreUri);
      await tester.pump(const Duration(seconds: 3));
      await closeAll(tester);
    });

    testWidgets('kv が無ければ「準備がまだです」', (tester) async {
      await openMenu(tester);
      expect(find.text('秘書の通知の準備がまだです'), findsOneWidget);
      expect(find.text('ntfy で購読する'), findsNothing);
      await closeAll(tester);
    });
  });

  group('秘書がやったこと・元に戻す', () {
    Map<String, dynamic> undo(String id, String status,
            {String at = '2026-11-09T10:00:00+09:00',
            String title = '模試を予定に追加',
            String kind = 'calendar_add',
            String? note}) =>
        {
          'id': id,
          'kind': kind,
          'title': title,
          'at': at,
          'day': '2026-11-09',
          'status': status,
          'how': '予定表に足した',
          if (note != null) 'note': note,
        };

    test('一覧の読み取り: あり・なし・壊れた形', () {
      expect(svc.undoItems(), isEmpty);
      svc.receive('undo', {
        'items': [
          undo('u1', 'done', at: '2026-11-09T09:00:00+09:00'),
          undo('u2', 'undone', at: '2026-11-09T11:00:00+09:00'),
          {'id': 'x'}, // 壊れた形
          'ゴミ',
          {'id': 'u3', 'title': 'a', 'at': '2026-11-09T08:00:00+09:00'},
        ],
        'updated': '2026-11-09T11:00:00+09:00',
      });
      expect(svc.undoItems().map((u) => u.id), ['u2', 'u1']);
      svc.receive('undo', {'items': 'こわれた'});
      expect(svc.undoItems(), isEmpty);
      expect(SecretaryService.parseUndo(null), isEmpty);
      expect(SecretaryService.parseUndo(42), isEmpty);
    });

    test('done だけ戻せる。状態に応じて変わる', () {
      svc.receive('undo', {
        'items': [
          undo('d', 'done'),
          undo('o', 'undone'),
          undo('f', 'undo_failed', note: '予定が変わっていました'),
          undo('r', 'reverted'),
        ]
      });
      expect(svc.canUndoId('d'), isTrue);
      for (final id in ['o', 'f', 'r']) {
        expect(svc.canUndoId(id), isFalse, reason: id);
      }
      expect(svc.undoState('f'), SecretaryUndoState.failed);
      expect(svc.undoState('r'), SecretaryUndoState.reverted);
    });

    test('戻す: decisions に正しい形で追記し(自分の kv だけ)、結果で状態が変わる', () async {
      svc.receive('undo', {
        'items': [undo('d', 'done')]
      });
      svc.receive('decisions', {
        'items': [
          {'id': 'a1', 'at': '2026-11-09T08:00:00+09:00', 'decision': 'ok'}
        ]
      });
      await svc.undo('d');
      expect(written.map((w) => w.$1), ['secretary:decisions']);
      final items = (written.single.$2['items'] as List).cast<Map>();
      expect(items.firstWhere((e) => e['id'] == 'd'), {
        'id': 'd',
        'at': '2026-11-09T12:00:00+09:00',
        'decision': 'undo',
      });
      // 既存の承認の書き方は壊さない。
      expect(items.firstWhere((e) => e['id'] == 'a1')['decision'], 'ok');
      expect(svc.undoState('d'), SecretaryUndoState.undoing);
      // 二重には送らない。
      await svc.undo('d');
      expect(written, hasLength(1));
      // サーバーが undone にしたら表示が変わる。
      svc.receive('undo', {
        'items': [undo('d', 'undone')]
      });
      expect(svc.undoState('d'), SecretaryUndoState.undone);
      // 待ちすぎたら、また押せる。
      svc.receive('undo', {
        'items': [undo('d', 'done')]
      });
      now = now.add(const Duration(minutes: 4));
      expect(svc.undoState('d'), SecretaryUndoState.available);
    });

    test('戻せないものは書かない・undo の決定は承認待ちに影響しない', () async {
      svc.receive('undo', {
        'items': [undo('o', 'undone')]
      });
      await svc.undo('o');
      expect(written, isEmpty);
      svc.receive('approvals', {
        'items': [
          {
            'id': 'o',
            'at': '2026-11-09T11:00:00+09:00',
            'title': '承認',
            'status': 'pending'
          }
        ]
      });
      svc.receive('decisions', {
        'items': [
          {'id': 'o', 'at': '2026-11-09T11:30:00+09:00', 'decision': 'undo'}
        ]
      });
      expect(svc.pendingApprovals().map((a) => a.id), ['o']);
    });

    test('声かけ kind=did の undoId', () {
      final n = SecretaryNote.fromJson({
        'id': 'n',
        'at': '2026-11-09T10:00:00+09:00',
        'kind': 'did',
        'title': '予定を足しました',
        'undoId': 'u9',
      })!;
      expect(n.canUndo, isTrue);
      expect(n.undoId, 'u9');
    });

    test('確認コードは detail から4桁の数字を取り出す。取れなければそのまま', () {
      SecretaryApproval ap(String detail) => SecretaryApproval.fromJson({
            'id': 'x',
            'at': '2026-11-09T11:58:00+09:00',
            'kind': 'connector_login',
            'title': 't',
            'detail': detail,
            'status': 'pending',
          })!;
      expect(ap('1234').confirmCode, '1234');
      expect(ap('コード: 0567 です').confirmCode, '0567');
      expect(ap('12345 と 9876').confirmCode, '9876');
      expect(ap('ABCD').confirmCode, 'ABCD');
      expect(ap('').confirmCode, '');
    });

    test('from:voice は本人の発言、via:voice の秘書の発言にも音声の印', () {
      svc.receive('chat:$_date:user', {
        'messages': [
          _msg('v1', '2026-11-09T10:00:00+09:00', 'voice', '今日の予定は?'),
        ],
      });
      svc.receive('chat:$_date:secretary', {
        'messages': [
          _msg('s1', '2026-11-09T10:01:00+09:00', 'secretary', '17時からです',
              replyTo: 'v1', via: 'voice'),
          _msg('s2', '2026-11-09T10:02:00+09:00', 'secretary', '文字の返事'),
        ],
      });
      final all = svc.conversation();
      expect(all.map((m) => m.id), ['v1', 's1', 's2']);
      expect(all[0].isUser, isTrue);
      expect(all.map((m) => m.isVoice), [true, true, false]);
    });

    test('connector_login は一番上。5分過ぎたら出ない', () {
      Map<String, dynamic> a(String id, String at, {String kind = ''}) => {
            'id': id,
            'at': at,
            'kind': kind,
            'title': id,
            'status': 'pending',
          };
      svc.receive('approvals', {
        'items': [
          a('old', '2026-11-09T07:00:00+09:00'),
          a('login', '2026-11-09T11:58:00+09:00', kind: 'connector_login'),
          a('expired', '2026-11-09T11:50:00+09:00', kind: 'connector_login'),
        ]
      });
      expect(svc.pendingApprovals().map((e) => e.id), ['login', 'old']);
      expect(svc.pendingLogins().map((e) => e.id), ['login']);
      expect(svc.badgeCount, 2);
      now = now.add(const Duration(minutes: 4));
      expect(svc.pendingLogins(), isEmpty);
      expect(svc.pendingApprovals().map((e) => e.id), ['old']);
    });

    Future<void> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: SecretaryScreen()));
      await tester.pump();
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
    }

    testWidgets('「秘書がやったこと」の欄: 新しい順・done だけ「元に戻す」・確認して追記', (tester) async {
      remote['secretary:undo'] = {
        'items': [
          undo('u1', 'done', at: '2026-11-09T09:00:00+09:00', title: '模試を追加'),
          undo('u2', 'undone',
              at: '2026-11-09T10:00:00+09:00', title: '英語の予定を移動'),
          undo('u3', 'undo_failed',
              at: '2026-11-08T10:00:00+09:00', title: '古い作業', note: '変更あり'),
        ],
      };
      await pump(tester);
      await tester.tap(find.text('秘書がやったこと'));
      await tester.pumpAndSettle();
      expect(find.text('模試を追加'), findsOneWidget);
      final y2 = tester.getTopLeft(find.text('英語の予定を移動')).dy;
      final y1 = tester.getTopLeft(find.text('模試を追加')).dy;
      final y3 = tester.getTopLeft(find.text('古い作業')).dy;
      expect(y2, lessThan(y1));
      expect(y1, lessThan(y3));
      expect(find.byKey(const ValueKey('undo-button-u1')), findsOneWidget);
      expect(find.byKey(const ValueKey('undo-button-u2')), findsNothing);
      expect(find.byKey(const ValueKey('undo-button-u3')), findsNothing);
      expect(find.text('戻しました'), findsOneWidget);
      expect(find.text('戻せませんでした(変更あり)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('undo-button-u1')));
      await tester.pumpAndSettle();
      expect(find.text('「模試を追加」を元に戻しますか?'), findsOneWidget);
      await tester.tap(find.text('キャンセル'));
      await tester.pumpAndSettle();
      expect(written, isEmpty);

      await tester.tap(find.byKey(const ValueKey('undo-button-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(CupertinoAlertDialog), matching: find.text('元に戻す')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(written.single.$1, 'secretary:decisions');
      expect(find.text('戻しています…'), findsOneWidget);
      expect(find.byKey(const ValueKey('undo-button-u1')), findsNothing);

      // サーバーが戻したら表示が変わる。
      svc.receive('undo', {
        'items': [
          undo('u1', 'undone', at: '2026-11-09T09:00:00+09:00', title: '模試を追加'),
        ]
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('戻しています…'), findsNothing);
      expect(find.text('戻しました'), findsOneWidget);
      await close(tester);
    });

    testWidgets('やったことが無ければ空の案内', (tester) async {
      await pump(tester);
      await tester.tap(find.text('秘書がやったこと'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('did-empty')), findsOneWidget);
      await close(tester);
    });

    testWidgets('声かけの kind=did にも「元に戻す」(undoId があるときだけ)', (tester) async {
      remote['secretary:notes:$_date'] = [
        {
          'id': 'n1',
          'at': '2026-11-09T10:00:00+09:00',
          'kind': 'did',
          'title': '模試を足しました',
          'undoId': 'u1',
        },
        {
          'id': 'n2',
          'at': '2026-11-09T09:00:00+09:00',
          'kind': 'did',
          'title': '戻せない作業',
        },
      ];
      await pump(tester);
      expect(find.byKey(const ValueKey('undo-button-u1')), findsOneWidget);
      expect(find.text('元に戻す'), findsOneWidget);
      await close(tester);
    });

    testWidgets('音声の発言は右側に「音声」の印、秘書の音声の返事にも印', (tester) async {
      remote['secretary:chat:$_date:user'] = {
        'messages': [
          _msg('v1', '2026-11-09T10:00:00+09:00', 'voice', '数学の予定は?'),
        ],
      };
      remote['secretary:chat:$_date:secretary'] = {
        'messages': [
          _msg('s1', '2026-11-09T10:01:00+09:00', 'secretary', '17時からです',
              replyTo: 'v1', via: 'voice'),
        ],
      };
      await pump(tester);
      expect(find.byKey(const ValueKey('voice-mark-v1')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mark-s1')), findsOneWidget);
      final mine = tester.getTopRight(find.text('数学の予定は?')).dx;
      final theirs = tester.getTopLeft(find.text('17時からです')).dx;
      expect(mine, greaterThan(theirs));
      await close(tester);
    });

    testWidgets('ログインの承認は承認待ちの一番上に、OK / やめる がすぐ押せる', (tester) async {
      remote['secretary:approvals'] = [
        {
          'id': 'a1',
          'at': '2026-11-09T08:00:00+09:00',
          'title': '模試を追加',
          'status': 'pending'
        },
        {
          'id': 'l1',
          'at': '2026-11-09T11:59:00+09:00',
          'kind': 'connector_login',
          'title': 'claude.ai からのログイン',
          'detail': '確認コード 4821',
          'status': 'pending'
        },
      ];
      await pump(tester);
      expect(find.text('claude.ai からログインしようとしています。あなたですか?'), findsOneWidget);
      expect(find.text('ブラウザに出ているコードと同じか確かめてください:'), findsOneWidget);
      expect(
          tester.widget<Text>(find.byKey(const ValueKey('login-code-l1'))).data,
          '4821');
      final login =
          tester.getTopLeft(find.byKey(const ValueKey('login-card-l1')));
      final card = tester
          .getTopLeft(find.byKey(const ValueKey('secretary-approvals-card')));
      expect(login.dy, lessThan(card.dy));
      expect(find.text('承認待ち 1件'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('login-ok-l1')));
      await tester.pumpAndSettle();
      final items = (written.single.$2['items'] as List).cast<Map>();
      expect(items.single, {
        'id': 'l1',
        'at': '2026-11-09T12:00:00+09:00',
        'decision': 'ok',
      });
      expect(find.byKey(const ValueKey('login-card-l1')), findsNothing);
      await close(tester);
    });
  });
}
