import Foundation

/// ノートの同期の中身: 部品ごとの版＋消した印（墓石）による、状態ベースの合わせ方。
/// 今のアプリの doc_crdt.dart をそのまま移したもの（同じ規則・同じ JSON）。
///
/// JSON の形（古いデータは v・z・gone・mv・pagesGone が無いだけで、そのまま読める）:
/// - 部品（strokes / textNotes / imageNotes / stickers / questions の各要素）: `v`（版）・`z`（重なり順）
/// - ページ: `v`（部品以外の欄の版）・`z`（ノート内の順）・`gone`（`{部品id: 消した版}`）
/// - ノート: `pagesGone`（`{ページid: 消した版}`）・`mv`（`{欄名: 版}`）・`metaGone`
///
/// `mergePage` / `mergeDoc` は純粋関数で、可換・結合的・冪等。
/// `stamp` は、書き手の基準との差から版を付ける（保存のとき）。
enum DocCRDT {
    static let elementKeys = ["strokes", "stickers", "textNotes", "imageNotes", "questions"]

    /// ページの「設定」（部品以外の欄）から外すキー。
    static let pageSkip: Set<String> = ["strokes", "stickers", "textNotes", "imageNotes", "questions", "v", "z", "gone"]
    static let vz: Set<String> = ["v", "z"]
    /// `pageSkip` から v・z を除いたもの（設定どうしの比べ方で使う）。
    private static let pageSkipKeepVZ: Set<String> = pageSkip.subtracting(vz)

    /// ノートの欄ごとの版の対象にしないキー。
    static let docSkip: Set<String> = [
        "pages", "updated", "pagesGone", "mv", "pageIds", "metaGone",
        "reviews", "chat", "vocabulary", "outline", "toc", "aiQuizzes", "aiWritten", "studyGuides",
    ]

    /// ノート情報の中の、一覧になっている欄。1件ごとに版と墓石を持つ。
    static let listFields = ["reviews", "chat", "vocabulary", "outline", "toc", "aiQuizzes", "aiWritten", "studyGuides"]

    /// 無くなる（null のとき書き出されない）ことのある欄。消えたことも版にする。
    static let removableMeta: Set<String> = ["pageTurn", "trashed", "outline", "tocMeta", "favorite", "rtl"]

    /// 一覧の欄で、時刻で並べるもの（欄 → 時刻のキー）。
    static let timeSorted = ["reviews": "at", "chat": "created"]

    /// 墓石を捨ててよい古さ（60日）。
    static let goneKeepMillis: Int64 = 60 * 24 * 60 * 60 * 1000

    // MARK: 基本の道具

    /// 一覧の1件を区別する鍵。id が無い復習記録・チャットは中身から決める。
    static func keyOf(_ field: String, _ e: JSONObject) -> String {
        if SyncJSON.nonNull(e["id"]) != nil { return SyncJSON.dartString(e["id"]) }
        switch field {
        case "reviews":
            return "\(SyncJSON.dartString(e["sid"]))|\(SyncJSON.dartString(e["pid"]))|\(SyncJSON.dartString(e["at"]))"
        case "chat":
            return "\(SyncJSON.dartString(e["created"]))|\(SyncJSON.dartString(e["role"]))"
        default:
            return jsonFingerprint(e)
        }
    }

    static func idKey(_ e: JSONObject) -> String { SyncJSON.dartString(e["id"]) }

    static func versionOf(_ m: JSONObject?) -> String {
        SyncJSON.string(m?["v"]) ?? HybridLogicalClock.zero
    }

    static func deepEq(_ a: JSONValue?, _ b: JSONValue?) -> Bool { a == b }

    static func eqIgnoring(_ a: JSONObject, _ b: JSONObject, _ skip: Set<String>) -> Bool {
        for (key, value) in a where !skip.contains(key) {
            guard let other = b[key], other == value else { return false }
        }
        for key in b.keys where !skip.contains(key) {
            if a[key] == nil { return false }
        }
        return true
    }

    private static func zOf(_ m: JSONObject, _ fallback: Int) -> Double {
        SyncJSON.number(m["z"]) ?? Double(fallback)
    }

