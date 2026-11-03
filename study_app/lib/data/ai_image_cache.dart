import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import 'repository.dart';

/// AI に送るページ画像(長辺1568px以内の JPEG)を、ページの画像ごとに一度だけ作って取っておく。
///
/// 前は質問のたびに全ページを端末の中で縮めて JPEG にし直していて、ページが多いノートでは
/// それだけで長く待たされた。縮小は OS の画像デコーダーで行い(速い)、結果はメモリと端末の
/// キャッシュに置く。中身が変わった画像(切り抜き・回転)は、別のものとして作り直す。
class AiImageCache {
  AiImageCache._();

  static final instance = AiImageCache._();

  static const maxSide = 1568;
  static const _memoryLimit = 60;

  final _memory = <String, Uint8List>{}; // 入れた順(古いものから捨てる)
  final _pending = <String, Future<Uint8List?>>{};
  Directory? _dir;

  /// [pages] の画像を、AI に送れる形でそろえる(読めないページは飛ばす)。
  Future<List<Uint8List>> imagesFor(
      List<StudyPage> pages, StudyRepository repo) async {
    final results = await Future.wait([
      for (final page in pages) _one(page.imageKey, repo),
    ]);
    return [
      for (final r in results)
        if (r != null) r
    ];
  }

  /// 先に作っておく(チャットを開いたときなど)。
  void prewarm(List<StudyPage> pages, StudyRepository repo) =>
      unawaited(imagesFor(pages, repo).catchError((_) => <Uint8List>[]));

  Future<Uint8List?> _one(String imageKey, StudyRepository repo) async {
    final bytes = await repo.ensureImageBytes(imageKey);
    if (bytes == null) return null;
    final key = _fingerprint(imageKey, bytes);
    final hit = _memory.remove(key);
    if (hit != null) return _memory[key] = hit;
    return _pending[key] ??= _load(key, bytes).whenComplete(() {
      _pending.remove(key);
    });
  }

  /// 画像の中身で見分ける(全体を読むと遅いので、大きさと先頭・末尾だけ)。
  static String _fingerprint(String imageKey, Uint8List bytes) {
    const span = 64 * 1024;
    final head = bytes.sublist(0, math.min(span, bytes.length));
    final tail = bytes.sublist(math.max(0, bytes.length - span));
    final digest = sha1.convert([
      ...imageKey.codeUnits,
      ...bytes.length.toString().codeUnits,
      ...head,
      ...tail,
    ]);
    return digest.toString();
  }

  Future<Uint8List?> _load(String key, Uint8List bytes) async {
    final file = await _file(key);
    if (file != null && await file.exists()) {
      try {
        return _remember(key, await file.readAsBytes());
      } on FileSystemException {
        // 作り直す。
      }
    }
    final jpeg = await prepare(bytes);
    if (jpeg == null) return null;
    if (file != null) {
      unawaited(file.writeAsBytes(jpeg, flush: false).catchError((_) => file));
    }
    return _remember(key, jpeg);
  }

  Uint8List _remember(String key, Uint8List jpeg) {
    _memory[key] = jpeg;
    while (_memory.length > _memoryLimit) {
      _memory.remove(_memory.keys.first);
    }
    return jpeg;
  }

  Future<File?> _file(String key) async {
    try {
      _dir ??= await Directory(
              '${(await getApplicationCacheDirectory()).path}/ai_images')
          .create(recursive: true);
      return File('${_dir!.path}/$key.jpg');
    } catch (_) {
      return null; // テストなど、保存場所が無いとき。
    }
  }

  /// 長辺 [maxSide] 以内の JPEG にする。縮小は OS のデコーダー、JPEG にするのは別スレッド。
  static Future<Uint8List?> prepare(Uint8List bytes) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width, h = descriptor.height;
      final scale = math.min(1.0, maxSide / math.max(w, h));
      final isJpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
      if (scale >= 1 && isJpeg && bytes.length < 1500 * 1024) {
        descriptor.dispose();
        buffer.dispose();
        return bytes;
      }
      final tw = math.max(1, (w * scale).round());
      final th = math.max(1, (h * scale).round());
      final codec =
          await descriptor.instantiateCodec(targetWidth: tw, targetHeight: th);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
      if (rgba == null) return null;
      return await compute(_encodeJpeg, (rgba.buffer.asUint8List(), tw, th));
    } catch (error) {
      debugPrint('AI image prepare fallback: $error');
      return compute(_prepareFallback, bytes);
    }
  }
}

Uint8List _encodeJpeg((Uint8List, int, int) input) {
  final (rgba, w, h) = input;
  final image = img.Image.fromBytes(
      width: w, height: h, bytes: rgba.buffer, numChannels: 4);
  return img.encodeJpg(image, quality: 82);
}

Uint8List? _prepareFallback(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  final longest = math.max(decoded.width, decoded.height);
  final resized = longest <= AiImageCache.maxSide
      ? decoded
      : img.copyResize(
          decoded,
          width: decoded.width >= decoded.height ? AiImageCache.maxSide : null,
          height: decoded.height > decoded.width ? AiImageCache.maxSide : null,
          interpolation: img.Interpolation.average,
        );
  return img.encodeJpg(resized, quality: 82);
}
