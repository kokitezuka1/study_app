import 'hlc.dart';
import 'home_sync_api.dart' show jsonFingerprint;

/// ノートの同期の中身: 部品ごとの版+消した印(墓石)による、状態ベースの合わせ方。
/// 詳しくは docs/sync-crdt-spec.md。
///
/// JSON の形(古いデータは v・z・gone・mv・pagesGone が無いだけで、そのまま読める):
/// - 部品(strokes / textNotes / imageNotes / stickers / questions の各要素): `v`(版)・`z`(重なり順)
/// - ページ: `v`(部品以外の欄の版)・`z`(ノート内の順)・`gone`(`{部品id: 消した版}`)
/// - ノート: `pagesGone`(`{ページid: 消した版}`)・`mv`(`{欄名: 版}`。題名・フォルダ・単語帳など欄ごと)
///
/// [mergePage] / [mergeDoc] は純粋関数で、可換・結合的・冪等。
/// [stamp] は、書き手の基準との差から版を付ける(保存のとき)。
class DocCrdt {
  DocCrdt._();

  static const elementKeys = [
    'strokes',
    'stickers',
    'textNotes',
    'imageNotes',
    'questions',
  ];

  /// ページの「設定」(部品以外の欄)から外すキー。
  static const _pageSkip = {
    'strokes',
    'stickers',
    'textNotes',
    'imageNotes',
    'questions',
    'v',
    'z',
    'gone',
  };
  static const _vz = {'v', 'z'};

  /// ノートの欄ごとの版の対象にしないキー。
  static const _docSkip = {
    'pages',
    'updated',
    'pagesGone',
    'mv',
    'pageIds',
    'metaGone',
    'reviews',
    'chat',
    'vocabulary',
    'outline',
    'toc',
    'aiQuizzes',
    'aiWritten',
    'studyGuides',
  };

  /// ノート情報の中の、一覧になっている欄。ページの部品と同じく、1件ごとに版と墓石を持つ。
  /// (復習記録・チャット・単語帳・目次・AI問題・学習ガイド)
  static const listFields = [
    'reviews',
    'chat',
    'vocabulary',
    'outline',
    'toc',
    'aiQuizzes',
    'aiWritten',
    'studyGuides',
  ];

  /// 一覧の1件を区別する鍵。id が無い復習記録・チャットは中身から決める。
  static String keyOf(String field, Map e) {
    if (e['id'] != null) return '${e['id']}';
    return switch (field) {
      'reviews' => '${e['sid']}|${e['pid']}|${e['at']}',
      'chat' => '${e['created']}|${e['role']}',
      _ => jsonFingerprint(e),
    };
  }

  static String _idKey(Map e) => '${e['id']}';

  /// 無くなる(null のとき書き出されない)ことのある欄。消えたことも版にする。
  static const _removableMeta = {
    'pageTurn',
    'trashed',
    'outline',
    'tocMeta',
    'favorite',
    'rtl',
  };

  /// 墓石を捨ててよい古さ。
  static const goneKeep = Duration(days: 60);

  // ---- 基本の道具 ----

  static String versionOf(Map? m) {
    final v = m?['v'];
    return v is String ? v : Hlc.zero;
  }

