import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/models.dart';
import 'repository.dart';
import 'toc_rules.dart';

/// AIに「この依頼文を処理して、文章を返して」と頼む口(本物は [ClaudeService.generateToc])。
typedef TocAsk = Future<String> Function(String prompt);

/// 目次づくりに渡す1ページ分の材料。
class TocPageInput {
  const TocPageInput({
    required this.pageId,
    required this.number,
    required this.text,
    required this.candidates,
  });

  final String pageId;

  /// 1から数えたページ番号。
  final int number;
  final String text;
  final List<String> candidates;
}

/// 目次づくりの結果。
class TocResult {
  const TocResult({
    required this.entries,
    this.usedAi = false,
    this.analyzedPages = 0,
    this.error,
  });

  final List<TocEntry> entries;

  /// AIで章にまとめたか(false なら規則の見出しだけ)。
  final bool usedAi;

  /// 今回、新しく調べたページ数。
  final int analyzedPages;

  /// AIが使えなかった理由(あれば)。
  final String? error;
}

/// 章の範囲(ページの位置は 0 から。[end] を含む)。
class TocRange {
  const TocRange(this.start, this.end);
  final int start;
  final int end;
  @override
  String toString() => end > start ? 'p.${start + 1}–${end + 1}' : 'p.${start + 1}';
}

/// 目次の読み出し(いまの章・章の範囲)。ページの位置から計算する。
class TocNav {
  TocNav._();

  /// ページが残っている項目を、ページの並び → 一覧の並びの順にしたもの。
  static List<TocEntry> sorted(List<TocEntry> toc, List<StudyPage> pages) {
    final order = {for (var i = 0; i < pages.length; i++) pages[i].id: i};
    final indexed = [
      for (var i = 0; i < toc.length; i++)
        if (order.containsKey(toc[i].pageId)) (i, toc[i]),
    ];
    indexed.sort((a, b) {
      final c = order[a.$2.pageId]!.compareTo(order[b.$2.pageId]!);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2];
  }

  /// [pageIndex] ページを含む、いまの章(そのページ以前で最後に始まった項目)。無ければ null。
  static TocEntry? current(
      List<TocEntry> toc, List<StudyPage> pages, int pageIndex) {
    final order = {for (var i = 0; i < pages.length; i++) pages[i].id: i};
    TocEntry? found;
    for (final e in sorted(toc, pages)) {
      if (order[e.pageId]! <= pageIndex) {
        found = e;
      } else {
        break;
      }
    }
    return found;
  }

  /// [entry] の章の範囲。同じかより上の水準の、次の項目の前まで(節は次の節か次の章の前まで)。
  static TocRange range(
      TocEntry entry, List<TocEntry> toc, List<StudyPage> pages) {
    final order = {for (var i = 0; i < pages.length; i++) pages[i].id: i};
    final list = sorted(toc, pages);
    final start = order[entry.pageId] ?? 0;
    final at = list.indexOf(entry);
    var end = pages.length - 1;
    for (var i = at + 1; i < list.length; i++) {
      if (list[i].level <= entry.level) {
        end = (order[list[i].pageId]! - 1).clamp(start, pages.length - 1);
        break;
      }
    }
    return TocRange(start, end);
  }
}

/// 目次を作る(ページの文字 → 見出しの候補 → AIで章にまとめる / 失敗したら規則の結果)。
/// ノートへの書き込みは [StudyRepository.editDocument](版つき・他の編集と混ぜる)を通す。
class TocService {
  TocService(this.repo, {this.ask});

  final StudyRepository repo;
  final TocAsk? ask;

  /// 1回のAIの依頼に入れるページの数(超えたら分けて送ってつなぐ)。
  static const chunkPages = 200;

  /// 各ページから送る本文の長さ。
  static const snippetChars = 200;

  /// 「消した章」として覚えておく数の上限。
  static const dismissedLimit = 500;

  // ---- 材料 ----

  /// 文字の指紋(増えたページ・変わったページを見分ける)。
  static String fingerprint(String text) =>
      sha1.convert(utf8.encode(text)).toString().substring(0, 10);

  /// 目次に使えるページ(文字・見出しの候補が1つでもあるページ)の材料。
  static List<TocPageInput> inputsOf(StudyDocument doc) {
    final out = <TocPageInput>[];
    for (var i = 0; i < doc.pages.length; i++) {
      final page = doc.pages[i];
      final text = TocRules.pageText(page);
      final cands = TocRules.candidatesOf(page);
      if (text.isEmpty && cands.isEmpty) continue;
      out.add(TocPageInput(
        pageId: page.id,
        number: i + 1,
        text: text,
        candidates: cands,
      ));
    }
    return out;
  }

