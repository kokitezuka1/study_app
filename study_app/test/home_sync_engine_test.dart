import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/doc_crdt.dart';
import 'package:study_app/data/hlc.dart';
import 'package:study_app/data/home_sync_api.dart';
import 'package:study_app/data/home_server.dart';
import 'package:study_app/data/home_sync_engine.dart';

/// 端末の中のノート(Hive の代わり)。
class _Local implements HomeSyncLocal {
  final Map<String, Map<String, dynamic>> docs = {};
  final List<String> removedImages = [];

  @override
  Iterable<String> localDocumentIds() => docs.keys.toList();

  @override
  Map<String, dynamic>? localDocumentJson(String id) => docs[id];

  @override
  Future<void> putLocalDocumentJson(String id, Map<String, dynamic> json) async =>
      docs[id] = json;

  @override
  Future<void> mergeLocalDocumentJson(
      String id,
      Future<Map<String, dynamic>?> Function(Map<String, dynamic>? current)
          merge) async {
    final next = await merge(docs[id]);
    if (next != null) docs[id] = next;
  }

  @override
  Future<void> removeLocalDocument(String id) async => docs.remove(id);

  @override
  Set<String> imageKeysOfJson(Map<String, dynamic> json) => {
        for (final p in json['pages'] as List? ?? const [])
          if ((p as Map)['img'] is String) p['img'] as String,
      };

  @override
  Uint8List? imageBytes(String key) => Uint8List.fromList([1, 2, 3]);

  @override
  Future<void> putLocalGroupQuiz(String id, Map<String, dynamic>? json) async {}
}

/// 家のサーバー(PocketBase)の代わり。行は (更新の連番, id) の順に並ぶ。
class _Server implements HomeSyncApi {
  final Map<String, Map<String, Map<String, dynamic>>> rows = {};
  final Set<String> blobs = {};
  int _clock = 0;
  int upserts = 0;
  bool failNextUpsert = false;
  final List<String> deletedBlobs = [];

  @override
  Future<Map<String, dynamic>?> get(String collection, String id) async =>
      rows[collection]?[id];

  @override
  Future<void> upsert(
      String collection, String id, Map<String, Object?> data) async {
    if (failNextUpsert) {
      failNextUpsert = false;
      throw Exception('offline');
    }
    upserts++;
    (rows[collection] ??= {})[id] = {
      ...data,
      'id': id,
      'updated': '2026-11-13 00:00:${(++_clock).toString().padLeft(6, '0')}Z',
    };
  }

  @override
  Future<void> delete(String collection, String id) async =>
      rows[collection]?.remove(id);

