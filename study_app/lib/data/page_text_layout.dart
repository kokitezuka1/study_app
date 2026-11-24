import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/models.dart';
import 'pen_style_store.dart';
import '../widgets/page_painter.dart';

/// 文字認識した1行。座標はすべてページ画像のピクセル座標。
class OcrLine {
  OcrLine({required this.text, required this.bounds, required this.chars})
      : glyphs = text.characters.toList();

  final String text;
  final Rect bounds;

  /// 1文字(書記素)ごとの矩形。[glyphs] と同じ長さ。
  final List<Rect> chars;
  final List<String> glyphs;
}

/// ページ内の文字の位置(行番号と、その行の何文字目か)。
@immutable
class OcrCaret implements Comparable<OcrCaret> {
  const OcrCaret(this.line, this.index);

  final int line;
  final int index;

  @override
  int compareTo(OcrCaret other) =>
      line != other.line ? line - other.line : index - other.index;

  @override
  bool operator ==(Object other) =>
      other is OcrCaret && other.line == line && other.index == index;

  @override
  int get hashCode => Object.hash(line, index);
}

/// 選択範囲。[start]〜[end] の文字を両端とも含む。
@immutable
class OcrSelection {
  OcrSelection(OcrCaret a, OcrCaret b)
      : start = a.compareTo(b) <= 0 ? a : b,
        end = a.compareTo(b) <= 0 ? b : a;

  final OcrCaret start;
  final OcrCaret end;
}

/// ページ全体の文字の配置。行は読む順(上から下、同じ高さなら左から右)に並ぶ。
class PageTextLayout {
  PageTextLayout(List<OcrLine> lines) : lines = _readingOrder(lines);

  final List<OcrLine> lines;

  bool get isEmpty => lines.isEmpty;

  /// 文字の配置を、サーバーにも置ける形(JSON)にする。座標はページの大きさで割った 0〜1。
  /// [PageTextLayout.fromBlob] で元に戻る。
  Uint8List toBlob(double width, double height) {
    double n(double v, double size) =>
        (v / (size <= 0 ? 1 : size) * 10000).round() / 10000;
    List<double> box(Rect r) => [
          n(r.left, width),
          n(r.top, height),
          n(r.width, width),
          n(r.height, height),
        ];
    return Uint8List.fromList(utf8.encode(jsonEncode({
      'v': 1,
      'lines': [
        for (final l in lines)
          {
            't': l.text,
            'b': box(l.bounds),
            'c': [for (final c in l.chars) ...box(c)],
          },
      ],
    })));
  }

