import Foundation

// アプリ全体の検索（今のアプリの screens/search_screen.dart）の、画面に依らない部分。
//
// - ノートの題名・教科・フォルダ・しおりの題、ページの文字（今のアプリが読み取った `txt`・手書きの
//   `handwrittenText`・テキストボックス、それにこの端末で読み取った文字）、単語帳のカードを探す。
// - 文字のそろえ方はノート内検索と同じ `SearchText.normalize`（全角・半角、大文字・小文字、空白の違いを見ない）。
// - 並べ方: 今のアプリと同じく、ノートごとに「題名・教科の一致」を先に、続けてページ順。
//   ノートの順は、題名が一致したノート → 教科・フォルダ・しおりが一致したノート → 本文だけのノートの順で、
//   同じ段の中は今のアプリの一覧と同じ「新しく更新された順」。

// MARK: - 探す対象（裏のキューで作る・Sendable）

/// しおり1つ。
struct SearchableBookmark: Equatable, Sendable {
    var pageIndex: Int
    var title: String
}

/// 文字のある1ページ。
struct SearchablePage: Equatable, Sendable {
    var index: Int
    var id: String
    /// 探す文字（そのまま。見せる切り出しに使う）。
    var text: String
    /// `SearchText.normalize(text)`。
    var normalized: String
}

/// ノート1冊ぶんの、探す対象。
struct SearchableNote: Equatable, Sendable {
    var id: String
    var title: String
    var subject: String
    var group: String
    var updatedAt: Date
    var pageCount: Int
    var bookmarks: [SearchableBookmark]
    /// 文字のあるページだけ。
    var pages: [SearchablePage]

    /// 今のアプリのごみ箱（`trashed`）に入っているノートか。
    nonisolated static func isTrashed(_ document: StudyDocument) -> Bool {
        if case .string? = document.extra["trashed"] { return true }
        return false
    }

    /// ページで探す文字。端末で読み取った文字・今のアプリの `txt`・手書き・テキストボックスの順（Dart の _pageText と同じ順）。
    nonisolated static func pageText(_ page: StudyPage, recognized: String?) -> String {
        var parts: [String] = [recognized ?? "", page.extractedText ?? "", page.handwrittenText ?? ""]
        parts += page.textNotes.map(\.text)
        return parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
    }

    /// `recognized`: ページの id → この端末で読み取った文字（あれば）。
    nonisolated static func make(_ document: StudyDocument, recognized: [String: String] = [:]) -> SearchableNote {
        var pages: [SearchablePage] = []
        var indexOfPage: [String: Int] = [:]
        for (i, page) in document.pages.enumerated() {
            indexOfPage[page.id] = indexOfPage[page.id] ?? i
            let text = pageText(page, recognized: recognized[page.id])
            guard !text.isEmpty else { continue }
            pages.append(SearchablePage(index: i, id: page.id, text: text, normalized: SearchText.normalize(text)))
        }
        let bookmarks = document.outline.compactMap { entry -> SearchableBookmark? in
            guard let index = indexOfPage[entry.pageID], !entry.title.isEmpty else { return nil }
            return SearchableBookmark(pageIndex: index, title: entry.title)
        }
        return SearchableNote(
            id: document.id,
            title: document.title,
            subject: document.subject,
            group: document.group,
            updatedAt: document.updatedAt,
            pageCount: document.pages.count,
            bookmarks: bookmarks,
            pages: pages
        )
    }
}

/// 単語帳のカード1枚ぶんの、探す対象。
struct SearchableCard: Equatable, Sendable {
    var deckID: String
    var deckTitle: String
    var cardID: String
    var front: String
    var answer: String
    /// ポイント・訳・選択肢（見せないが探す）。
    var detail: String
    /// 束の中の並び（本の順）。
    var order: Int

    init(deckID: String, deckTitle: String, cardID: String, front: String, answer: String, detail: String = "", order: Int = 0) {
        self.deckID = deckID
        self.deckTitle = deckTitle
        self.cardID = cardID
        self.front = front
        self.answer = answer
        self.detail = detail
        self.order = order
    }