  @override
  Future<void> pullSince(String collection,
      {String since = '',
      String sinceId = '',
      int perPage = 200,
      required Future<void> Function(List<Map<String, dynamic>> batch)
          onBatch}) async {
    var cursor = since, cursorId = sinceId;
    while (true) {
      final all = (rows[collection]?.values.toList() ?? [])
        ..sort((a, b) {
          final c = (a['updated'] as String).compareTo(b['updated'] as String);
          return c != 0 ? c : (a['id'] as String).compareTo(b['id'] as String);
        });
      final batch = [
        for (final r in all)
          if (cursor.isEmpty ||
              (r['updated'] as String).compareTo(cursor) > 0 ||
              (r['updated'] == cursor && (r['id'] as String).compareTo(cursorId) > 0))
            r,
      ].take(perPage).toList();
      if (batch.isEmpty) return;
      await onBatch(batch);
      cursor = batch.last['updated'] as String;
      cursorId = batch.last['id'] as String;
      if (batch.length < perPage) return;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> list(String collection,
          {String filter = '', String sort = '-updated', int limit = 200}) async =>
      rows[collection]?.values.toList() ?? [];

  @override
  Future<Set<String>> listIds(String collection) async => blobs;

  @override
  Future<void> uploadBlob(String blobKey, Uint8List bytes) async =>
      blobs.add(HomeSyncApi.recordId('b:$blobKey'));

  @override
  Future<void> deleteBlob(String blobKey) async {
    deletedBlobs.add(blobKey);
    blobs.remove(HomeSyncApi.recordId('b:$blobKey'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Map<String, dynamic> _stroke(String id) => {
      'id': id,
      'color': 0,
      'width': 2.0,
      'marker': false,
      'pts': [0.0, 0.0, 1.0, 1.0],
    };

Map<String, dynamic> _page(String id, List<Map<String, dynamic>> strokes,
        {String img = 'k'}) =>
    {
      'id': id,
      'img': img,
      'w': 100.0,
      'h': 100.0,
      'strokes': strokes,
      'stickers': <Object>[],
      'textNotes': <Object>[],
      'imageNotes': <Object>[],
      'questions': <Object>[],
    };

Map<String, dynamic> _doc(String id, List<Map<String, dynamic>> pages) => {
      'id': id,
      'title': 't',
      'sync': true,
      'created': '2026-11-13T00:00:00.000',
      'updated': '2026-11-13T00:00:00.000',
      'pages': pages,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _Server server;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sync_engine');
    Hive.init(dir.path);
    server = _Server();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<(HomeSyncEngine, _Local)> device(String name) async {
    final local = _Local();
    final engine = HomeSyncEngine(local);
    engine.debugAttach(server, await Hive.openBox<dynamic>('state_$name'), name);
    return (engine, local);
  }

  /// この端末での編集(画面の内容を直して保存 = 差から版を付ける)。
  void edit(_Local local, String noteId, Hlc hlc,
      void Function(Map<String, dynamic> own) change) {
    final basis = local.docs[noteId]!;
    final own = DocCrdt.stamp(basis, null, hlc); // 版を外した形が欲しいので、いったん基準なしで付ける
    own
      ..remove('mv')
      ..remove('pagesGone');
    for (final p in own['pages'] as List) {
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
    change(own);
    final stamped = DocCrdt.stamp(own, basis, hlc);
    stamped['updated'] =
        DateTime.now().add(const Duration(seconds: 1)).toIso8601String();
    local.docs[noteId] = stamped;
  }

  test('接続設定を保存し直すと、再起動しなくても新しいサーバーへつなぎ直す', () async {
    final (engine, _) = await device('a');
    final first = engine.api;
    expect(first, isNotNull);
    engine.applyConfig(
        const HomeServerConfig(baseUrl: 'https://192.168.0.9:3212'), 'key');
    expect(engine.api, isNotNull);
    expect(identical(engine.api, first), isFalse);
    expect(engine.api!.client.config.baseUrl, 'https://192.168.0.9:3212');
    // URLを空にすると同期は止まる。
    engine.applyConfig(const HomeServerConfig(), 'key');
    expect(engine.enabled, isFalse);
  });

  test('2台が同時に直しても、送受信を繰り返すと同じ内容にそろい、そのあとは送り合わない', () async {
    final (a, la) = await device('a');
    final (b, lb) = await device('b');
    final base = _doc('n1', [
      _page('p1', [_stroke('s1'), _stroke('s2')]),
      _page('p2', [_stroke('s3')]),
    ]);
    la.docs['n1'] = Map.of(base);
    a.schedulePush('n1');
    await a.syncNow();
    await a.syncNow();
    await b.syncNow();
    expect(lb.docs['n1'], isNotNull, reason: 'B に届く');

    final hlcA = Hlc(device: 'a'), hlcB = Hlc(device: 'b');
    // A は線 s1 を消して s9 を足す。B は s2 を消して sb を足し、p2 を消す。
    edit(la, 'n1', hlcA, (own) {
      final p = (own['pages'] as List).first as Map;
      (p['strokes'] as List)
        ..removeWhere((s) => (s as Map)['id'] == 's1')
        ..add(_stroke('s9'));
    });
    edit(lb, 'n1', hlcB, (own) {
      final p = (own['pages'] as List).first as Map;
      (p['strokes'] as List)
        ..removeWhere((s) => (s as Map)['id'] == 's2')
        ..add(_stroke('sb'));
      (own['pages'] as List).removeAt(1);
    });
    a.schedulePush('n1');
    b.schedulePush('n1');
    for (var i = 0; i < 4; i++) {
      await a.syncNow();
      await b.syncNow();
    }
    final before = server.upserts;
    for (var i = 0; i < 3; i++) {
      await a.syncNow();
      await b.syncNow();
    }
    expect(server.upserts, before, reason: 'そろったあとは、もう送らない');

    List<String> ids(_Local l) => [
          for (final s in (l.docs['n1']!['pages'] as List).first['strokes'] as List)
            (s as Map)['id'] as String,
        ];
    expect(ids(la).toSet(), {'s9', 'sb'});
    expect(ids(lb).toSet(), {'s9', 'sb'});
    expect((la.docs['n1']!['pages'] as List).length, 1, reason: '消したページは両方で消える');
    expect((lb.docs['n1']!['pages'] as List).length, 1);
    a.dispose();
    b.dispose();
  });

  test('古い版のアプリが送ったページ(版・墓石なし)が届いても、手元の部品を消さない', () async {
    final (a, la) = await device('a');
    la.docs['n1'] = _doc('n1', [
      _page('p1', [_stroke('s1'), _stroke('s2')])
    ]);
    a.schedulePush('n1');
    await a.syncNow();
    // 古いアプリが、s2 を知らないまま s9 を足して送った(印なし・版なし)。
    final id = HomeSyncApi.recordId('p:p1');
    server.rows['pages']![id] = {
      ...server.rows['pages']![id]!,
      'data': _page('p1', [_stroke('s1'), _stroke('s9')]),
      'edited': DateTime.now().millisecondsSinceEpoch,
      'device': 'old',
      'updated': '2026-11-13 00:09:000000Z',
    };
    await a.pullNow();
    final ids = [
      for (final s in (la.docs['n1']!['pages'] as List).first['strokes'] as List)
        (s as Map)['id'],
    ];
    expect(ids.toSet(), {'s1', 's2', 's9'});
    a.dispose();
  });

  test('受け口がまだ無い kv は取っておき、あとで受け口が付いたときに渡す', () async {
    final (a, _) = await device('a');
    server.rows['kv'] = {
      'x': {
        'id': 'x',
        'key': 'recording:1',
        'data': {'a': 1},
        'deleted': false,
        'device': 'other',
        'updated': '2026-11-13 00:00:000001Z',
      },
    };
    await a.pullNow(); // この時点では受け口が無い
    final got = <String>[];
    a.onKv('recording:', (rest, value, record) async => got.add(rest));
    await Future<void>.delayed(Duration.zero);
    expect(got, ['1']);
    // 自分が送ったものは渡さない。
    a.dispose();
  });

  test('頭が重なる受け口は、長いほうだけに渡す(secretary: と secretary:appcmd:)', () async {
    final (a, _) = await device('a');
    final short = <String>[], long = <String>[];
    a.onKv('secretary:', (rest, value, record) async => short.add(rest));
    a.onKv('secretary:appcmd:', (rest, value, record) async => long.add(rest));
    server.rows['kv'] = {
      for (final k in ['secretary:appcmd:c1', 'secretary:status'])
        k: {
          'id': k.hashCode.toString(),
          'key': k,
          'data': {'a': 1},
          'deleted': false,
          'device': 'server',
          'updated': '2026-11-13 00:00:00${k.length.toString().padLeft(4, '0')}Z',
        },
    };
    await a.pullNow();
    expect(long, ['c1']);
    expect(short, ['status']);
    a.dispose();
  });

  test('送れなかった削除は覚えておき、次にやり直す。ほかのノートが使う画像はサーバーから消さない', () async {
    final (a, la) = await device('a');
    la.docs['keep'] = _doc('keep', [_page('pk', [], img: 'shared')]);
    la.docs['gone'] = _doc('gone', [_page('pg', [], img: 'shared'), _page('pg2', [], img: 'own')]);
    a.schedulePush('keep');
    a.schedulePush('gone');
    await a.syncNow();
    expect(server.blobs, hasLength(2));
    // 'gone' を消す。1回目は送れない。
    final removed = la.docs.remove('gone')!;
    server.failNextUpsert = true;
    await a.removeRemote('gone', ['shared', 'own']);
    expect(server.deletedBlobs, isEmpty, reason: '送れなかった');
    await a.syncNow(); // やり直し
    expect(server.rows['notes']![HomeSyncApi.recordId('n:gone')]!['deleted'], true);
    expect(server.deletedBlobs, ['own'], reason: '共有の画像は残す');
    expect(server.blobs, contains(HomeSyncApi.recordId('b:shared')));
    expect(removed['id'], 'gone');
    a.dispose();
  });
}