  /// 中身が同じか(1 と 1.0 は同じ)。
  static bool deepEq(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is num && b is num) return a == b;
    if (a is Map) {
      if (b is! Map || a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key)) return false;
        if (!deepEq(entry.value, b[entry.key])) return false;
      }
      return true;
    }
    if (a is List) {
      if (b is! List || a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!deepEq(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  static bool _eqIgnoring(Map a, Map b, Set<String> skip) {
    for (final entry in a.entries) {
      if (skip.contains(entry.key)) continue;
      if (!b.containsKey(entry.key) || !deepEq(entry.value, b[entry.key])) {
        return false;
      }
    }
    for (final key in b.keys) {
      if (skip.contains(key)) continue;
      if (!a.containsKey(key)) return false;
    }
    return true;
  }

  static Map<String, dynamic> _strMap(Object? m) => m is Map
      ? {for (final e in m.entries) '${e.key}': e.value}
      : <String, dynamic>{};

  static Map<String, String> _goneOf(Object? m) => m is Map
      ? {
          for (final e in m.entries)
            if (e.value is String) '${e.key}': e.value as String,
        }
      : <String, String>{};

  static double _zOf(Map m, int fallback) {
    final z = m['z'];
    return z is num ? z.toDouble() : fallback.toDouble();
  }

  static List<Map> _maps(Object? list) =>
      [for (final e in list as List? ?? const []) if (e is Map) e];

  /// z を持たない(古い)要素に、その並びでの位置を z として持たせる。
  static List<Map> _withZ(Object? list) {
    final maps = _maps(list);
    return [
      for (var i = 0; i < maps.length; i++)
        if (maps[i]['z'] is num) maps[i] else {...maps[i], 'z': i.toDouble()},
    ];
  }

  static int Function(Map, Map) _comparer(String Function(Map) key,
          [String? timeKey]) =>
      (a, b) {
        if (timeKey != null) {
          final t = '${a[timeKey]}'.compareTo('${b[timeKey]}');
          if (t != 0) return t;
        }
        final c = _zOf(a, 0).compareTo(_zOf(b, 0));
        return c != 0 ? c : key(a).compareTo(key(b));
      };

  /// 一覧の欄で、時刻で並べるもの(欄 → 時刻のキー)。
  static const _timeSorted = {'reviews': 'at', 'chat': 'created'};

  // ---- 版を付ける(保存のとき) ----

  /// 書き手の今の内容[own]に、基準[basis](その書き手が知っていた内容)との差から版を付ける。
  /// - 基準に無い部品 / 基準と違う部品 → 新しい版
  /// - 基準にあって今無い部品・ページ → 墓石(新しい版)
  /// - 並び: 前より大きい z になるよう、動かしたものだけ z と版を付け直す
  /// [basis] が null なら全部が新しい。変わらないものは基準の版・z をそのまま引き継ぐ。
  static Map<String, dynamic> stamp(
      Map<String, dynamic> own, Map<String, dynamic>? basis, Hlc hlc) {
    final base = basis ?? const <String, dynamic>{};
    String? fresh;
    String nv() => fresh ??= hlc.tick();

    final out = Map<String, dynamic>.of(own);

    // ノートの欄(題名・フォルダ・単語帳など)。
    final mv = _strMap(base['mv']);
    for (final f in {...own.keys, ...base.keys}) {
      if (_docSkip.contains(f)) continue;
      final inOwn = own.containsKey(f);
      final inBase = base.containsKey(f);
      if (inOwn && inBase) {
        if (!deepEq(own[f], base[f])) mv[f] = nv();
      } else if (inOwn) {
        mv[f] = nv();
      } else if (_removableMeta.contains(f)) {
        mv[f] = nv();
      } else {
        out[f] = base[f]; // この書き手が知らない欄は、基準のまま持ち越す。
      }
    }

    // ページ。
    final basePages = {
      for (final p in _maps(base['pages'])) '${p['id']}': p,
    };
    final baseIds = [for (final p in _maps(base['pages'])) '${p['id']}'];
    final ownPages = _maps(own['pages']);
    final ownIds = [for (final p in ownPages) '${p['id']}'];
    final orderChanged =
        ownIds.length != baseIds.length || !_sameSeq(ownIds, baseIds);
    Map<String, double> pageZ = const {};
    Set<String> pageMoved = const {};
    if (orderChanged) {
      final carry = <String, double>{};
      for (var i = 0; i < baseIds.length; i++) {
        carry[baseIds[i]] = _zOf(basePages[baseIds[i]]!, i);
      }
      final assigned = _assignZ(ownIds, carry);
      pageZ = assigned.z;
      pageMoved = assigned.moved;
    }

    final pagesGone = _goneOf(base['pagesGone']);
    final pages = <Map<String, dynamic>>[];
    for (var i = 0; i < ownPages.length; i++) {
      final page = ownPages[i];
      final id = ownIds[i];
      final b = basePages[id];
      pages.add(_stampPage(page, b, nv,
          z: orderChanged ? pageZ[id] : null,
          zMoved: pageMoved.contains(id),
          isNew: b == null));
    }
    for (final id in baseIds) {
      if (!ownIds.contains(id)) pagesGone[id] = nv();
    }
    // 復活したページ(版が墓石より新しい)の墓石は捨てる。
    for (final page in pages) {
      final t = pagesGone['${page['id']}'];
      if (t != null && versionOf(page).compareTo(t) > 0) {
        pagesGone.remove('${page['id']}');
      }
    }
    out['pages'] = pages;
    _setOrRemove(out, 'pagesGone', pagesGone);
    _setOrRemove(out, 'mv', mv);

    // 復習記録・チャット・単語帳などの一覧は、1件ごと。
    final metaGone = <String, dynamic>{};
    final baseGone = base['metaGone'] is Map ? base['metaGone'] as Map : const {};
    for (final f in listFields) {
      String key(Map e) => keyOf(f, e);
      final gone = _goneOf(baseGone[f]);
      final list = _stampList(own[f], base[f], gone, nv, key);
      final present = {for (final e in list) key(e): versionOf(e)};
      gone.removeWhere((id, t) {
        final v = present[id];
        return v != null && v.compareTo(t) > 0;
      });
      if (own.containsKey(f) || list.isNotEmpty) {
        out[f] = list;
      } else {
        out.remove(f);
      }
      if (gone.isNotEmpty) metaGone[f] = gone;
    }
    _setOrRemove(out, 'metaGone', metaGone);
    return out;
  }

  static void _setOrRemove(Map<String, dynamic> m, String key, Map value) {
    if (value.isEmpty) {
      m.remove(key);
    } else {
      m[key] = value;
    }
  }

  static bool _sameSeq(List<String> a, List<String> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Map<String, dynamic> _stampPage(
    Map page,
    Map? base,
    String Function() nv, {
    required double? z,
    required bool zMoved,
    required bool isNew,
  }) {
    final result = <String, dynamic>{};
    for (final e in page.entries) {
      if (!_pageSkip.contains(e.key)) result['${e.key}'] = e.value;
    }
    final settingsChanged =
        isNew || zMoved || !_eqIgnoring(page, base!, _pageSkip);
    if (settingsChanged) {
      result['v'] = nv();
    } else if (base['v'] is String) {
      result['v'] = base['v'];
    }
    if (z != null) {
      result['z'] = z;
    } else if (base != null && base['z'] is num) {
      result['z'] = base['z'];
    }
    final gone = _goneOf(base?['gone']);
    for (final key in elementKeys) {
      result[key] = _stampList(page[key], base?[key], gone, nv);
    }
    // 復活した部品(版が墓石より新しい)の墓石は捨てる。
    final present = <String, String>{};
    for (final key in elementKeys) {
      for (final e in result[key] as List) {
        present['${(e as Map)['id']}'] = versionOf(e);
      }
    }
    gone.removeWhere((id, t) {
      final v = present[id];
      return v != null && v.compareTo(t) > 0;
    });
    _setOrRemove(result, 'gone', gone);
    return result;
  }

  static List<Map> _stampList(
    Object? ownList,
    Object? baseList,
    Map<String, String> gone,
    String Function() nv, [
    String Function(Map) key = _idKey,
  ]) {
    final own = _maps(ownList);
    final base = _maps(baseList);
    final baseById = {for (final e in base) key(e): e};
    final ownIds = [for (final e in own) key(e)];
    final baseIds = [for (final e in base) key(e)];

    // 何も変わっていなければ基準のまま(版も z も引き継ぐ)。
    if (ownIds.length == baseIds.length && _sameSeq(ownIds, baseIds)) {
      var same = true;
      for (var i = 0; i < own.length && same; i++) {
        same = _eqIgnoring(own[i], base[i], _vz);
      }
      if (same) return List<Map>.of(base);
    }

    final carry = <String, double>{};
    for (var i = 0; i < base.length; i++) {
      carry[baseIds[i]] = _zOf(base[i], i);
    }
    final assigned = _assignZ(ownIds, carry);
    final result = <Map>[];
    for (var i = 0; i < own.length; i++) {
      final id = ownIds[i];
      final b = baseById[id];
      final m = <String, dynamic>{};
      for (final e in own[i].entries) {
        if (e.key != 'v' && e.key != 'z') m['${e.key}'] = e.value;
      }
      m['z'] = assigned.z[id];
      final unchanged = b != null &&
          _eqIgnoring(own[i], b, _vz) &&
          !assigned.moved.contains(id);
      if (unchanged) {
        if (b['v'] is String) m['v'] = b['v'];
      } else {
        m['v'] = nv();
      }
      result.add(m);
    }
    final present = ownIds.toSet();
    for (final id in baseIds) {
      if (!present.contains(id)) gone[id] = nv();
    }
    return result;
  }

  /// [ids](今の並び)に z を決める。[carry](前に付いていた z)が前から後ろへ増えていく
  /// 最長の並びはそのまま残し、ほかは前後の z の間に入れる(動かしたものだけ [moved] になる)。
  static ({Map<String, double> z, Set<String> moved}) _assignZ(
      List<String> ids, Map<String, double> carry) {
    final n = ids.length;
    // carry を持つものの中で、狭義単調増加の最長部分列(LIS)を求める。
    final idx = <int>[]; // carry を持つ位置
    for (var i = 0; i < n; i++) {
      if (carry.containsKey(ids[i])) idx.add(i);
    }
    final tails = <int>[]; // tails[k] = 長さ k+1 の列の末尾の idx 添字
    final prev = List<int>.filled(idx.length, -1);
    for (var j = 0; j < idx.length; j++) {
      final value = carry[ids[idx[j]]]!;
      var lo = 0, hi = tails.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (carry[ids[idx[tails[mid]]]]! < value) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      if (lo > 0) prev[j] = tails[lo - 1];
      if (lo == tails.length) {
        tails.add(j);
      } else {
        tails[lo] = j;
      }
    }
    final kept = <int>{}; // 残す位置(ids の添字)
    if (tails.isNotEmpty) {
      var j = tails.last;
      while (j >= 0) {
        kept.add(idx[j]);
        j = prev[j];
      }
    }
    final z = <String, double>{};
    final moved = <String>{};
    var i = 0;
    double? lo;
    while (i < n) {
      if (kept.contains(i)) {
        lo = carry[ids[i]];
        z[ids[i]] = lo!;
        i++;
        continue;
      }
      // 残さないものの連なり [i, j) を、lo と次に残すものの z の間に並べる。
      var j = i;
      while (j < n && !kept.contains(j)) {
        j++;
      }
      final hi = j < n ? carry[ids[j]] : null;
      final count = j - i;
      for (var k = 0; k < count; k++) {
        final double value;
        if (lo != null && hi != null) {
          value = lo + (hi - lo) * (k + 1) / (count + 1);
        } else if (lo != null) {
          value = lo + (k + 1);
        } else if (hi != null) {
          value = hi - (count - k);
        } else {
          value = k.toDouble();
        }
        z[ids[i + k]] = value;
        if (carry.containsKey(ids[i + k])) moved.add(ids[i + k]);
      }
      if (count > 0) lo = z[ids[j - 1]];
      i = j;
    }
    return (z: z, moved: moved);
  }

  // ---- 混ぜる ----

  /// 部品どうしの新旧。版 → (テキストボックスの古い直した時刻 ed) → 中身の指紋。
  static int _compareElement(Map a, Map b) {
    final c = versionOf(a).compareTo(versionOf(b));
    if (c != 0) return c;
    final ea = (a['ed'] as num?) ?? 0, eb = (b['ed'] as num?) ?? 0;
    if (ea != eb) return ea.compareTo(eb);
    if (deepEq(a, b)) return 0;
    return jsonFingerprint(a).compareTo(jsonFingerprint(b));
  }

  /// ページ設定どうしの新旧(版 → 指紋)。a が新しい(または同じ)なら 0 以上。
  static int _compareSettings(Map a, Map b) {
    final c = versionOf(a).compareTo(versionOf(b));
    if (c != 0) return c;
    if (_eqIgnoring(a, b, _pageSkip.difference(_vz))) return 0;
    return jsonFingerprint(_settingsOf(a))
        .compareTo(jsonFingerprint(_settingsOf(b)));
  }

  static Map<String, dynamic> _settingsOf(Map page) => {
        for (final e in page.entries)
          if (e.key != 'gone' && !elementKeys.contains(e.key)) '${e.key}': e.value,
      };

  /// 2つのページを混ぜる。可換・結合的・冪等。
  /// [gcBeforeMs] より古い墓石は捨てる(null なら捨てない)。
  static Map<String, dynamic> mergePage(Map a, Map b, {int? gcBeforeMs}) {
    if (deepEq(a, b)) return _strMap(a);
    final winner = _compareSettings(a, b) >= 0 ? a : b;
    final result = _settingsOf(winner);

    final gone = _goneOf(a['gone']);
    for (final e in _goneOf(b['gone']).entries) {
      final cur = gone[e.key];
      if (cur == null || e.value.compareTo(cur) > 0) gone[e.key] = e.value;
    }

    final alive = <String, String>{};
    for (final key in elementKeys) {
      result[key] = _mergeLists(a[key], b[key], gone, alive, _idKey);
    }
    // 部品の方が新しければ、その墓石は役目を終えている。
    gone.removeWhere((id, t) => alive.containsKey(id));
    if (gcBeforeMs != null) {
      gone.removeWhere((id, t) => Hlc.millisOf(t) < gcBeforeMs);
    }
    _setOrRemove(result, 'gone', gone);
    return result;
  }

  /// 一覧[la]と[lb]を、鍵ごとに版の新しい方で混ぜる。[gone](墓石)が新しければ消える。
  /// 残った鍵の版を[alive]に入れる。並びは (z, 鍵)、[field]が時刻順の欄ならその時刻 → z → 鍵。
  static List<Map> _mergeLists(Object? la, Object? lb, Map<String, String> gone,
      Map<String, String> alive, String Function(Map) key,
      [String? timeKey]) {
    final best = <String, Map>{};
    for (final e in [..._withZ(la), ..._withZ(lb)]) {
      final id = key(e);
      final cur = best[id];
      if (cur == null || _compareElement(e, cur) > 0) best[id] = e;
    }
    final list = <Map>[];
    for (final entry in best.entries) {
      final t = gone[entry.key];
      if (t != null && t.compareTo(versionOf(entry.value)) >= 0) continue;
      list.add(entry.value);
      alive[entry.key] = versionOf(entry.value);
    }
    list.sort(_comparer(key, timeKey));
    return list;
  }

  static int _updatedMs(Object? v) =>
      v is String ? (DateTime.tryParse(v)?.millisecondsSinceEpoch ?? 0) : 0;

  /// 2つのノート(の全体、または一部だけを持つ断片)を混ぜる。可換・結合的・冪等。
  /// 断片に無い欄・ページは「消した」ことにならない(墓石が無いので)。
  static Map<String, dynamic> mergeDoc(Map a, Map b, {int? gcBeforeMs}) {
    if (deepEq(a, b)) return _strMap(a);
    final out = <String, dynamic>{};

    // 欄ごとに版の新しい方。
    final mvA = _goneOf(a['mv']), mvB = _goneOf(b['mv']);
    final mvOut = <String, String>{};
    for (final f in {...a.keys, ...b.keys}) {
      if (_docSkip.contains(f)) continue;
      final ha = a.containsKey(f), hb = b.containsKey(f);
      final va = mvA['$f'] ?? Hlc.zero, vb = mvB['$f'] ?? Hlc.zero;
      final bool pickA;
      String v = va;
      if (va != vb) {
        pickA = va.compareTo(vb) > 0;
        if (!pickA) v = vb;
      } else if (ha != hb) {
        pickA = ha;
      } else if (deepEq(a[f], b[f])) {
        pickA = true;
      } else {
        pickA = jsonFingerprint(a[f]).compareTo(jsonFingerprint(b[f])) >= 0;
      }
      final has = pickA ? ha : hb;
      if (has) out['$f'] = pickA ? a[f] : b[f];
      if (v != Hlc.zero) mvOut['$f'] = v;
    }
    final ua = _updatedMs(a['updated']), ub = _updatedMs(b['updated']);
    if (a['updated'] != null || b['updated'] != null) {
      out['updated'] = ua >= ub ? (a['updated'] ?? b['updated']) : b['updated'];
    }

    // ページ。
    final pagesGone = _goneOf(a['pagesGone']);
    for (final e in _goneOf(b['pagesGone']).entries) {
      final cur = pagesGone[e.key];
      if (cur == null || e.value.compareTo(cur) > 0) pagesGone[e.key] = e.value;
    }
    final pa = _maps(a['pages']), pb = _maps(b['pages']);
    final byA = {for (var i = 0; i < pa.length; i++) '${pa[i]['id']}': i};
    final byB = {for (var i = 0; i < pb.length; i++) '${pb[i]['id']}': i};
    final merged = <(double, String, Map<String, dynamic>)>[];
    for (final id in {...byA.keys, ...byB.keys}) {
      final ia = byA[id], ib = byB[id];
      final Map<String, dynamic> page;
      double vz;
      if (ia != null && ib != null) {
        page = mergePage(pa[ia], pb[ib], gcBeforeMs: gcBeforeMs);
        final fromA = _compareSettings(pa[ia], pb[ib]) >= 0;
        vz = _zOf(page, fromA ? ia : ib);
      } else if (ia != null) {
        page = _strMap(pa[ia]);
        vz = _zOf(page, ia);
      } else {
        page = _strMap(pb[ib!]);
        vz = _zOf(page, ib);
      }
      final t = pagesGone[id];
      if (t != null && t.compareTo(versionOf(page)) >= 0) continue;
      pagesGone.remove(id);
      // 並びの位置(古いデータは並びの番号)を z として持たせる。混ぜる順番で位置がずれないように。
      page['z'] = vz;
      merged.add((vz, id, page));
    }
    merged.sort((x, y) {
      final c = x.$1.compareTo(y.$1);
      return c != 0 ? c : x.$2.compareTo(y.$2);
    });
    if (gcBeforeMs != null) {
      pagesGone.removeWhere((id, t) => Hlc.millisOf(t) < gcBeforeMs);
    }
    out['pages'] = [for (final m in merged) m.$3];
    _setOrRemove(out, 'pagesGone', pagesGone);
    _setOrRemove(out, 'mv', mvOut);

    final goneA = a['metaGone'] is Map ? a['metaGone'] as Map : const {};
    final goneB = b['metaGone'] is Map ? b['metaGone'] as Map : const {};
    final metaGone = <String, dynamic>{};
    for (final f in listFields) {
      if (!a.containsKey(f) &&
          !b.containsKey(f) &&
          goneA[f] == null &&
          goneB[f] == null) {
        continue;
      }
      final gone = _goneOf(goneA[f]);
      for (final e in _goneOf(goneB[f]).entries) {
        final cur = gone[e.key];
        if (cur == null || e.value.compareTo(cur) > 0) gone[e.key] = e.value;
      }
      final alive = <String, String>{};
      final list = _mergeLists(
          a[f], b[f], gone, alive, (e) => keyOf(f, e), _timeSorted[f]);
      gone.removeWhere((id, t) => alive.containsKey(id));
      if (gcBeforeMs != null) {
        gone.removeWhere((id, t) => Hlc.millisOf(t) < gcBeforeMs);
      }
      if (a.containsKey(f) || b.containsKey(f) || list.isNotEmpty) {
        out[f] = list;
      }
      if (gone.isNotEmpty) metaGone[f] = gone;
    }
    _setOrRemove(out, 'metaGone', metaGone);
    return out;
  }

  // ---- 古い端末が送ったデータの取り込み ----

  /// 版を持たない古い端末が送ったページ[remote]を、手元のページ[local]と見比べて版を付ける。
  /// 手元に同じ部品があり中身が違うなら「送られた時刻」[editedMs]を版にする(後から直した方が勝つ)。
  /// 手元に無い部品は版を付けない("0": 墓石には負け、無ければ足される)。同じ中身なら手元の版のまま。
  static Map<String, dynamic> adoptLegacyPage(
      Map remote, Map? local, int editedMs) {
    final result = _strMap(remote);
    if (local == null) return result;
    if (remote['v'] is! String) {
      if (_eqIgnoring(remote, local, _pageSkip)) {
        if (local['v'] is String) result['v'] = local['v'];
      } else {
        result['v'] = Hlc.fromMillis(editedMs);
      }
    }
    for (final key in elementKeys) {
      final mine = {for (final e in _maps(local[key])) '${e['id']}': e};
      var touched = false;
      final list = <Map>[];
      for (final e in _maps(remote[key])) {
        final m = mine['${e['id']}'];
        if (e['v'] is String || m == null) {
          list.add(e);
          continue;
        }
        touched = true;
        if (_eqIgnoring(e, m, _vz)) {
          list.add({
            ...e,
            if (m['v'] is String) 'v': m['v'],
          });
        } else {
          list.add({...e, 'v': Hlc.fromMillis(editedMs)});
        }
      }
      if (touched) result[key] = list;
    }
    return result;
  }

  /// 古い端末が送ったノート情報の欄に、版を付ける([adoptLegacyPage] と同じ考え方)。
  static Map<String, dynamic> adoptLegacyMeta(
      Map remote, Map? local, int editedMs) {
    final result = _strMap(remote);
    if (local == null) return result;
    final mv = _goneOf(remote['mv']);
    for (final f in remote.keys) {
      if (_docSkip.contains(f) || mv.containsKey('$f')) continue;
      if (!local.containsKey(f) || deepEq(local[f], remote[f])) continue;
      mv['$f'] = Hlc.fromMillis(editedMs);
    }
    _setOrRemove(result, 'mv', mv);
    for (final f in listFields) {
      if (remote[f] is! List) continue;
      final mine = {
        for (final e in _maps(local[f])) keyOf(f, e): e,
      };
      var touched = false;
      final list = <Map>[];
      for (final e in _maps(remote[f])) {
        final m = mine[keyOf(f, e)];
        if (e['v'] is String || m == null) {
          list.add(e);
          continue;
        }
        touched = true;
        list.add(_eqIgnoring(e, m, _vz)
            ? {...e, if (m['v'] is String) 'v': m['v']}
            : {...e, 'v': Hlc.fromMillis(editedMs)});
      }
      if (touched) result[f] = list;
    }
    return result;
  }

  // ---- 画面の基準・反映の道具 ----

  /// 部品の中身が同じか(版 v と順 z は見ない)。
  static bool sameElement(Map a, Map b) => _eqIgnoring(a, b, _vz);

  /// ページの設定(部品以外の欄。版 v・順 z・墓石も見ない)が同じか。
  static bool samePageSettings(Map a, Map b) => _eqIgnoring(a, b, _pageSkip);

  /// 開いた画面の最初の基準。画面が持つ内容[model]に、Hive の内容[hive]の版・z・墓石を足す。
  /// 中身が Hive と同じ部品だけ Hive の版を引き継ぎ、違う部品(画面が古い)は版なしのままにする
  /// (Hive の新しい方が混ぜるときに勝つ)。Hive にだけある部品は含めない(消したことにしない)。
  static Map<String, dynamic> alignBasis(
      Map<String, dynamic> model, Map<String, dynamic>? hive) {
    if (hive == null) return model;
    final out = Map<String, dynamic>.of(model);
    final mv = <String, String>{};
    final hmv = _goneOf(hive['mv']);
    for (final f in model.keys) {
      if (_docSkip.contains(f)) continue;
      final v = hmv[f];
      if (v != null && hive.containsKey(f) && deepEq(model[f], hive[f])) {
        mv[f] = v;
      }
    }
    _setOrRemove(out, 'mv', mv);
    if (hive['pagesGone'] != null) out['pagesGone'] = hive['pagesGone'];
    if (hive['metaGone'] != null) out['metaGone'] = hive['metaGone'];
    for (final f in listFields) {
      if (model[f] is! List) continue;
      final theirs = {for (final e in _maps(hive[f])) keyOf(f, e): e};
      out[f] = _alignList(model[f], theirs, (e) => keyOf(f, e));
    }
    final hivePages = {for (final p in _maps(hive['pages'])) '${p['id']}': p};
    out['pages'] = [
      for (final page in _maps(model['pages']))
        _alignPage(page, hivePages['${page['id']}']),
    ];
    return out;
  }

  static List<Map> _alignList(
      Object? list, Map<String, Map> theirs, String Function(Map) key) {
    return [
      for (final e in _maps(list))
        if (theirs[key(e)] case final t? when sameElement(e, t))
          t
        else if (theirs[key(e)]?['z'] case final num z)
          {...e, 'z': z}
        else
          e,
    ];
  }

  static Map<String, dynamic> _alignPage(Map page, Map? hive) {
    if (hive == null) return _strMap(page);
    final out = _strMap(page);
    if (samePageSettings(page, hive) && hive['v'] is String) {
      out['v'] = hive['v'];
    }
    if (hive['z'] is num) out['z'] = hive['z'];
    if (hive['gone'] != null) out['gone'] = hive['gone'];
    for (final key in elementKeys) {
      final theirs = {for (final e in _maps(hive[key])) _idKey(e): e};
      out[key] = _alignList(page[key], theirs, _idKey);
    }
    return out;
  }

  // ---- そのほか ----

  /// ノート内にある一番新しい版(HLC を受け取って進めるため)。無ければ null。
  static String? maxVersion(Map doc) {
    String? best;
    void see(Object? v) {
      if (v is String && v != Hlc.zero && (best == null || v.compareTo(best!) > 0)) {
        best = v;
      }
    }

    for (final v in _goneOf(doc['mv']).values) {
      see(v);
    }
    for (final v in _goneOf(doc['pagesGone']).values) {
      see(v);
    }
    if (doc['metaGone'] is Map) {
      for (final g in (doc['metaGone'] as Map).values) {
        for (final v in _goneOf(g).values) {
          see(v);
        }
      }
    }
    for (final f in listFields) {
      for (final e in _maps(doc[f])) {
        see(e['v']);
      }
    }
    for (final page in _maps(doc['pages'])) {
      see(page['v']);
      for (final v in _goneOf(page['gone']).values) {
        see(v);
      }
      for (final key in elementKeys) {
        for (final e in _maps(page[key])) {
          see(e['v']);
        }
      }
    }
    return best;
  }

  /// 墓石を捨てる基準の時刻(ミリ秒)。
  static int gcBefore([DateTime? now]) =>
      (now ?? DateTime.now()).subtract(goneKeep).millisecondsSinceEpoch;

  /// 確認用: 指紋が同じか(内容が同じか)。
  static bool sameContent(Map a, Map b) =>
      jsonFingerprint(a) == jsonFingerprint(b);
}