    init(deck: DeckInfo, card: Flashcard, order: Int) {
        let detail = ([card.point, card.ja] + card.choices).filter { !$0.isEmpty }.joined(separator: "\n")
        self.init(deckID: deck.id, deckTitle: deck.title, cardID: card.id, front: card.front, answer: card.answer, detail: detail, order: order)
    }
}

// MARK: - 結果

enum GlobalSearchScope: Int, CaseIterable, Sendable {
    /// すべて。
    case all
    /// 題名・教科・フォルダ・しおり。
    case titles
    /// ページの文字。
    case pages
    /// 単語帳。
    case cards

    var title: String {
        switch self {
        case .all: "すべて"
        case .titles: "題名"
        case .pages: "本文"
        case .cards: "単語帳"
        }
    }

    var includesTitles: Bool { self == .all || self == .titles }
    var includesPages: Bool { self == .all || self == .pages }
    var includesCards: Bool { self == .all || self == .cards }
}

/// 一致したページ1つ。
struct GlobalPageMatch: Equatable, Sendable {
    var pageIndex: Int
    var pageID: String
    /// 最初に当たった所の前後（今のアプリと同じく前20字・後ろ40字、空白は1つに）。
    var snippet: String
    /// このページで何か所当たったか。
    var count: Int
}

/// 一致したノート1冊。
struct GlobalNoteResult: Equatable, Sendable {
    enum Tier: Int, Comparable, Sendable {
        /// 題名が検索語で始まる（または同じ）。
        case titlePrefix = 0
        /// 題名に含む。
        case title = 1
        /// 教科・フォルダ・しおり。
        case meta = 2
        /// 本文だけ。
        case body = 3

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var noteID: String
    var title: String
    var subject: String
    var group: String
    var updatedAt: Date
    var tier: Tier
    var titleMatched: Bool
    var subjectMatched: Bool
    var groupMatched: Bool
    var bookmarks: [SearchableBookmark]
    var pages: [GlobalPageMatch]

    /// 本文で当たった数（全ページの合計）。
    var bodyCount: Int { pages.reduce(0) { $0 + $1.count } }
    /// 題名・教科・フォルダ・しおりのどれかで当たったか。
    var metaMatched: Bool { titleMatched || subjectMatched || groupMatched || !bookmarks.isEmpty }
    /// ノートの行をタップした時に開くページ。題名・教科で当たったら1ページ目（今のアプリと同じ）、本文だけなら最初に当たったページ。
    var openPageIndex: Int {
        if titleMatched || subjectMatched || groupMatched { return 0 }
        return bookmarks.first?.pageIndex ?? pages.first?.pageIndex ?? 0
    }
}

/// 一致したカード1枚。
struct GlobalCardResult: Equatable, Sendable {
    enum Tier: Int, Comparable, Sendable {
        case exact = 0
        case prefix = 1
        case front = 2
        case other = 3

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var deckID: String
    var deckTitle: String
    var cardID: String
    var front: String
    var answer: String
    var tier: Tier
}

struct GlobalSearchResults: Equatable, Sendable {
    var query: String
    var scope: GlobalSearchScope
    var notes: [GlobalNoteResult]
    var cards: [GlobalCardResult]
    /// 見せるのを打ち切ったカードの数。
    var omittedCards: Int

    static let empty = GlobalSearchResults(query: "", scope: .all, notes: [], cards: [], omittedCards: 0)

    var isEmpty: Bool { notes.isEmpty && cards.isEmpty }
    var pageMatchCount: Int { notes.reduce(0) { $0 + $1.pages.count } }
}

// MARK: - 探し方

enum GlobalSearchEngine {
    /// カードを見せる上限（多すぎると表が重い）。
    static let cardLimit = 200

