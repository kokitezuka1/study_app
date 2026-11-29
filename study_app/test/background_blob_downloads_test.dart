import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/background_blob_downloads.dart';
import 'package:study_app/data/home_server.dart';
import 'package:study_app/data/home_sync_api.dart';
import 'package:study_app/data/image_files.dart';
import 'package:study_app/data/note_prefetch.dart';
import 'package:study_app/data/repository.dart';

/// 一覧の問い合わせだけに答える偽のサーバー。
class _FakeClient extends HomeServerClient {
  _FakeClient(this.files) : super(const HomeServerConfig(baseUrl: 'https://h'));

  /// 行ID → ファイル名(サーバーにあるもの)。
  final Map<String, String> files;
  final paths = <String>[];

  @override
  Future<HomeResponse> request(String method, String path,
      {Map<String, String> headers = const {},
      List<int>? body,
      ContentType? contentType,
      Duration timeout = const Duration(seconds: 30),
      bool bearer = true}) async {
    paths.add(path);
    final filter = Uri.parse('https://h$path').queryParameters['filter']!;
    final ids = RegExp(r"id='([a-z0-9]+)'")
        .allMatches(filter)
        .map((m) => m.group(1)!)
        .toList();
    final items = [
      for (final id in ids)
        if (files[id] case final f?) {'id': id, 'file': f}
    ];
    return HomeResponse(
        200, Uint8List.fromList(utf8.encode(jsonEncode({'items': items}))));
  }
}

class _Env implements PrefetchEnvironment {
  bool wifi = true;
  bool charging = false;
  @override
  Future<bool> onWifi() async => wifi;
  @override
  Future<bool> isCharging() async => charging;
  @override
  Stream<void> get changes => const Stream.empty();
}

class _FakeDownloads implements BackgroundBlobDownloads {
  var cancelled = 0;
  @override
  bool get available => true;
  @override
  Future<void> cancelAll() async => cancelled++;
  @override
  Future<int> enqueue(List<BackgroundBlobItem> items,
          {required Map<String, String> headers,
          required List<String> anchors}) async =>
      items.length;
  @override
  Future<Set<String>> queuedKeys() async => {};
  @override
  Future<Map<String, dynamic>> status() async => {};
}

void main() {
  test('ファイルの取り出し口を80個ずつまとめて調べ、サーバーに無いキーは入れない', () async {
    final keys = [for (var i = 0; i < 170; i++) 'k$i'];
    final files = {
      for (final k in keys)
        if (k != 'k5') HomeSyncApi.recordId('b:$k'): '${k}_x.bin'
    };
    final client = _FakeClient(files);
    final api = HomeSyncApi(client, 'secret');
    final paths = await api.blobFilePaths(keys);
    expect(client.paths, hasLength(3));
    expect(paths, hasLength(169));
    expect(paths.containsKey('k5'), isFalse);
    final id = HomeSyncApi.recordId('b:k7');
    expect(paths['k7'], '/api/files/blobs/$id/k7_x.bin');
    expect(api.baseUrl, 'https://h');
  });

  group('iOS の裏でのダウンロード', () {
    late Directory dir;
    late StudyRepository repo;
    late _FakeDownloads downloads;
    late _Env env;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bgdl');
      Hive.init(dir.path);
      final box = await Hive.openBox<dynamic>('documents');
      final images = ImageFiles(Directory('${dir.path}/images'));
      await images.init();
      downloads = _FakeDownloads();
      env = _Env();
      repo = StudyRepository()
        ..attachDocumentsBoxForTest(box)
        ..attachImagesForTest(images)
        ..prefetchEnvironment = env
        ..backgroundDownloads = downloads;
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('「しない」や「Wi-Fi で充電中」で充電していないときは、頼んだ分をやめる', () async {
      await repo.prefetchAllImages(mode: PrefetchMode.off);
      expect(downloads.cancelled, 1);
      await repo.prefetchAllImages(mode: PrefetchMode.wifiCharging);
      expect(downloads.cancelled, 2);
    });

    test('Wi-Fi でないだけなら、頼んだ分はやめない(iOS が Wi-Fi を待つ)', () async {
      env.wifi = false;
      await repo.prefetchAllImages(mode: PrefetchMode.wifi);
      expect(downloads.cancelled, 0);
    });
  });
}