  /// [toBlob] で作ったものを読む。読めなければ null。
  static PageTextLayout? fromBlob(Uint8List bytes, double width, double height) {
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map || json['v'] != 1 || json['lines'] is! List) return null;
      Rect rect(List<num> v, int i) => Rect.fromLTWH(
          v[i] * width, v[i + 1] * height, v[i + 2] * width, v[i + 3] * height);
      final result = <OcrLine>[];
      for (final item in json['lines'] as List) {
        if (item is! Map) continue;
        final text = item['t'];
        final b = (item['b'] as List?)?.cast<num>();
        final c = (item['c'] as List?)?.cast<num>() ?? const <num>[];
        if (text is! String || b == null || b.length < 4) continue;
        final chars = [for (var i = 0; i + 3 < c.length; i += 4) rect(c, i)];
        if (chars.length != text.characters.length) continue;
        result.add(OcrLine(text: text, bounds: rect(b, 0), chars: chars));
      }
      return PageTextLayout(result);
    } catch (_) {
      return null;
    }
  }

  String get fullText => lines.map((l) => l.text).join('\n');

  /// [p] にある文字。行の矩形を [slop] だけ広げて判定する。
  OcrCaret? hit(Offset p, {double slop = 0}) {
    OcrCaret? best;
    var bestDistance = double.infinity;
    for (var li = 0; li < lines.length; li++) {
      final line = lines[li];
      if (!line.bounds.inflate(slop).contains(p)) continue;
      for (var ci = 0; ci < line.chars.length; ci++) {
        final d = _distanceTo(line.chars[ci], p);
        if (d < bestDistance) {
          bestDistance = d;
          best = OcrCaret(li, ci);
        }
      }
    }
    return best;
  }

  /// [p] に最も近い文字(選択範囲をなぞって広げるときに使う)。
  OcrCaret? nearest(Offset p) {
    if (lines.isEmpty) return null;
    var bestLine = 0;
    var bestDistance = double.infinity;
    for (var li = 0; li < lines.length; li++) {
      final b = lines[li].bounds;
      // 縦の距離を優先し、横は少しだけ考慮する。
      final dy = p.dy < b.top
          ? b.top - p.dy
          : p.dy > b.bottom
              ? p.dy - b.bottom
              : 0.0;
      final dx = p.dx < b.left
          ? b.left - p.dx
          : p.dx > b.right
              ? p.dx - b.right
              : 0.0;
      final d = dy * 3 + dx;
      if (d < bestDistance) {
        bestDistance = d;
        bestLine = li;
      }
    }
    final chars = lines[bestLine].chars;
    var bestChar = 0;
    var bestDx = double.infinity;
    for (var ci = 0; ci < chars.length; ci++) {
      final dx = (chars[ci].center.dx - p.dx).abs();
      if (dx < bestDx) {
        bestDx = dx;
        bestChar = ci;
      }
    }
    return OcrCaret(bestLine, bestChar);
  }

  OcrSelection get all => OcrSelection(
        const OcrCaret(0, 0),
        OcrCaret(lines.length - 1, lines.last.chars.length - 1),
      );

  /// 選択範囲を行ごとの矩形にする。
  List<Rect> rectsFor(OcrSelection s) {
    final rects = <Rect>[];
    for (var li = s.start.line; li <= s.end.line; li++) {
      final chars = lines[li].chars;
      if (chars.isEmpty) continue;
      final from = li == s.start.line ? s.start.index : 0;
      final to = li == s.end.line ? s.end.index : chars.length - 1;
      if (from > to) continue;
      rects.add(_union(chars.sublist(from, to + 1)));
    }
    return rects;
  }

  String textFor(OcrSelection s) {
    final buffer = StringBuffer();
    for (var li = s.start.line; li <= s.end.line; li++) {
      final glyphs = lines[li].glyphs;
      final from = li == s.start.line ? s.start.index : 0;
      final to = li == s.end.line ? s.end.index : glyphs.length - 1;
      if (li > s.start.line) buffer.write('\n');
      if (from <= to) buffer.write(glyphs.sublist(from, to + 1).join());
    }
    return buffer.toString();
  }

  /// ダブルタップ相当の「単語」選択。日本語は漢字・ひらがな・カタカナ・英数字の
  /// まとまりを1語とみなす。
  OcrSelection wordAt(OcrCaret c) {
    final glyphs = lines[c.line].glyphs;
    final kind = _scriptOf(glyphs[c.index]);
    if (kind == _Script.other) return OcrSelection(c, c);
    var from = c.index;
    var to = c.index;
    while (from > 0 && _scriptOf(glyphs[from - 1]) == kind) {
      from--;
    }
    while (to < glyphs.length - 1 && _scriptOf(glyphs[to + 1]) == kind) {
      to++;
    }
    return OcrSelection(OcrCaret(c.line, from), OcrCaret(c.line, to));
  }

  /// [line] 行の中で [text] に当たる部分の矩形。見つからなければnull。
  Rect? locate(int line, String text) {
    if (line < 0 || line >= lines.length) return null;
    final l = lines[line];
    final target = _normalize(text);
    if (target.isEmpty) return null;
    for (var i = 0; i < l.glyphs.length; i++) {
      if (_normalize(l.glyphs[i]).isEmpty) continue;
      var joined = '';
      for (var j = i; j < l.glyphs.length; j++) {
        joined += _normalize(l.glyphs[j]);
        if (joined == target) return _union(l.chars.sublist(i, j + 1));
        if (joined.length >= target.length) break;
      }
    }
    return null;
  }

  /// [query] に一致する箇所すべての矩形(1行の中で見つかったものだけ)。
  /// 全角・半角、大文字・小文字、空白の違いは無視する。
  List<Rect> findAll(String query) {
    final target = normalizeForSearch(query);
    if (target.isEmpty) return const [];
    final result = <Rect>[];
    for (final line in lines) {
      final chars = <int>[];
      final buffer = StringBuffer();
      for (var i = 0; i < line.glyphs.length; i++) {
        final norm = normalizeForSearch(line.glyphs[i]);
        for (var k = 0; k < norm.length; k++) {
          chars.add(i);
        }
        buffer.write(norm);
      }
      final text = buffer.toString();
      var from = 0;
      while (true) {
        final at = text.indexOf(target, from);
        if (at < 0) break;
        final first = chars[at];
        final last = chars[at + target.length - 1];
        result.add(_union(line.chars.sublist(first, last + 1)));
        from = at + target.length;
      }
    }
    return result;
  }

  // ---- 内部 ----

  static List<OcrLine> _readingOrder(List<OcrLine> input) {
    final sorted = [...input]
      ..sort((a, b) => a.bounds.center.dy.compareTo(b.bounds.center.dy));
    final rows = <List<OcrLine>>[];
    for (final line in sorted) {
      final row = rows.isEmpty ? null : rows.last;
      if (row != null) {
        final band = _union([for (final l in row) l.bounds]);
        final overlap = math.min(band.bottom, line.bounds.bottom) -
            math.max(band.top, line.bounds.top);
        if (overlap > math.min(band.height, line.bounds.height) * 0.5) {
          row.add(line);
          continue;
        }
      }
      rows.add([line]);
    }
    return [
      for (final row in rows)
        ...(row..sort((a, b) => a.bounds.left.compareTo(b.bounds.left))),
    ];
  }

  static double _distanceTo(Rect r, Offset p) {
    final dx = math.max(0.0, math.max(r.left - p.dx, p.dx - r.right));
    final dy = math.max(0.0, math.max(r.top - p.dy, p.dy - r.bottom));
    return math.sqrt(dx * dx + dy * dy);
  }

  static Rect _union(List<Rect> rects) =>
      rects.reduce((a, b) => a.expandToInclude(b));

  static String _normalize(String s) => normalizeForSearch(s);
}

