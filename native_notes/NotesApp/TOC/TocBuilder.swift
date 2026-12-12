import CryptoKit
import Foundation

// 目次を作る（ページの文字 → 見出しの候補 → AI で章にまとめる / AI が無い・失敗したら規則の結果）。
// 今のアプリの toc_service.dart の TocService と同じ働き。
//
// AI の口（`TocAsk`）は外から渡す（アプリの AI の設定を使う口は `TocAI.defaultAsk()`）。渡さなければ規則の見出しだけで作る。

/// AI に「この依頼文を処理して、文章を返して」と頼む口。
typealias TocAsk = @Sendable (String) async throws -> String

/// 目次づくりに渡す1ページ分の材料。
struct TocPageInput: Equatable, Sendable {
    var pageID: String
    /// 1から数えたページ番号。
    var number: Int
    var text: String
    var candidates: [String]
}

/// これから調べるページ（`TocBuilder.plan` で作る）。
struct TocPlan: Equatable, Sendable {
    var targets: [TocPageInput]
    var title: String
    var regenerate: Bool
}

/// 作った項目（id つき）と、AI を使ったか・使えなかった理由。
struct TocGenerated: Equatable, Sendable {
    var entries: [TocEntry]
    var usedAI: Bool
    var error: String?
}

/// 目次づくりの結果。
struct TocResult: Equatable, Sendable {
    var entries: [TocEntry]
    /// AI で章にまとめたか（false なら規則の見出しだけ）。
    var usedAI = false
    /// 今回、新しく調べたページ数。
    var analyzedPages = 0
    /// AI が使えなかった理由（あれば）。
    var error: String?
}

enum TocBuilder {
    /// 1回の AI の依頼に入れるページの数（超えたら分けて送ってつなぐ）。
    static let chunkPages = 200
    /// 各ページから送る本文の長さ。
    static let snippetChars = 200

    // MARK: 材料

