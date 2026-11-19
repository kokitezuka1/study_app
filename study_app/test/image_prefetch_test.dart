import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/image_files.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';

StudyDocument _doc(String id, DateTime at, String key, {bool trashed = false}) =>
    StudyDocument(
      id: id,
      title: id,
      subject: '',
      createdAt: at,
      updatedAt: at,
      trashedAt: trashed ? at : null,
      pages: [
        StudyPage(id: '$id-p', imageKey: key, imageWidth: 10, imageHeight: 10)
      ],
    );

void main() {
  test('パソコン: 手元に無い画像だけを、新しいノートから順に取ってきて保存する(ゴミ箱は除く)', () async {
    final dir = await Directory.systemTemp.createTemp('prefetch');
    Hive.init(dir.path);
    final box = await Hive.openBox<dynamic>('documents');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    await box.put('old', _doc('old', DateTime(2026, 1, 1), 'k-old').toJson());
    await box.put('new', _doc('new', DateTime(2026, 2, 1), 'k-new').toJson());
    await box.put('have', _doc('have', DateTime(2026, 3, 1), 'k-have').toJson());
    await box.put('trash',
        _doc('trash', DateTime(2026, 4, 1), 'k-trash', trashed: true).toJson());
    final images = ImageFiles(Directory('${dir.path}/images'));
    await images.init();
    await images.write('k-have', Uint8List.fromList([1]));
    final repo = StudyRepository()
      ..attachDocumentsBoxForTest(box)
      ..attachImagesForTest(images);

    final asked = <String>[];
    final n = await repo.prefetchAllImages(download: (key) async {
      asked.add(key);
      return Uint8List.fromList([7]);
    });
    expect(asked, ['k-new', 'k-old']);
    expect(n, 2);
    expect(images.read('k-old'), [7]);

    // もう全部あるので、次は何も取りに行かない。
    asked.clear();
    expect(await repo.prefetchAllImages(download: (key) async {
      asked.add(key);
      return null;
    }), 0);
    expect(asked, isEmpty);
  });
}