/// 検索用に文字列をそろえる(全角英数字を半角に、空白を除き、小文字に)。
String normalizeForSearch(String s) {
  final buffer = StringBuffer();
  for (final rune in s.runes) {
    // 全角英数字・記号を半角へ寄せ、空白は無視する。
    if (rune == 0x20 || rune == 0x3000 || rune == 0x09) continue;
    if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString().toLowerCase();
}

enum _Script { kanji, hiragana, katakana, latin, other }

_Script _scriptOf(String glyph) {
  if (glyph.isEmpty) return _Script.other;
  final r = glyph.runes.first;
  if ((r >= 0x4E00 && r <= 0x9FFF) ||
      (r >= 0x3400 && r <= 0x4DBF) ||
      r == 0x3005) {
    return _Script.kanji;
  }
  if (r >= 0x3041 && r <= 0x309F) return _Script.hiragana;
  if ((r >= 0x30A0 && r <= 0x30FF) || (r >= 0xFF66 && r <= 0xFF9F)) {
    return _Script.katakana;
  }
  if ((r >= 0x30 && r <= 0x39) ||
      (r >= 0x41 && r <= 0x5A) ||
      (r >= 0x61 && r <= 0x7A) ||
      (r >= 0xFF10 && r <= 0xFF19) ||
      (r >= 0xFF21 && r <= 0xFF3A) ||
      (r >= 0xFF41 && r <= 0xFF5A) ||
      r == 0x2D ||
      r == 0x2E) {
    return _Script.latin;
  }
  return _Script.other;
}

/// ページ画像と手書きを1枚に合成して文字認識し、結果をページごとに覚えておく。
class PageTextLayoutService {
  PageTextLayoutService._();

  /// 設定の「文書の言語」に合わせた、Visionの認識言語(優先順)。
  static List<String> get recognitionLanguages =>
      switch (PenStyleStore.loadString('documentLanguage')) {
        'en' => const ['en-US'],
        'zh' => const ['zh-Hans', 'en-US'],
        'ko' => const ['ko-KR', 'en-US'],
        _ => const ['ja-JP', 'en-US'],
      };

  static final instance = PageTextLayoutService._();

  static const _channel = MethodChannel('study_app/live_text');

  static bool get isAvailablePlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  final Map<String, (int, PageTextLayout)> _cache = {};

  /// 自動の文字起こしで保存された配置(ページの `tlk` から読んだもの)。印刷の文字だけ。
  /// ページID → (tlk のキー, 配置)。
  final Map<String, (String, PageTextLayout)> _stored = {};
  final Map<String, Future<PageTextLayout?>> _storedInflight = {};

  /// 保存された文字の配置の blob のキー(画像のキーから決まる)。
  static String layoutKeyFor(String imageKey) => 'txl-$imageKey';

  /// このページの画像に合う、保存済みの文字の配置があるか。
  static bool hasStoredLayout(StudyPage page) =>
      page.textLayoutKey != null &&
      page.textLayoutKey == layoutKeyFor(page.imageKey);

  /// 保存された文字の配置を使えるようにする(Vision を呼ばない)。
  /// [loadBlob] は手元(無ければサーバー)から blob を読む。使えなければ null。
  Future<PageTextLayout?> storedLayoutFor(
    StudyPage page,
    Future<Uint8List?> Function(String key) loadBlob,
  ) {
    if (!hasStoredLayout(page)) return Future.value(null);
    final key = page.textLayoutKey!;
    final hit = _stored[page.id];
    if (hit != null && hit.$1 == key) return Future.value(hit.$2);
    final width = page.imageWidth;
    final height = page.imageHeight;
    final id = '${page.id}|$key';
    return _storedInflight[id] ??= () async {
      try {
        final bytes = await loadBlob(key);
        if (bytes == null) return null;
        final layout = PageTextLayout.fromBlob(bytes, width, height);
        if (layout != null) _stored[page.id] = (key, layout);
        return layout;
      } catch (error) {
        debugPrint('Stored text layout failed: $error');
        return null;
      } finally {
        unawaited(Future.microtask(() => _storedInflight.remove(id)));
      }
    }();
  }

  @visibleForTesting
  void debugClear() {
    _stored.clear();
    _cache.clear();
  }
  final Map<String, (int, Future<PageTextLayout?>)> _inflight = {};

  /// 手書きを書き足したり消したりすると変わる値。
  static int signatureOf(StudyPage page) => Object.hash(
        page.imageKey,
        recognitionLanguages.join(','),
        Object.hashAll([
          for (final s in page.strokes)
            if (!s.isMarker)
              Object.hash(s.id, s.points.length,
                  s.points.isEmpty ? null : s.points.first),
        ]),
      );

  /// 選んだ文字をiOSの「調べる」で表示する。[globalRect]は画面上の選択範囲。
  static Future<void> lookUp(String text, Rect globalRect) async {
    if (!isAvailablePlatform) return;
    try {
      final how = await _channel.invokeMethod<String>('lookUp', {
        'text': text,
        'x': globalRect.left,
        'y': globalRect.top,
        'width': globalRect.width,
        'height': globalRect.height,
      });
      debugPrint('Look Up: $how');
    } on PlatformException catch (error) {
      debugPrint('Look Up failed: $error');
    }
  }

  @visibleForTesting
  void debugSetLayout(StudyPage page, PageTextLayout layout) =>
      _cache[page.id] = (signatureOf(page), layout);

  PageTextLayout? cached(StudyPage page) {
    final entry = _cache[page.id];
    if (entry != null && entry.$1 == signatureOf(page)) return entry.$2;
    final stored = _stored[page.id];
    return stored != null && hasStoredLayout(page) && stored.$1 == page.textLayoutKey
        ? stored.$2
        : null;
  }

  Future<PageTextLayout?> layoutFor(StudyPage page, ui.Image image) {
    final signature = signatureOf(page);
    final hit = _cache[page.id];
    if (hit != null && hit.$1 == signature) return Future.value(hit.$2);
    final running = _inflight[page.id];
    if (running != null && running.$1 == signature) return running.$2;
    final future = _recognize(page, image).then((layout) {
      if (layout != null) _cache[page.id] = (signature, layout);
      return layout;
    }).whenComplete(() {
      if (_inflight[page.id]?.$1 == signature) _inflight.remove(page.id);
    });
    _inflight[page.id] = (signature, future);
    return future;
  }

  Future<PageTextLayout?> _recognize(StudyPage page, ui.Image image) async {
    if (!isAvailablePlatform) return null;
    final png = await renderPagePng(page, image, maxSide: 3200);
    final raw = await _channel.invokeListMethod<Object?>(
      'recognizeLayout',
      {'image': png, 'languages': recognitionLanguages},
    );
    if (raw == null) return null;
    return PageTextLayout([
      for (final item in raw)
        if (item is Map) lineFrom(item, page.imageWidth, page.imageHeight),
    ].whereType<OcrLine>().toList());
  }

  /// Vision の結果1行(0〜1の座標)を、画像のピクセル座標の行にする。
  static OcrLine? lineFrom(Map<Object?, Object?> map, double w, double h) {
    final text = map['text'] as String?;
    final box = (map['box'] as List?)?.cast<num>();
    final flat = (map['chars'] as List?)?.cast<num>() ?? const <num>[];
    if (text == null || box == null || box.length < 4) return null;
    Rect rect(int i, List<num> v) =>
        Rect.fromLTWH(v[i] * w, v[i + 1] * h, v[i + 2] * w, v[i + 3] * h);
    final bounds = rect(0, box);
    final glyphCount = text.characters.length;
    var chars = [for (var i = 0; i + 3 < flat.length; i += 4) rect(i, flat)];
    if (chars.length != glyphCount) {
      // Swift と Dart で文字の区切りが食い違ったときは、行を均等に割る。
      final step = bounds.width / math.max(1, glyphCount);
      chars = [
        for (var i = 0; i < glyphCount; i++)
          Rect.fromLTWH(
              bounds.left + step * i, bounds.top, step, bounds.height),
      ];
    }
    return OcrLine(text: text, bounds: bounds, chars: chars);
  }

  /// ページ画像に手書き(蛍光ペンを除く)を重ねたPNG。座標はページ画像と同じ比率。
  static Future<Uint8List> renderPagePng(
    StudyPage page,
    ui.Image image, {
    int maxSide = 3200,
  }) async {
    final rendered = await renderPage(page, image, maxSide: maxSide);
    try {
      final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      rendered.dispose();
    }
  }

  static Future<ui.Image> renderPage(
    StudyPage page,
    ui.Image image, {
    required int maxSide,
  }) {
    final longest = math.max(page.imageWidth, page.imageHeight);
    final scale = longest > maxSide ? maxSide / longest : 1.0;
    final width = math.max(1, (page.imageWidth * scale).round());
    final height = math.max(1, (page.imageHeight * scale).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final dst = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    canvas.drawRect(dst, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.high,
    );
    canvas.clipRect(dst);
    canvas.scale(scale);
    PagePainter.paintStrokesInImageSpace(
      canvas,
      [
        for (final s in page.strokes)
          if (!s.isMarker) s
      ],
      imageSize: Size(page.imageWidth, page.imageHeight),
    );
    return recorder.endRecording().toImage(width, height);
  }
}
