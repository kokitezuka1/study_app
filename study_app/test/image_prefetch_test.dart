import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/image_files.dart';
import 'package:study_app/data/note_prefetch.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';

StudyDocument _doc(String id, DateTime at, String key,
        {bool trashed = false, String? tlk}) =>
    StudyDocument(
      id: id,
      title: id,
      subject: '',
      createdAt: at,
      updatedAt: at,
      trashedAt: trashed ? at : null,
      pages: [
        StudyPage(
            id: '$id-p',
            imageKey: key,
            imageWidth: 10,
            imageHeight: 10,
            textLayoutKey: tlk)
      ],
    );

/// Wi-Fi・充電の状態を手で変えられる環境。
class _Env implements PrefetchEnvironment {
  bool wifi = true;
  bool charging = true;
  @override
  Future<bool> onWifi() async => wifi;
  @override
  Future<bool> isCharging() async => charging;
  @override
  Stream<void> get changes => const Stream.empty();
}

void main() {
  late Directory dir;
  late Box<dynamic> box;
  late ImageFiles images;
  late StudyRepository repo;
  late _Env env;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('prefetch');
    Hive.init(dir.path);
    box = await Hive.openBox<dynamic>('documents');
    images = ImageFiles(Directory('${dir.path}/images'));
    await images.init();
    env = _Env();
    repo = StudyRepository()
      ..attachDocumentsBoxForTest(box)
      ..attachImagesForTest(images)
      ..prefetchEnvironment = env;
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> seed() async {
    await box.put('old', _doc('old', DateTime(2026, 1, 1), 'k-old').toJson());
    await box.put('new', _doc('new', DateTime(2026, 2, 1), 'k-new').toJson());
  }

  test('パソコン: 手元に無い画像だけを、新しいノートから順に取ってきて保存する(ゴミ箱は除く)', () async {
    await box.put('old', _doc('old', DateTime(2026, 1, 1), 'k-old').toJson());
    await box.put('new', _doc('new', DateTime(2026, 2, 1), 'k-new').toJson());
    await box.put('have', _doc('have', DateTime(2026, 3, 1), 'k-have').toJson());
    await box.put('trash',
        _doc('trash', DateTime(2026, 4, 1), 'k-trash', trashed: true).toJson());
    await images.write('k-have', Uint8List.fromList([1]));

    final asked = <String>[];
    final n = await repo.prefetchAllImages(
        mode: PrefetchMode.always,
        parallel: 1,
        download: (key) async {
          asked.add(key);
          return Uint8List.fromList([7]);
        });
    expect(asked, ['k-new', 'k-old']);
    expect(n, 2);
    expect(images.read('k-old'), [7]);

    // もう全部あるので、次は何も取りに行かない。
    asked.clear();
    expect(await repo.prefetchAllImages(
        mode: PrefetchMode.always,
        download: (key) async {
          asked.add(key);
          return null;
        }), 0);
    expect(asked, isEmpty);
  });

  group('設定ごとの条件', () {
    Future<List<String>> run(PrefetchMode mode) async {
      final asked = <String>[];
      await repo.prefetchAllImages(
          mode: mode,
          parallel: 1,
          download: (key) async {
            asked.add(key);
            return Uint8List.fromList([1]);
          });
      return asked;
    }

    test('しない: 何も取りに行かない', () async {
      await seed();
      expect(await run(PrefetchMode.off), isEmpty);
    });

    test('Wi-Fi のとき: Wi-Fi でなければ取りに行かず、Wi-Fi なら取る', () async {
      await seed();
      env.wifi = false;
      env.charging = true;
      expect(await run(PrefetchMode.wifi), isEmpty);
      env.wifi = true;
      env.charging = false;
      expect(await run(PrefetchMode.wifi), ['k-new', 'k-old']);
    });

    test('Wi-Fi で充電中のとき: どちらかが欠けたら取りに行かない', () async {
      await seed();
      env.wifi = true;
      env.charging = false;
      expect(await run(PrefetchMode.wifiCharging), isEmpty);
      env.wifi = false;
      env.charging = true;
      expect(await run(PrefetchMode.wifiCharging), isEmpty);
      env.wifi = true;
      expect(await run(PrefetchMode.wifiCharging), ['k-new', 'k-old']);
    });

    test('いつでも: Wi-Fi でなくても取る', () async {
      await seed();
      env.wifi = false;
      env.charging = false;
      expect(await run(PrefetchMode.always), ['k-new', 'k-old']);
    });

    test('途中で Wi-Fi が切れたら、そこで止まる(1枚ごとに確かめる)', () async {
      await seed();
      await box.put('mid', _doc('mid', DateTime(2026, 3, 1), 'k-mid').toJson());
      final asked = <String>[];
      final n = await repo.prefetchAllImages(
          mode: PrefetchMode.wifi,
          parallel: 1,
          download: (key) async {
            asked.add(key);
            env.wifi = false; // 1枚取った直後に切れた
            return Uint8List.fromList([1]);
          });
      expect(asked, ['k-mid']);
      expect(n, 1);
      // Wi-Fi に戻ったら、続きから取る。
      env.wifi = true;
      expect(await run(PrefetchMode.wifi), ['k-new', 'k-old']);
    });

    test('途中で充電をやめたら止まる', () async {
      await seed();
      final asked = <String>[];
      await repo.prefetchAllImages(
          mode: PrefetchMode.wifiCharging,
          parallel: 1,
          download: (key) async {
            asked.add(key);
            env.charging = false;
            return Uint8List.fromList([1]);
          });
      expect(asked, ['k-new']);
    });

    test('並列は指定した数まで(iPhone・iPad は2)', () async {
      for (var i = 0; i < 6; i++) {
        await box.put('d$i', _doc('d$i', DateTime(2026, 1, 1 + i), 'k$i').toJson());
      }
      var inFlight = 0;
      var peak = 0;
      await repo.prefetchAllImages(
          mode: PrefetchMode.always,
          parallel: 2,
          download: (key) async {
            inFlight++;
            if (inFlight > peak) peak = inFlight;
            await Future<void>.delayed(const Duration(milliseconds: 5));
            inFlight--;
            return Uint8List.fromList([1]);
          });
      expect(peak, 2);
    });
  });

  test('文字の配置(tlk)の blob も一緒に取ってくる', () async {
    await box.put('a',
        _doc('a', DateTime(2026, 2, 1), 'k-a', tlk: 'txl-k-a').toJson());
    final asked = <String>[];
    await repo.prefetchAllImages(
        mode: PrefetchMode.always,
        parallel: 1,
        download: (key) async {
          asked.add(key);
          return Uint8List.fromList([1]);
        });
    expect(asked.toSet(), {'k-a', 'txl-k-a'});
  });

  test('サーバーにあるものだけ消す(送っていないものは消さない)。消したあとはすぐ取り直さない', () async {
    await box.put('a', _doc('a', DateTime(2026, 2, 1), 'k-a').toJson());
    await box.put('b', _doc('b', DateTime(2026, 2, 2), 'k-b', tlk: 'txl-k-b').toJson());
    for (final k in ['k-a', 'k-b', 'txl-k-b']) {
      await images.write(k, Uint8List.fromList([1, 2, 3]));
    }
    expect(await repo.localBlobBytes(), 9);
    final removed = await repo.clearLocalBlobs(
        onServer: (key) => key != 'k-b'); // k-b はまだ送っていない
    expect(removed, 2);
    expect(images.read('k-a'), isNull);
    expect(images.read('txl-k-b'), isNull);
    expect(images.read('k-b'), isNotNull);
    // 消したあとは、再起動か設定の変更まで取りに行かない。
    final asked = <String>[];
    await repo.prefetchAllImages(
        mode: PrefetchMode.always,
        download: (key) async {
          asked.add(key);
          return Uint8List.fromList([1]);
        });
    expect(asked, isEmpty);
  });

  test('サイズの表示', () {
    expect(formatBytes(512), '512B');
    expect(formatBytes(1536 * 1024 * 1024), '1.5GB');
  });
}
