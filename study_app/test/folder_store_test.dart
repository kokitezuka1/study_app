import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/folder_store.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/library_provider.dart';

class _Repository extends StudyRepository {
  _Repository(this.docs);

  final List<StudyDocument> docs;
  final saved = <String>[];

  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(docs);

  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);

  @override
  Future<void> save(StudyDocument doc) async => saved.add(doc.id);

  @override
  Future<StudyDocument?> editDocument(
    String id,
    FutureOr<void> Function(StudyDocument doc) edit, {
    bool touch = true,
  }) async {
    final doc = docs.firstWhere((d) => d.id == id);
    await edit(doc);
    saved.add(id);
    return doc;
  }
}

StudyDocument _doc(String id, String group) {
  final now = DateTime(2026, 10, 3);
  return StudyDocument(
    id: id,
    title: id,
    subject: '',
    group: group,
    createdAt: now,
    updatedAt: now,
    pages: const [],
  );
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('folders');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    FolderStore.instance.load();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('フォルダの道筋を扱う', () {
    expect(FolderStore.parentOf('英語/単語'), '英語');
    expect(FolderStore.parentOf('英語'), '');
    expect(FolderStore.nameOf('英語/単語'), '単語');
    expect(FolderStore.join('', '英語'), '英語');
    expect(FolderStore.join('英語', '単語'), '英語/単語');
    expect(FolderStore.isWithin('英語/単語', '英語'), isTrue);
    expect(FolderStore.isWithin('英語表現', '英語'), isFalse, reason: '名前の前半が同じだけ');
    expect(FolderStore.cleanName(' 1/2学期 '), '1・2学期');
    expect(FolderStore.moved('英語/単語/前半', '英語', '外国語'), '外国語/単語/前半');
  });

  test('ノートの入ったフォルダと空のフォルダを合わせて並べる', () {
    final store = FolderStore.instance;
    store.create('', '数学');
    store.create('英語', '文法');
    final docs = [_doc('a', '英語/単語'), _doc('b', ''), _doc('c', '理科')];

    expect(store.allFolders(docs), {'数学', '英語', '英語/文法', '英語/単語', '理科'});
    expect(store.childrenOf('', docs), ['数学', '理科', '英語']);
    expect(store.childrenOf('英語', docs), ['英語/単語', '英語/文法']);
  });

  test('フォルダの名前を変えると、中のノートと下のフォルダも一緒に移る', () async {
    final docs = [_doc('a', '英語/単語'), _doc('b', '英語'), _doc('c', '英語表現')];
    final repo = _Repository(docs);
    final lib = LibraryProvider(repo);
    await pumpEventQueue();
    FolderStore.instance.create('英語', '空のフォルダ');

    await lib.moveFolder('英語', '外国語/英語');

    expect(docs.map((d) => d.group), ['外国語/英語/単語', '外国語/英語', '英語表現']);
    expect(FolderStore.instance.allFolders(docs), contains('外国語/英語/空のフォルダ'));
    expect(FolderStore.instance.allFolders(docs), isNot(contains('英語/空のフォルダ')));
  });

  test('自分の中へは移せない', () async {
    final docs = [_doc('a', '英語')];
    final lib = LibraryProvider(_Repository(docs));
    await pumpEventQueue();
    await lib.moveFolder('英語', '英語/中');
    expect(docs.single.group, '英語');
  });

  test('フォルダを消しても、ノートは消さずに一つ上へ出す', () async {
    final docs = [_doc('a', '英語/単語'), _doc('b', '英語/単語'), _doc('c', '数学')];
    final repo = _Repository(docs);
    final lib = LibraryProvider(repo);
    await pumpEventQueue();

    await lib.deleteFolder('英語/単語');

    expect(docs.map((d) => d.group), ['英語', '英語', '数学']);
    expect(repo.saved, ['a', 'b']);
  });

  test('ノートをフォルダへ移す', () async {
    final docs = [_doc('a', '')];
    final repo = _Repository(docs);
    final lib = LibraryProvider(repo);
    await pumpEventQueue();
    await lib.moveToFolder(docs.single, '理科/生物');
    expect(docs.single.group, '理科/生物');
    expect(repo.saved, ['a']);
  });
}