    nonisolated static func search(
        _ rawQuery: String,
        scope: GlobalSearchScope,
        notes: [SearchableNote],
        cards: [SearchableCard]
    ) -> GlobalSearchResults {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = SearchText.normalize(query)
        guard !target.isEmpty else { return GlobalSearchResults(query: query, scope: scope, notes: [], cards: [], omittedCards: 0) }

        var noteResults: [GlobalNoteResult] = []
        if scope.includesTitles || scope.includesPages {
            for note in notes {
                if let result = match(note, target: target, query: query, scope: scope) {
                    noteResults.append(result)
                }
            }
            noteResults.sort { a, b in
                if a.tier != b.tier { return a.tier < b.tier }
                if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
                return a.noteID < b.noteID
            }
        }

        var cardResults: [GlobalCardResult] = []
        if scope.includesCards {
            // 同じ段の中は渡された順（束の順・本の順）のまま。sort は安定でないので、元の番号で比べる。
            var numbered: [(offset: Int, result: GlobalCardResult)] = []
            for (offset, card) in cards.enumerated() {
                if let result = match(card, target: target) { numbered.append((offset, result)) }
            }
            numbered.sort { a, b in
                if a.result.tier != b.result.tier { return a.result.tier < b.result.tier }
                return a.offset < b.offset
            }
            cardResults = numbered.map(\.result)
        }
        let omitted = max(0, cardResults.count - cardLimit)
        if omitted > 0 { cardResults.removeLast(omitted) }
        return GlobalSearchResults(query: query, scope: scope, notes: noteResults, cards: cardResults, omittedCards: omitted)
    }

    nonisolated static func match(_ note: SearchableNote, target: String, query: String, scope: GlobalSearchScope) -> GlobalNoteResult? {
        var titleMatched = false, subjectMatched = false, groupMatched = false
        var bookmarks: [SearchableBookmark] = []
        var titlePrefix = false
        if scope.includesTitles {
            let title = SearchText.normalize(note.title)
            titleMatched = title.contains(target)
            titlePrefix = titleMatched && title.hasPrefix(target)
            subjectMatched = SearchText.normalize(note.subject).contains(target)
            groupMatched = SearchText.normalize(note.group).contains(target)
            bookmarks = note.bookmarks.filter { SearchText.normalize($0.title).contains(target) }
        }
        var pages: [GlobalPageMatch] = []
        if scope.includesPages {
            for page in note.pages {
                let count = occurrences(of: target, in: page.normalized)
                guard count > 0 else { continue }
                pages.append(GlobalPageMatch(pageIndex: page.index, pageID: page.id, snippet: snippet(page.text, query: query), count: count))
            }
        }
        guard titleMatched || subjectMatched || groupMatched || !bookmarks.isEmpty || !pages.isEmpty else { return nil }
        let tier: GlobalNoteResult.Tier =
            titlePrefix ? .titlePrefix :
            titleMatched ? .title :
            (subjectMatched || groupMatched || !bookmarks.isEmpty) ? .meta : .body
        return GlobalNoteResult(
            noteID: note.id,
            title: note.title,
            subject: note.subject,
            group: note.group,
            updatedAt: note.updatedAt,
            tier: tier,
            titleMatched: titleMatched,
            subjectMatched: subjectMatched,
            groupMatched: groupMatched,
            bookmarks: bookmarks,
            pages: pages
        )
    }

    nonisolated static func match(_ card: SearchableCard, target: String) -> GlobalCardResult? {
        let front = SearchText.normalize(card.front)
        let tier: GlobalCardResult.Tier
        if front == target {
            tier = .exact
        } else if front.hasPrefix(target) {
            tier = .prefix
        } else if front.contains(target) {
            tier = .front
        } else if SearchText.normalize(card.answer).contains(target) || SearchText.normalize(card.detail).contains(target) {
            tier = .other
        } else {
            return nil
        }
        return GlobalCardResult(deckID: card.deckID, deckTitle: card.deckTitle, cardID: card.cardID, front: card.front, answer: card.answer, tier: tier)
    }

