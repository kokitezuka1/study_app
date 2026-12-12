import Foundation

// 目次（自動の章・節）の形と、読み出し・直す操作。今のアプリの models.dart の TocEntry、
// toc_service.dart の TocNav、document_controller.dart の「自動の目次」と同じ働き。
//
// 保存はノートの `toc`（[{id, title, lv, page, sum, src}]）と `tocMeta`（{basedOn, at, dismissed}）。
// どちらも StudyDocument.extra に、今のアプリと同じ形で読み書きする。

/// 目次の1項目（章か節）。
struct TocEntry: Equatable, Sendable {
    static let sourceAI = "ai"
    static let sourceRule = "rule"
    static let sourcePDF = "pdf"
    static let sourceUser = "user"

    var id: String
    var title: String
    /// 1=章、2=節（字下げして出す）。
    var level: Int
    var pageID: String
    var summary: String
    /// ai / rule / pdf / user。user（本人が直した・足した）は作り直しでも上書きしない。
    var source: String

    init(id: String, title: String, level: Int = 1, pageID: String, summary: String = "", source: String = TocEntry.sourceAI) {
        self.id = id
        self.title = title
        self.level = level
        self.pageID = pageID
        self.summary = summary
        self.source = source
    }

    var isUser: Bool { source == Self.sourceUser }

    /// 作り直しでも残す項目（本人が直した・足した、PDF のしおり）。
    var isProtected: Bool { source == Self.sourceUser || source == Self.sourcePDF }

    init?(json: FlutterJSON) {
        guard case .object(let o) = json else { return nil }
        func string(_ key: String) -> String? {
            if case .string(let value)? = o[key] { return value }
            return nil
        }
        var level = 1
        if case .number(let value)? = o["lv"] { level = min(max(Int(value), 1), 2) }
        self.init(
            id: string("id") ?? "",
            title: string("title") ?? "",
            level: level,
            pageID: string("page") ?? "",
            summary: string("sum") ?? "",
            source: string("src") ?? Self.sourceAI
        )
    }

    var json: FlutterJSON {
        var o: [String: FlutterJSON] = [
            "id": .string(id),
            "title": .string(title),
            "lv": .number(Double(level)),
            "page": .string(pageID),
            "src": .string(source),
        ]
        if !summary.isEmpty { o["sum"] = .string(summary) }
        return .object(o)
    }
}

/// 章の範囲（ページの位置は 0 から。`end` を含む）。
struct TocRange: Equatable, Sendable {
    var start: Int
    var end: Int

    /// 「p.3–5」「p.3」。
    var text: String {
        end > start ? "p.\(start + 1)–\(end + 1)" : "p.\(start + 1)"
    }
}

// MARK: - ページ・ノートの項目

extension StudyPage {
    /// 見出しの候補（今のアプリが印刷の文字の認識で拾って保存した `hd`）。無ければ nil。
    var headings: [String]? {
        get {
            guard case .array(let items)? = extra["hd"] else { return nil }
            return items.compactMap { item in
                switch item {
                case .string(let value): return value
                case .number(let value): return value == value.rounded() ? String(Int(value)) : String(value)
                default: return nil
                }
            }
        }
        set {
            if let newValue {
                extra["hd"] = .array(newValue.map { FlutterJSON.string($0) })
            } else {
                extra.removeValue(forKey: "hd")
            }
        }
    }
}

extension StudyDocument {
    /// 自動の目次（保存した並び。表示は `TocNav.sorted` でページ順にする）。
    var toc: [TocEntry] {
        get {
            guard case .array(let items)? = extra["toc"] else { return [] }
            return items.compactMap(TocEntry.init(json:))
        }
        set {
            // 空でも空の配列を書く（読み込んだ元の JSON に重ねて書き出す時に、古い目次が残らないように）。
            extra["toc"] = .array(newValue.map(\.json))
        }
    }

