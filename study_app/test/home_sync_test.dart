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
    // 同じ ID のものは受け取った側(remote)の内容。
    expect((merged['textNotes'] as List).single['text'], 'Macで直した');
    expect((merged['stickers'] as List).single['id'], 'k1');
    // 設定などの値は受け取った側。
    expect(merged['infiniteBoard'], true);
    // 元のデータは書き換えない。
    expect((remote['strokes'] as List).length, 2);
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
