import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import 'handwriting_recognition_service.dart';
import 'page_text_layout.dart';
import 'repository.dart';
import 'toc_rules.dart';

/// ページ画像の文字認識(Vision)。行ごとの文字と、位置・高さ(0〜1、上が0)を返す。
/// iOS は ios/Runner、macOS は macos/Runner の TextLayoutRecognizer.swift。
class TocOcr {
  TocOcr._();

  static const _channel = MethodChannel('study_app/live_text');

  static bool get isAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  /// 読めない端末・読み込めない画像は null。
  static Future<List<OcrTextLine>?> recognize(Uint8List image) async {
    if (!isAvailable) return null;
    try {
      final raw = await _channel.invokeListMethod<Object?>('recognizeLayout', {
        'image': image,
        'languages': PageTextLayoutService.recognitionLanguages,
        'lite': true,
      });
      if (raw == null) return null;
      return parse(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('TOC OCR failed: $error');
      return null;
    }
  }

  /// 認識結果(`[{text, box: [l, t, w, h]}]`)を行にする。上から下の順。
  @visibleForTesting
  static List<OcrTextLine> parse(List<Object?> raw) {
    final lines = <OcrTextLine>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final text = item['text'];
      final box = item['box'];
      if (text is! String || box is! List || box.length < 4) continue;
      lines.add(OcrTextLine(text,
          top: (box[1] as num).toDouble(), height: (box[3] as num).toDouble()));
    }
    lines.sort((a, b) => a.top.compareTo(b.top));
    return lines;
  }
}

/// 1ページ分の集めた文字。
class _Collected {
  _Collected(this.pageId);
  final String pageId;
  String? printed;
  List<String>? headings;
  String? handwritten;
  int handwritingStrokes = 0;
}

/// ノートを開いている間、見ていないときに、ページの文字を1ページずつ集める(端末内・無料)。
/// - 印刷の文字: 画像を Vision で読み、行の文字と見出しの候補を `extractedText` / `headings` に。
/// - 手書き: 既存の端末内の手書き認識を `handwrittenText` に(iOS)。
/// - すでに文字があるページ(PDFの文字の層・検索画面で取り込んだもの)は飛ばす。
/// 画面を止めない: 1ページずつ・ページの間を空ける・ペンが触れている間と保存中は待つ。
/// 保存は [StudyRepository.editDocument](版つき)で、空の欄だけを埋める(同時の編集を消さない)。
class TocCollector extends ChangeNotifier {
  TocCollector({
    required this.repo,
    required this.docId,
    required this.pages,
    this.isBusy,
    this.ocr,
    this.recognizeHandwriting,
    this.gap = const Duration(milliseconds: 300),
    this.flushEvery = 4,
    this.useDevice = true,
  });

  final StudyRepository repo;
  final String docId;

  /// いま開いているノートのページ(生きたもの。他の端末の変更も入る)。
  final List<StudyPage> Function() pages;

  /// ペンが触れている・保存中など、いまは処理を進めてはいけないとき true。
  final bool Function()? isBusy;

  /// 画像 → 行(テストで差し替える。省略なら端末の Vision)。
  final Future<List<OcrTextLine>?> Function(Uint8List image)? ocr;

  /// 手書き → 文字(テストで差し替える。省略なら端末内の手書き認識)。
  final Future<String?> Function(StudyPage page)? recognizeHandwriting;

  /// ページの間に空ける時間(画面の処理に譲る)。
  final Duration gap;
  final int flushEvery;

  /// false にすると、Vision・手書き認識の代わりに差し替えたものだけを使う(テスト用)。
  final bool useDevice;

  bool _running = false;
  bool _stopped = false;
  final Set<String> _failed = {};

  /// 集めたがまだ保存していないページ(保存までの間に、同じページをもう一度読まない)。
  final Set<String> _unsaved = {};

  /// この回に保存まで済んだページ(画面のノートが追いつく前に、同じページをもう一度読まない)。
  final Set<String> _done = {};

  int done = 0;
  int total = 0;
  bool get running => _running;

  /// まだ文字を集めていないページの数。
  int get pending => [for (final p in pages()) if (_needs(p)) p].length;

  bool _hasHandwriting(StudyPage p) => p.strokes.any((s) => !s.isMarker);

  bool _handwritingAvailable() =>
      recognizeHandwriting != null ||
      (useDevice && HandwritingRecognitionService.isAvailablePlatform);

  bool _ocrAvailable() => ocr != null || (useDevice && TocOcr.isAvailable);

  bool _needs(StudyPage p) {
    if (_failed.contains(p.id) || _unsaved.contains(p.id) || _done.contains(p.id)) return false;
    if (p.extractedText == null && _ocrAvailable()) return true;
    if (p.handwrittenText == null && _hasHandwriting(p) && _handwritingAvailable()) {
      return true;
    }
    return false;
  }

  void stop() {
    _stopped = true;
  }

  bool _disposedFlag = false;

  void _notify() {
    if (!_disposedFlag) notifyListeners();
  }

