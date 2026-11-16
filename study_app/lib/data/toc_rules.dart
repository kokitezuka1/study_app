import '../models/models.dart';

/// 文字認識した1行(目次づくり用)。位置・高さは0〜1の正規化値で、上が0。
class OcrTextLine {
  const OcrTextLine(this.text, {required this.top, required this.height});

  final String text;
  final double top;
  final double height;
}

/// 見出しの候補(行の文字と、規則から見た水準・点数)。
class HeadingCandidate {
  const HeadingCandidate(this.text, this.level, this.score);

  final String text;

  /// 1=章、2=節。
  final int level;

  /// 大きいほど見出しらしい。
  final int score;
}

/// ページの文字から「見出しの候補」を拾う規則(端末内・無料)。
/// 第N章/編/部/節、Chapter/Unit/Lesson N、「1.」「1-2」「(1)」「Ⅰ」で始まる行、
/// ページの上の方にある周りより大きい文字の行。
class TocRules {
  TocRules._();

  /// 1ページに残す候補の数。
  static const maxPerPage = 3;

  static const _kanjiNum = '0-9０-９一二三四五六七八九十百';

  static final _bigUnit = RegExp('^第\\s*[$_kanjiNum]+\\s*(章|編|部|講|課|回)');
  static final _section = RegExp('^第\\s*[$_kanjiNum]+\\s*節');
  static final _english = RegExp(
      r'^(chapter|unit|lesson|part|module|week)\s*[0-9ivx]+\b',
      caseSensitive: false);
  static final _englishSection = RegExp(r'^section\s*[0-9]+\b',
      caseSensitive: false);
  static final _dotted = RegExp(r'^[0-9０-９]+\s*[-.．－][0-9０-９]+(\s|[.．、:：)）]|$)');
  static final _numbered = RegExp(r'^[0-9０-９]{1,2}\s*[.．、)）]\s*\S');
  static final _paren = RegExp(r'^[（(][0-9０-９]{1,2}[)）]\s*\S');
  static final _roman = RegExp(r'^([ⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩⅪⅫ]+|[IVX]{1,4}\.)\s*[.．、]?\s*\S');
  static final _onlyDigits = RegExp(r'^[\s0-9０-９\-–—./・:：]+$');

  /// 行が見出しの書き出しなら、(水準, 点数)。そうでなければ null。
  static (int, int)? patternOf(String raw) {
    final line = raw.trim();
    if (line.length < 2 || line.length > 60) return null;
    if (_onlyDigits.hasMatch(line)) return null;
    if (_bigUnit.hasMatch(line)) return (1, 100);
    if (_section.hasMatch(line)) return (2, 90);
    if (_english.hasMatch(line)) return (1, 95);
    if (_englishSection.hasMatch(line)) return (2, 85);
    // 長い文は見出しではない(番号つきの箇条書きの本文を避ける)。
    final sentence = line.length > 30 && (line.endsWith('。') || line.endsWith('.'));
    if (sentence) return null;
    if (_dotted.hasMatch(line)) return (2, 70);
    if (_roman.hasMatch(line)) return (1, 65);
    if (_numbered.hasMatch(line) && line.length <= 40) return (1, 55);
    if (_paren.hasMatch(line) && line.length <= 40) return (2, 45);
    return null;
  }

  /// 文字だけ(位置のない)のページ本文から、見出しの書き出しの行を拾う。
  static List<HeadingCandidate> fromText(String text) {
    final out = <HeadingCandidate>[];
    for (final raw in text.split(RegExp(r'[\r\n]+'))) {
      final line = raw.trim();
      final p = patternOf(line);
      if (p != null) out.add(HeadingCandidate(line, p.$1, p.$2));
    }
    return out;
  }

