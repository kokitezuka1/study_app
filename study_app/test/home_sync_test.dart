import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/home_sync_api.dart';
import 'package:study_app/data/home_sync_engine.dart';

void main() {
  test('JSONの指紋は、キーの順番と 1.0 / 1 の書き方の違いに左右されない', () {
    expect(
      jsonFingerprint({
        'b': 1.0,
        'a': [
          2,
          {'y': 3.5, 'x': 0}
        ]
      }),
      jsonFingerprint({
        'a': [
          2.0,
          {'x': 0.0, 'y': 3.5}
        ],
        'b': 1
      }),
    );
    expect(jsonFingerprint({'a': 1}), isNot(jsonFingerprint({'a': 2})));
  });

  test('行IDはノート・ページごとに決まった15文字になる', () {
    final id = HomeSyncApi.recordId('p:page-1');
    expect(id, hasLength(15));
    expect(RegExp(r'^[a-z0-9]+$').hasMatch(id), isTrue);
    expect(HomeSyncApi.recordId('p:page-1'), id);
    expect(HomeSyncApi.recordId('p:page-2'), isNot(id));
  });

  test('ノート情報はページの中身を除き、ページの並びだけを持つ', () {
    final meta = HomeSyncEngine.metaOf({
      'id': 'n',
      'title': 't',
      'updated': '2026-10-03T00:00:00.000',
      'pages': [
        {'id': 'p1', 'strokes': []},
        {'id': 'p2', 'strokes': []},
      ],
    });
    expect(meta['pageIds'], ['p1', 'p2']);
    expect(meta.containsKey('pages'), isFalse);
    expect(meta.containsKey('updated'), isFalse);
    expect(meta['title'], 't');
  });

  test('2台が同じページを直したときは、書いた内容を片方も捨てずに合わせる', () {
    final remote = {
      'id': 'p1',
      'strokes': [
        {'id': 's1'},
        {'id': 's2'},
      ],
      'textNotes': [
        {'id': 't1', 'text': 'Macで直した'}
      ],
      'infiniteBoard': true,
    };
    final local = {
      'id': 'p1',
      'strokes': [
        {'id': 's1'},
        {'id': 's3'},
      ],
      'textNotes': [
        {'id': 't1', 'text': 'iPadで直した'}
      ],
      'stickers': [
        {'id': 'k1'}
      ],
      'infiniteBoard': false,
    };
    final merged = HomeSyncEngine.unionPages(remote, local);
    expect((merged['strokes'] as List).map((s) => (s as Map)['id']),
        ['s1', 's2', 's3']);
    // 同じ ID で文字が違うとき、直した時刻が無ければ手元(まだ送っていない直し)を残す。
    expect((merged['textNotes'] as List).single['text'], 'iPadで直した');
    expect((merged['stickers'] as List).single['id'], 'k1');
    // 設定などの値は受け取った側。
    expect(merged['infiniteBoard'], true);
    // 元のデータは書き換えない。
    expect((remote['strokes'] as List).length, 2);
  });

  test('同じテキストボックスを両方で直したとき、直した時刻が新しい方の文字を残す', () {
    Map<String, dynamic> page(String text, int? ed) => {
          'id': 'p1',
          'textNotes': [
            {'id': 't1', 'text': text, if (ed != null) 'ed': ed}
          ],
        };
    String textOf(Map<String, dynamic> m) =>
        (m['textNotes'] as List).single['text'] as String;
    // 手元の方が新しい。
    expect(textOf(HomeSyncEngine.unionPages(page('相手', 100), page('手元', 200))),
        '手元');
    // 相手の方が新しい。
    expect(textOf(HomeSyncEngine.unionPages(page('相手', 300), page('手元', 200))),
        '相手');
    // 手元にだけ時刻がある(相手は古いデータ)なら手元。
    expect(textOf(HomeSyncEngine.unionPages(page('相手', null), page('手元', 5))),
        '手元');
    // 文字が同じなら相手の内容のまま。
    expect(
        textOf(HomeSyncEngine.unionPages(page('同じ', 1), page('同じ', 9))), '同じ');
  });

  test('ページの並びは和集合: 両方で同時に足したページが消えない', () {
    // 相手の並び a,b,d(dは相手が足した)に、手元にしかない c(bの後ろ)を手元の位置に入れる。
    expect(
      HomeSyncEngine.unionPageOrder(['a', 'b', 'd'], ['a', 'b', 'c']),
      ['a', 'b', 'c', 'd'],
    );
    // 手元で消したページ(keepOtherがfalse)は戻さない。
    expect(
      HomeSyncEngine.unionPageOrder(['a', 'd'], ['a', 'b', 'c'],
          keepOther: (id) => id != 'b'),
      ['a', 'c', 'd'],
    );
    // 先頭に足したページは先頭へ。
    expect(HomeSyncEngine.unionPageOrder(['b'], ['x', 'b']), ['x', 'b']);
  });

  test('ノート情報の単語帳・目次などは、idで和集合にする', () {
    final merged = HomeSyncEngine.unionMetaLists({
      'title': 'T',
      'vocabulary': [
        {'id': 'v1', 'word': 'a'}
      ],
    }, {
      'vocabulary': [
        {'id': 'v1', 'word': 'a2'},
        {'id': 'v2', 'word': 'b'},
      ],
      'outline': [
        {'id': 'o1'}
      ],
    });
    expect((merged['vocabulary'] as List).map((v) => (v as Map)['id']),
        ['v1', 'v2']);
    // 同じidは基準側の内容。
    expect((merged['vocabulary'] as List).first['word'], 'a');
    expect((merged['outline'] as List).single['id'], 'o1');
    expect(merged['title'], 'T');
  });

  test('保存の直前に、他で足されたページ・手書き・文字を取り込む(手元で消したものは戻さない)', () {
    Map<String, dynamic> doc(
            String updated, List<Map<String, dynamic>> pages) =>
        {'id': 'n', 'title': 't', 'updated': updated, 'pages': pages};
    final basis = doc('1', [
      {
        'id': 'p1',
        'strokes': [
          {'id': 's1'},
          {'id': 's2'}
        ],
        'textNotes': [],
      },
    ]);
    // 手元: s2を消し、s3を足した。
    final local = doc('2', [
      {
        'id': 'p1',
        'strokes': [
          {'id': 's1'},
          {'id': 's3'}
        ],
        'textNotes': [],
      },
    ]);
    // 他の端末: s4と文字t1とページp2を足した(s2は残っている)。
    final latest = doc('9', [
      {
        'id': 'p1',
        'strokes': [
          {'id': 's1'},
          {'id': 's2'},
          {'id': 's4'}
        ],
        'textNotes': [
          {'id': 't1', 'text': '相手の文字'}
        ],
      },
      {'id': 'p2', 'strokes': []},
    ]);
    final merged = HomeSyncEngine.mergeLatestAdditions(local, latest, basis);
    final pages = merged['pages'] as List;
    expect(pages.map((p) => (p as Map)['id']), ['p1', 'p2']);
    expect((pages.first['strokes'] as List).map((s) => (s as Map)['id']),
        ['s1', 's3', 's4'],
        reason: '消したs2は戻さず、相手のs4は足す');
    expect((pages.first['textNotes'] as List).single['text'], '相手の文字');
    // 他で変わっていなければ(updatedが同じ)そのまま。
    expect(
        identical(
            HomeSyncEngine.mergeLatestAdditions(local, basis, basis), local),
        isTrue);
  });

  test('取り込んだ直後、画面が追いつく前の次の保存でも、他の端末の線を消さない', () {
    Map<String, dynamic> doc(int updated, List<String> strokes) => {
          'id': 'd',
          'updated': updated,
          'pages': [
            {
              'id': 'p1',
              'strokes': [for (final s in strokes) {'id': s}],
            },
          ],
        };
    final basis0 = doc(1, ['a']);
    final own1 = doc(2, ['a', 'mine1']);
    final latest = doc(3, ['a', 'theirs']);
    final merged = HomeSyncEngine.mergeLatestAdditions(own1, latest, basis0);
    // DocumentController は取り込んだとき、手元の内容(updated なし)を次の基準にする。
    final basis1 = Map<String, dynamic>.of(own1)..remove('updated');
    final own2 = doc(4, ['a', 'mine1', 'mine2']);
    final merged2 = HomeSyncEngine.mergeLatestAdditions(own2, merged, basis1);
    expect(
        ((merged2['pages'] as List).single['strokes'] as List)
            .map((s) => (s as Map)['id']),
        containsAll(['a', 'mine1', 'mine2', 'theirs']));
    // 手元で消した線(mine1)は戻さない。
    final own3 = doc(5, ['a', 'theirs']);
    final basis2 = Map<String, dynamic>.of(own2)..remove('updated');
    final merged3 = HomeSyncEngine.mergeLatestAdditions(own3, merged2, basis2);
    expect(
        ((merged3['pages'] as List).single['strokes'] as List)
            .map((s) => (s as Map)['id']),
        isNot(contains('mine1')));
  });

  test('自分が送った内容の返りで、手元の直し(消した線)を戻さない', () {
    // 送ったのは hashA。そのあと手元で線を消して hashB。サーバーからは自分の hashA が返ってくる。
    expect(
      HomeSyncEngine.decidePageMerge(
          remoteHash: 'A', localHash: 'B', syncedHash: 'A'),
      PageMerge.keepLocal,
    );
    // 他の端末が直した新しい内容(hashC)が届き、手元にも未送信の直しがある → 合わせる。
    expect(
      HomeSyncEngine.decidePageMerge(
          remoteHash: 'C', localHash: 'B', syncedHash: 'A'),
      PageMerge.union,
    );
    // 手元に直しがなく、新しい内容が届いた → 受け取る。
    expect(
      HomeSyncEngine.decidePageMerge(
          remoteHash: 'C', localHash: 'A', syncedHash: 'A'),
      PageMerge.takeRemote,
    );
    expect(
      HomeSyncEngine.decidePageMerge(
          remoteHash: 'A', localHash: 'A', syncedHash: 'A'),
      PageMerge.same,
    );
    expect(
      HomeSyncEngine.decidePageMerge(
          remoteHash: 'C', localHash: null, syncedHash: null),
      PageMerge.takeRemote,
    );
  });

  test('指紋: キーの順番・1.0と1の違いに左右されず、中身が変われば変わる', () {
    final a = {
      'id': 'p1',
      'strokes': [
        {
          'id': 's1',
          'points': [1.0, 2.5, 3.0, 4.25]
        }
      ],
    };
    final reordered = {
      'strokes': [
        {
          'points': [1, 2.5, 3, 4.25],
          'id': 's1'
        }
      ],
      'id': 'p1',
    };
    expect(jsonFingerprint(a), jsonFingerprint(reordered));
    expect(jsonFingerprint(a), startsWith('f1:'));
    // 点が1つ違う・順番が違う・線が減る、はすべて別の指紋。
    final moved = {
      'id': 'p1',
      'strokes': [
        {
          'id': 's1',
          'points': [1.0, 2.5, 3.0, 4.26]
        }
      ],
    };
    final swapped = {
      'id': 'p1',
      'strokes': [
        {
          'id': 's1',
          'points': [2.5, 1.0, 3.0, 4.25]
        }
      ],
    };
    final erased = {'id': 'p1', 'strokes': <Object>[]};
    final prints = {
      jsonFingerprint(a),
      jsonFingerprint(moved),
      jsonFingerprint(swapped),
      jsonFingerprint(erased),
    };
    expect(prints.length, 4);
    // 文字列・真偽・null・入れ子の空も区別する。
    expect(jsonFingerprint({'x': 'a'}) == jsonFingerprint({'x': 'b'}), isFalse);
    expect(
        jsonFingerprint({'x': null}) == jsonFingerprint({'x': false}), isFalse);
    expect(jsonFingerprint({'x': <Object>[]}) == jsonFingerprint({'x': {}}),
        isFalse);
  });

  test('旧形式(SHA-1)の保存済み指紋は、内容が同じなら新形式に置き換わり、違えばそのまま', () {
    final page = {
      'id': 'p1',
      'strokes': [
        {
          'id': 's1',
          'points': [1.5, 2.5]
        }
      ],
    };
    final fresh = jsonFingerprint(page);
    final legacy = legacyJsonFingerprint(page);
    expect(legacy.length, 40);
    expect(HomeSyncEngine.normalizeSynced(legacy, [(page, fresh)]), fresh);
    final other = {'id': 'p1', 'strokes': <Object>[]};
    expect(
        HomeSyncEngine.normalizeSynced(
            legacy, [(other, jsonFingerprint(other))]),
        legacy);
    // 新形式や未保存はそのまま。
    expect(HomeSyncEngine.normalizeSynced(fresh, [(page, fresh)]), fresh);
    expect(HomeSyncEngine.normalizeSynced(null, [(page, fresh)]), isNull);
  });

  test('旧形式の指紋は、以前の実装と同じ値(SHA-1)', () {
    String oldCanonical(Object? value) {
      if (value is Map) {
        final keys = value.keys.map((k) => k.toString()).toList()..sort();
        return '{${keys.map((k) => '${jsonEncode(k)}:${oldCanonical(value[k])}').join(',')}}';
      }
      if (value is List) return '[${value.map(oldCanonical).join(',')}]';
      if (value is double &&
          value == value.truncateToDouble() &&
          value.abs() < 1e15) {
        return value.toInt().toString();
      }
      return jsonEncode(value);
    }

    final sample = {
      'z': [1, 2.5, -0.0, 3.0, 1e21, 1e-7, 123456789.123456789, -4.25],
      'a': {'b': null, 'c': true, 'd': 'あい"う\n', 'e': <Object>[]},
      'n': 1e15,
      'm': 999999999999999.0,
    };
    expect(legacyJsonFingerprint(sample),
        sha1.convert(utf8.encode(oldCanonical(sample))).toString());
  });
}