  @override
  void dispose() {
    _disposedFlag = true;
    _stopped = true;
    super.dispose();
  }

  /// 集める。すでに動いていれば何もしない。終わると(止められても)戻る。
  Future<void> run() async {
    if (_running) return;
    _running = true;
    _stopped = false;
    _done.clear();
    done = 0;
    total = pending;
    _notify();
    final batch = <_Collected>[];
    try {
      while (!_stopped) {
        final page = _next();
        if (page == null) break;
        // ペンが触れている間・保存中は待つ(書き味を落とさない)。
        while (!_stopped && (isBusy?.call() ?? false)) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        if (_stopped) break;
        try {
          final c = await _collect(page);
          if (c != null) {
            batch.add(c);
            _unsaved.add(c.pageId);
          }
        } catch (e) {
          debugPrint('TOC collect failed: $e');
          _failed.add(page.id);
        }
        done++;
        if (batch.length >= flushEvery) await _flush(batch);
        _notify();
        // 次のページの前に、画面の処理に譲る。
        await Future<void>.delayed(gap);
      }
    } finally {
      try {
        await _flush(batch);
      } catch (e) {
        debugPrint('TOC flush failed: $e');
      }
      _running = false;
      _notify();
    }
  }

  StudyPage? _next() {
    final list = pages();
    // 開いているページの近くから、ではなく先頭から順に(目次はノートの頭から欲しい)。
    for (final p in list) {
      if (_needs(p)) return p;
    }
    return null;
  }

  Future<_Collected?> _collect(StudyPage page) async {
    final c = _Collected(page.id);
    if (page.extractedText == null && _ocrAvailable()) {
      if (page.backgroundTemplateStyle != null) {
        // ノートの罫線・方眼の背景。印刷の文字は無い。
        c.printed = '';
        c.headings = const [];
      } else {
        final bytes = await repo.ensureImageBytes(page.imageKey);
        if (bytes == null) {
          _failed.add(page.id); // 画像がまだ無い。次に開いたときにまた試す。
        } else {
          final recognize = ocr ?? (useDevice ? TocOcr.recognize : null);
          final lines = recognize == null ? null : await recognize(bytes);
          if (lines == null) {
            _failed.add(page.id);
          } else {
            c.printed = [for (final l in lines) l.text.trim()]
                .where((t) => t.isNotEmpty)
                .join('\n');
            c.headings = [
              for (final h in TocRules.fromLines(lines)) h.text,
            ];
          }
        }
      }
    }
    if (page.handwrittenText == null &&
        _hasHandwriting(page) &&
        _handwritingAvailable()) {
      final recognize = recognizeHandwriting ?? _deviceHandwriting;
      final strokeCount = page.strokes.where((s) => !s.isMarker).length;
      final text = await recognize(page);
      if (text != null) {
        c.handwritten = text;
        c.handwritingStrokes = strokeCount;
      } else {
        _failed.add(page.id);
      }
    }
    return c.printed == null && c.handwritten == null ? null : c;
  }

  Future<String?> _deviceHandwriting(StudyPage page) async {
    final image = await repo.uiImage(page.imageKey);
    try {
      return await HandwritingRecognitionService().recognizePage(page, image);
    } finally {
      image.dispose();
    }
  }

  Future<void> _flush(List<_Collected> batch) async {
    if (batch.isEmpty) return;
    final items = List<_Collected>.of(batch);
    batch.clear();
    try {
      await _save(items);
      _done.addAll([for (final c in items) c.pageId]);
    } catch (e) {
      _failed.addAll([for (final c in items) c.pageId]);
      rethrow;
    } finally {
      _unsaved.removeAll([for (final c in items) c.pageId]);
    }
  }

  Future<void> _save(List<_Collected> items) async {
    await saveCollected(
      repo,
      docId,
      {
        for (final c in items)
          c.pageId: (
            printed: c.printed,
            headings: c.headings,
            handwritten: c.handwritten,
            strokes: c.handwritingStrokes,
          ),
      },
    );
  }

  /// 集めた文字を、ノートの最新の内容の「空の欄」にだけ書く
  /// (集めている間に書かれた・他の端末で入った分を消さない)。
  @visibleForTesting
  static Future<void> saveCollected(
    StudyRepository repo,
    String docId,
    Map<
            String,
            ({
              String? printed,
              List<String>? headings,
              String? handwritten,
              int strokes
            })>
        results,
  ) async {
    await repo.editDocument(docId, (doc) {
      for (final page in doc.pages) {
        final r = results[page.id];
        if (r == null) continue;
        if (r.printed != null && page.extractedText == null) {
          page.extractedText = r.printed;
          page.headings ??= r.headings;
        }
        if (r.handwritten != null &&
            page.handwrittenText == null &&
            // 認識している間に手書きが変わっていたら、捨てる(次の回にやり直す)。
            page.strokes.where((s) => !s.isMarker).length == r.strokes) {
          page.handwrittenText = r.handwritten;
        }
      }
    });
  }
}
