import Foundation

private typealias Std = SecretaryStandardActions
private typealias Sup = SecretaryActionSupport

// 速く探すための、読むだけの命令。
//
// - activity_log: アプリの動きの記録を文字で読む（Activity/）。「今日書いたページは？」も、これ1回で答えが出る。
// - notes_search: 今までと同じ引数・同じ結果。探すのを裏で行い、`image` で当たったページの絵も1回で受け取れる。
// - read_many: 読むだけの命令をいくつか、1往復でまとめて行う。
//
// どれもノートの読み込みと数える所はメインの外で行う（書いている画面を止めない）。
enum SecretaryLookupActions {
    static let maxSteps = 8
    /// 秘書の側は、長い結果を途中で切る（12/28 に見た所では 3000 字ほど）。その中に収まる長さを既定にする。
    static let defaultChars = 2400

    private static let imageNote = "絵は1枚だけ"

    static var definitions: [SecretaryActionDefinition] {
        [
            SecretaryActionDefinition(
                name: "activity_log",
                description: "アプリの動きの記録を文字で読む（いつ・どのノートの何ページ目で・開いた／見た／書いた／消した／蛍光ペン／付箋／文字／カード／命令。"
                    + "本人とDuetを分けて出す。中身の文は入らない）。省略なら今日の分をページごとに新しい順。「今日書いたページ」もこれで分かる。"
                    + "記録を始める前の日は、残っている線の時刻から「書いた」だけが分かる",
                args: [
                    "from": .string("いつから（YYYY-MM-DD か、時刻つきの ISO。既定は今日の0時）"),
                    "to": .string("いつまで（YYYY-MM-DD ならその日の終わりまで。既定は今）"),
                    "note": .string("このノートだけ（id か、題の一部）"),
                    "kinds": .array("この種類だけ（\(ActivityKind.allCases.map(\.rawValue).joined(separator: "・"))）"),
                    "by": .string("誰の動きか（省略なら全部。me=本人、duet=Duet、ai=アプリの中のAI）", values: ActivityAuthor.allCases.map(\.rawValue)),
                    "form": .string("まとめ方（pages=ページごと・既定、timeline=起きた順、days=日ごと）", values: ActivityReport.Form.allCases.map(\.rawValue)),
                    "limit": .integer("最大の行数（既定30、最大500）"),
                    "maxChars": .integer("文字の長さの上限（既定2000、最大50000）"),
                    "image": .boolean("trueなら、いちばん新しく書いたページの絵も付ける"),
                ], readOnly: true, needsDevice: true),
            SecretaryActionDefinition(
                name: "notes_search",
                description: "ノートの中の文字を全部のノートから探す（題・テキストボックス・手書きの読み取り・抽出文字。ノートとページと前後の文を返す）",
                args: [
                    "query": .string("探す語", required: true),
                    "folder": .string("このフォルダ（とその下）のノートだけ"),
                    "subject": .string("この教科のノートだけ"),
                    "trashed": .boolean("trueならゴミ箱のノートだけ（既定はゴミ箱以外）"),
                    "limit": .integer("最大件数（ページの数。既定30、最大200）"),
                    "image": .boolean("trueなら、いちばん多く当たったページの絵も付ける"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "read_many",
                description: "読むだけの命令をいくつか、1往復でまとめて行う（続けて何度も頼むより速い）。失敗した手順があっても、ほかの結果は返る",
                args: [
                    "steps": .array("手順の配列（[{action, args}]。\(maxSteps)個まで。読むだけの命令だけ。\(imageNote)）", required: true),
                    "maxChars": .integer("結果全体の文字の長さの上限（手順の数で分ける。既定\(defaultChars)、最大50000）"),
                ], readOnly: true, needsDevice: true),
        ]
    }

    /// ほかの命令がそろった表に足す（notes_search は置き換える）。
    @MainActor
    static func install(into registry: inout SecretaryActionRegistry, log: ActivityLog = .shared) {
        let base = registry
        registry.add(definitions, [
            "activity_log": { c, a in try activityPlan(c, a, log: log, registry: base) },
            "notes_search": { c, a in try searchPlan(c, a, registry: base) },
        ])
        let inner = registry
        registry.add([], ["read_many": { c, a in try manyPlan(c, a, registry: inner) }])
    }

    // MARK: 動きの記録

    /// 「いつから・いつまで」。日付だけなら、日本時間のその日の始まり・終わり。
    static func period(_ a: SecretaryObject, now: Date) throws -> (from: Date, to: Date) {
        func read(_ key: String, endOfDay: Bool) throws -> Date? {
            guard let text = Sup.trimmed(a, key), !text.isEmpty else { return nil }
            if text.count == 10 {
                guard let start = SecretaryTime.parseString(try Sup.checkDate(text) + "T00:00:00+09:00") else {
                    throw SecretaryActionError("日付は YYYY-MM-DD の形にしてください: \(text)")
                }
                return endOfDay ? start.addingTimeInterval(24 * 3600) : start
            }
            guard let date = SecretaryTime.parseString(text) else {
                throw SecretaryActionError("\(key) は YYYY-MM-DD か、時刻つきの ISO にしてください: \(text)")
            }
            return date
        }
        let to = try read("to", endOfDay: true) ?? now.addingTimeInterval(1)
        let today = SecretaryTime.parseString(SecretaryTime.jstDate(min(now, to.addingTimeInterval(-1))) + "T00:00:00+09:00") ?? now
        let from = try read("from", endOfDay: false) ?? today
        guard from < to else { throw SecretaryActionError("from が to より後になっています") }
        return (from, to)
    }

    @MainActor
    private static func activityPlan(_ c: SecretaryActionContext, _ a: SecretaryObject, log: ActivityLog,
                                     registry: SecretaryActionRegistry) throws -> SecretaryActionPlan {
        let (from, to) = try period(a, now: c.now)
        var report = ActivityReport(from: from, to: to)
        report.form = a.secString("form").flatMap(ActivityReport.Form.init) ?? .pages
        report.note = Sup.trimmed(a, "note") ?? ""
        report.author = a.secString("by").flatMap(ActivityAuthor.init)
        let names = Sup.strings(a["kinds"])
        if !names.isEmpty {
            report.kinds = Set(try names.map { name in
                guard let kind = ActivityKind(rawValue: name) else { throw SecretaryActionError("kinds に知らない種類があります: \(name)") }
                return kind
            })
        }
        report.limit = min(max(a.secInt("limit") ?? 30, 1), 500)
        report.maxChars = min(max(a.secInt("maxChars") ?? 2000, 200), 50_000)
        let query = report
        return SecretaryActionPlan {
            let documents = await c.repo.allNotesInBackground()
            let slice = await log.read(from: from, to: to)
            let locked = Set(documents.map(\.id).filter { c.center?.isLocked($0) ?? false })
            let result = await Task.detached(priority: .userInitiated) {
                let ink = InkClock.entries(in: documents, from: from, to: to)
                return query.make(ActivityReport.combined(log: slice.entries, ink: ink),
                                  places: ActivityReport.places(documents), locked: locked)
            }.value
            var data: SecretaryObject = [
                "text": .string(result.text), "from": .string(SecretaryTime.jstISO(from)), "to": .string(SecretaryTime.jstISO(to)),
                "rows": .number(Double(result.rows)),
            ]
            if result.shown < result.rows { data["truncated"] = true }
            var summary = result.summary
            if slice.since.map({ $0 > from }) ?? true {
                let start = slice.since.map { "記録は \(ActivityReport.day($0)) \(SecretaryTime.jstHM($0)) から" } ?? "記録はまだありません"
                data["note"] = .string("\(start)。それより前は、残っている線の時刻から分かった「書いた」だけ")
            }
            if let latest = result.latest {
                data["latest"] = ["note": .string(latest.note), "page": .string(latest.page), "index": .number(Double(latest.number)),
                                  "at": .string(SecretaryTime.jstISO(latest.end))]
                if a.secBool("image") ?? false {
                    await attachImage(c, note: latest.note, page: latest.page, registry: registry, data: &data, summary: &summary)
                }
            }
            return SecretaryActionOutcome(summary, data: data)
        }
    }

    /// page_image と同じ絵を、この結果にも付ける（受け取る側は `data.image` を見る）。描けなくても、読んだ結果は返す。
    @MainActor
    private static func attachImage(_ c: SecretaryActionContext, note: String, page: String, registry: SecretaryActionRegistry,
                                    data: inout SecretaryObject, summary: inout String) async {
        guard !page.isEmpty, let handler = registry.handlers["page_image"] else { return }
        do {
            let outcome = try await handler(c, ["note": .string(note), "page": .string(page)]).run()
            data["image"] = outcome.data?["image"]
        } catch {
            summary += "（絵は付けられませんでした: \((error as? SecretaryActionError)?.message ?? "エラー")）"
        }
    }

    // MARK: 文字を探す

    struct Hit: Sendable {
        var document: Int
        var hits: [NoteSearchHit]
        var title: Bool
        var score: Int
    }

    /// 全部のノートから探す（裏で呼ぶ）。当たりうるページだけを、画面の検索と同じ仕組みで数える。
    nonisolated static func find(_ query: String, in documents: [StudyDocument]) -> [Hit] {
        let target = SearchText.normalize(query)
        let filter = QuickTextFilter(target)
        var out: [Hit] = []
        for (i, doc) in documents.enumerated() {
            let pages = doc.pages.indices.filter { filter.mayContain(doc.pages[$0]) }
            let hits = pages.flatMap { NoteSearch.search(query, pages: doc.pages, layouts: [:], onlyPage: $0) }
            let title = SearchText.normalize(doc.title).contains(target)
            guard title || !hits.isEmpty else { continue }
            out.append(Hit(document: i, hits: hits, title: title, score: hits.reduce(0) { $0 + $1.count } + (title ? 1000 : 0)))
        }
        return out.sorted {
            $0.score != $1.score ? $0.score > $1.score : documents[$0.document].updatedAt > documents[$1.document].updatedAt
        }
    }

    @MainActor
    private static func searchPlan(_ c: SecretaryActionContext, _ a: SecretaryObject, registry: SecretaryActionRegistry) throws -> SecretaryActionPlan {
        let query = (a.secString("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if SearchText.normalize(query).isEmpty { throw SecretaryActionError("探す語が空です") }
        let folder = Std.cleanFolder(a.secString("folder"))
        let subject = a.secString("subject")
        let trashed = a.secBool("trashed") ?? false
        let limit = min(max(a.secInt("limit") ?? 30, 1), 200)
        return SecretaryActionPlan {
            let documents = await c.repo.allNotesInBackground().filter { d in
                (d.secretaryTrashedAt != nil) == trashed && (folder.isEmpty || Std.isWithin(d.group, folder)) && (subject == nil || d.subject == subject)
            }
            let found = await Task.detached(priority: .userInitiated) { find(query, in: documents) }.value
            var results: [SecretaryJSON] = [], titles: [SecretaryJSON] = []
            for hit in found {
                let d = documents[hit.document]
                if hit.title { titles.append(["note": .string(d.id), "title": .string(d.title), "folder": .string(d.group)]) }
                for h in hit.hits where results.count < limit {
                    results.append([
                        "note": .string(d.id), "title": .string(d.title), "page": .number(Double(h.pageIndex + 1)),
                        "pageId": .string(h.pageID), "snippet": .string(h.snippet), "count": .number(Double(h.count)),
                    ])
                }
            }
            let total = found.reduce(0) { $0 + $1.hits.count }
            var data: SecretaryObject = ["query": .string(query), "results": .array(results), "titleMatches": .array(titles),
                                         "notes": .number(Double(found.count)), "total": .number(Double(total))]
            var summary = "「\(query)」: ノート \(found.count) 冊・\(total) ページ"
            if a.secBool("image") ?? false {
                // いちばん多く当たったページ（同じ数なら、上に出ているもの）。
                var best: (note: StudyDocument, hit: NoteSearchHit)?
                for f in found { for h in f.hits where h.count > (best?.hit.count ?? 0) { best = (documents[f.document], h) } }
                if let best {
                    await attachImage(c, note: best.note.id, page: best.hit.pageID, registry: registry, data: &data, summary: &summary)
                    if data["image"] != nil { summary += "。絵は「\(best.note.title)」の \(best.hit.pageIndex + 1) ページ目" }
                }
            }
            return SecretaryActionOutcome(summary, data: data)
        }
    }

    // MARK: まとめて読む

    /// まとめて読む中に入れられない命令（画面を動かす・声を出すもの）。
    private static let notInside: Set<String> = ["read_many", "open", "explain_play", "explain_control", "sync_now"]

    @MainActor
    private static func manyPlan(_ c: SecretaryActionContext, _ a: SecretaryObject, registry: SecretaryActionRegistry) throws -> SecretaryActionPlan {
        let raw = a["steps"]?.array ?? []
        if raw.isEmpty { throw SecretaryActionError("手順がありません") }
        if raw.count > maxSteps { throw SecretaryActionError("手順は \(maxSteps) 個までです（\(raw.count) 個）") }
        let steps = try raw.enumerated().map { i, item -> (definition: SecretaryActionDefinition, handler: SecretaryActionHandler, args: SecretaryObject) in
            let name = item["action"]?.string ?? ""
            guard let def = registry.definition(name), let handler = registry.handlers[name] else {
                throw SecretaryActionError("手順 \(i + 1): 知らない命令です: \(name)")
            }
            guard def.readOnly, !notInside.contains(name) else {
                throw SecretaryActionError("手順 \(i + 1): \(name) は、まとめて読む中には入れられません")
            }
            return (def, handler, item["args"]?.object ?? [:])
        }
        let budget = min(max(a.secInt("maxChars") ?? defaultChars, 400), 50_000) / steps.count
        return SecretaryActionPlan {
            var rows: [SecretaryJSON] = []
            var image: SecretaryJSON?
            var failed = 0
            for (i, step) in steps.enumerated() {
                var row: SecretaryObject = ["step": .number(Double(i + 1)), "action": .string(step.definition.name)]
                do {
                    try step.definition.validate(step.args)
                    if image != nil, step.definition.name == "page_image" || step.args.secBool("image") == true {
                        throw SecretaryActionError("絵は1回に1枚だけです")
                    }
                    let outcome = try await step.handler(c, step.args).run()
                    row["summary"] = .string(outcome.summary)
                    if var data = outcome.data {
                        if let one = data.removeValue(forKey: "image") { image = one }
                        row["data"] = clip(data, budget)
                    }
                } catch {
                    failed += 1
                    row["error"] = .string((error as? SecretaryActionError)?.message ?? "エラーが起きました")
                }
                rows.append(.object(row))
            }
            var data: SecretaryObject = ["steps": .array(rows)]
            data["image"] = image
            return SecretaryActionOutcome("\(steps.count) 個の命令を読みました" + (failed > 0 ? "（\(failed) 個は失敗）" : ""), data: data)
        }
    }

    /// 長すぎる中身は、文字にして途中までにする。
    static func clip(_ data: SecretaryObject, _ limit: Int) -> SecretaryJSON {
        let json = SecretaryJSON.object(data)
        let text = String(decoding: json.canonicalData, as: UTF8.self)
        return text.count <= limit ? json : .string(String(text.prefix(limit)) + "…（続きは、この命令だけで読んでください）")
    }
}

/// 「このページに探す語がありうるか」を速く見る（全部のページの文字を1文字ずつそろえると、本が多い時に1秒近くかかるため）。
/// 無いと言い切れる時だけ false。濁点が分かれた文字などの難しい形は true にして、本当の検索に任せる。
struct QuickTextFilter: Sendable {
    private let needle: [UInt8]
    /// 大文字・小文字のある、英字以外の文字（é など）を含む語は、そのまま本当の検索に任せる。
    private let plain: Bool

    init(_ normalized: String) {
        needle = Array(normalized.utf8)
        plain = normalized.unicodeScalars.allSatisfy { ($0.isASCII || $0.value >= 0x2E80) && $0.properties.canonicalCombiningClass == .notReordered }
    }

    func mayContain(_ page: StudyPage) -> Bool {
        guard plain, !needle.isEmpty else { return true }
        var texts = [page.extractedText ?? "", page.handwrittenText ?? ""]
        texts += page.textNotes.map(\.text)
        // 画面の検索は全部を改行でつないで探すので、語が2つの文にまたがることはない（改行は語に入らない）。
        return texts.contains { mayContain($0) }
    }

    func mayContain(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var folded: [UInt8] = []
        folded.reserveCapacity(text.utf8.count)
        var hard = false
        var copy = text
        copy.withUTF8 { b in
            var i = 0
            while i < b.count {
                let x = b[i]
                if x < 0x80 {
                    if x >= 0x41, x <= 0x5A { folded.append(x + 0x20) } else if x != 0x20, x != 0x09 { folded.append(x) }
                    i += 1
                } else if x == 0xE3, i + 2 < b.count, b[i + 1] == 0x80, b[i + 2] == 0x80 {
                    i += 3 // 全角の空白
                } else if x == 0xE3, i + 2 < b.count, b[i + 1] == 0x82, b[i + 2] == 0x99 || b[i + 2] == 0x9A {
                    hard = true // 分かれた濁点・半濁点
                    return
                } else if x == 0xEF, i + 2 < b.count, b[i + 1] == 0xBC || b[i + 1] == 0xBD {
                    // 全角の英数字・記号（U+FF01〜U+FF5E）を半角に。
                    let value = 0xF000 | (UInt32(b[i + 1] & 0x3F) << 6) | UInt32(b[i + 2] & 0x3F)
                    if value >= 0xFF01, value <= 0xFF5E {
                        let half = UInt8(value - 0xFEE0)
                        folded.append(half >= 0x41 && half <= 0x5A ? half + 0x20 : half)
                    } else {
                        folded.append(contentsOf: b[i..<(i + 3)])
                    }
                    i += 3
                } else {
                    folded.append(x)
                    i += 1
                }
            }
        }
        return hard || Self.contains(folded, needle)
    }

    private static func contains(_ text: [UInt8], _ needle: [UInt8]) -> Bool {
        guard text.count >= needle.count else { return false }
        return text.withUnsafeBufferPointer { t in
            needle.withUnsafeBufferPointer { n in
                let first = n[0], last = t.count - n.count
                var i = 0
                while i <= last {
                    if t[i] == first {
                        var j = 1
                        while j < n.count, t[i + j] == n[j] { j += 1 }
                        if j == n.count { return true }
                    }
                    i += 1
                }
                return false
            }
        }
    }
}
