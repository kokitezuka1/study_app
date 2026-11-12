import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/hlc.dart';

// ---- 部品のJSON(モデルの toJson と同じ形。v・z・gone は付けない) ----

Map<String, dynamic> stroke(String id) => {
      'id': id,
      'color': 0,
      'width': 2.0,
      'marker': false,
      'pts': [0.0, 0.0, 1.0, 1.0],
    };

Map<String, dynamic> note(String id, String text) => {
      'id': id,
      'rect': [0.0, 0.0, 10.0, 10.0],
      'text': text,
      'color': 0,
      'fs': 24.0,
    };

Map<String, dynamic> page(String id,
        {List<Map<String, dynamic>> strokes = const [],
        List<Map<String, dynamic>> notes = const []}) =>
    {
      'id': id,
      'img': 'k',
      'w': 100.0,
      'h': 100.0,
      'strokes': strokes,
      'stickers': <Object>[],
      'textNotes': notes,
      'imageNotes': <Object>[],
      'questions': <Object>[],
    };

Map<String, dynamic> doc(List<Map<String, dynamic>> pages,
        {String title = 't', List<Map<String, dynamic>> chat = const []}) =>
    {
      'id': 'n',
      'title': title,
      'updated': '2026-11-13T00:00:00.000',
      'pages': pages,
      'chat': chat,
    };

Map<String, dynamic> copy(Map<String, dynamic> m) =>
    (jsonDecode(jsonEncode(m)) as Map).cast<String, dynamic>();

/// モデルの toJson が返す形(版・z・墓石を持たない)にする。
Map<String, dynamic> strip(Map<String, dynamic> d) {
  final out = copy(d);
  for (final k in ['pagesGone', 'mv', 'metaGone']) {
    out.remove(k);
  }
  for (final f in DocCrdt.listFields) {
    for (final e in (out[f] as List? ?? const [])) {
      (e as Map)
        ..remove('v')
        ..remove('z');
    }
  }
  for (final p in out['pages'] as List) {
    (p as Map)
      ..remove('v')
      ..remove('z')
      ..remove('gone');
    for (final k in DocCrdt.elementKeys) {
      for (final e in p[k] as List) {
        (e as Map)
          ..remove('v')
          ..remove('z');
      }
    }
  }
  return out;
}

List<Map<String, dynamic>> strokesOf(Map<String, dynamic> d, [String id = 'p']) =>
    [
      for (final p in d['pages'] as List)
        if ((p as Map)['id'] == id)
          for (final s in p['strokes'] as List) (s as Map).cast<String, dynamic>(),
    ];

List<String> strokeIds(Map<String, dynamic> d, [String id = 'p']) =>
    [for (final s in strokesOf(d, id)) s['id'] as String];

String? textOf(Map<String, dynamic> d, String noteId, [String id = 'p']) {
  for (final p in d['pages'] as List) {
    if ((p as Map)['id'] != id) continue;
    for (final n in p['textNotes'] as List) {
      if ((n as Map)['id'] == noteId) return n['text'] as String;
    }
  }
  return null;
}

/// 1台の端末。画面の内容(state)と、版を付ける基準(basis)を持つ。
class Rep {
  Rep(String device, {int Function()? now})
      : hlc = Hlc(device: device, now: now ?? (() => 1000000000000));

  final Hlc hlc;
  late Map<String, dynamic> state;
  late Map<String, dynamic> basis;

  Rep load(Map<String, dynamic> d) {
    state = copy(d);
    basis = copy(d);
    return this;
  }

  /// 画面の内容を[change]で直して保存する(差から版を付ける)。
  void edit(void Function(Map<String, dynamic> own) change) {
    final own = strip(state);
    change(own);
    state = DocCrdt.stamp(own, basis, hlc);
    basis = state;
  }

  /// 相手の内容を受け取って混ぜる(画面にも反映されるので、基準も進む)。
  void receive(Map<String, dynamic> other) {
    hlc.observe(DocCrdt.maxVersion(other));
    state = DocCrdt.mergeDoc(state, other);
    basis = state;
  }

