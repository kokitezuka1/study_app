import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';

StudyDocument _doc(String id, DateTime at, {String title = 't'}) =>
    StudyDocument(
      id: id,
      title: title,
      subject: '',
      createdAt: at,
      updatedAt: at,
      pages: [
        StudyPage(id: '$id-p', imageKey: 'k$id', imageWidth: 10, imageHeight: 10)
      ],
    );

void main() {
  test('一覧の購読は、変わったノートだけ読み直し、ほかは同じものを使い回す', () async {
    final dir = await Directory.systemTemp.createTemp('repo_watch');
    Hive.init(dir.path);
    final box = await Hive.openBox<dynamic>('documents');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    final a = _doc('a', DateTime(2026, 1, 1));
    final b = _doc('b', DateTime(2026, 1, 2));
    await box.put('a', a.toJson());
    await box.put('b', b.toJson());
    final repo = StudyRepository()..attachDocumentsBoxForTest(box);

    final emissions = <List<StudyDocument>>[];
    final sub = repo.watchAll().listen(emissions.add);
    await Future<void>.delayed(Duration.zero);
    expect(emissions.last.map((d) => d.id), ['b', 'a']);
    final firstA = emissions.last.firstWhere((d) => d.id == 'a');

    final changed = _doc('b', DateTime(2026, 1, 3), title: '新');
    await box.put('b', changed.toJson());
    await Future<void>.delayed(Duration.zero);
    expect(emissions.last.first.title, '新');
    expect(identical(emissions.last.firstWhere((d) => d.id == 'a'), firstA),
        isTrue);

    await box.delete('a');
    await Future<void>.delayed(Duration.zero);
    expect(emissions.last.map((d) => d.id), ['b']);
    await sub.cancel();
  });

  test('画像のキーは、全体を作り直さずJSONから拾える', () {
    final doc = _doc('a', DateTime(2026, 1, 1));
    doc.pages.first.originalImageKey = 'orig';
    doc.pages.first.imageNotes.add(ImageNote(
        id: 'n', rect: const Rect.fromLTWH(0, 0, 1, 1), imageKey: 'placed'));
    final repo = StudyRepository();
    expect(repo.imageKeysOfJson(doc.toJson()), {'ka', 'orig', 'placed'});
  });
}