    /// 目次づくりの記録（{basedOn: {ページid: 指紋}, at, dismissed: [id]}）。一度も作っていなければ nil。
    var tocMeta: [String: FlutterJSON]? {
        get {
            guard case .object(let o)? = extra["tocMeta"] else { return nil }
            return o
        }
        set {
            if let newValue {
                extra["tocMeta"] = .object(newValue)
            } else {
                extra.removeValue(forKey: "tocMeta")
            }
        }
    }

    /// 目次に入れたページ（ページの id → 文字の指紋）。
    var tocBasedOn: [String: String] {
        guard case .object(let o)? = tocMeta?["basedOn"] else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in o {
            if case .string(let s) = value { result[key] = s }
        }
        return result
    }

    /// 本人が消した章の id（作り直しでも戻さない）。
    var tocDismissed: [String] {
        guard case .array(let items)? = tocMeta?["dismissed"] else { return [] }
        return items.compactMap { item in
            switch item {
            case .string(let value): return value
            case .number(let value): return String(Int(value))
            default: return nil
            }
        }
    }

    /// 他の端末で消された目次の項目の id（今のアプリの CRDT の墓石 `metaGone.toc`。あれば）。
    var tocTombstones: Set<String> {
        guard case .object(let gone)? = extra["metaGone"], case .object(let toc)? = gone["toc"] else { return [] }
        return Set(toc.keys)
    }

    fileprivate mutating func editTocMeta(_ edit: (inout [String: FlutterJSON]) -> Void) {
        var meta = tocMeta ?? [:]
        edit(&meta)
        tocMeta = meta
    }
}

// MARK: - 読み出し（いまの章・章の範囲）

enum TocNav {
    nonisolated static func pageOrder(_ pages: [StudyPage]) -> [String: Int] {
        var order: [String: Int] = [:]
        for (index, page) in pages.enumerated() where order[page.id] == nil {
            order[page.id] = index
        }
        return order
    }

    /// ページが残っている項目を、ページの並び → 保存の並びの順にしたもの。
    nonisolated static func sorted(_ toc: [TocEntry], pages: [StudyPage]) -> [TocEntry] {
        let order = pageOrder(pages)
        let indexed = toc.enumerated().compactMap { item -> (Int, Int, TocEntry)? in
            guard let page = order[item.element.pageID] else { return nil }
            return (page, item.offset, item.element)
        }
        return indexed.sorted { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }.map { $0.2 }
    }

    /// `pageIndex` ページを含む、いまの章（そのページ以前で最後に始まった項目）。無ければ nil。
    nonisolated static func current(_ toc: [TocEntry], pages: [StudyPage], pageIndex: Int) -> TocEntry? {
        let order = pageOrder(pages)
        var found: TocEntry?
        for entry in sorted(toc, pages: pages) {
            guard let page = order[entry.pageID] else { continue }
            if page <= pageIndex { found = entry } else { break }
        }
        return found
    }

    /// 整えた並び `list` の `at` 番目の範囲。同じかより上の水準の、次の項目の前まで。
    nonisolated static func range(at: Int, in list: [TocEntry], order: [String: Int], pageCount: Int) -> TocRange {
        let last = max(pageCount - 1, 0)
        let start = order[list[at].pageID] ?? 0
        var end = last
        var i = at + 1
        while i < list.count {
            if list[i].level <= list[at].level {
                let next = (order[list[i].pageID] ?? 0) - 1
                end = min(max(next, start), last)
                break
            }
            i += 1
        }
        return TocRange(start: start, end: end)
    }

    /// `entry` の章の範囲。
    nonisolated static func range(of entry: TocEntry, toc: [TocEntry], pages: [StudyPage]) -> TocRange {
        let list = sorted(toc, pages: pages)
        let order = pageOrder(pages)
        guard let at = list.firstIndex(where: { $0.id == entry.id && $0.pageID == entry.pageID }) else {
            let start = order[entry.pageID] ?? 0
            return TocRange(start: start, end: max(pages.count - 1, start))
        }
        return range(at: at, in: list, order: order, pageCount: pages.count)
    }
}

// MARK: - 目次の一覧の行（章としおり）