  List<Map<String, dynamic>> strokes(List<dynamic> own, [String id = 'p']) => [
        for (final p in own)
          if ((p as Map)['id'] == id)
            for (final s in p['strokes'] as List) (s as Map).cast<String, dynamic>(),
      ];
}

void main() {
  group('Hlc', () {
    test('tick は必ず増え、observe で受け取った版より大きくなる', () {
      var now = 5000000000000;
      final a = Hlc(device: 'a', now: () => now);
      final v1 = a.tick();
      final v2 = a.tick();
      expect(v2.compareTo(v1), greaterThan(0));
      now -= 100000; // 時計が戻っても、逆戻りしない
      expect(a.tick().compareTo(v2), greaterThan(0));
      a.observe('9000000000000-0005-b');
      expect(a.tick().compareTo('9000000000000-0005-b'), greaterThan(0));
      expect(Hlc.millisOf(a.tick()), 9000000000000);
    });

    test('保存した値から続けると、再起動しても逆戻りしない', () {
      final a = Hlc(device: 'a', now: () => 1000);
      a.observe('7000000000000-0003-x');
      final saved = a.current;
      final b = Hlc(device: 'a', now: () => 1000)..restore(saved);
      expect(b.tick().compareTo(saved), greaterThan(0));
      expect(Hlc.parse('0'), isNull);
    });
  });

  group('混ぜ方', () {
    test('線を消した端末と、その線を知っている古い端末: どちらの順に混ぜても消える', () {
      final base = doc([
        page('p', strokes: [stroke('s1'), stroke('s2')])
      ]);
      final a = Rep('a').load(base);
      final b = Rep('b').load(base);
      a.edit((own) => ((own['pages'] as List).first['strokes'] as List)
          .removeWhere((s) => (s as Map)['id'] == 's1'));
      final ab = DocCrdt.mergeDoc(a.state, b.state);
      final ba = DocCrdt.mergeDoc(b.state, a.state);
      expect(strokeIds(ab), ['s2']);
      expect(strokeIds(ba), ['s2']);
      expect(DocCrdt.deepEq(ab, ba), isTrue);
    });

    test('消した線は、古い端末が何度送り直しても戻らない', () {
      final base = doc([
        page('p', strokes: [stroke('s1')])
      ]);
      final a = Rep('a').load(base);
      final b = Rep('b').load(base);
      a.edit((own) =>
          ((own['pages'] as List).first['strokes'] as List).clear());
      b.receive(a.state);
      b.receive(base); // 古い内容が戻ってきても
      a.receive(b.state);
      expect(strokeIds(a.state), isEmpty);
      expect(strokeIds(b.state), isEmpty);
    });

    test('同じページに別々に足した線・文字は、両方残る。古い内容を送られても消えない', () {
      final base = doc([page('p', strokes: [stroke('s1')])]);
      final a = Rep('a').load(base);
      final b = Rep('b').load(base);
      a.edit((own) {
        final p = (own['pages'] as List).first as Map;
        (p['textNotes'] as List).add(note('t1', 'Aの文字'));
        (p['strokes'] as List).add(stroke('sa'));
      });
      b.edit((own) =>
          ((own['pages'] as List).first['strokes'] as List).add(stroke('sb')));
      final ab = DocCrdt.mergeDoc(a.state, b.state);
      final ba = DocCrdt.mergeDoc(b.state, a.state);
      for (final m in [ab, ba]) {
        expect(strokeIds(m).toSet(), {'s1', 'sa', 'sb'});
        expect(textOf(m, 't1'), 'Aの文字');
      }
      expect(DocCrdt.deepEq(ab, ba), isTrue);
      // Bが古い内容(Aの文字を知らない)を送っても、Aの文字は消えない。
      final stale = DocCrdt.mergeDoc(a.state, b.state);
      expect(textOf(stale, 't1'), 'Aの文字');
    });

    test('同じテキストボックスを両方で直したら、後に直した方。どちらの端末でも同じ', () {
      final base = doc([page('p', notes: [note('t1', '元')])]);
      final a = Rep('a', now: () => 1000000001000).load(base);
      final b = Rep('b', now: () => 1000000002000).load(base);
      a.edit((own) => ((own['pages'] as List).first['textNotes'] as List)
          .first['text'] = 'A');
      b.edit((own) => ((own['pages'] as List).first['textNotes'] as List)
          .first['text'] = 'B');
      final ab = DocCrdt.mergeDoc(a.state, b.state);
      final ba = DocCrdt.mergeDoc(b.state, a.state);
      expect(textOf(ab, 't1'), 'B');
      expect(DocCrdt.deepEq(ab, ba), isTrue);
      // 同じ時刻でも、どちらの端末でも同じ答え。
      final c = Rep('c').load(base), d = Rep('d').load(base);
      c.edit((o) => ((o['pages'] as List).first['textNotes'] as List)
          .first['text'] = 'C');
      d.edit((o) => ((o['pages'] as List).first['textNotes'] as List)
          .first['text'] = 'D');
      expect(
          DocCrdt.deepEq(
              DocCrdt.mergeDoc(c.state, d.state), DocCrdt.mergeDoc(d.state, c.state)),
          isTrue);
    });

    test('元に戻すで復活させた線は、相手に古い墓石があっても復活したまま', () {
      final base = doc([page('p', strokes: [stroke('s1')])]);
      final a = Rep('a').load(base);
      final b = Rep('b').load(base);
      a.edit((own) => ((own['pages'] as List).first['strokes'] as List).clear());
      b.receive(a.state); // Bは墓石を知る
      // Aが元に戻す(同じ線がもう一度現れる)
      a.edit((own) =>
          ((own['pages'] as List).first['strokes'] as List).add(stroke('s1')));
      expect(strokeIds(a.state), ['s1']);
      final ab = DocCrdt.mergeDoc(a.state, b.state);
      final ba = DocCrdt.mergeDoc(b.state, a.state);
      expect(strokeIds(ab), ['s1']);
      expect(strokeIds(ba), ['s1']);
      expect((strokesOf(ab).single['v'] as String).compareTo('0'), greaterThan(0));
      b.receive(a.state);
      expect(strokeIds(b.state), ['s1']);
    });

    test('時計が5分ずれた端末どうしでも、後から直した方が勝つ(受信で時計が進む)', () {
      final base = doc([page('p', notes: [note('t1', '元')])]);
      const t = 1800000000000;
      final fast = Rep('fast', now: () => t).load(base);
      final slow = Rep('slow', now: () => t - 5 * 60 * 1000).load(base);
      fast.edit((own) => ((own['pages'] as List).first['textNotes'] as List)
          .first['text'] = '先(進んだ時計)');
      slow.receive(fast.state); // 受け取ると、遅い時計も追いつく
      slow.edit((own) => ((own['pages'] as List).first['textNotes'] as List)
          .first['text'] = '後(遅れた時計)');
      fast.receive(slow.state);
      expect(textOf(fast.state, 't1'), '後(遅れた時計)');
      expect(textOf(slow.state, 't1'), '後(遅れた時計)');
      // 受け取らずに直した場合は、時計が進んでいる方が勝つ(それが時計の限界)。
      final slow2 = Rep('slow', now: () => t - 5 * 60 * 1000).load(base);
      slow2.edit((own) => ((own['pages'] as List).first['textNotes'] as List)
          .first['text'] = '知らずに直した');
      expect(Hlc.millisOf(versionOfNote(slow2.state)),
          lessThan(Hlc.millisOf(versionOfNote(fast.state))));
    });

    test('古いデータ(v・z・gone なし)を読み、混ぜ、版を付けられる', () {
      final legacyA = doc([
        page('p', strokes: [stroke('s1'), stroke('s2')], notes: [note('t', 'a')])
      ]);
      final legacyB = doc([
        page('p', strokes: [stroke('s1'), stroke('s3')], notes: [note('t', 'b')])
      ]);
      final ab = DocCrdt.mergeDoc(legacyA, legacyB);
      final ba = DocCrdt.mergeDoc(legacyB, legacyA);
      expect(DocCrdt.deepEq(ab, ba), isTrue);
      expect(strokeIds(ab).toSet(), {'s1', 's2', 's3'});
      // 変わっていなければ、混ぜても形は変わらない(送り直しにならない)。
      expect(DocCrdt.deepEq(DocCrdt.mergeDoc(legacyA, legacyA), legacyA), isTrue);
      // 古い内容に版を付けて保存できる。変わっていない部品は版なしのまま。
      final r = Rep('a').load(legacyA);
      r.edit((own) =>
          ((own['pages'] as List).first['strokes'] as List).add(stroke('new')));
      final s = {for (final e in strokesOf(r.state)) e['id']: e};
      expect(s['s1']!['v'], isNull);
      expect(s['new']!['v'], isNotNull);
      expect(strokeIds(r.state), ['s1', 's2', 'new']);
    });

    test('古い版のアプリが送ったページ(墓石なし)は、何も消さない', () {
      final a = Rep('a').load(doc([
        page('p', strokes: [stroke('s1'), stroke('s2')])
      ]));
      a.edit((own) => ((own['pages'] as List).first['strokes'] as List)
          .removeWhere((s) => (s as Map)['id'] == 's1'));
      // 古いアプリのページ: s2 を知らず、s9 を足している。s1 は(消したことを知らず)持っている。
      final oldPage = page('p', strokes: [stroke('s1'), stroke('s9')]);
      final adopted = DocCrdt.adoptLegacyPage(
          oldPage, (a.state['pages'] as List).first as Map, 1000000000000);
      final merged = DocCrdt.mergeDoc(a.state, doc([adopted]));
      expect(strokeIds(merged).toSet(), {'s2', 's9'},
          reason: 's2 は消えず、s1 は墓石で消えたまま、s9 は足される');
    });

    test('古い版のアプリが直した部品は、送られた時刻で比べる', () {
      final base = doc([page('p', notes: [note('t1', '元')])]);
      final a = Rep('a', now: () => 1000000005000).load(base);
      a.edit((own) => ((own['pages'] as List).first['textNotes'] as List)
          .first['text'] = '新アプリで直した');
      final old = page('p', notes: [note('t1', '古いアプリで直した')]);
      // 古いアプリの方が後に送った。
      final later = DocCrdt.adoptLegacyPage(
          old, (a.state['pages'] as List).first as Map, 1000000009000);
      expect(textOf(DocCrdt.mergeDoc(a.state, doc([later])), 't1'), '古いアプリで直した');
      // 先に送っていた。
      final earlier = DocCrdt.adoptLegacyPage(
          old, (a.state['pages'] as List).first as Map, 1000000001000);
      expect(textOf(DocCrdt.mergeDoc(a.state, doc([earlier])), 't1'), '新アプリで直した');
    });

    test('ページの削除・追加・並べ替えも混ざる。消したページは戻らない', () {
      final base = doc([page('a'), page('b'), page('c')]);
      final x = Rep('x').load(base);
      final y = Rep('y').load(base);
      x.edit((own) => (own['pages'] as List).removeAt(1)); // b を消す
      y.edit((own) => (own['pages'] as List).insert(1, page('n'))); // a の後ろに n
      final xy = DocCrdt.mergeDoc(x.state, y.state);
      final yx = DocCrdt.mergeDoc(y.state, x.state);
      expect(DocCrdt.deepEq(xy, yx), isTrue);
      expect([for (final p in xy['pages'] as List) (p as Map)['id']],
          ['a', 'n', 'c']);
      y.receive(x.state);
      expect([for (final p in y.state['pages'] as List) (p as Map)['id']],
          ['a', 'n', 'c']);
      // 先頭のページを最後へ動かす。
      x.receive(y.state);
      x.edit((own) {
        final pages = own['pages'] as List;
        pages.add(pages.removeAt(0));
      });
      y.receive(x.state);
      expect([for (final p in y.state['pages'] as List) (p as Map)['id']],
          ['n', 'c', 'a']);
    });

    test('ノート情報(題名)は欄ごと、チャットなどの一覧は1件ごとに混ざる', () {
      final base = doc([page('p')], chat: [
        {'role': 'user', 'text': 'こんにちは', 'created': '2026-11-13T00:00:01'},
      ]);
      final a = Rep('a').load(base);
      final b = Rep('b').load(base);
      a.edit((own) {
        own['title'] = 'A題';
        (own['chat'] as List).add(
            {'role': 'model', 'text': 'Aの返事', 'created': '2026-11-13T00:00:02'});
      });
      b.edit((own) => (own['chat'] as List).add(
          {'role': 'user', 'text': 'Bの発言', 'created': '2026-11-13T00:00:03'}));
      final ab = DocCrdt.mergeDoc(a.state, b.state);
      expect(DocCrdt.deepEq(ab, DocCrdt.mergeDoc(b.state, a.state)), isTrue);
      expect(ab['title'], 'A題');
      expect([for (final m in ab['chat'] as List) (m as Map)['text']],
          ['こんにちは', 'Aの返事', 'Bの発言']);
      // 消したメッセージは戻らない。
      a.edit((own) => (own['chat'] as List).removeAt(0));
      final merged = DocCrdt.mergeDoc(a.state, b.state);
      expect([for (final m in merged['chat'] as List) (m as Map)['text']],
          ['Aの返事', 'Bの発言']);
    });

    test('保存の基準が Hive より古くても、相手にだけある部品を墓石にしない', () {
      final hive0 = doc([page('p', strokes: [stroke('s1')])]);
      final hive = Rep('r').load(hive0);
      // 相手が s2 を足し、Hive に入った。
      final remote = Rep('r').load(hive0)
        ..edit((own) =>
            ((own['pages'] as List).first['strokes'] as List).add(stroke('s2')));
      hive.receive(remote.state);
      // この画面は古い内容(s1 だけ)を知っていて、s3 を足して保存する。
      final model = strip(hive0);
      final basis = DocCrdt.alignBasis(model, hive.state);
      final own = copy(model);
      ((own['pages'] as List).first['strokes'] as List).add(stroke('s3'));
      final stamped = DocCrdt.stamp(own, basis, Hlc(device: 'me'));
      expect((stamped['pages'] as List).first['gone'], isNull,
          reason: 's2 を知らない書き手は、s2 を消したことにしない');
      final written = DocCrdt.mergeDoc(stamped, hive.state);
      expect(strokeIds(written).toSet(), {'s1', 's2', 's3'});
      // 基準が画面より古い Hive(未反映)でも同じ。
      final stale = DocCrdt.stamp(own, hive0, Hlc(device: 'me'));
      expect(strokeIds(DocCrdt.mergeDoc(stale, hive.state)).toSet(),
          {'s1', 's2', 's3'});
    });

    test('墓石は60日より古いものを捨てる', () {
      final old = Hlc.fromMillis(
          DateTime.now().subtract(const Duration(days: 90)).millisecondsSinceEpoch);
      final recent = Hlc.fromMillis(
          DateTime.now().subtract(const Duration(days: 3)).millisecondsSinceEpoch);
      final a = doc([page('p')])
        ..['pagesGone'] = {'x': old, 'y': recent};
      final b = doc([page('q')]);
      final m = DocCrdt.mergeDoc(a, b, gcBeforeMs: DocCrdt.gcBefore());
      expect((m['pagesGone'] as Map).keys, ['y']);
      final withTomb = doc([
        {
          ...page('p'),
          'gone': {'s1': old, 's2': recent}
        }
      ]);
      final merged = DocCrdt.mergePage((withTomb['pages'] as List).first as Map,
          page('p', strokes: [stroke('s9')]),
          gcBeforeMs: DocCrdt.gcBefore());
      expect((merged['gone'] as Map).keys, ['s2']);
    });
  });

  group('性質テスト(ランダムな操作列)', () {
    Map<String, dynamic> randomWorld(Random rnd, List<Rep> reps,
        {required bool pageDeletes, required int steps}) {
      var counter = 0;
      String fresh(String p) => '$p${counter++}_${rnd.nextInt(1 << 20)}';
      for (var i = 0; i < steps; i++) {
        final r = reps[rnd.nextInt(reps.length)];
        switch (rnd.nextInt(10)) {
          case 0 || 1: // 線を足す
            r.edit((own) {
              final pages = own['pages'] as List;
              if (pages.isEmpty) return;
              final p = pages[rnd.nextInt(pages.length)] as Map;
              final list = p['strokes'] as List;
              list.insert(rnd.nextInt(list.length + 1), stroke(fresh('s')));
            });
          case 2 || 3: // 線を消す
            r.edit((own) {
              for (final p in own['pages'] as List) {
                final list = (p as Map)['strokes'] as List;
                if (list.isNotEmpty && rnd.nextInt(3) == 0) {
                  list.removeAt(rnd.nextInt(list.length));
                }
              }
            });
          case 4: // 線を動かす(並べ替え)
            r.edit((own) {
              for (final p in own['pages'] as List) {
                final list = (p as Map)['strokes'] as List;
                if (list.length > 1) {
                  final e = list.removeAt(rnd.nextInt(list.length));
                  list.insert(rnd.nextInt(list.length + 1), e);
                }
              }
            });
          case 5: // 文字を足す・直す
            r.edit((own) {
              final pages = own['pages'] as List;
              if (pages.isEmpty) return;
              final p = pages[rnd.nextInt(pages.length)] as Map;
              final notes = p['textNotes'] as List;
              if (notes.isEmpty || rnd.nextBool()) {
                notes.add(note(fresh('t'), 'x${rnd.nextInt(100)}'));
              } else {
                (notes[rnd.nextInt(notes.length)] as Map)['text'] =
                    'y${rnd.nextInt(100)}';
              }
            });
          case 6: // ページを足す
            r.edit((own) {
              final pages = own['pages'] as List;
              pages.insert(rnd.nextInt(pages.length + 1), page(fresh('p')));
            });
          case 7: // ページを消す
            if (!pageDeletes) continue;
            r.edit((own) {
              final pages = own['pages'] as List;
              if (pages.length > 1) pages.removeAt(rnd.nextInt(pages.length));
            });
          case 8: // 題名・チャット
            r.edit((own) {
              if (rnd.nextBool()) {
                own['title'] = 'T${rnd.nextInt(5)}';
              } else {
                (own['chat'] as List).add({
                  'role': 'user',
                  'text': fresh('c'),
                  'created': '2026-11-13T00:00:${10 + rnd.nextInt(40)}'
                });
              }
            });
          default: // 誰かから受け取る
            final other = reps[rnd.nextInt(reps.length)];
            if (!identical(other, r)) r.receive(other.state);
        }
      }
      return {};
    }

    List<Rep> newReps(Random rnd, {bool legacy = false}) {
      final base = doc([
        page('p0', strokes: [stroke('b1'), stroke('b2')], notes: [note('bt', '元')]),
        page('p1'),
      ]);
      return [
        for (var i = 0; i < 3; i++)
          Rep('dev$i', now: () => 1000000000000 + rnd.nextInt(20000)).load(base),
      ];
    }

    test('200通りの操作列: 受け取り合って落ち着くと、3台が同じ内容になる(ページ削除あり)', () {
      for (var seed = 0; seed < 200; seed++) {
        final rnd = Random(seed);
        final reps = newReps(rnd);
        randomWorld(rnd, reps, pageDeletes: true, steps: 40);
        // サーバー経由の送受信: 混ぜて、違えば書き戻す。順番はランダム。
        var server = reps.first.state;
        for (var round = 0; round < 8; round++) {
          var wrote = false;
          final order = [0, 1, 2]..shuffle(rnd);
          for (final i in order) {
            final merged = DocCrdt.mergeDoc(reps[i].state, server);
            reps[i].hlc.observe(DocCrdt.maxVersion(server));
            if (!DocCrdt.deepEq(merged, server)) {
              server = merged;
              wrote = true;
            }
            if (!DocCrdt.deepEq(merged, reps[i].state)) {
              reps[i].state = merged;
              reps[i].basis = merged;
              wrote = true;
            }
          }
          if (!wrote) break;
          expect(round, lessThan(7), reason: 'seed $seed: 落ち着かない(送り合いが止まらない)');
        }
        for (final r in reps) {
          expect(DocCrdt.deepEq(r.state, server), isTrue, reason: 'seed $seed');
        }
      }
    });

    test('200通りの操作列: 可換・結合的・冪等(ページ削除なし)', () {
      for (var seed = 1000; seed < 1200; seed++) {
        final rnd = Random(seed);
        final reps = newReps(rnd);
        randomWorld(rnd, reps, pageDeletes: false, steps: 40);
        final [a, b, c] = [for (final r in reps) r.state];
        bool eq(Map<String, dynamic> x, Map<String, dynamic> y) =>
            DocCrdt.deepEq(x, y);
        expect(eq(DocCrdt.mergeDoc(a, b), DocCrdt.mergeDoc(b, a)), isTrue,
            reason: 'seed $seed 可換');
        expect(
            eq(DocCrdt.mergeDoc(DocCrdt.mergeDoc(a, b), c),
                DocCrdt.mergeDoc(a, DocCrdt.mergeDoc(b, c))),
            isTrue,
            reason: 'seed $seed 結合');
        expect(
            eq(DocCrdt.mergeDoc(DocCrdt.mergeDoc(a, b), c),
                DocCrdt.mergeDoc(DocCrdt.mergeDoc(c, a), b)),
            isTrue,
            reason: 'seed $seed 順序');
        expect(eq(DocCrdt.mergeDoc(a, a), a), isTrue, reason: 'seed $seed 冪等');
        final ab = DocCrdt.mergeDoc(a, b);
        expect(eq(DocCrdt.mergeDoc(ab, b), ab), isTrue, reason: 'seed $seed 冪等2');
        expect(eq(DocCrdt.mergeDoc(ab, a), ab), isTrue, reason: 'seed $seed 冪等3');
      }
    });

    test('2台がずれた内容を混ぜ合ったあとは、もう送り合わない(送り直しの無限ループがない)', () {
      // 古いデータ(版なし)から始めて、両方で直す。
      final base = doc([
        page('p', strokes: [stroke('s1'), stroke('s2')], notes: [note('t', '元')])
      ]);
      final a = Rep('a').load(base);
      final b = Rep('b').load(base);
      a.edit((own) {
        final p = (own['pages'] as List).first as Map;
        (p['strokes'] as List).removeAt(0);
        (p['textNotes'] as List).first['text'] = 'A';
      });
      b.edit((own) {
        final p = (own['pages'] as List).first as Map;
        (p['strokes'] as List).add(stroke('sb'));
        (p['textNotes'] as List).first['text'] = 'B';
      });
      var server = doc([page('p', strokes: [stroke('s1'), stroke('s2')])]);
      var pushes = 0;
      bool round(Rep r) {
        // 送る: サーバーを取り、混ぜ、違えば書く。手元にも書く。
        final merged = DocCrdt.mergeDoc(r.state, server);
        var wrote = false;
        if (!DocCrdt.deepEq(merged, server)) {
          server = merged;
          pushes++;
          wrote = true;
        }
        if (!DocCrdt.deepEq(merged, r.state)) r.state = merged;
        r.basis = r.state;
        return wrote;
      }

      var rounds = 0;
      while (true) {
        final w1 = round(a), w2 = round(b);
        rounds++;
        if (!w1 && !w2) break;
        expect(rounds, lessThan(6));
      }
      expect(pushes, lessThanOrEqualTo(3));
      expect(DocCrdt.deepEq(a.state, b.state), isTrue);
      expect(DocCrdt.deepEq(a.state, server), isTrue);
      // もう一巡しても書かない。
      expect(round(a), isFalse);
      expect(round(b), isFalse);
      expect(strokeIds(server).toSet(), {'s2', 'sb'});
      expect(textOf(server, 't'), isIn(['A', 'B']));
    });
  });
}

String versionOfNote(Map<String, dynamic> d) {
  for (final p in d['pages'] as List) {
    for (final n in (p as Map)['textNotes'] as List) {
      return DocCrdt.versionOf(n as Map);
    }
  }
  return '0';
}
