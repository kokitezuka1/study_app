import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/version_history.dart';
import 'package:study_app/models/models.dart';

StudyDocument _doc(String id, {String imageKey = 'img-1', int strokes = 3}) {
  final now = DateTime(2026, 1, 1);
  return StudyDocument(
    id: id,
    title: 't',
    subject: 's',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(
        id: 'p1',
        imageKey: imageKey,
        imageWidth: 100,
        imageHeight: 100,
        strokes: [
          for (var i = 0; i < strokes; i++)
            Stroke(
                id: 's$i',
                color: 0xff000000,
                width: 3,
                isMarker: false,
                points: [for (var k = 0; k < 20; k++) Offset(k.toDouble(), i.toDouble())]),
        ],
      ),
    ],
  );
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('version_history_test');
    Hive.init(dir.path);
    VersionHistory.resetForTest();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('保存したバージョンを新しい順に読める・画像のキーを覚える', () async {
    final doc = _doc('d1');
    await VersionHistory.save(doc, '手動で保存');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await VersionHistory.save(_doc('d1', imageKey: 'img-2'), '復元前');
    final list = await VersionHistory.list('d1');
    expect(list.map((v) => v.label), ['復元前', '手動で保存']);
    expect(list.first.pageCount, 1);
    expect((jsonDecode(list.first.json) as Map)['pages'], isNotEmpty);
    expect(await VersionHistory.usesImage('d1', 'img-1'), isTrue);
    expect(await VersionHistory.usesImage('d1', 'img-2'), isTrue);
    expect(await VersionHistory.usesImage('d1', 'nothing'), isFalse);
    expect(await VersionHistory.list('other'), isEmpty);
  });

  test('最大数を超えたら古いものから消える', () async {
    final doc = _doc('d1');
    for (var i = 0; i < VersionHistory.maxVersions + 3; i++) {
      await VersionHistory.save(doc, 'v$i');
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    final list = await VersionHistory.list('d1');
    expect(list.length, VersionHistory.maxVersions);
    expect(list.first.label, 'v${VersionHistory.maxVersions + 2}');
    expect(list.map((v) => v.label), isNot(contains('v0')));
  });

  test('自動保存は、最後の保存から1日たつまでしない', () async {
    final doc = _doc('d1');
    await VersionHistory.autoSaveIfStale(doc);
    await VersionHistory.autoSaveIfStale(doc);
    expect((await VersionHistory.list('d1')).length, 1);
    expect(await VersionHistory.lastSavedAt('d1'), isNotNull);
    expect(await VersionHistory.lastSavedAt('zzz'), isNull);
  });

  test('バージョンを消せる', () async {
    final doc = _doc('d1');
    final v = await VersionHistory.save(doc, 'a');
    await VersionHistory.delete('d1', v.id);
    expect(await VersionHistory.list('d1'), isEmpty);
    expect(await VersionHistory.usesImage('d1', 'img-1'), isFalse);
  });

  test('古い形式(ノートごとの一覧)も読めて、保存すると新しい形式に移る', () async {
    final old = NoteVersion(
      id: '1700000000000000',
      savedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      label: '昔の保存',
      pageCount: 1,
      json: jsonEncode(_doc('d1', imageKey: 'old-img').toJson()),
    );
    final box = await Hive.openLazyBox<dynamic>('note_versions');
    await box.put('d1', [old.toMap()]);
    expect((await VersionHistory.list('d1')).single.label, '昔の保存');
    expect(await VersionHistory.usesImage('d1', 'old-img'), isTrue);
    expect(await VersionHistory.lastSavedAt('d1'),
        DateTime.fromMillisecondsSinceEpoch(1700000000000));

    await VersionHistory.save(_doc('d1'), '新しい保存');
    expect(box.containsKey('d1'), isFalse);
    final list = await VersionHistory.list('d1');
    expect(list.map((v) => v.label), ['新しい保存', '昔の保存']);
    expect(await VersionHistory.usesImage('d1', 'old-img'), isTrue);
  });

  test('開くときに他のノートの履歴(大きな値)を読まない: LazyBox で開く', () async {
    final big = 'x' * (5 * 1024 * 1024);
    final box = await Hive.openLazyBox<dynamic>('note_versions');
    for (var i = 0; i < 6; i++) {
      await box.put('v|other|$i', big);
      await box.put('m|other|$i', {'id': '$i', 'at': i, 'label': '', 'pages': 1});
    }
    await box.close();
    VersionHistory.resetForTest();
    final sw = Stopwatch()..start();
    await VersionHistory.lastSavedAt('d1'); // 箱を開いて、このノートのぶんだけ調べる
    sw.stop();
    expect(Hive.isBoxOpen('note_versions'), isTrue);
    expect(Hive.lazyBox<dynamic>('note_versions'), isNotNull);
    // 6 x 5MB を全部読むと数百ms以上かかるが、キーだけなら速い(余裕を見て 400ms)。
    expect(sw.elapsedMilliseconds, lessThan(400));
  });
}