  /// 毎ページに出るヘッダ・フッタ(同じ見出しの候補が3ページ以上・4分の1以上のページに出る)を外す。
  static List<TocPageInput> withoutRunningHeaders(List<TocPageInput> inputs) {
    final counts = <String, int>{};
    for (final p in inputs) {
      for (final c in p.candidates.map(TocRules.normalize).toSet()) {
        counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    final limit = inputs.length / 4;
    bool repeated(String c) {
      final n = counts[TocRules.normalize(c)] ?? 0;
      return n >= 3 && n > limit;
    }

    return [
      for (final p in inputs)
        TocPageInput(
          pageId: p.pageId,
          number: p.number,
          text: p.text,
          candidates: [
            for (final c in p.candidates)
              if (!repeated(c)) c,
          ],
        ),
    ];
  }

  /// 目次にまだ入っていない(AIに送る必要のある)ページがあるか。
  static bool hasNewPages(StudyDocument doc) {
    final based = doc.tocBasedOn;
    return inputsOf(doc).any((p) => !based.containsKey(p.pageId));
  }

  // ---- AI ----

  /// AIへの依頼文(各ページの「候補の見出し + 先頭200字」)。[before] は前の分までの目次(続きを作るとき)。
  static String buildPrompt(List<TocPageInput> pages,
      {List<TocEntry> before = const [], String title = ''}) {
    final b = StringBuffer()
      ..writeln('あなたは学習ノートの編集者です。ノート${title.isEmpty ? '' : '「$title」'}の各ページから'
          '端末で拾った「見出しの候補」と「先頭の文字」を渡します。これをもとに、ノート全体の目次(章の一覧)を作ってください。')
      ..writeln('- 章(level 1)と、その下の節(level 2)に分ける。細かく分けすぎず、ページ数の1/3〜1/8くらいの項目数にする。')
      ..writeln('- title は短く(30字以内)。見出しの候補があればそれを整えて使い、無ければ内容から付ける。')
      ..writeln('- page はその章が始まるページ番号(下の p.N の N)。小さい順に並べる。')
      ..writeln('- summary は内容を1行で(40字以内)。')
      ..writeln('- 毎ページ同じ文字(ヘッダ・フッタ・ページ番号)や、目次・表紙そのものは章にしない。')
      ..writeln('- 本文に無いことは書かない。')
      ..writeln('返事は次の形のJSONだけにしてください(前置き・説明は不要):')
      ..writeln('{"chapters":[{"title":"章の題","level":1,"page":1,"summary":"1行の要約"}]}');
    if (before.isNotEmpty) {
      b.writeln('\nここまでの目次(この続きのページだけを章にまとめる。重ねて書かない):');
      for (final e in before.take(60)) {
        b.writeln('- ${e.level == 2 ? '  ' : ''}${e.title}');
      }
    }
    b.writeln('\nページ:');
    for (final p in pages) {
      final snippet = _snippet(p.text);
      b.write('p.${p.number}');
      if (p.candidates.isNotEmpty) b.write(' | 見出しの候補: ${p.candidates.join(' / ')}');
      if (snippet.isNotEmpty) b.write(' | 本文: $snippet');
      b.writeln();
    }
    return b.toString();
  }

  static String _snippet(String text) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= snippetChars ? flat : flat.substring(0, snippetChars);
  }

  /// AIの返事を章の一覧にする。壊れていたら null(呼ぶ側が規則の結果にする)。
  /// [pageIds] はページ番号 → ページの id(範囲外・重複の項目は捨てる)。
  static List<TocEntry>? parseAi(String raw, Map<int, String> pageIds) {
    final decoded = _decodeLoose(raw);
    List? list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map) {
      final c = decoded['chapters'] ?? decoded['toc'] ?? decoded['entries'];
      if (c is List) list = c;
    }
    if (list == null) return null;
    final out = <TocEntry>[];
    for (final item in list) {
      if (item is! Map) continue;
      final title = '${item['title'] ?? ''}'.trim();
      final page = item['page'] is num
          ? (item['page'] as num).toInt()
          : int.tryParse('${item['page']}');
      final pageId = page == null ? null : pageIds[page];
      if (title.isEmpty || pageId == null) continue;
      final lv = item['level'] is num
          ? (item['level'] as num).toInt()
          : int.tryParse('${item['level']}') ?? 1;
      out.add(TocEntry(
        id: '',
        title: title.length > 60 ? title.substring(0, 60) : title,
        level: lv >= 2 ? 2 : 1,
        pageId: pageId,
        summary: '${item['summary'] ?? ''}'.trim(),
        source: TocEntry.sourceAi,
      ));
    }
    return out.isEmpty ? null : out;
  }