    // MARK: 一致の位置と切り出し

    /// 重ならずに何か所あるか（どちらもそろえた後の文字）。
    nonisolated static func occurrences(of target: String, in text: String) -> Int {
        guard !target.isEmpty else { return 0 }
        var count = 0
        var start = text.startIndex
        while start < text.endIndex, let found = text.range(of: target, options: .literal, range: start..<text.endIndex) {
            count += 1
            start = found.upperBound
        }
        return count
    }

    /// `text` の中で `query` に当たる所（元の文字列の文字＝書記素の番号の範囲）。そろえ方は `SearchText.normalize`。
    nonisolated static func characterMatches(_ query: String, in text: String) -> [Range<Int>] {
        let target = Array(SearchText.normalize(query))
        guard !target.isEmpty else { return [] }
        var owner: [Int] = []
        var normalized: [Character] = []
        for (i, character) in text.enumerated() {
            for ch in SearchText.normalize(String(character)) {
                owner.append(i)
                normalized.append(ch)
            }
        }
        var result: [Range<Int>] = []
        var from = 0
        while let at = PageTextLayout.index(of: target, in: normalized, from: from) {
            result.append(owner[at]..<(owner[at + target.count - 1] + 1))
            from = at + target.count
        }
        return result
    }

    /// 当たった所の NSRange（UTF-16。太字にする用）。
    nonisolated static func highlightRanges(_ query: String, in text: String) -> [NSRange] {
        let matches = characterMatches(query, in: text)
        guard !matches.isEmpty else { return [] }
        var offsets: [Int] = [0]
        offsets.reserveCapacity(text.count + 1)
        for character in text { offsets.append(offsets[offsets.count - 1] + character.utf16.count) }
        return matches.map { NSRange(location: offsets[$0.lowerBound], length: offsets[$0.upperBound] - offsets[$0.lowerBound]) }
    }

    /// 最初に当たった所の前後を切り出す（今のアプリの _makeSnippet と同じ: 前20字・後ろ40字、空白・改行は1つの空白に、切った側に「…」）。
    nonisolated static func snippet(_ text: String, query: String, before: Int = 20, after: Int = 40) -> String {
        guard let first = characterMatches(query, in: text).first else {
            return NoteSearch.snippet(text, ratio: 0)
        }
        let chars = Array(text)
        let start = min(max(first.lowerBound - before, 0), chars.count)
        let end = min(max(first.upperBound + after, 0), chars.count)
        let body = collapseWhitespace(String(chars[start..<end]))
        return (start > 0 ? "…" : "") + body + (end < chars.count ? "…" : "")
    }

    /// 続く空白・改行を1つの空白にする（Dart の replaceAll(RegExp(r'\s+'), ' ') と同じ）。
    nonisolated static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        var inSpace = false
        for character in text {
            if character.isWhitespace {
                if !inSpace { result.append(" ") }
                inSpace = true
            } else {
                result.append(character)
                inSpace = false
            }
        }
        return result
    }
}

// MARK: - 最近の検索

/// 最近の検索（新しい順・10件まで）。同じ言葉（そろえると同じ）は1つにまとめる。
struct RecentSearches {
    static let defaultKey = "globalSearch.recent"
    let defaults: UserDefaults
    let key: String
    let limit: Int

    init(defaults: UserDefaults = .standard, key: String = RecentSearches.defaultKey, limit: Int = 10) {
        self.defaults = defaults
        self.key = key
        self.limit = limit
    }

    var items: [String] { defaults.stringArray(forKey: key) ?? [] }

    func add(_ raw: String) {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = SearchText.normalize(query)
        guard !normalized.isEmpty else { return }
        var list = items.filter { SearchText.normalize($0) != normalized }
        list.insert(query, at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
        defaults.set(list, forKey: key)
    }

    func remove(_ query: String) {
        defaults.set(items.filter { $0 != query }, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
