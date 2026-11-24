import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// ページ画像の置き場。1枚ずつのファイル(`<dir>/<key>`)にして、使うときにだけ読む。
///
/// 以前は Hive の box `images` に全部入れていたが、Hive の普通の box は開くときに
/// 中身を丸ごとメモリに読むため、画像が2GBを超えた iPad で起動できなくなった
/// (2026-10-15)。古い box の画像は [migrateLegacy] で少しずつファイルへ移し、
/// 移し終えるまでは [legacyBytes] で古い box からも読める。
class ImageFiles {
  ImageFiles(this.dir);

  final Directory dir;

  /// 古い box(移し終えるまで。中身は持たない LazyBox)。
  LazyBox<dynamic>? _legacy;
  Future<void>? _migration;
  final Completer<void> _legacyReady = Completer<void>();

  static const legacyBoxName = 'images';

  /// key をファイル名にする(英数字と - _ . 以外は置き換える)。
  File fileFor(String key) =>
      File('${dir.path}/${key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}');

  Future<void> init() => dir.create(recursive: true);

  Uint8List? read(String key) {
    final file = fileFor(key);
    try {
      return file.existsSync() ? file.readAsBytesSync() : null;
    } on FileSystemException {
      return null;
    }
  }

  /// [read]の非同期版。一覧のサムネイルなど、描画中に大きな画像を同期で読んで画面を止めないために使う。
  Future<Uint8List?> readAsync(String key) async {
    final file = fileFor(key);
    try {
      return await file.exists() ? await file.readAsBytes() : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> write(String key, Uint8List bytes) async {
    final file = fileFor(key);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
  }

  Future<void> delete(String key) async {
    final file = fileFor(key);
    if (await file.exists()) await file.delete();
    final legacy = _legacy;
    if (legacy != null && legacy.isOpen && legacy.containsKey(key)) {
      await legacy.delete(key);
    }
  }

  /// 手元に保存したファイルの大きさの合計(バイト)。
  Future<int> totalBytes() async {
    var total = 0;
    try {
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && !entity.path.endsWith('.tmp')) {
          try {
            total += await entity.length();
          } on FileSystemException {
            // 消えたファイルは数えない。
          }
        }
      }
    } on FileSystemException {
      return total;
    }
    return total;
  }

  /// 古い box にまだ残っている画像(無ければ null)。
  Future<Uint8List?> legacyBytes(String key) async {
    // 移し始めていれば、古いboxを開き終えるまで待つ(数秒)。
    if (_migration != null) await _legacyReady.future;
    final legacy = _legacy;
    if (legacy == null || !legacy.isOpen || !legacy.containsKey(key)) {
      return null;
    }
    return _bytes(await legacy.get(key));
  }

  static Uint8List? _bytes(Object? v) {
    if (v is Uint8List) return v;
    if (v is List) return Uint8List.fromList(v.cast<int>());
    return null;
  }

  /// 古い box があれば、中身を持たずに開き、画像を1枚ずつファイルへ移して、
  /// 移し終えたら box を消す。起動を待たせないよう、裏で少しずつ進める。
  Future<void> migrateLegacy({String? hivePath}) =>
      _migration ??= _migrate(hivePath);

  Future<void> _migrate(String? hivePath) async {
    try {
      await _openLegacy(hivePath);
    } finally {
      if (!_legacyReady.isCompleted) _legacyReady.complete();
    }
    final legacy = _legacy;
    if (legacy == null) return;
    await _moveAll(legacy);
  }

  Future<void> _openLegacy(String? hivePath) async {
    if (!await Hive.boxExists(legacyBoxName, path: hivePath)) return;
    final LazyBox<dynamic> legacy;
    try {
      legacy = await Hive.openLazyBox<dynamic>(
        legacyBoxName,
        path: hivePath,
        // 2GB の box を開いたときに書き直さない(移したら消すので要らない)。
        compactionStrategy: (_, __) => false,
      );
    } catch (error) {
      debugPrint('Could not open the old image box: $error');
      return;
    }
    _legacy = legacy;
  }

  Future<void> _moveAll(LazyBox<dynamic> legacy) async {
    var moved = 0;
    for (final key in legacy.keys.toList()) {
      if (key is! String) continue;
      try {
        if (!fileFor(key).existsSync()) {
          final bytes = _bytes(await legacy.get(key));
          if (bytes != null) await write(key, bytes);
          moved++;
        }
      } catch (error) {
        debugPrint('Could not move image $key: $error');
        return; // 残りは次に開いたときに続ける
      }
      // 画面の操作を止めないよう、ときどき譲る。
      if (moved % 8 == 0) await Future<void>.delayed(Duration.zero);
    }
    _legacy = null;
    await legacy.deleteFromDisk();
    debugPrint('Moved $moved images out of the old box');
  }
}