  /// 前後に文章・コードブロックがあっても、最初の JSON(配列かオブジェクト)を取り出す。
  static Object? _decodeLoose(String text) {
    final obj = text.indexOf('{');
    final arr = text.indexOf('[');
    final order = [
      if (obj >= 0) obj,
      if (arr >= 0) arr,
    ]..sort();
    for (final start in order) {
      final isObj = text[start] == '{';
      final end = text.lastIndexOf(isObj ? '}' : ']');
      if (end <= start) continue;
      try {
        return jsonDecode(text.substring(start, end + 1));
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  // ---- 規則だけの目次(AIが使えない・返事が壊れているとき) ----

  static List<TocEntry> ruleEntries(List<TocPageInput> pages) {
    final out = <TocEntry>[];
    for (final p in withoutRunningHeaders(pages)) {
      for (final c in p.candidates) {
        out.add(TocEntry(
          id: '',
          title: c.length > 60 ? c.substring(0, 60) : c,
          level: TocRules.levelOf(c),
          pageId: p.pageId,
          source: TocEntry.sourceRule,
        ));
      }
    }
    return _dedupe(out);
  }

  /// 続けて同じ題・同じ水準になった項目をまとめる(分けて送ったつなぎ目・複数ページの同じ見出し)。
  static List<TocEntry> _dedupe(List<TocEntry> list) {
    final out = <TocEntry>[];
    for (final e in list) {
      final last = out.isEmpty ? null : out.last;
      if (last != null &&
          last.level == e.level &&
          TocRules.normalize(last.title) == TocRules.normalize(e.title)) {
        continue;
      }
      out.add(e);
    }
    return out;
  }

  /// 項目に、ページ・水準・同じページの何番目かで決まる id を付ける
  /// (作り直しても同じ位置の項目は同じ id。「消した章」を覚えておくため)。
  static List<TocEntry> assignIds(List<TocEntry> list) {
    final counts = <String, int>{};
    return [
      for (final e in list)
        TocEntry(
          id: () {
            final k = '${e.pageId}:${e.level}';
            final n = counts[k] = (counts[k] ?? 0) + 1;
            return 'toc-$k:$n';
          }(),
          title: e.title,
          level: e.level,
          pageId: e.pageId,
          summary: e.summary,
          source: e.source,
        ),
    ];
  }

  // ---- 混ぜる ----

  /// 今の目次 [existing] に、作った項目 [generated] を混ぜる。
  /// - 本人が直した・足した項目(user)と PDF のしおり(pdf)は、作り直しでも残す。
  /// - 作り直し [regenerate] なら、AI・規則の古い項目は新しいものと入れ替える。
  ///   そうでなければ(増えたページを足すとき)、今の項目はそのまま残して足す。
  /// - 本人が消した章([dismissed] の id)と、残す項目と同じページ・同じ水準の項目は足さない。
  /// - ページが無くなった項目は外す。ページの並び → 元の並びの順に返す。
  static List<TocEntry> merge({
    required List<TocEntry> existing,
    required List<TocEntry> generated,
    required Set<String> dismissed,
    required List<StudyPage> pages,
    required bool regenerate,
  }) {
    final pageIds = {for (final p in pages) p.id};
    bool protected(TocEntry e) => e.source == TocEntry.sourceUser || e.source == TocEntry.sourcePdf;
    final kept = [
      for (final e in existing)
        if (pageIds.contains(e.pageId) && (protected(e) || !regenerate)) e,
    ];
    final taken = {for (final e in kept) e.id};
    final claimed = {
      for (final e in kept)
        if (protected(e)) '${e.pageId}:${e.level}',
    };
    final added = <TocEntry>[];
    for (final e in generated) {
      if (!pageIds.contains(e.pageId)) continue;
      if (dismissed.contains(e.id) || taken.contains(e.id)) continue;
      if (claimed.contains('${e.pageId}:${e.level}')) continue;
      added.add(e);
    }
    final all = [...kept, ...added];
    return sorted(all, pages);
  }

  static List<TocEntry> sorted(List<TocEntry> list, List<StudyPage> pages) =>
      TocNav.sorted(list, pages);

  // ---- 実行 ----

  /// 目次を作る。
  /// - 作り直し(regenerate): 材料のあるページ全部を調べ直す。
  /// - そうでなければ、まだ調べていないページだけを調べて足す(全体は作り直さない)。
  /// AIが使えない(例外)・返事が壊れているときは、規則の見出しで作る(例外は投げない)。
  Future<TocResult> build(String docId, {bool regenerate = false}) async {
    final doc = repo.documentById(docId);
    if (doc == null) return const TocResult(entries: []);
    final based = doc.tocBasedOn;
    final all = inputsOf(doc);
    final targets = regenerate
        ? all
        : [
            for (final p in all)
              if (!based.containsKey(p.pageId)) p,
          ];
    if (targets.isEmpty) {
      return TocResult(entries: TocNav.sorted(doc.toc, doc.pages));
    }

    final filtered = withoutRunningHeaders(targets);
    final generated = <TocEntry>[];
    var usedAi = false;
    String? error;
    final asker = ask;
    var aiOk = asker != null;
    for (var start = 0; start < filtered.length; start += chunkPages) {
      final chunk = filtered.sublist(
          start, (start + chunkPages).clamp(0, filtered.length));
      List<TocEntry>? parsed;
      if (aiOk) {
        try {
          final raw = await asker!(buildPrompt(chunk,
              before: _tail(generated), title: doc.title));
          parsed = parseAi(raw, {for (final p in chunk) p.number: p.pageId});
          if (parsed == null) error = 'AIの返事を読み取れませんでした';
        } catch (e) {
          error = '$e';
          aiOk = false; // 429・オフラインなら、残りも規則で。
        }
      }
      if (parsed != null) {
        usedAi = true;
        generated.addAll(_dedupe([..._tail(generated), ...parsed])
            .skip(_tail(generated).length));
      } else {
        generated.addAll(ruleEntries(chunk));
      }
    }
    final ids = assignIds(generated);

    final fingerprints = {
      for (final p in targets) p.pageId: fingerprint('${p.text}\n${p.candidates.join('|')}'),
    };
    List<TocEntry> result = const [];
    await repo.editDocument(docId, (d) {
      final gone = _tombstonesOf(docId);
      final meta = Map<String, dynamic>.of(d.tocMeta ?? const {});
      final dismissed = {
        for (final x in (meta['dismissed'] as List? ?? const [])) '$x',
        // 作り直しで外れた項目の墓石は数えない(外れただけで、消されたのではない)。
        if (!regenerate) ...gone,
      };
      final merged = merge(
        existing: d.toc,
        generated: ids,
        dismissed: dismissed,
        pages: d.pages,
        regenerate: regenerate,
      );
      d.toc
        ..clear()
        ..addAll(merged);
      final basedOn = regenerate
          ? <String, String>{}
          : Map<String, String>.of(d.tocBasedOn);
      basedOn.addAll(fingerprints);
      basedOn.removeWhere((id, _) => !d.pages.any((p) => p.id == id));
      meta['basedOn'] = basedOn;
      meta['at'] = DateTime.now().toIso8601String();
      d.tocMeta = meta;
      result = merged;
    });
    return TocResult(
      entries: result,
      usedAi: usedAi,
      analyzedPages: targets.length,
      error: error,
    );
  }

  static List<TocEntry> _tail(List<TocEntry> list) =>
      list.length <= 8 ? list : list.sublist(list.length - 8);

  /// CRDT の墓石(他の端末で消された項目の id)。
  Set<String> _tombstonesOf(String docId) {
    try {
      final j = repo.localDocumentJson(docId);
      final gone = (j?['metaGone'] as Map?)?['toc'];
      if (gone is Map) return {for (final k in gone.keys) '$k'};
    } catch (_) {}
    return {};
  }

  /// 項目を名前の変更などで直す時の、「消した章」の記録に足す id(上限つき)。
  static List<String> addDismissed(Map<String, dynamic>? meta, String id) {
    final list = [for (final x in (meta?['dismissed'] as List? ?? const [])) '$x'];
    if (!list.contains(id)) list.add(id);
    return list.length > dismissedLimit
        ? list.sublist(list.length - dismissedLimit)
        : list;
  }
}
