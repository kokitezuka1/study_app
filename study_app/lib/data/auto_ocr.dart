import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import 'page_text_layout.dart';
import 'repository.dart';
import 'toc_rules.dart';

/// 画像を文字認識(Vision)して、行ごとの結果(0〜1の座標)を返す。読めなければ null。
typedef LayoutRecognizer = Future<List<Map<Object?, Object?>>?> Function(
    Uint8List image);

/// 端末の Vision で、ページ画像(手書きは重ねない)を読む。
Future<List<Map<Object?, Object?>>?> recognizeLayoutOnDevice(
    Uint8List image) async {
  try {
    final raw = await const MethodChannel('study_app/live_text')
        .invokeListMethod<Object?>('recognizeLayout', {
      'image': image,
      'languages': PageTextLayoutService.recognitionLanguages,
    });
    if (raw == null) return null;
    return [
      for (final item in raw)
        if (item is Map) item.cast<Object?, Object?>(),
    ];
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    debugPrint('Auto OCR failed: $error');
    return null;
  }
}

/// ノートのページ(JSON)が、これから文字の配置を作る対象か。
/// 画像があって、まだ配置が無い(または今の画像と合わない)ページ。
/// 白紙・罫線などの背景テンプレートと、無限フリーボードは、読む文字が無いので対象にしない。
bool pageNeedsTextLayout(Map<dynamic, dynamic> page) {
  final img = page['img'];
  if (img is! String || img.isEmpty) return false;
  if (page['backgroundTemplate'] != null || page['inf'] == true) return false;
  return page['tlk'] != PageTextLayoutService.layoutKeyFor(img);
}

/// アップロードされたノートのページ画像を、裏で1ページずつ文字起こしする。
///
/// - 結果(行の文字・枠・文字ごとの枠)を blob `txl-<imageKey>` として手元とサーバーに置き、
///   ページに `tlk`(そのキー)と `txt`(全文)を書く。ページのほかの部分は触らない。
/// - 保存は [StudyRepository.editDocument](部品ごとの版・CRDT)で、開いているノートや
///   ほかの端末の書き込みを消さない。更新日時は動かさない。
/// - 同じ画像なら、どの端末が読んでも結果は同じ(キーが画像から決まる)。
/// - 画面を止めない: 1ページずつ、間に少し待つ。
class AutoOcr {
  AutoOcr(
    this.repo, {
    LayoutRecognizer? recognize,
    this.available = _defaultAvailable,
    this.allowed,
    Future<bool> Function(String key, Uint8List bytes)? upload,
    this.gap = const Duration(milliseconds: 80),
    this.flushEvery = 10,
  })  : recognize = recognize ?? recognizeLayoutOnDevice,
        upload = upload ?? repo.homeSync.uploadImage;

  final StudyRepository repo;
  final LayoutRecognizer recognize;

  /// この端末で文字認識できるか(macOS・iOS)。
  final bool Function() available;

  /// いま動かしてよいか(iOS は「前もって保存」の条件。macOS は常に)。null なら常に。
  final Future<bool> Function()? allowed;

  /// サーバーへ blob を置く。置けたら true。
  final Future<bool> Function(String key, Uint8List bytes) upload;
  final Duration gap;

  /// 1ノートの中で、これだけ読むたびにまとめて保存する。
  final int flushEvery;

  static bool _defaultAvailable() =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  bool _running = false;
  bool get running => _running;

  /// この起動の間に、読めなかったページ(ページID|画像のキー)。同じ失敗を繰り返さない。
  final Set<String> _failed = {};

  /// 文字の配置がまだ無いページの数(読む対象のノートだけ)。
  int remainingPages() {
    var n = 0;
    for (final id in repo.localDocumentIds()) {
      final json = repo.localDocumentJson(id);
      if (json == null || json['trashed'] is String) continue;
      for (final p in json['pages'] as List? ?? const []) {
        if (p is Map && pageNeedsTextLayout(p)) n++;
      }
    }
    return n;
  }

  /// 配置のあるページの数。
  int donePages() {
    var n = 0;
    for (final id in repo.localDocumentIds()) {
      final json = repo.localDocumentJson(id);
      if (json == null || json['trashed'] is String) continue;
      for (final p in json['pages'] as List? ?? const []) {
        if (p is! Map || p['img'] is! String) continue;
        if (p['tlk'] == PageTextLayoutService.layoutKeyFor(p['img'] as String)) {
          n++;
        }
      }
    }
    return n;
  }

  Future<bool> _ok() async {
    if (!available()) return false;
    final check = allowed;
    return check == null ? true : await check();
  }

  /// 読めるだけ読む。すでに動いていれば何もしない。読んだページの数を返す。
  Future<int> run() async {
    if (_running || !await _ok()) return 0;
    _running = true;
    var count = 0;
    try {
      while (true) {
        final next = _nextDoc();
        if (next == null) break;
        final read = await _readDoc(next);
        count += read;
        if (read == 0) break;
      }
    } catch (error, stack) {
      debugPrint('Auto OCR failed: $error\n$stack');
    } finally {
      _running = false;
    }
    return count;
  }