    /// 文字の指紋（増えたページ・変わったページを見分ける）。今のアプリと同じ sha1 の先頭10桁。
    static func fingerprint(_ text: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(10))
    }

    /// 目次に使えるページ（文字・見出しの候補が1つでもあるページ）の材料。
    /// `layouts` は端末で読んだ文字の配置（ページの id ごと。保存された文字が無いページに使う）。
    static func inputs(of doc: StudyDocument, layouts: [String: PageTextLayout] = [:]) -> [TocPageInput] {
        var out: [TocPageInput] = []
        for (index, page) in doc.pages.enumerated() {
            let layout = layouts[page.id]
            let text = TocRules.pageText(page, layout: layout)
            let candidates = TocRules.candidates(of: page, layout: layout)
            if text.isEmpty, candidates.isEmpty { continue }
            out.append(TocPageInput(pageID: page.id, number: index + 1, text: text, candidates: candidates))
        }
        return out
    }

    /// 毎ページに出るヘッダ・フッタ（同じ見出しの候補が3ページ以上・4分の1より多いページに出る）を外す。
    static func withoutRunningHeaders(_ inputs: [TocPageInput]) -> [TocPageInput] {
        var counts: [String: Int] = [:]
        for input in inputs {
            for candidate in Set(input.candidates.map(TocRules.normalize)) {
                counts[candidate, default: 0] += 1
            }
        }
        let limit = Double(inputs.count) / 4
        func repeated(_ c: String) -> Bool {
            let n = counts[TocRules.normalize(c)] ?? 0
            return n >= 3 && Double(n) > limit
        }
        return inputs.map { input in
            var copy = input
            copy.candidates = input.candidates.filter { !repeated($0) }
            return copy
        }
    }

    /// 目次にまだ入っていない（調べる必要のある）ページがあるか。
    static func hasNewPages(_ doc: StudyDocument, layouts: [String: PageTextLayout] = [:]) -> Bool {
        let based = doc.tocBasedOn
        return inputs(of: doc, layouts: layouts).contains { based[$0.pageID] == nil }
    }

    /// これから調べるページ。作り直しなら材料のあるページ全部、そうでなければまだ調べていないページだけ。
    /// 調べるページが無ければ nil。
    static func plan(for doc: StudyDocument, layouts: [String: PageTextLayout] = [:], regenerate: Bool) -> TocPlan? {
        let based = doc.tocBasedOn
        let all = inputs(of: doc, layouts: layouts)
        let targets = regenerate ? all : all.filter { based[$0.pageID] == nil }
        guard !targets.isEmpty else { return nil }
        return TocPlan(targets: targets, title: doc.title, regenerate: regenerate)
    }

    // MARK: AI

    /// AI への依頼文（各ページの「候補の見出し + 先頭200字」）。`before` は前の分までの目次（続きを作るとき）。
    static func buildPrompt(_ pages: [TocPageInput], before: [TocEntry] = [], title: String = "") -> String {
        var lines: [String] = []
        lines.append("あなたは学習ノートの編集者です。ノート\(title.isEmpty ? "" : "「\(title)」")の各ページから"
            + "端末で拾った「見出しの候補」と「先頭の文字」を渡します。これをもとに、ノート全体の目次(章の一覧)を作ってください。")
        lines.append("- 章(level 1)と、その下の節(level 2)に分ける。細かく分けすぎず、ページ数の1/3〜1/8くらいの項目数にする。")
        lines.append("- title は短く(30字以内)。見出しの候補があればそれを整えて使い、無ければ内容から付ける。")
        lines.append("- page はその章が始まるページ番号(下の p.N の N)。小さい順に並べる。")
        lines.append("- summary は内容を1行で(40字以内)。")
        lines.append("- 毎ページ同じ文字(ヘッダ・フッタ・ページ番号)や、目次・表紙そのものは章にしない。")
        lines.append("- 本文に無いことは書かない。")
        lines.append("返事は次の形のJSONだけにしてください(前置き・説明は不要):")
        lines.append("{\"chapters\":[{\"title\":\"章の題\",\"level\":1,\"page\":1,\"summary\":\"1行の要約\"}]}")
        if !before.isEmpty {
            lines.append("\nここまでの目次(この続きのページだけを章にまとめる。重ねて書かない):")
            for entry in before.prefix(60) {
                lines.append("- \(entry.level == 2 ? "  " : "")\(entry.title)")
            }
        }
        lines.append("\nページ:")
        for page in pages {
            var line = "p.\(page.number)"
            if !page.candidates.isEmpty { line += " | 見出しの候補: \(page.candidates.joined(separator: " / "))" }
            let snippet = Self.snippet(page.text)
            if !snippet.isEmpty { line += " | 本文: \(snippet)" }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func snippet(_ text: String) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return flat.count <= snippetChars ? flat : String(flat.prefix(snippetChars))
    }

    /// AI の返事を章の一覧にする。壊れていたら nil（呼ぶ側が規則の結果にする）。
    /// `pageIDs` はページ番号 → ページの id（範囲外の項目は捨てる）。
    static func parseAI(_ raw: String, pageIDs: [Int: String]) -> [TocEntry]? {
        guard let decoded = decodeLoose(raw) else { return nil }
        var list: [Any]?
        if let array = decoded as? [Any] {
            list = array
        } else if let object = decoded as? [String: Any] {
            list = (object["chapters"] ?? object["toc"] ?? object["entries"]) as? [Any]
        }
        guard let list else { return nil }
        var out: [TocEntry] = []
        for item in list {
            guard let o = item as? [String: Any] else { continue }
            let title = describe(o["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let page = intValue(o["page"])
            guard !title.isEmpty, let page, let pageID = pageIDs[page] else { continue }
            let level = intValue(o["level"]) ?? 1
            out.append(TocEntry(
                id: "",
                title: String(title.prefix(60)),
                level: level >= 2 ? 2 : 1,
                pageID: pageID,
                summary: describe(o["summary"]).trimmingCharacters(in: .whitespacesAndNewlines),
                source: TocEntry.sourceAI
            ))
        }
        return out.isEmpty ? nil : out
    }

    private static func describe(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return ""
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return "\(value!)"
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    /// 前後に文章・コードブロックがあっても、最初の JSON（配列かオブジェクト）を取り出す。
    static func decodeLoose(_ text: String) -> Any? {
        let starts = [text.firstIndex(of: "{"), text.firstIndex(of: "[")].compactMap { $0 }.sorted()
        for start in starts {
            let close: Character = text[start] == "{" ? "}" : "]"
            guard let end = text.lastIndex(of: close), end > start else { continue }
            let slice = String(text[start...end])
            if let value = try? JSONSerialization.jsonObject(with: Data(slice.utf8), options: [.fragmentsAllowed]) {
                return value
            }
        }
        return nil
    }

    // MARK: 規則だけの目次

    static func ruleEntries(_ pages: [TocPageInput]) -> [TocEntry] {
        var out: [TocEntry] = []
        for page in withoutRunningHeaders(pages) {
            for candidate in page.candidates {
                out.append(TocEntry(
                    id: "",
                    title: String(candidate.prefix(60)),
                    level: TocRules.levelOf(candidate),
                    pageID: page.pageID,
                    source: TocEntry.sourceRule
                ))
            }
        }
        return dedupe(out)
    }

    /// 続けて同じ題・同じ水準になった項目をまとめる。
    static func dedupe(_ list: [TocEntry]) -> [TocEntry] {
        var out: [TocEntry] = []
        for entry in list {
            if let last = out.last, last.level == entry.level,
               TocRules.normalize(last.title) == TocRules.normalize(entry.title) {
                continue
            }
            out.append(entry)
        }
        return out
    }

    /// 項目に、ページ・水準・同じページの何番目かで決まる id を付ける
    /// （作り直しても同じ位置の項目は同じ id。「消した章」を覚えておくため）。
    static func assignIDs(_ list: [TocEntry]) -> [TocEntry] {
        var counts: [String: Int] = [:]
        return list.map { entry in
            let key = "\(entry.pageID):\(entry.level)"
            let n = (counts[key] ?? 0) + 1
            counts[key] = n
            var copy = entry
            copy.id = "toc-\(key):\(n)"
            return copy
        }
    }

    // MARK: 混ぜる

    /// 今の目次 `existing` に、作った項目 `generated` を混ぜる。
    /// - 本人が直した・足した項目（user）と PDF のしおり（pdf）は、作り直しでも残す。
    /// - 作り直しなら、AI・規則の古い項目は新しいものと入れ替える。そうでなければ今の項目は残して足す。
    /// - 本人が消した章（`dismissed`）と、残す項目と同じページ・同じ水準の項目は足さない。
    /// - ページが無くなった項目は外す。ページの並び → 元の並びの順に返す。
    static func merge(existing: [TocEntry], generated: [TocEntry], dismissed: Set<String>, pages: [StudyPage], regenerate: Bool) -> [TocEntry] {
        let pageIDs = Set(pages.map(\.id))
        let kept = existing.filter { pageIDs.contains($0.pageID) && ($0.isProtected || !regenerate) }
        let taken = Set(kept.map(\.id))
        let claimed = Set(kept.filter(\.isProtected).map { "\($0.pageID):\($0.level)" })
        var added: [TocEntry] = []
        for entry in generated {
            if !pageIDs.contains(entry.pageID) { continue }
            if dismissed.contains(entry.id) || taken.contains(entry.id) { continue }
            if claimed.contains("\(entry.pageID):\(entry.level)") { continue }
            added.append(entry)
        }
        return TocNav.sorted(kept + added, pages: pages)
    }

    // MARK: 実行

    /// 規則の見出しだけで項目を作る（AI を使わない）。
    static func generateWithRules(_ plan: TocPlan) -> TocGenerated {
        var generated: [TocEntry] = []
        var start = 0
        while start < plan.targets.count {
            let chunk = Array(plan.targets[start..<min(start + chunkPages, plan.targets.count)])
            generated += ruleEntries(chunk)
            start += chunkPages
        }
        return TocGenerated(entries: assignIDs(generated), usedAI: false, error: nil)
    }

    /// AI で章にまとめて項目を作る。AI が投げた（429・オフラインなど）・返事が壊れているときは、その分から規則の見出しにする。
    static func generate(_ plan: TocPlan, ask: TocAsk?) async -> TocGenerated {
        guard let ask else { return generateWithRules(plan) }
        let filtered = withoutRunningHeaders(plan.targets)
        var generated: [TocEntry] = []
        var usedAI = false
        var error: String?
        var aiOK = true
        var start = 0
        while start < filtered.count {
            let chunk = Array(filtered[start..<min(start + chunkPages, filtered.count)])
            start += chunkPages
            var parsed: [TocEntry]?
            if aiOK {
                do {
                    let tail = Self.tail(generated)
                    let raw = try await ask(buildPrompt(chunk, before: tail, title: plan.title))
                    var numbers: [Int: String] = [:]
                    for page in chunk { numbers[page.number] = page.pageID }
                    parsed = parseAI(raw, pageIDs: numbers)
                    if parsed == nil { error = "AIの返事を読み取れませんでした" }
                } catch let thrown {
                    error = "\(thrown)"
                    aiOK = false
                }
            }
            if let parsed {
                usedAI = true
                let tail = Self.tail(generated)
                generated += dedupe(tail + parsed).dropFirst(tail.count)
            } else {
                generated += ruleEntries(chunk)
            }
        }
        return TocGenerated(entries: assignIDs(generated), usedAI: usedAI, error: error)
    }

    private static func tail(_ list: [TocEntry]) -> [TocEntry] {
        list.count <= 8 ? list : Array(list.suffix(8))
    }

    /// 作った項目を、ノートの最新の内容に混ぜて書く（目次・tocMeta の basedOn・at）。混ぜた目次を返す。
    @discardableResult
    static func apply(_ generated: TocGenerated, plan: TocPlan, to doc: inout StudyDocument, now: Date = Date()) -> [TocEntry] {
        var dismissed = Set(doc.tocDismissed)
        // 作り直しで外れた項目の墓石は数えない（外れただけで、消されたのではない）。
        if !plan.regenerate { dismissed.formUnion(doc.tocTombstones) }
        let merged = merge(existing: doc.toc, generated: generated.entries, dismissed: dismissed, pages: doc.pages, regenerate: plan.regenerate)
        doc.toc = merged
        var basedOn = plan.regenerate ? [:] : doc.tocBasedOn
        for page in plan.targets {
            basedOn[page.pageID] = fingerprint("\(page.text)\n\(page.candidates.joined(separator: "|"))")
        }
        let pageIDs = Set(doc.pages.map(\.id))
        basedOn = basedOn.filter { pageIDs.contains($0.key) }
        var meta = doc.tocMeta ?? [:]
        meta["basedOn"] = .object(basedOn.mapValues { FlutterJSON.string($0) })
        meta["at"] = .string(isoString(now))
        doc.tocMeta = meta
        return merged
    }

    /// Dart の `DateTime.toIso8601String()`（端末の時刻、ミリ秒まで）に近い形。
    static func isoString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        return formatter.string(from: date)
    }

    /// 規則の見出しだけで目次を作る。調べるページが無ければ、今の目次をそのまま返す
    /// （一度も作っていないノートだけは、作った記録を残す。開くたびに作り直さず、文字が読めたら増えた分を足すため）。
    @discardableResult
    static func buildWithRules(_ doc: inout StudyDocument, layouts: [String: PageTextLayout] = [:], regenerate: Bool = false, now: Date = Date()) -> TocResult {
        guard let plan = Self.plan(for: doc, layouts: layouts, regenerate: regenerate) else {
            if doc.tocMeta == nil {
                let empty = TocPlan(targets: [], title: doc.title, regenerate: regenerate)
                let entries = apply(TocGenerated(entries: [], usedAI: false, error: nil), plan: empty, to: &doc, now: now)
                return TocResult(entries: entries)
            }
            return TocResult(entries: TocNav.sorted(doc.toc, pages: doc.pages))
        }
        let generated = generateWithRules(plan)
        let entries = apply(generated, plan: plan, to: &doc, now: now)
        return TocResult(entries: entries, usedAI: false, analyzedPages: plan.targets.count, error: nil)
    }
}
