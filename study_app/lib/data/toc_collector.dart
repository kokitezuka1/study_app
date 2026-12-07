import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import 'handwriting_recognition_service.dart';
import 'page_text_layout.dart';
import 'power_saver.dart';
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

/// 手書きの指紋(線の数と形を、決まった計算で短い文字列にしたもの)。
/// マーカーは認識の対象外なので入れない。端末が違っても同じ手書きなら同じ値になる。
String handwritingFingerprint(StudyPage page) {
  var h = 0x811c9dc5;
  void mix(int v) {
    h = ((h ^ (v & 0xffffffff)) * 0x01000193) & 0xffffffff;
  }

  var n = 0;
  for (final s in page.strokes) {
    if (s.isMarker) continue;
    n++;
    for (final c in s.id.codeUnits) {
      mix(c);
    }
    mix(s.points.length);
    mix((s.width * 10).round());
    mix(s.color);
    if (s.points.isNotEmpty) {
      for (final i in {0, s.points.length ~/ 2, s.points.length - 1}) {
        mix((s.points[i].dx * 4).round());
        mix((s.points[i].dy * 4).round());
      }
    }
  }
  return '$n-${h.toRadixString(16)}';
}

/// 1ページ分の集めた結果(保存するもの)。
class TocCollectedPage {
  TocCollectedPage(this.pageId);
  final String pageId;

  /// 印刷の文字(読めたとき)と、そのときの画像。
  String? printed;
  List<String>? headings;
  String? imageKey;

  /// 手書きの認識結果(認識できたとき)と、そのときの指紋・線の数。
  String? handwritten;
  String? handFingerprint;
  int handwritingStrokes = 0;

  /// 読めなかった(失敗を数える)。
  bool printedFailed = false;
  bool handFailed = false;

  bool get isEmpty =>
      printed == null && handwritten == null && !printedFailed && !handFailed;
}