/// 目次の画面の1行（自動の章か、手で登録したしおりか）。
struct TocRow: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case chapter(TocEntry, TocRange)
        case bookmark(OutlineEntry)
    }

    var kind: Kind
    var pageIndex: Int

    var id: String {
        switch kind {
        case .chapter(let entry, _): "toc-\(entry.id)"
        case .bookmark(let entry): "bookmark-\(entry.id)"
        }
    }

    var title: String {
        switch kind {
        case .chapter(let entry, _): entry.title
        case .bookmark(let entry): entry.title
        }
    }

    var summary: String {
        if case .chapter(let entry, _) = kind { return entry.summary }
        return ""
    }

    var level: Int {
        if case .chapter(let entry, _) = kind { return entry.level }
        return 1
    }

    var isBookmark: Bool {
        if case .bookmark = kind { return true }
        return false
    }

    /// 右に出すページ（章は範囲、しおりはそのページ）。
    var pageText: String {
        switch kind {
        case .chapter(_, let range): range.text
        case .bookmark: "p.\(pageIndex + 1)"
        }
    }
}

enum TocRows {
    /// 自動の章（ページ順・範囲つき）。
    nonisolated static func chapters(_ doc: StudyDocument) -> [TocRow] {
        let order = TocNav.pageOrder(doc.pages)
        let list = TocNav.sorted(doc.toc, pages: doc.pages)
        return list.indices.map { at in
            let range = TocNav.range(at: at, in: list, order: order, pageCount: doc.pages.count)
            return TocRow(kind: .chapter(list[at], range), pageIndex: order[list[at].pageID] ?? 0)
        }
    }

    /// しおり（今あるページのものだけ。ページ順、同じページは登録の並び）。
    nonisolated static func bookmarks(_ doc: StudyDocument) -> [TocRow] {
        let order = TocNav.pageOrder(doc.pages)
        let rows = doc.outline.enumerated().compactMap { item -> (Int, TocRow)? in
            guard let index = order[item.element.pageID] else { return nil }
            return (item.offset, TocRow(kind: .bookmark(item.element), pageIndex: index))
        }
        return rows.sorted { a, b in
            a.1.pageIndex != b.1.pageIndex ? a.1.pageIndex < b.1.pageIndex : a.0 < b.0
        }.map { $0.1 }
    }

    /// 今のアプリの buildTocRows と同じ、章としおりをページ順に混ぜた一覧（同じページは章 → しおり）。
    nonisolated static func all(_ doc: StudyDocument) -> [TocRow] {
        let rows = chapters(doc) + bookmarks(doc)
        return rows.enumerated().sorted { a, b in
            if a.element.pageIndex != b.element.pageIndex { return a.element.pageIndex < b.element.pageIndex }
            let ka = a.element.isBookmark ? 1 : 0, kb = b.element.isBookmark ? 1 : 0
            return ka != kb ? ka < kb : a.offset < b.offset
        }.map { $0.element }
    }

    /// 題・要約に `query` を含む行（大文字・小文字は区別しない）。空なら全部。
    nonisolated static func filter(_ rows: [TocRow], query: String) -> [TocRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.title.lowercased().contains(q) || $0.summary.lowercased().contains(q) }
    }
}

// MARK: - 直す操作（document_controller.dart と同じ）

extension StudyDocument {
    /// 「消した章」として覚える数の上限。
    static let tocDismissedLimit = 500

    /// いまの章。
    func currentToc(pageIndex: Int) -> TocEntry? {
        TocNav.current(toc, pages: pages, pageIndex: pageIndex)
    }