  /// 読むページがあるノートのうち、いちばん新しく更新されたもののID。
  String? _nextDoc() {
    String? best;
    var bestUpdated = '';
    for (final id in repo.localDocumentIds()) {
      final json = repo.localDocumentJson(id);
      if (json == null || json['trashed'] is String) continue;
      final updated = '${json['updated'] ?? ''}';
      if (best != null && updated.compareTo(bestUpdated) <= 0) continue;
      if (_pendingPages(json).isEmpty) continue;
      best = id;
      bestUpdated = updated;
    }
    return best;
  }

  List<Map<dynamic, dynamic>> _pendingPages(Map<String, dynamic> json) => [
        for (final p in json['pages'] as List? ?? const [])
          if (p is Map &&
              pageNeedsTextLayout(p) &&
              !_failed.contains('${p['id']}|${p['img']}'))
            p,
      ];

  /// 1冊を、読める限り先頭のページから読む。読んだページ数を返す。
  Future<int> _readDoc(String docId) async {
    final json = repo.localDocumentJson(docId);
    if (json == null) return 0;
    final syncs = json['sync'] != false;
    final done = <OcrPageResult>[];
    var count = 0;
    for (final page in _pendingPages(json)) {
      if (!await _ok()) break;
      final pageId = '${page['id']}';
      final key = page['img'] as String;
      final failKey = '$pageId|$key';
      final width = (page['w'] as num?)?.toDouble() ?? 0;
      final height = (page['h'] as num?)?.toDouble() ?? 0;
      try {
        final bytes = await repo.ensureBlobBytes(key);
        if (bytes == null || width <= 0 || height <= 0) {
          _failed.add(failKey);
          continue;
        }
        final raw = await recognize(bytes);
        if (raw == null) {
          _failed.add(failKey);
          continue;
        }
        final layout = PageTextLayout([
          for (final item in raw)
            PageTextLayoutService.lineFrom(item, width, height),
        ].whereType<OcrLine>().toList());
        final blob = layout.toBlob(width, height);
        final blobKey = PageTextLayoutService.layoutKeyFor(key);
        await repo.saveBlobLocal(blobKey, blob);
        // 他の端末が使えるよう、サーバーに置けてからページに書く。
        if (syncs && !await upload(blobKey, blob)) {
          _failed.add(failKey);
          continue;
        }
        done.add(OcrPageResult(pageId, key, layout, height));
        count++;
      } catch (error) {
        debugPrint('Auto OCR page failed: $error');
        _failed.add(failKey);
      }
      if (done.length >= flushEvery) await _flush(docId, done);
      // 次のページの前に、画面の処理に譲る。
      await Future<void>.delayed(gap);
    }
    await _flush(docId, done);
    return count;
  }

  /// 読んだ結果を、ノートの最新の内容に書く(`tlk`・`txt` と、目次用の見出し・読んだ記録だけ)。
  Future<void> _flush(String docId, List<OcrPageResult> done) async {
    if (done.isEmpty) return;
    final items = {for (final r in done) r.pageId: r};
    done.clear();
    await saveLayouts(repo, docId, items);
  }

  /// 文字の配置の結果をページに書く。
  /// - 読んでいる間に画像が変わっていたページは、書かない。
  /// - `txt` は、まだ無いとき、または前に自動で読んだ画像から変わったときだけ書く
  ///   (AI で読み取った文字や PDF の文字の層を、上書きしない)。
  /// - 目次用の `hd`(見出しの候補)と `rd`(読んだ画像の記録)は、文字集めと同じ決まりで足す。
  @visibleForTesting
  static Future<void> saveLayouts(
    StudyRepository repo,
    String docId,
    Map<String, OcrPageResult> results,
  ) async {
    await repo.editDocument(docId, (doc) {
      for (final page in doc.pages) {
        final r = results[page.id];
        if (r == null || r.imageKey != page.imageKey) continue;
        final blobKey = PageTextLayoutService.layoutKeyFor(page.imageKey);
        final mark = (page.readMark ?? PageReadMark()).copy();
        final text = r.layout.fullText;
        final reread = mark.img != null && mark.img != page.imageKey;
        if (page.extractedText == null || reread) {
          page.extractedText = text;
          final lines = [
            for (final l in r.layout.lines)
              OcrTextLine(l.text.trim(),
                  top: l.bounds.top / r.height, height: l.bounds.height / r.height),
          ];
          final headings = [for (final h in TocRules.fromLines(lines)) h.text];
          if (reread) {
            page.headings = headings;
          } else {
            page.headings ??= headings;
          }
          mark.img = page.imageKey;
          mark.printedFails = 0;
          mark.printedFailKey = null;
          page.readMark = mark;
        }
        page.textLayoutKey = blobKey;
      }
    }, touch: false);
  }
}

/// 1ページ分の文字起こしの結果(保存前)。[height] はページ画像の高さ(座標を 0〜1 に戻すため)。
class OcrPageResult {
  OcrPageResult(this.pageId, this.imageKey, this.layout, this.height);

  final String pageId;
  final String imageKey;
  final PageTextLayout layout;
  final double height;
}