/// ノートを開いている間、見ていないときに、ページの文字を1ページずつ集める(端末内・無料)。
/// - 印刷の文字: 画像を Vision で読み、行の文字と見出しの候補を `extractedText` / `headings` に。
/// - 手書き: 既存の端末内の手書き認識を `handwrittenText` に(iOS)。
/// - すでに文字があるページ(PDFの文字の層・検索画面で取り込んだもの)は飛ばす。
/// - 読んだ・読めなかった記録はページの `readMark`(同期する)に残し、開き直しても、他の端末でも、
///   中身が変わるまで読み直さない。読めなかったページは [PageReadMark.maxFails] 回まで試す。
/// - 手書きは、書いている最中のページを避け、書き終えて [handwritingIdle] 経ち、指紋が変わっていたら読み直す。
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
    this.handwritingEditedAt,
    this.handwritingIdle = const Duration(minutes: 2),
    this.gap = const Duration(milliseconds: 300),
    this.flushEvery = 8,
    this.useDevice = true,
    this.powerDeferred,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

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

  /// ページの手書きを最後に直した時刻(このノートを開いてから)。無ければ null。
  final DateTime? Function(String pageId)? handwritingEditedAt;

  /// 手書きを直してから、これだけ経たないと認識しない(書いている最中に読まない)。
  final Duration handwritingIdle;

  final DateTime Function() _now;

  /// ページの間に空ける時間(画面の処理に譲る)。
  final Duration gap;
  final int flushEvery;

  /// false にすると、Vision・手書き認識の代わりに差し替えたものだけを使う(テスト用)。
  final bool useDevice;

  /// 電池を節約するべきとき(低電力モードで電源なし)に true を返す。省略なら端末の状態。
  /// true の間は文字集めを始めず、途中なら次のページの前で止める(電源につながったら続ける)。
  final Future<bool> Function()? powerDeferred;

  bool _running = false;
  bool _stopped = false;

  /// この開いている間だけ覚える失敗(ページの id、または 'id|p|画像' / 'id|h|指紋')。
  /// 記録に残す失敗とは別に、同じ開いている間に同じものを何度も試さないために持つ。
  /// 画像がまだ届いていない場合も入れる(読む失敗ではないので記録には数えない)。
  final Set<String> _failed = {};

  /// 集めたがまだ保存していないページ(保存までの間に、同じページをもう一度読まない)。
  final Set<String> _unsaved = {};

  /// この回に保存まで済んだページ(画面のノートが追いつく前に、同じページをもう一度読まない)。
  final Set<String> _done = {};

  int done = 0;
  int total = 0;

  /// この回に保存したページの数(0 なら、目次を作り直す必要はない)。
  int savedCount = 0;
  bool get running => _running;

  /// まだ文字を集めていないページの数(手書きを書いている最中のページは数えない)。
  int get pending => [for (final p in pages()) if (_needs(p)) p].length;

  /// 手書きが変わっていて、書き終わるのを待っているページの数。
  int get deferred => [
        for (final p in pages())
          if (_handNeeded(p, ignoreIdle: true) && !_handIdle(p)) p
      ].length;

  bool _hasHandwriting(StudyPage p) => p.strokes.any((s) => !s.isMarker);

  bool _handwritingAvailable() =>
      recognizeHandwriting != null ||
      (useDevice && HandwritingRecognitionService.isAvailablePlatform);

  bool _ocrAvailable() => ocr != null || (useDevice && TocOcr.isAvailable);

  bool _handIdle(StudyPage p) {
    final at = handwritingEditedAt?.call(p.id);
    return at == null || _now().difference(at) >= handwritingIdle;
  }

  /// 印刷の文字をこれから読むか。
  bool _printedNeeded(StudyPage p) {
    if (!_ocrAvailable()) return false;
    final mark = p.readMark;
    if (mark?.printedGaveUp(p.imageKey) ?? false) return false;
    if (_failed.contains('${p.id}|p|${p.imageKey}')) return false;
    if (p.extractedText == null) return mark?.img != p.imageKey;
    // 文字はあるが、読んだ後に画像が差し替わったページは読み直す(PDFの層などは記録が無いので飛ばす)。
    return mark?.img != null && mark!.img != p.imageKey;
  }

  /// 手書きをこれから認識するか(指紋が、前に認識したときと違うとき)。
  bool _handNeeded(StudyPage p, {bool ignoreIdle = false}) {
    if (!_handwritingAvailable()) return false;
    final mark = p.readMark;
    final fp = handwritingFingerprint(p);
    if (mark?.hw == fp || _failed.contains('${p.id}|h|$fp')) return false;
    if (_hasHandwriting(p)) {
      if (mark?.handGaveUp(fp) ?? false) return false;
    } else {
      // 手書きが無い: 前に読んだ文字が残っているときだけ、消しに行く。
      if (mark?.hw == null || (p.handwrittenText ?? '').isEmpty) return false;
    }
    return ignoreIdle || _handIdle(p);
  }

  bool _needs(StudyPage p) {
    if (_failed.contains(p.id) || _unsaved.contains(p.id) || _done.contains(p.id)) {
      return false;
    }
    return _printedNeeded(p) || _handNeeded(p);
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

  /// 読めなかった回数の記録を消して、もう一度試せるようにする(「作り直す」のとき)。
  Future<void> resetFailures() async {
    _failed.clear();
    final live = pages();
    if (!live.any((p) =>
        (p.readMark?.printedFails ?? 0) > 0 || (p.readMark?.handFails ?? 0) > 0)) {
      return;
    }
    await repo.editDocument(docId, (doc) {
      for (final page in doc.pages) {
        final m = page.readMark;
        if (m == null) continue;
        m.printedFails = 0;
        m.printedFailKey = null;
        m.handFails = 0;
        m.handFailKey = null;
        if (m.isEmpty) page.readMark = null;
      }
    });
  }

  /// 集める。すでに動いていれば何もしない。終わると(止められても)戻る。
  /// 集めるものが無ければ、何も通知せずに戻る(開くたびに「読んでいます」を出さない)。
  Future<void> run({bool force = false}) async {
    if (_running) return;
    if (!force && await (powerDeferred ?? PowerSaver.instance.shouldDefer)()) {
      return;
    }
    if (_running) return;
    _stopped = false;
    _done.clear();
    final first = pending;
    if (first == 0) return;
    _running = true;
    done = 0;
    savedCount = 0;
    total = first;
    _notify();
    final batch = <TocCollectedPage>[];
    try {
      while (!_stopped) {
        final page = _next();
        if (page == null) break;
        if (!force && await (powerDeferred ?? PowerSaver.instance.shouldDefer)()) {
          break;
        }
        // ペンが触れている間・保存中は待つ(書き味を落とさない)。
        while (!_stopped && (isBusy?.call() ?? false)) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        if (_stopped) break;
        // 待っている間に、他の端末が読んだ記録が届いたかもしれない。読む直前にもう一度確かめる。
        final fresh = _byId(page.id);
        if (fresh == null || !_needs(fresh)) {
          continue;
        }
        try {
          final c = await _collect(fresh);
          if (c != null && !c.isEmpty) {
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

  StudyPage? _byId(String id) {
    for (final p in pages()) {
      if (p.id == id) return p;
    }
    return null;
  }

  StudyPage? _next() {
    final list = pages();
    // 開いているページの近くから、ではなく先頭から順に(目次はノートの頭から欲しい)。
    for (final p in list) {
      if (_needs(p)) return p;
    }
    return null;
  }

  Future<TocCollectedPage?> _collect(StudyPage page) async {
    final c = TocCollectedPage(page.id);
    if (_printedNeeded(page)) {
      c.imageKey = page.imageKey;
      if (page.backgroundTemplateStyle != null) {
        // ノートの罫線・方眼の背景。印刷の文字は無い。
        c.printed = '';
        c.headings = const [];
      } else {
        final bytes = await repo.ensureImageBytes(page.imageKey);
        if (bytes == null) {
          _failed.add('${page.id}|p|${page.imageKey}'); // 画像がまだ無い。この開いている間は飛ばす(失敗の数には入れない)。
        } else {
          List<OcrTextLine>? lines;
          try {
            final recognize = ocr ?? (useDevice ? TocOcr.recognize : null);
            lines = recognize == null ? null : await recognize(bytes);
          } catch (e) {
            debugPrint('TOC OCR threw: $e');
          }
          if (lines == null) {
            c.printedFailed = true;
            _failed.add('${page.id}|p|${page.imageKey}');
          } else {
            // 空の結果('')も「読んだ」として記録する。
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
    if (_handNeeded(page)) {
      final fp = handwritingFingerprint(page);
      c.handFingerprint = fp;
      final strokeCount = page.strokes.where((s) => !s.isMarker).length;
      c.handwritingStrokes = strokeCount;
      if (strokeCount == 0) {
        c.handwritten = ''; // 手書きが無くなった。前の文字を消す。
      } else if (page.readMark?.hw == null && page.handwrittenText != null) {
        // 記録の無い旧いページで、認識結果がすでにある。読み直さず、いまの指紋を記録するだけ。
        c.handwritten = page.handwrittenText;
      } else {
        String? text;
        try {
          text = await (recognizeHandwriting ?? _deviceHandwriting)(page);
        } catch (e) {
          debugPrint('TOC handwriting threw: $e');
        }
        if (text != null) {
          c.handwritten = text;
        } else {
          c.handFailed = true;
          _failed.add('${page.id}|h|$fp');
        }
      }
    }
    return c.isEmpty ? null : c;
  }

  Future<String?> _deviceHandwriting(StudyPage page) async {
    final image = await repo.uiImage(page.imageKey);
    try {
      return await HandwritingRecognitionService().recognizePage(page, image);
    } finally {
      image.dispose();
    }
  }

  Future<void> _flush(List<TocCollectedPage> batch) async {
    if (batch.isEmpty) return;
    final items = List<TocCollectedPage>.of(batch);
    batch.clear();
    try {
      await saveCollected(repo, docId, {for (final c in items) c.pageId: c});
      _done.addAll([for (final c in items) c.pageId]);
      savedCount += items.length;
    } catch (e) {
      _failed.addAll([for (final c in items) c.pageId]);
      rethrow;
    } finally {
      _unsaved.removeAll([for (final c in items) c.pageId]);
    }
  }

  /// 集めた文字と記録を、ノートの最新の内容に書く。
  /// - 文字は「空の欄」にだけ(集めている間に書かれた・他の端末で入った分を消さない)。
  /// - 他の端末がすでに同じ内容を読んだ記録を書いていれば、重ねて書かない。
  /// - 認識している間に手書き・画像が変わっていたら、結果は捨てる(次の回にやり直す)。
  @visibleForTesting
  static Future<void> saveCollected(
    StudyRepository repo,
    String docId,
    Map<String, TocCollectedPage> results,
  ) async {
    await repo.editDocument(docId, (doc) {
      for (final page in doc.pages) {
        final r = results[page.id];
        if (r == null) continue;
        final mark = (page.readMark ?? PageReadMark()).copy();
        var changed = false;

        // 印刷の文字
        if (r.imageKey != null && r.imageKey == page.imageKey) {
          final already = mark.img == page.imageKey; // 他の端末が先に読んだ
          if (r.printed != null) {
            final reread = mark.img != null && !already; // 画像が変わったあとの読み直し
            if (!already && (page.extractedText == null || reread)) {
              page.extractedText = r.printed;
              if (reread) {
                page.headings = r.headings;
              } else {
                page.headings ??= r.headings;
              }
              mark.img = page.imageKey;
              mark.printedFails = 0;
              mark.printedFailKey = null;
              changed = true;
            }
          } else if (r.printedFailed && !already) {
            mark.printedFails =
                (mark.printedFailKey == page.imageKey ? mark.printedFails : 0) + 1;
            mark.printedFailKey = page.imageKey;
            changed = true;
          }
        }

        // 手書き
        if (r.handFingerprint != null &&
            r.handFingerprint == handwritingFingerprint(page) &&
            mark.hw != r.handFingerprint) {
          if (r.handwritten != null) {
            page.handwrittenText = r.handwritten;
            mark.hw = r.handFingerprint;
            mark.handFails = 0;
            mark.handFailKey = null;
            changed = true;
          } else if (r.handFailed) {
            mark.handFails =
                (mark.handFailKey == r.handFingerprint ? mark.handFails : 0) + 1;
            mark.handFailKey = r.handFingerprint;
            changed = true;
          }
        }
        if (changed) page.readMark = mark.isEmpty ? null : mark;
      }
    });
  }
}