  /// 文字認識の行(位置・高さつき)から候補を拾う。
  /// 規則の行に加えて、ページの上の方で、行の高さの中央値の [bigRatio] 倍以上の短い行を足す。
  static List<HeadingCandidate> fromLines(
    List<OcrTextLine> lines, {
    double bigRatio = 1.35,
    double topLimit = 0.45,
  }) {
    final out = <HeadingCandidate>[];
    final seen = <String>{};
    void add(HeadingCandidate c) {
      if (seen.add(_norm(c.text))) out.add(c);
    }

    double? median;
    if (lines.length >= 3) {
      final heights = [for (final l in lines) l.height]..sort();
      median = heights[heights.length ~/ 2];
    }
    for (final line in lines) {
      final text = line.text.trim();
      final p = patternOf(text);
      var level = p?.$1 ?? 1;
      var score = p?.$2 ?? 0;
      final m = median;
      if (m != null && m > 0) {
        final ratio = line.height / m;
        if (ratio >= bigRatio &&
            line.top <= topLimit &&
            text.length >= 2 &&
            text.length <= 40 &&
            !_onlyDigits.hasMatch(text)) {
          final big = 80 + ((ratio - bigRatio) * 10).clamp(0, 15).round();
          if (big > score) score = big;
        }
      }
      if (score > 0) add(HeadingCandidate(text, level, score));
    }
    return top(out);
  }

  /// 点数の高い順に [maxPerPage] 個まで選び、ページの中の並びに戻す。
  static List<HeadingCandidate> top(List<HeadingCandidate> all) {
    if (all.length <= maxPerPage) return all;
    final ranked = [...all]..sort((a, b) => b.score.compareTo(a.score));
    final keep = ranked.take(maxPerPage).toSet();
    return [
      for (final c in all)
        if (keep.contains(c)) c,
    ];
  }

  /// 見出しの文字から、章か節かの水準(規則に当たらなければ 1)。
  static int levelOf(String text) => patternOf(text)?.$1 ?? 1;

  static String _norm(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();

  /// 比べるための正規化(空白を除き、小文字にする)。
  static String normalize(String s) => _norm(s);

  /// ページの本文(印刷の文字・手書き・テキストボックス)をまとめた文字列。
  static String pageText(StudyPage page) {
    final parts = <String>[
      if ((page.extractedText ?? '').trim().isNotEmpty) page.extractedText!.trim(),
      if ((page.handwrittenText ?? '').trim().isNotEmpty)
        page.handwrittenText!.trim(),
      for (final t in page.textNotes)
        if (t.text.trim().isNotEmpty) t.text.trim(),
    ];
    return parts.join('\n');
  }

  /// ページの見出しの候補(最大 [maxPerPage])。保存済みの候補(印刷の文字の認識で拾ったもの)を先に、
  /// 手書き・テキストボックス・抽出した文字の規則の行を足す。
  static List<String> candidatesOf(StudyPage page) {
    final out = <String>[];
    final seen = <String>{};
    void add(String s) {
      final t = s.trim();
      if (t.isEmpty || out.length >= maxPerPage) return;
      if (seen.add(_norm(t))) out.add(t);
    }

    for (final h in page.headings ?? const <String>[]) {
      add(h);
    }
    for (final src in [
      page.handwrittenText ?? '',
      ...[for (final t in page.textNotes) t.text],
      page.extractedText ?? '',
    ]) {
      for (final c in fromText(src)) {
        add(c.text);
      }
    }
    // テキストボックスで、ほかより明らかに大きい文字の短い1行。
    if (out.length < maxPerPage && page.textNotes.length >= 2) {
      final sizes = [for (final t in page.textNotes) t.fontSize]..sort();
      final median = sizes[sizes.length ~/ 2];
      for (final t in page.textNotes) {
        final first = t.text.trim().split('\n').first.trim();
        if (median > 0 &&
            t.fontSize >= median * 1.4 &&
            first.length >= 2 &&
            first.length <= 40) {
          add(first);
        }
      }
    }
    return out;
  }
}
