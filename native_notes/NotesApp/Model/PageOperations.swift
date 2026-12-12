import Foundation

// ページ一覧の操作（今のアプリの page_sidebar.dart / DocumentController と同じ働き）。
//
// - 前・後ろに白紙を入れる、複製する（書き込み・付箋ごと。中の id はすべて新しくする）、並べ替える、消す
// - しおり＝ノートの `outline`（[{id, page, title}]）。今のアプリと同じ形で extra に読み書きする

/// しおり（アウトラインの1項目）。今のアプリの OutlineEntry と同じ形。
struct OutlineEntry: Equatable, Sendable {
    var id: String
    var pageID: String
    var title: String

    init(id: String = NoteID.make(), pageID: String, title: String) {
        self.id = id
        self.pageID = pageID
        self.title = title
    }

    init?(json: FlutterJSON) {
        guard case .object(let o) = json else { return nil }
        guard case .string(let page)? = o["page"] else { return nil }
        var id = ""
        if case .string(let value)? = o["id"] { id = value }
        var title = ""
        if case .string(let value)? = o["title"] { title = value }
        self.init(id: id, pageID: page, title: title)
    }

    var json: FlutterJSON {
        .object(["id": .string(id), "page": .string(pageID), "title": .string(title)])
    }
}

extension StudyDocument {
    // MARK: しおり

    /// しおりの一覧（ページ順に並んでいる）。今のアプリの `outline`。
    var outline: [OutlineEntry] {
        get {
            guard case .array(let items)? = extra["outline"] else { return [] }
            return items.compactMap(OutlineEntry.init(json:))
        }
        set {
            extra["outline"] = .array(newValue.map(\.json))
        }
    }

    func isBookmarked(pageID: String) -> Bool {
        outline.contains { $0.pageID == pageID }
    }

    /// しおりを付ける・外す。付けたら true。名前は「ページ N」（今のアプリと同じ）。
    @discardableResult
    mutating func toggleBookmark(pageID: String) -> Bool {
        var entries = outline
        if entries.contains(where: { $0.pageID == pageID }) {
            entries.removeAll { $0.pageID == pageID }
            outline = entries
            return false
        }
        guard let index = pages.firstIndex(where: { $0.id == pageID }) else { return false }
        let order = Dictionary(pages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entry = OutlineEntry(pageID: pageID, title: "ページ \(index + 1)")
        let at = entries.firstIndex { (order[$0.pageID] ?? Int.max) > index } ?? entries.count
        entries.insert(entry, at: at)
        outline = entries
        return true
    }

    /// しおりの名前を変える（空なら変えない）。
    mutating func renameBookmark(id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var entries = outline
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].title = trimmed
        outline = entries
    }

    /// 今あるページを指すしおりだけ（消したページのしおりは出さない。データには残す＝元に戻せる）。
    var visibleOutline: [OutlineEntry] {
        let ids = Set(pages.map(\.id))
        return outline.filter { ids.contains($0.pageID) }
    }

    // MARK: ページを増やす・並べ替える・消す

    /// 白紙のページを `index` の位置に入れる。大きさは、となりのページ（無ければA4縦）に合わせる。
    @discardableResult
    mutating func insertBlankPage(at index: Int) -> StudyPage {
        let at = min(max(index, 0), pages.count)
        let neighbor = at > 0 ? pages[at - 1] : pages.first
        var page = StudyPage.blank()
        if let neighbor, neighbor.imageWidth > 0, neighbor.imageHeight > 0 {
            page.imageWidth = neighbor.imageWidth
            page.imageHeight = neighbor.imageHeight
        }
        pages.insert(page, at: at)
        return page
    }

    /// `index` のページを、書き込み・付箋ごと複製して直後に入れる。複製したページを返す。
    @discardableResult
    mutating func duplicatePage(at index: Int) -> StudyPage? {
        guard pages.indices.contains(index), let copy = Self.copyWithNewIDs(pages[index]) else { return nil }
        pages.insert(copy, at: index + 1)
        return copy
    }

    /// ページを `from` から `to`（動かした後の位置）へ動かす。
    mutating func movePage(from: Int, to: Int) {
        guard pages.indices.contains(from) else { return }
        let page = pages.remove(at: from)
        pages.insert(page, at: min(max(to, 0), pages.count))
    }

    /// ページを消す。最後の1ページは消さない（消したら true）。
    @discardableResult
    mutating func removePages(ids: Set<String>) -> Int {
        let keep = pages.filter { !ids.contains($0.id) }
        guard !keep.isEmpty else { return 0 }
        let removed = pages.count - keep.count
        pages = keep
        return removed
    }

    /// ページを、中の id（線・画像・付箋・テキスト・まだ知らない項目まで）をすべて新しくして写す。
    /// 今のアプリの `_withNewIds` と同じく、どの深さでも "id" という名前の値を新しくする。
    static func copyWithNewIDs(_ page: StudyPage) -> StudyPage? {
        guard let data = try? NoteJSON.encoder().encode(page),
              let json = try? NoteJSON.decoder().decode(FlutterJSON.self, from: data)
        else { return nil }
        let renewed = renewIDs(json)
        guard let out = try? NoteJSON.encoder().encode(renewed) else { return nil }
        return try? NoteJSON.decoder().decode(StudyPage.self, from: out)
    }

    private static func renewIDs(_ value: FlutterJSON) -> FlutterJSON {
        switch value {
        case .object(let o):
            var result: [String: FlutterJSON] = [:]
            for (key, item) in o {
                result[key] = key == "id" ? .string(NoteID.make()) : renewIDs(item)
            }
            return .object(result)
        case .array(let items):
            return .array(items.map(renewIDs))
        default:
            return value
        }
    }
}

/// ページの表示の番号（「3 / 12」など）。
enum PageNumberText {
    static func of(_ index: Int, total: Int) -> String {
        "\(index + 1) / \(total)"
    }
}