    /// 章の名前を変える。本人が直した章になる（作り直しでも上書きしない）。空なら変えない。
    mutating func renameToc(id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = toc
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].title = trimmed
        list[index].source = TocEntry.sourceUser
        toc = list
    }

    /// 章を消す。AI・規則の章は「消した章」に記録して、作り直しでも戻さない。
    /// 戻すための（消した項目, 保存の並びでの位置）を返す。
    @discardableResult
    mutating func removeToc(id: String) -> (entry: TocEntry, index: Int)? {
        var list = toc
        guard let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = list.remove(at: index)
        toc = list
        if !entry.isUser {
            let dismissed: [FlutterJSON] = Self.addingDismissed(tocDismissed, id: entry.id).map { FlutterJSON.string($0) }
            editTocMeta { meta in meta["dismissed"] = .array(dismissed) }
        }
        return (entry, index)
    }

    /// 消した章を戻す（「消した章」の記録からも外す）。
    mutating func restoreToc(_ entry: TocEntry, at index: Int) {
        var list = toc
        guard !list.contains(where: { $0.id == entry.id }) else { return }
        list.insert(entry, at: min(max(index, 0), list.count))
        toc = list
        let dismissed = tocDismissed
        if dismissed.contains(entry.id) {
            let kept: [FlutterJSON] = dismissed.filter { $0 != entry.id }.map { FlutterJSON.string($0) }
            editTocMeta { meta in meta["dismissed"] = .array(kept) }
        }
    }

    /// `pageIndex` のページから新しい章を始める（水準はいまの章と同じ）。
    @discardableResult
    mutating func splitToc(atPage pageIndex: Int, title: String) -> TocEntry? {
        guard pages.indices.contains(pageIndex) else { return nil }
        let here = currentToc(pageIndex: pageIndex)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = TocEntry(
            id: NoteID.make(),
            title: trimmed.isEmpty ? "新しい章" : trimmed,
            level: here?.level ?? 1,
            pageID: pages[pageIndex].id,
            source: TocEntry.sourceUser
        )
        var list = toc
        list.append(entry)
        toc = list
        return entry
    }

    /// この章と、すぐ下の章（同じ水準の次の章。無ければすぐ下の項目）をまとめる。
    /// 下の章を消し、この章は本人が直した章になる。戻すための（消した項目, 位置）を返す。
    @discardableResult
    mutating func mergeTocWithNext(id: String) -> (entry: TocEntry, index: Int)? {
        let list = TocNav.sorted(toc, pages: pages)
        guard let at = list.firstIndex(where: { $0.id == id }), at + 1 < list.count else { return nil }
        let entry = list[at]
        var next = list[at + 1]
        var i = at + 1
        while i < list.count {
            if list[i].level < entry.level { break }
            if list[i].level == entry.level {
                next = list[i]
                break
            }
            i += 1
        }
        guard let removed = removeToc(id: next.id) else { return nil }
        var all = toc
        if let index = all.firstIndex(where: { $0.id == id }) {
            all[index].source = TocEntry.sourceUser
            toc = all
        }
        return removed
    }

    /// 「消した章」の記録に足す（上限つき。古いものから落とす）。
    nonisolated static func addingDismissed(_ list: [String], id: String) -> [String] {
        var out = list
        if !out.contains(id) { out.append(id) }
        return out.count > tocDismissedLimit ? Array(out.suffix(tocDismissedLimit)) : out
    }

    // MARK: しおり

    /// しおりを登録する（同じページにいくつでも。ページ順に並ぶ位置へ入れる）。今のアプリの addOutline。
    @discardableResult
    mutating func addBookmark(pageID: String, title: String) -> OutlineEntry? {
        let order = TocNav.pageOrder(pages)
        guard let page = order[pageID] else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = OutlineEntry(pageID: pageID, title: trimmed.isEmpty ? "\(page + 1)ページ" : trimmed)
        var entries = outline
        let at = entries.firstIndex { (order[$0.pageID] ?? Int.max) > page } ?? entries.count
        entries.insert(entry, at: at)
        outline = entries
        return entry
    }

    /// しおりを外す。戻すための（外した項目, 位置）を返す。
    @discardableResult
    mutating func removeBookmark(id: String) -> (entry: OutlineEntry, index: Int)? {
        var entries = outline
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = entries.remove(at: index)
        outline = entries
        return (entry, index)
    }

    /// 外したしおりを戻す。
    mutating func restoreBookmark(_ entry: OutlineEntry, at index: Int) {
        var entries = outline
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.insert(entry, at: min(max(index, 0), entries.count))
        outline = entries
    }
}