    private static func hasNumber(_ m: JSONObject?, _ key: String) -> Bool {
        SyncJSON.number(m?[key]) != nil
    }

    private static func hasString(_ m: JSONObject?, _ key: String) -> Bool {
        SyncJSON.string(m?[key]) != nil
    }

    /// z を持たない（古い）要素に、その並びでの位置を z として持たせる。
    private static func withZ(_ list: JSONValue?) -> [JSONObject] {
        let maps = SyncJSON.maps(list)
        return maps.enumerated().map { i, m in
            if hasNumber(m, "z") { return m }
            var copy = m
            copy["z"] = .number(Double(i))
            return copy
        }
    }

    private static func comparer(_ key: @escaping (JSONObject) -> String, _ timeKey: String?) -> (JSONObject, JSONObject) -> Bool {
        { a, b in
            if let timeKey {
                let t = SyncJSON.compare(SyncJSON.dartString(a[timeKey]), SyncJSON.dartString(b[timeKey]))
                if t != 0 { return t < 0 }
            }
            let za = zOf(a, 0), zb = zOf(b, 0)
            if za != zb { return za < zb }
            return SyncJSON.less(key(a), key(b))
        }
    }

    private static func setOrRemove(_ m: inout JSONObject, _ key: String, _ value: [String: String]) {
        m[key] = value.isEmpty ? nil : SyncJSON.value(value)
    }

    private static func setOrRemove(_ m: inout JSONObject, _ key: String, _ value: JSONObject) {
        m[key] = value.isEmpty ? nil : .object(value)
    }

