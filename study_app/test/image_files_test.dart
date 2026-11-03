import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:study_app/data/image_files.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('image_files_test');
    Hive.init(dir.path);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('画像は1枚ずつのファイルに書いて読み、消せる', () async {
    final files = ImageFiles(Directory('${dir.path}/images'));
    await files.init();
    await files.write('a1', Uint8List.fromList([1, 2, 3]));
    expect(files.read('a1'), [1, 2, 3]);
    await files.delete('a1');
    expect(files.read('a1'), isNull);
  });

  test('古いboxの画像を開くときに全部読まず、ファイルへ移してからboxを消す', () async {
    final old = await Hive.openBox<dynamic>('images');
    await old.put('p1', Uint8List.fromList([9, 9]));
    await old.put('p2', [7, 8]);
    await old.close();

    final files = ImageFiles(Directory('${dir.path}/images'));
    await files.init();
    final migration = files.migrateLegacy();
    // 移している途中でも、古いboxから読める。
    expect(await files.legacyBytes('p2'), [7, 8]);
    await migration;
    expect(files.read('p1'), [9, 9]);
    expect(files.read('p2'), [7, 8]);
    expect(await Hive.boxExists('images'), isFalse);
  });
}
