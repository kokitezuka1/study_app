import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/folder_store.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/library_provider.dart';

class _Repo extends StudyRepository {
  final saved = <String, Uint8List>{};
  int active = 0;
  int maxActive = 0;
  final deleted = <String>[];

  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(const []);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async {
    active++;
    if (active > maxActive) maxActive = active;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final key = 'k${saved.length}';
    saved[key] = bytes;
    active--;
    return key;
  }

  @override
  Future<void> deleteImage(String key) async {
    deleted.add(key);
    saved.remove(key);
  }

  @override
  Future<void> save(StudyDocument doc) async {}
}

Uint8List _png(int w, int h) =>
    Uint8List.fromList(image.encodePng(image.Image(width: w, height: h)));

StudyDocument _doc(String id, {String group = '', DateTime? updated}) =>
    StudyDocument(
      id: id,
      title: id,
      subject: '',
      group: group,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: updated ?? DateTime(2026, 1, 1),
      pages: [
        StudyPage(id: 'p$id', imageKey: 'k$id', imageWidth: 10, imageHeight: 10)
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('取り込み(createDocument)', () {
    test('ページは最大3つずつ処理し、保存したページのバイト列は手放す', () async {
      final repo = _Repo();
      final lib = LibraryProvider(repo);
      final images = [for (var i = 0; i < 12; i++) _png(4 + i, 5)];
      final progress = <int>[];
      final doc = await lib.createDocument(
        title: 't',
        subject: '',
        images: images,
        releaseImages: true,
        onProgress: (d, t) => progress.add(d),
      );
      expect(doc!.pages, hasLength(12));
      expect(doc.pages.map((p) => p.imageWidth), [for (var i = 0; i < 12; i++) 4.0 + i]);
      expect(repo.maxActive, lessThanOrEqualTo(LibraryProvider.importConcurrency));
      expect(images.every((b) => b.isEmpty), isTrue);
      expect(progress.last, 12);
    });

    test('キャンセルすると、保存済みの画像を消してノートは作らない', () async {
      final repo = _Repo();
      final lib = LibraryProvider(repo);
      final images = [for (var i = 0; i < 20; i++) _png(4, 5)];
      var cancel = false;
      final doc = await lib.createDocument(
        title: 't',
        subject: '',
        images: images,
        cancelled: () => cancel,
        onProgress: (d, t) {
          if (d >= 5) cancel = true;
        },
      );
      expect(doc, isNull);
      expect(repo.saved, isEmpty, reason: '途中まで保存した画像も残さない');
      expect(repo.deleted, isNotEmpty);
    });
  });

  group('他の端末の編集を消さない', () {
    late Directory dir;
    late StudyRepository repo;
    late Box<dynamic> box;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('safe_edit');
      Hive.init(dir.path);
      box = await Hive.openBox<dynamic>('documents');
      await Hive.openBox<dynamic>('settings');
      FolderStore.instance.load();
      repo = _RealRepo()..attachDocumentsBoxForTest(box);
    });
    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('古いノートで名前を変えても、そのあいだに足された手書きは消えない', () async {
      final base = _doc('a', updated: DateTime(2026, 5, 1));
      await box.put('a', base.toJson());
      final lib = LibraryProvider(repo);
      final stale = repo.documentById('a')!; // 画面が持っている古い写し

      // 他の端末で手書きが足された(最新の保存)。
      await repo.editDocument('a', (d) {
        d.pages.first.strokes.add(Stroke(
          id: 's1',
          color: 0xFF000000,
          width: 2,
          isMarker: false,
          points: const [Offset(1, 1), Offset(5, 5)],
        ));
      });
      expect(repo.documentById('a')!.pages.first.strokes, hasLength(1));

      await lib.rename(stale, title: '新しい名前', subject: '英語');

      final after = repo.documentById('a')!;
      expect(after.title, '新しい名前');
      expect(after.pages.first.strokes.map((s) => s.id), ['s1']);
    });

    test('お気に入り・移動・名前変更では更新日時を動かさない', () async {
      final base = _doc('a', updated: DateTime(2026, 5, 1));
      await box.put('a', base.toJson());
      final lib = LibraryProvider(repo);
      final doc = repo.documentById('a')!;
      await lib.setFavorite(doc, true);
      await lib.moveToFolder(doc, '英語');
      await lib.rename(doc, title: 'x', subject: '');
      final after = repo.documentById('a')!;
      expect(after.favorite, isTrue);
      expect(after.group, '英語');
      expect(after.updatedAt, DateTime(2026, 5, 1));
    });

    test('ゴミ箱に入れて戻しても更新日時は同じ', () async {
      await box.put('a', _doc('a', updated: DateTime(2026, 5, 1)).toJson());
      final lib = LibraryProvider(repo);
      final doc = repo.documentById('a')!;
      await lib.moveToTrash(doc);
      expect(repo.documentById('a')!.trashed, isTrue);
      await lib.restore(doc);
      expect(repo.documentById('a')!.trashed, isFalse);
      expect(repo.documentById('a')!.updatedAt, DateTime(2026, 5, 1));
    });

    test('本当に中身を変えたときは、これまでどおり更新日時が進む', () async {
      await box.put('a', _doc('a', updated: DateTime(2026, 5, 1)).toJson());
      await repo.editDocument('a', (d) => d.title = 'y');
      expect(repo.documentById('a')!.updatedAt.isAfter(DateTime(2026, 6, 1)),
          isTrue);
    });
  });

  group('フォルダの名前がぶつかるとき', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('folder_collide');
      Hive.init(dir.path);
      await Hive.openBox<dynamic>('settings');
      FolderStore.instance.load();
      for (final f in FolderStore.instance.allFolders(const [])) {
        FolderStore.instance.remove(f);
      }
    });
    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('同じ名前のフォルダへ移すと混ぜず「名前 2」になり、元に戻せる', () async {
      final docs = [_doc('a', group: '英語/単語'), _doc('b', group: '数学/単語')];
      final repo = _FakeEdit(docs);
      final lib = LibraryProvider(repo);
      await pumpEventQueue();
      final r = await lib.moveFolder('数学/単語', '英語/単語');
      expect(r.to, '英語/単語 2');
      expect(docs.map((d) => d.group), ['英語/単語', '英語/単語 2']);
      await r.undo();
      expect(docs.map((d) => d.group), ['英語/単語', '数学/単語']);
    });

    test('フォルダを消すと、親に同じ名前があれば「名前 2」で出し、元に戻すとそっくり戻る', () async {
      FolderStore.instance.create('', '英語');
      FolderStore.instance.create('英語', '単語');
      FolderStore.instance.create('', '単語'); // 親(ルート)にすでにある
      FolderStore.instance.setColor('英語/単語', 0xFFFF9500);
      final docs = [_doc('a', group: '英語/単語'), _doc('b', group: '英語')];
      final lib = LibraryProvider(_FakeEdit(docs));
      await pumpEventQueue();
      final r = await lib.deleteFolder('英語');
      expect(docs.map((d) => d.group), ['単語 2', '']);
      expect(FolderStore.instance.colorOf('単語 2'), 0xFFFF9500);
      await r.undo();
      expect(docs.map((d) => d.group), ['英語/単語', '英語']);
      expect(FolderStore.instance.colorOf('英語/単語'), 0xFFFF9500);
      expect(FolderStore.instance.colorOf('単語 2'), 0);
    });
  });
}

class _RealRepo extends StudyRepository {
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
}

class _FakeEdit extends StudyRepository {
  _FakeEdit(this.docs);
  final List<StudyDocument> docs;
  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(docs);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
  @override
  Future<StudyDocument?> editDocument(
    String id,
    FutureOr<void> Function(StudyDocument doc) edit, {
    bool touch = true,
  }) async {
    final doc = docs.firstWhere((d) => d.id == id);
    await edit(doc);
    return doc;
  }
}