    private static func sameSeq(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0 == $1 }
    }

    /// 墓石の表どうしを、新しいほうで合わせる。
    private static func unionGone(_ a: [String: String], _ b: [String: String]) -> [String: String] {
        var out = a
        for (k, v) in b {
            if let cur = out[k], SyncJSON.compare(v, cur) <= 0 { continue }
            out[k] = v
        }
        return out
    }

    // MARK: 版を付ける（保存のとき）

    /// 書き手の今の内容 own に、基準 basis（その書き手が知っていた内容）との差から版を付ける。
    /// - 基準に無い部品 / 基準と違う部品 → 新しい版
    /// - 基準にあって今無い部品・ページ → 墓石（新しい版）
    /// - 並び: 動かしたものだけ z と版を付け直す
    /// basis が nil なら全部が新しい。変わらないものは基準の版・z をそのまま引き継ぐ。
    static func stamp(_ own: JSONObject, basis: JSONObject?, clock: HybridLogicalClock) -> JSONObject {
        let base = basis ?? [:]
        var fresh: String?
        let nv: () -> String = {
            if let fresh { return fresh }
            let v = clock.tick()
            fresh = v
            return v
        }

        var out = own

        // ノートの欄（題名・フォルダ・単語帳など）。
        var mv = SyncJSON.stringMap(base["mv"])
        for f in Set(own.keys).union(base.keys) where !docSkip.contains(f) {
            let inOwn = own[f] != nil
            let inBase = base[f] != nil
            if inOwn && inBase {
                if own[f] != base[f] { mv[f] = nv() }
            } else if inOwn {
                mv[f] = nv()
            } else if removableMeta.contains(f) {
                mv[f] = nv()
            } else {
                out[f] = base[f] // この書き手が知らない欄は、基準のまま持ち越す。
            }
        }

        // ページ。
        let baseList = SyncJSON.maps(base["pages"])
        var basePages: [String: JSONObject] = [:]
        for p in baseList { basePages[idKey(p)] = p }
        let baseIds = baseList.map(idKey)
        let ownPages = SyncJSON.maps(own["pages"])
        let ownIds = ownPages.map(idKey)
        let orderChanged = !sameSeq(ownIds, baseIds)
        var pageZ: [String: Double] = [:]
        var pageMoved: Set<String> = []
        if orderChanged {
            var carry: [String: Double] = [:]
            for (i, id) in baseIds.enumerated() {
                carry[id] = zOf(basePages[id] ?? [:], i)
            }
            let assigned = assignZ(ownIds, carry)
            pageZ = assigned.z
            pageMoved = assigned.moved
        }

        var pagesGone = SyncJSON.stringMap(base["pagesGone"])
        var pages: [JSONObject] = []
        for (i, page) in ownPages.enumerated() {
            let id = ownIds[i]
            let b = basePages[id]
            pages.append(stampPage(page, base: b, nv: nv,
                                   z: orderChanged ? pageZ[id] : nil,
                                   zMoved: pageMoved.contains(id),
                                   isNew: b == nil))
        }
        let ownIdSet = Set(ownIds)
        for id in baseIds where !ownIdSet.contains(id) { pagesGone[id] = nv() }
        // 復活したページ（版が墓石より新しい）の墓石は捨てる。
        for page in pages {
            let id = idKey(page)
            if let t = pagesGone[id], SyncJSON.compare(versionOf(page), t) > 0 { pagesGone[id] = nil }
        }
        out["pages"] = SyncJSON.list(pages)
        setOrRemove(&out, "pagesGone", pagesGone)
        setOrRemove(&out, "mv", mv)

        // 復習記録・チャット・単語帳などの一覧は、1件ごと。
        var metaGone: JSONObject = [:]
        let baseGone = SyncJSON.object(base["metaGone"]) ?? [:]
        for f in listFields {
            let key: (JSONObject) -> String = { keyOf(f, $0) }
            var gone = SyncJSON.stringMap(baseGone[f])
            let list = stampList(own[f], base[f], &gone, nv, key)
            var present: [String: String] = [:]
            for e in list { present[key(e)] = versionOf(e) }
            gone = gone.filter { id, t in
                guard let v = present[id] else { return true }
                return !(SyncJSON.compare(v, t) > 0)
            }
            if own[f] != nil || !list.isEmpty {
                out[f] = SyncJSON.list(list)
            } else {
                out[f] = nil
            }
            if !gone.isEmpty { metaGone[f] = SyncJSON.value(gone) }
        }
        setOrRemove(&out, "metaGone", metaGone)
        return out
    }

    private static func stampPage(_ page: JSONObject, base: JSONObject?, nv: () -> String,
                                  z: Double?, zMoved: Bool, isNew: Bool) -> JSONObject {
        var result: JSONObject = [:]
        for (k, v) in page where !pageSkip.contains(k) { result[k] = v }
        let settingsChanged = isNew || zMoved || !eqIgnoring(page, base ?? [:], pageSkip)
        if settingsChanged {
            result["v"] = .string(nv())
        } else if let v = SyncJSON.string(base?["v"]) {
            result["v"] = .string(v)
        }
        if let z {
            result["z"] = .number(z)
        } else if let bz = SyncJSON.number(base?["z"]) {
            result["z"] = .number(bz)
        }
        var gone = SyncJSON.stringMap(base?["gone"])
        for key in elementKeys {
            result[key] = SyncJSON.list(stampList(page[key], base?[key], &gone, nv, idKey))
        }
        // 復活した部品（版が墓石より新しい）の墓石は捨てる。
        var present: [String: String] = [:]
        for key in elementKeys {
            for e in SyncJSON.maps(result[key]) { present[idKey(e)] = versionOf(e) }
        }
        gone = gone.filter { id, t in
            guard let v = present[id] else { return true }
            return !(SyncJSON.compare(v, t) > 0)
        }
        setOrRemove(&result, "gone", gone)
        return result
    }

    private static func stampList(_ ownList: JSONValue?, _ baseList: JSONValue?,
                                  _ gone: inout [String: String], _ nv: () -> String,
                                  _ key: (JSONObject) -> String) -> [JSONObject] {
        let own = SyncJSON.maps(ownList)
        let base = SyncJSON.maps(baseList)
        var baseById: [String: JSONObject] = [:]
        for e in base { baseById[key(e)] = e }
        let ownIds = own.map(key)
        let baseIds = base.map(key)

        // 何も変わっていなければ基準のまま（版も z も引き継ぐ）。
        if sameSeq(ownIds, baseIds) {
            var same = true
            for i in own.indices where same {
                same = eqIgnoring(own[i], base[i], vz)
            }
            if same { return base }
        }

        var carry: [String: Double] = [:]
        for (i, e) in base.enumerated() { carry[baseIds[i]] = zOf(e, i) }
        let assigned = assignZ(ownIds, carry)
        var result: [JSONObject] = []
        for (i, element) in own.enumerated() {
            let id = ownIds[i]
            let b = baseById[id]
            var m: JSONObject = [:]
            for (k, v) in element where k != "v" && k != "z" { m[k] = v }
            m["z"] = .number(assigned.z[id] ?? Double(i))
            let unchanged = b.map { eqIgnoring(element, $0, vz) } == true && !assigned.moved.contains(id)
            if unchanged {
                if let v = SyncJSON.string(b?["v"]) { m["v"] = .string(v) }
            } else {
                m["v"] = .string(nv())
            }
            result.append(m)
        }
        let present = Set(ownIds)
        for id in baseIds where !present.contains(id) { gone[id] = nv() }
        return result
    }

    /// ids（今の並び）に z を決める。carry（前に付いていた z）が前から後ろへ増えていく
    /// 最長の並びはそのまま残し、ほかは前後の z の間に入れる（動かしたものだけ moved になる）。
    static func assignZ(_ ids: [String], _ carry: [String: Double]) -> (z: [String: Double], moved: Set<String>) {
        let n = ids.count
        // carry を持つものの中で、狭義単調増加の最長部分列（LIS）を求める。
        var idx: [Int] = []
        for i in 0..<n where carry[ids[i]] != nil { idx.append(i) }
        var tails: [Int] = []
        var prev = [Int](repeating: -1, count: idx.count)
        for j in 0..<idx.count {
            let value = carry[ids[idx[j]]]!
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if carry[ids[idx[tails[mid]]]]! < value {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            if lo > 0 { prev[j] = tails[lo - 1] }
            if lo == tails.count {
                tails.append(j)
            } else {
                tails[lo] = j
            }
        }
        var kept: Set<Int> = []
        if var j = tails.last {
            while j >= 0 {
                kept.insert(idx[j])
                j = prev[j]
            }
        }
        var z: [String: Double] = [:]
        var moved: Set<String> = []
        var i = 0
        var lo: Double?
        while i < n {
            if kept.contains(i) {
                lo = carry[ids[i]]
                z[ids[i]] = lo
                i += 1
                continue
            }
            // 残さないものの連なり [i, j) を、lo と次に残すものの z の間に並べる。
            var j = i
            while j < n && !kept.contains(j) { j += 1 }
            let hi: Double? = j < n ? carry[ids[j]] : nil
            let count = j - i
            for k in 0..<count {
                let value: Double
                if let lo, let hi {
                    value = lo + (hi - lo) * Double(k + 1) / Double(count + 1)
                } else if let lo {
                    value = lo + Double(k + 1)
                } else if let hi {
                    value = hi - Double(count - k)
                } else {
                    value = Double(k)
                }
                z[ids[i + k]] = value
                if carry[ids[i + k]] != nil { moved.insert(ids[i + k]) }
            }
            if count > 0 { lo = z[ids[j - 1]] }
            i = j
        }
        return (z, moved)
    }

    // MARK: 混ぜる

    /// 部品どうしの新旧。版 → （テキストボックスの古い直した時刻 ed） → 中身の指紋。
    static func compareElement(_ a: JSONObject, _ b: JSONObject) -> Int {
        let c = SyncJSON.compare(versionOf(a), versionOf(b))
        if c != 0 { return c }
        let ea = SyncJSON.number(a["ed"]) ?? 0, eb = SyncJSON.number(b["ed"]) ?? 0
        if ea != eb { return ea < eb ? -1 : 1 }
        if a == b { return 0 }
        return SyncJSON.compare(jsonFingerprint(a), jsonFingerprint(b))
    }

    /// ページ設定どうしの新旧（版 → 指紋）。a が新しい（または同じ）なら 0 以上。
    static func compareSettings(_ a: JSONObject, _ b: JSONObject) -> Int {
        let c = SyncJSON.compare(versionOf(a), versionOf(b))
        if c != 0 { return c }
        if eqIgnoring(a, b, pageSkipKeepVZ) { return 0 }
        return SyncJSON.compare(jsonFingerprint(settingsOf(a)), jsonFingerprint(settingsOf(b)))
    }

    private static func settingsOf(_ page: JSONObject) -> JSONObject {
        page.filter { k, _ in k != "gone" && !elementKeys.contains(k) }
    }

    /// 2つのページを混ぜる。可換・結合的・冪等。gcBeforeMs より古い墓石は捨てる（nil なら捨てない）。
    static func mergePage(_ a: JSONObject, _ b: JSONObject, gcBeforeMs: Int64? = nil) -> JSONObject {
        if a == b { return a }
        let winner = compareSettings(a, b) >= 0 ? a : b
        var result = settingsOf(winner)
        var gone = unionGone(SyncJSON.stringMap(a["gone"]), SyncJSON.stringMap(b["gone"]))
        var alive: [String: String] = [:]
        for key in elementKeys {
            result[key] = SyncJSON.list(mergeLists(a[key], b[key], gone, &alive, idKey, nil))
        }
        // 部品の方が新しければ、その墓石は役目を終えている。
        gone = gone.filter { id, _ in alive[id] == nil }
        if let gcBeforeMs {
            gone = gone.filter { _, t in HybridLogicalClock.millisOf(t) >= gcBeforeMs }
        }
        setOrRemove(&result, "gone", gone)
        return result
    }

    /// 一覧 la と lb を、鍵ごとに版の新しい方で混ぜる。gone（墓石）が新しければ消える。
    /// 残った鍵の版を alive に入れる。並びは (z, 鍵)、timeKey があればその時刻 → z → 鍵。
    private static func mergeLists(_ la: JSONValue?, _ lb: JSONValue?, _ gone: [String: String],
                                   _ alive: inout [String: String], _ key: @escaping (JSONObject) -> String,
                                   _ timeKey: String?) -> [JSONObject] {
        var best: [String: JSONObject] = [:]
        for e in withZ(la) + withZ(lb) {
            let id = key(e)
            if let cur = best[id], compareElement(e, cur) <= 0 { continue }
            best[id] = e
        }
        var list: [JSONObject] = []
        for (id, e) in best {
            if let t = gone[id], SyncJSON.compare(t, versionOf(e)) >= 0 { continue }
            list.append(e)
            alive[id] = versionOf(e)
        }
        list.sort(by: comparer(key, timeKey))
        return list
    }

    /// 2つのノート（の全体、または一部だけを持つ断片）を混ぜる。可換・結合的・冪等。
    /// 断片に無い欄・ページは「消した」ことにならない（墓石が無いので）。
    static func mergeDoc(_ a: JSONObject, _ b: JSONObject, gcBeforeMs: Int64? = nil) -> JSONObject {
        if a == b { return a }
        var out: JSONObject = [:]

        // 欄ごとに版の新しい方。
        let mvA = SyncJSON.stringMap(a["mv"]), mvB = SyncJSON.stringMap(b["mv"])
        var mvOut: [String: String] = [:]
        for f in Set(a.keys).union(b.keys) where !docSkip.contains(f) {
            let ha = a[f] != nil, hb = b[f] != nil
            let va = mvA[f] ?? HybridLogicalClock.zero, vb = mvB[f] ?? HybridLogicalClock.zero
            let pickA: Bool
            var v = va
            if va != vb {
                pickA = SyncJSON.compare(va, vb) > 0
                if !pickA { v = vb }
            } else if ha != hb {
                pickA = ha
            } else if a[f] == b[f] {
                pickA = true
            } else {
                pickA = SyncJSON.compare(jsonFingerprint(a[f]), jsonFingerprint(b[f])) >= 0
            }
            let has = pickA ? ha : hb
            if has { out[f] = pickA ? a[f] : b[f] }
            if v != HybridLogicalClock.zero { mvOut[f] = v }
        }
        let ua = SyncJSON.millis(ofISO: a["updated"]), ub = SyncJSON.millis(ofISO: b["updated"])
        let updA = SyncJSON.nonNull(a["updated"]), updB = SyncJSON.nonNull(b["updated"])
        if updA != nil || updB != nil {
            out["updated"] = (ua >= ub ? (updA ?? updB) : updB) ?? .null
        }

        // ページ。
        var pagesGone = unionGone(SyncJSON.stringMap(a["pagesGone"]), SyncJSON.stringMap(b["pagesGone"]))
        let pa = SyncJSON.maps(a["pages"]), pb = SyncJSON.maps(b["pages"])
        var byA: [String: Int] = [:], byB: [String: Int] = [:]
        var order: [String] = []
        for (i, p) in pa.enumerated() {
            let id = idKey(p)
            if byA[id] == nil && byB[id] == nil { order.append(id) }
            byA[id] = i
        }
        for (i, p) in pb.enumerated() {
            let id = idKey(p)
            if byA[id] == nil && byB[id] == nil { order.append(id) }
            byB[id] = i
        }
        var merged: [(z: Double, id: String, page: JSONObject)] = []
        for id in order {
            let ia = byA[id], ib = byB[id]
            var page: JSONObject
            let vz: Double
            if let ia, let ib {
                page = mergePage(pa[ia], pb[ib], gcBeforeMs: gcBeforeMs)
                let fromA = compareSettings(pa[ia], pb[ib]) >= 0
                vz = zOf(page, fromA ? ia : ib)
            } else if let ia {
                page = pa[ia]
                vz = zOf(page, ia)
            } else if let ib {
                page = pb[ib]
                vz = zOf(page, ib)
            } else {
                continue
            }
            if let t = pagesGone[id], SyncJSON.compare(t, versionOf(page)) >= 0 { continue }
            pagesGone[id] = nil
            // 並びの位置（古いデータは並びの番号）を z として持たせる。混ぜる順番で位置がずれないように。
            page["z"] = .number(vz)
            merged.append((vz, id, page))
        }
        merged.sort { x, y in
            if x.z != y.z { return x.z < y.z }
            return SyncJSON.less(x.id, y.id)
        }
        if let gcBeforeMs {
            pagesGone = pagesGone.filter { _, t in HybridLogicalClock.millisOf(t) >= gcBeforeMs }
        }
        out["pages"] = SyncJSON.list(merged.map(\.page))
        setOrRemove(&out, "pagesGone", pagesGone)
        setOrRemove(&out, "mv", mvOut)

        let goneA = SyncJSON.object(a["metaGone"]) ?? [:]
        let goneB = SyncJSON.object(b["metaGone"]) ?? [:]
        var metaGone: JSONObject = [:]
        for f in listFields {
            if a[f] == nil && b[f] == nil && SyncJSON.nonNull(goneA[f]) == nil && SyncJSON.nonNull(goneB[f]) == nil {
                continue
            }
            var gone = unionGone(SyncJSON.stringMap(goneA[f]), SyncJSON.stringMap(goneB[f]))
            var alive: [String: String] = [:]
            let list = mergeLists(a[f], b[f], gone, &alive, { keyOf(f, $0) }, timeSorted[f])
            gone = gone.filter { id, _ in alive[id] == nil }
            if let gcBeforeMs {
                gone = gone.filter { _, t in HybridLogicalClock.millisOf(t) >= gcBeforeMs }
            }
            if a[f] != nil || b[f] != nil || !list.isEmpty { out[f] = SyncJSON.list(list) }
            if !gone.isEmpty { metaGone[f] = SyncJSON.value(gone) }
        }
        setOrRemove(&out, "metaGone", metaGone)
        return out
    }

    // MARK: 古い端末が送ったデータの取り込み

    /// 版を持たない古い端末が送ったページ remote を、手元のページ local と見比べて版を付ける。
    /// 手元に同じ部品があり中身が違うなら「送られた時刻」editedMs を版にする（後から直した方が勝つ）。
    /// 手元に無い部品は版を付けない（"0": 墓石には負け、無ければ足される）。同じ中身なら手元の版のまま。
    static func adoptLegacyPage(_ remote: JSONObject, local: JSONObject?, editedMs: Int64) -> JSONObject {
        var result = remote
        guard let local else { return result }
        if !hasString(remote, "v") {
            if eqIgnoring(remote, local, pageSkip) {
                if let v = SyncJSON.string(local["v"]) { result["v"] = .string(v) }
            } else {
                result["v"] = .string(HybridLogicalClock.fromMillis(editedMs))
            }
        }
        for key in elementKeys {
            var mine: [String: JSONObject] = [:]
            for e in SyncJSON.maps(local[key]) { mine[idKey(e)] = e }
            var touched = false
            var list: [JSONObject] = []
            for e in SyncJSON.maps(remote[key]) {
                guard !hasString(e, "v"), let m = mine[idKey(e)] else {
                    list.append(e)
                    continue
                }
                touched = true
                list.append(adoptElement(e, m, editedMs))
            }
            if touched { result[key] = SyncJSON.list(list) }
        }
        return result
    }

    private static func adoptElement(_ e: JSONObject, _ m: JSONObject, _ editedMs: Int64) -> JSONObject {
        var copy = e
        if eqIgnoring(e, m, vz) {
            if let v = SyncJSON.string(m["v"]) { copy["v"] = .string(v) }
        } else {
            copy["v"] = .string(HybridLogicalClock.fromMillis(editedMs))
        }
        return copy
    }

    /// 古い端末が送ったノート情報の欄に、版を付ける（adoptLegacyPage と同じ考え方）。
    static func adoptLegacyMeta(_ remote: JSONObject, local: JSONObject?, editedMs: Int64) -> JSONObject {
        var result = remote
        guard let local else { return result }
        var mv = SyncJSON.stringMap(remote["mv"])
        for f in remote.keys where !docSkip.contains(f) && mv[f] == nil {
            guard let mine = local[f], mine != remote[f] else { continue }
            mv[f] = HybridLogicalClock.fromMillis(editedMs)
        }
        setOrRemove(&result, "mv", mv)
        for f in listFields {
            guard SyncJSON.array(remote[f]) != nil else { continue }
            var mine: [String: JSONObject] = [:]
            for e in SyncJSON.maps(local[f]) { mine[keyOf(f, e)] = e }
            var touched = false
            var list: [JSONObject] = []
            for e in SyncJSON.maps(remote[f]) {
                guard !hasString(e, "v"), let m = mine[keyOf(f, e)] else {
                    list.append(e)
                    continue
                }
                touched = true
                list.append(adoptElement(e, m, editedMs))
            }
            if touched { result[f] = SyncJSON.list(list) }
        }
        return result
    }

    // MARK: 画面の基準・反映の道具

    /// 部品の中身が同じか（版 v と順 z は見ない）。
    static func sameElement(_ a: JSONObject, _ b: JSONObject) -> Bool { eqIgnoring(a, b, vz) }

    /// ページの設定（部品以外の欄。版 v・順 z・墓石も見ない）が同じか。
    static func samePageSettings(_ a: JSONObject, _ b: JSONObject) -> Bool { eqIgnoring(a, b, pageSkip) }

    /// 開いた画面の最初の基準。画面が持つ内容 model に、保存されている内容 stored の版・z・墓石を足す。
    /// 中身が同じ部品だけ版を引き継ぎ、違う部品（画面が古い）は版なしのままにする。
    static func alignBasis(_ model: JSONObject, stored: JSONObject?) -> JSONObject {
        guard let hive = stored else { return model }
        var out = model
        var mv: [String: String] = [:]
        let hmv = SyncJSON.stringMap(hive["mv"])
        for f in model.keys where !docSkip.contains(f) {
            if let v = hmv[f], let h = hive[f], model[f] == h { mv[f] = v }
        }
        setOrRemove(&out, "mv", mv)
        if let g = SyncJSON.nonNull(hive["pagesGone"]) { out["pagesGone"] = g }
        if let g = SyncJSON.nonNull(hive["metaGone"]) { out["metaGone"] = g }
        for f in listFields {
            guard SyncJSON.array(model[f]) != nil else { continue }
            var theirs: [String: JSONObject] = [:]
            for e in SyncJSON.maps(hive[f]) { theirs[keyOf(f, e)] = e }
            out[f] = SyncJSON.list(alignList(model[f], theirs) { keyOf(f, $0) })
        }
        var hivePages: [String: JSONObject] = [:]
        for p in SyncJSON.maps(hive["pages"]) { hivePages[idKey(p)] = p }
        out["pages"] = SyncJSON.list(SyncJSON.maps(model["pages"]).map { alignPage($0, hivePages[idKey($0)]) })
        return out
    }

    private static func alignList(_ list: JSONValue?, _ theirs: [String: JSONObject],
                                  _ key: (JSONObject) -> String) -> [JSONObject] {
        SyncJSON.maps(list).map { e in
            if let t = theirs[key(e)] {
                if sameElement(e, t) { return t }
                if let z = SyncJSON.number(t["z"]) {
                    var copy = e
                    copy["z"] = .number(z)
                    return copy
                }
            }
            return e
        }
    }

    private static func alignPage(_ page: JSONObject, _ hive: JSONObject?) -> JSONObject {
        guard let hive else { return page }
        var out = page
        if samePageSettings(page, hive), let v = SyncJSON.string(hive["v"]) { out["v"] = .string(v) }
        if let z = SyncJSON.number(hive["z"]) { out["z"] = .number(z) }
        if let g = SyncJSON.nonNull(hive["gone"]) { out["gone"] = g }
        for key in elementKeys {
            var theirs: [String: JSONObject] = [:]
            for e in SyncJSON.maps(hive[key]) { theirs[idKey(e)] = e }
            out[key] = SyncJSON.list(alignList(page[key], theirs, idKey))
        }
        return out
    }

    // MARK: そのほか

    /// ノート内にある一番新しい版（HLC を受け取って進めるため）。無ければ nil。
    static func maxVersion(_ doc: JSONObject) -> String? {
        var best: String?
        func see(_ v: JSONValue?) {
            guard let s = SyncJSON.string(v), s != HybridLogicalClock.zero else { return }
            if best == nil || SyncJSON.compare(s, best!) > 0 { best = s }
        }
        func seeAll(_ m: [String: String]) { for v in m.values { see(.string(v)) } }
        seeAll(SyncJSON.stringMap(doc["mv"]))
        seeAll(SyncJSON.stringMap(doc["pagesGone"]))
        if let metaGone = SyncJSON.object(doc["metaGone"]) {
            for g in metaGone.values { seeAll(SyncJSON.stringMap(g)) }
        }
        for f in listFields {
            for e in SyncJSON.maps(doc[f]) { see(e["v"]) }
        }
        for page in SyncJSON.maps(doc["pages"]) {
            see(page["v"])
            seeAll(SyncJSON.stringMap(page["gone"]))
            for key in elementKeys {
                for e in SyncJSON.maps(page[key]) { see(e["v"]) }
            }
        }
        return best
    }

    /// 墓石を捨てる基準の時刻（ミリ秒）。
    static func gcBefore(now: Date = Date()) -> Int64 {
        Int64((now.timeIntervalSince1970 * 1000).rounded(.down)) - goneKeepMillis
    }

    /// この端末が今、墓石を捨ててよいか。捨ててよければ基準の時刻（ミリ秒）、だめなら nil（捨てない）。
    ///
    /// 墓石を捨てるのは「60日より古い」かつ「伝わり終えた」と言える時だけ:
    /// - 最後に受信が最後までうまくいったのが 60 日より前（長くつながっていなかった端末）・一度も無いなら捨てない。
    ///   その端末の墓石は、まだほかの端末に伝わっていないかもしれない。先に捨てると、サーバーや
    ///   ほかの端末に残っている同じ線が、混ぜた時に生き返る。一度受信が追いつけば、次から捨てる。
    /// - そのノートにまだ送っていない変更があるなら捨てない（その墓石をまだサーバーに書いていない）。
    /// 送る時の混ぜ合わせ（push）では捨てない（送る中身の墓石は、まだ伝わっていない）。
    static func gcBefore(now: Date, lastSuccessfulPull: Date?, hasUnsentChanges: Bool) -> Int64? {
        guard !hasUnsentChanges, let lastSuccessfulPull else { return nil }
        let staleMillis = now.timeIntervalSince(lastSuccessfulPull) * 1000
        guard staleMillis < Double(goneKeepMillis) else { return nil }
        return gcBefore(now: now)
    }

    /// 確認用: 指紋が同じか（内容が同じか）。
    static func sameContent(_ a: JSONObject, _ b: JSONObject) -> Bool {
        jsonFingerprint(a) == jsonFingerprint(b)
    }
}
