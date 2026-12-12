import UIKit
import XCTest
@testable import PrintNoteNotes

/// アプリ全体の検索（今のアプリの search_screen.dart）の、索引・並べ方・切り出し。
final class GlobalSearchTests: XCTestCase {
    private func page(_ id: String, txt: String? = nil, handwritten: String? = nil, boxes: [String] = []) -> StudyPage {
        var page = StudyPage.blank(id: id)
        if let txt { page.extra["txt"] = .string(txt) }
        if let handwritten { page.extra["handwrittenText"] = .string(handwritten) }
        page.textNotes = boxes.enumerated().map { i, text in
            TextNote(id: "\(id)-t\(i)", rect: CGRect(x: 0, y: 0, width: 10, height: 10), text: text, color: TextNote.defaultColor, fontSize: 20)
        }
        return page
    }

    private func note(
        _ id: String,
        title: String,
        subject: String = "",
        group: String = "",
        updated: TimeInterval = 0,
        pages: [StudyPage] = []
    ) -> StudyDocument {
        var document = StudyDocument(
            id: id,
            title: title,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 1_000_000 + updated),
            pages: pages.isEmpty ? [StudyPage.blank(id: "\(id)-p0")] : pages
        )
        document.subject = subject
        document.group = group
        return document
    }

    // MARK: 索引に入れる文字

    func testSearchableNoteCollectsEveryTextSourceInDartOrder() {
        var document = note("n", title: "化学", pages: [
            page("p0", txt: "印刷の文字", handwritten: "手書きの文字", boxes: ["箱の文字", "  "]),
            page("p1"),
            page("p2", boxes: ["二つ目"]),
        ])
        document.outline = [OutlineEntry(id: "o", pageID: "p2", title: "まとめ"), OutlineEntry(id: "x", pageID: "消えたページ", title: "迷子")]
        let searchable = SearchableNote.make(document, recognized: ["p0": "読み取った文字", "p1": "  "])

        XCTAssertEqual(searchable.pages.map(\.index), [0, 2], "文字の無いページは入れない")
        XCTAssertEqual(searchable.pages[0].text, "読み取った文字\n印刷の文字\n手書きの文字\n箱の文字")
        XCTAssertEqual(searchable.pages[0].normalized, SearchText.normalize(searchable.pages[0].text))
        XCTAssertEqual(searchable.bookmarks, [SearchableBookmark(pageIndex: 2, title: "まとめ")], "無いページのしおりは捨てる")
        XCTAssertEqual(searchable.pageCount, 3)
    }

    func testTrashedNotesAreRecognised() {
        var document = note("n", title: "a")
        XCTAssertFalse(SearchableNote.isTrashed(document))
        document.extra["trashed"] = .string("2026-12-01T00:00:00.000")
        XCTAssertTrue(SearchableNote.isTrashed(document))
    }

    // MARK: 並べ方

    func testNotesAreRankedByWhereTheyMatchThenByUpdateDate() {
        let notes = [
            note("body-old", title: "ノートA", updated: 1, pages: [page("a", txt: "光合成の仕組み")]),
            note("body-new", title: "ノートB", updated: 5, pages: [page("b", txt: "光合成")]),
            note("subject", title: "ノートC", subject: "光合成の単元", updated: 0),
            note("title", title: "植物と光合成", updated: 0),
            note("prefix", title: "光合成まとめ", updated: -10),
            note("none", title: "数学", updated: 100, pages: [page("c", txt: "二次関数")]),
        ].map { SearchableNote.make($0) }

        let results = GlobalSearchEngine.search("光合成", scope: .all, notes: notes, cards: [])
        XCTAssertEqual(results.notes.map(\.noteID), ["prefix", "title", "subject", "body-new", "body-old"])
        XCTAssertEqual(results.notes.map(\.tier), [.titlePrefix, .title, .meta, .body, .body])
        XCTAssertTrue(results.notes[2].subjectMatched)
        XCTAssertEqual(results.notes[0].openPageIndex, 0, "題名で当たったら1ページ目（今のアプリと同じ）")
    }

    func testPagesKeepPageOrderAndCountEveryOccurrence() {
        let document = note("n", title: "英語", pages: [
            page("p0", txt: "nothing here"),
            page("p1", txt: "Apple apple ＡＰＰＬＥ"),
            page("p2", boxes: ["an apple a day"]),
        ])
        let results = GlobalSearchEngine.search(" apple ", scope: .all, notes: [SearchableNote.make(document)], cards: [])
        XCTAssertEqual(results.query, "apple")
        XCTAssertEqual(results.notes.count, 1)
        let hit = results.notes[0]
        XCTAssertEqual(hit.tier, .body)
        XCTAssertEqual(hit.pages.map(\.pageIndex), [1, 2])
        XCTAssertEqual(hit.pages.map(\.count), [3, 1], "全角・大文字も同じ語として数える")
        XCTAssertEqual(hit.bodyCount, 4)
        XCTAssertEqual(hit.openPageIndex, 1, "本文だけなら最初に当たったページを開く")
        XCTAssertEqual(results.pageMatchCount, 2)
    }

    func testSpacesInTheQueryAreIgnoredLikeInNoteSearch() {
        let document = note("n", title: "数学", pages: [page("p0", txt: "二次関数の最大値")])
        let results = GlobalSearchEngine.search("二次　関数", scope: .all, notes: [SearchableNote.make(document)], cards: [])
        XCTAssertEqual(results.notes.first?.pages.first?.count, 1)
        XCTAssertTrue(GlobalSearchEngine.search("   ", scope: .all, notes: [SearchableNote.make(document)], cards: []).isEmpty)
    }

    func testBookmarksMatchAndOpenTheirPage() {
        var document = note("n", title: "歴史", pages: [page("p0"), page("p1"), page("p2")])
        document.outline = [OutlineEntry(id: "o", pageID: "p1", title: "フランス革命")]
        let results = GlobalSearchEngine.search("革命", scope: .all, notes: [SearchableNote.make(document)], cards: [])
        XCTAssertEqual(results.notes.first?.tier, .meta)
        XCTAssertEqual(results.notes.first?.bookmarks.map(\.pageIndex), [1])
        XCTAssertEqual(results.notes.first?.openPageIndex, 1)
    }

    func testScopesFilterWhatIsSearched() {
        let notes = [
            note("t", title: "細胞の構造"),
            note("b", title: "生物", pages: [page("p", txt: "細胞分裂")]),
        ].map { SearchableNote.make($0) }
        let cards = [SearchableCard(deckID: "d", deckTitle: "生物", cardID: "c1", front: "細胞膜", answer: "cell membrane")]

        XCTAssertEqual(GlobalSearchEngine.search("細胞", scope: .titles, notes: notes, cards: cards).notes.map(\.noteID), ["t"])
        XCTAssertTrue(GlobalSearchEngine.search("細胞", scope: .titles, notes: notes, cards: cards).cards.isEmpty)
        let pages = GlobalSearchEngine.search("細胞", scope: .pages, notes: notes, cards: cards)
        XCTAssertEqual(pages.notes.map(\.noteID), ["b"])
        XCTAssertFalse(pages.notes[0].titleMatched)
        let onlyCards = GlobalSearchEngine.search("細胞", scope: .cards, notes: notes, cards: cards)
        XCTAssertTrue(onlyCards.notes.isEmpty)
        XCTAssertEqual(onlyCards.cards.map(\.cardID), ["c1"])
        XCTAssertEqual(GlobalSearchEngine.search("細胞", scope: .all, notes: notes, cards: cards).notes.count, 2)
    }

    func testCardsAreRankedExactPrefixFrontThenOtherKeepingDeckOrder() {
        let cards = [
            SearchableCard(deckID: "d", deckTitle: "英単語", cardID: "other", front: "りんご", answer: "apple"),
            SearchableCard(deckID: "d", deckTitle: "英単語", cardID: "front", front: "pineapple", answer: "パイナップル"),
            SearchableCard(deckID: "d", deckTitle: "英単語", cardID: "prefix", front: "apple pie", answer: "アップルパイ"),
            SearchableCard(deckID: "d", deckTitle: "英単語", cardID: "exact", front: "Ａｐｐｌｅ", answer: "りんご"),
            SearchableCard(deckID: "d", deckTitle: "英単語", cardID: "detail", front: "果物", answer: "fruit", detail: "例: apple"),
            SearchableCard(deckID: "d", deckTitle: "英単語", cardID: "miss", front: "banana", answer: "バナナ"),
        ]
        let results = GlobalSearchEngine.search("apple", scope: .cards, notes: [], cards: cards)
        XCTAssertEqual(results.cards.map(\.cardID), ["exact", "prefix", "front", "other", "detail"])
    }

    func testCardResultsAreCapped() {
        let cards = (0..<(GlobalSearchEngine.cardLimit + 5)).map {
            SearchableCard(deckID: "d", deckTitle: "", cardID: "c\($0)", front: "word\($0)", answer: "")
        }
        let results = GlobalSearchEngine.search("word", scope: .cards, notes: [], cards: cards)
        XCTAssertEqual(results.cards.count, GlobalSearchEngine.cardLimit)
        XCTAssertEqual(results.omittedCards, 5)
        XCTAssertEqual(results.cards.first?.cardID, "c0")
    }

    func testSearchableCardFromFlashcard() {
        let deck = DeckInfo(id: "d1", title: "ターゲット")
        let card = Flashcard(id: "d1:1:3", front: "abandon", answer: "捨てる", choices: ["捨てる", "拾う"], point: "abandon A", ja: "見捨てる")
        let searchable = SearchableCard(deck: deck, card: card, order: 2)
        XCTAssertEqual(searchable.deckTitle, "ターゲット")
        XCTAssertEqual(searchable.detail, "abandon A\n見捨てる\n捨てる\n拾う")
        XCTAssertEqual(GlobalSearchEngine.search("見捨て", scope: .cards, notes: [], cards: [searchable]).cards.first?.tier, .other)
    }

    // MARK: 切り出しと太字

    func testSnippetCutsTwentyBeforeAndFortyAfterLikeDart() {
        let text = String(repeating: "あ", count: 30) + "目印" + String(repeating: "い", count: 50)
        let snippet = GlobalSearchEngine.snippet(text, query: "目印")
        XCTAssertEqual(snippet, "…" + String(repeating: "あ", count: 20) + "目印" + String(repeating: "い", count: 40) + "…")
        XCTAssertEqual(GlobalSearchEngine.snippet("短い 目印\n\n  です", query: "目印"), "短い 目印 です")
    }

    func testSnippetFindsFullWidthAndSpacedMatches() {
        let snippet = GlobalSearchEngine.snippet("Ｔｈｅ　Ａｐｐｌｅ　Ｐｉｅ", query: "apple")
        XCTAssertTrue(snippet.contains("Ａｐｐｌｅ"))
        XCTAssertEqual(GlobalSearchEngine.characterMatches("ab", in: "a b ab"), [0..<3, 4..<6])
    }

    func testHighlightRangesAreUTF16() {
        let text = "😀Apple と apple"
        let ranges = GlobalSearchEngine.highlightRanges("APPLE", in: text)
        XCTAssertEqual(ranges, [NSRange(location: 2, length: 5), NSRange(location: 10, length: 5)])
        XCTAssertEqual((text as NSString).substring(with: ranges[0]), "Apple")
        XCTAssertTrue(GlobalSearchEngine.highlightRanges("", in: text).isEmpty)
    }

    func testCollapseWhitespace() {
        XCTAssertEqual(GlobalSearchEngine.collapseWhitespace("a \n\t b\u{3000}c"), "a b c")
    }

    func testOccurrencesDoNotOverlap() {
        XCTAssertEqual(GlobalSearchEngine.occurrences(of: "aa", in: "aaaaa"), 2)
        XCTAssertEqual(GlobalSearchEngine.occurrences(of: "x", in: ""), 0)
        XCTAssertEqual(GlobalSearchEngine.occurrences(of: "", in: "abc"), 0)
    }

    // MARK: 最近の検索

    func testRecentSearchesDeduplicateAndKeepTheNewestTen() throws {
        let suite = "GlobalSearchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recents = RecentSearches(defaults: defaults, limit: 3)
        recents.add("  ")
        XCTAssertEqual(recents.items, [])
        recents.add("apple")
        recents.add("光合成")
        recents.add(" ＡＰＰＬＥ ")
        XCTAssertEqual(recents.items, ["ＡＰＰＬＥ", "光合成"], "そろえて同じ言葉は1つにまとめ、新しいほうを先頭に")
        recents.add("a")
        recents.add("b")
        XCTAssertEqual(recents.items, ["b", "a", "ＡＰＰＬＥ"])
        recents.remove("a")
        XCTAssertEqual(recents.items, ["b", "ＡＰＰＬＥ"])
        recents.clear()
        XCTAssertEqual(recents.items, [])
    }

    // MARK: 読み取った文字の覚え

    func testOCRCacheSignatureIsStableAndFollowsTheInk() {
        var page = StudyPage.blank(id: "p")
        let empty = GlobalSearchOCRCache.signature(page)
        XCTAssertEqual(empty, GlobalSearchOCRCache.signature(page))
        page.strokes = [Stroke(id: "s", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])]
        let inked = GlobalSearchOCRCache.signature(page)
        XCTAssertNotEqual(empty, inked)
        page.strokes.append(Stroke(id: "m", color: 0xFFFFFF00, width: 20, isMarker: true, points: [CGPoint(x: 1, y: 2)]))
        XCTAssertEqual(inked, GlobalSearchOCRCache.signature(page), "蛍光ペンは読み取りに関係しない")
    }

    func testWantsRecognition() {
        let blank = StudyPage.blank(id: "b")
        XCTAssertFalse(GlobalSearchOCRCache.wantsRecognition(blank, noteHasPDF: false))
        XCTAssertTrue(GlobalSearchOCRCache.wantsRecognition(blank, noteHasPDF: true))
        var photo = StudyPage.blank(id: "p")
        photo.imageKey = "photo.jpg"
        XCTAssertTrue(GlobalSearchOCRCache.wantsRecognition(photo, noteHasPDF: false))
        photo.extra["txt"] = .string("もう読んである")
        XCTAssertFalse(GlobalSearchOCRCache.wantsRecognition(photo, noteHasPDF: false))
        photo.strokes = [Stroke(id: "s", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])]
        XCTAssertTrue(GlobalSearchOCRCache.wantsRecognition(photo, noteHasPDF: false), "手書きがあれば読む")
    }

    func testOCRCacheRoundTripsAndDropsChangedPages() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ocr.json")
        var page = StudyPage.blank(id: "p")
        page.strokes = [Stroke(id: "s", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])]
        var document = note("n", title: "t", pages: [page, StudyPage.blank(id: "q")])

        let cache = GlobalSearchOCRCache(url: url)
        cache.store(noteID: "n", pages: document.pages, texts: ["p": "手書きの答え", "q": ""])
        cache.save()

        let reopened = GlobalSearchOCRCache(url: url)
        XCTAssertEqual(reopened.recognized(for: document), ["p": "手書きの答え"], "空の文字は返さない")
        XCTAssertTrue(reopened.hasEntry(noteID: "n", page: document.pages[1]), "空でも読んだことは覚える")

        document.pages[0].strokes.append(Stroke(id: "s2", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 5, y: 5)]))
        XCTAssertEqual(reopened.recognized(for: document), [:], "書き足したページは読み直す")
        XCTAssertFalse(reopened.hasEntry(noteID: "n", page: document.pages[0]))

        reopened.prune(keeping: [])
        XCTAssertFalse(reopened.hasEntry(noteID: "n", page: document.pages[1]))
    }

    // MARK: 索引（裏のキュー）

    private func write(_ document: StudyDocument, in folder: URL) throws {
        try DocumentStore.encodeAndWrite(document, to: folder.appendingPathComponent("\(document.id).json"))
    }

    func testIndexReadsNotesSkipsTrashAndFollowsChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gs-\(UUID().uuidString)", isDirectory: true)
        let pdf = folder.appendingPathComponent("pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: pdf, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        try write(note("a", title: "化学基礎", updated: 1, pages: [page("a0", txt: "モル濃度の計算")]), in: folder)
        var trashed = note("t", title: "化学のごみ", updated: 2)
        trashed.extra["trashed"] = .string("2026-12-01T00:00:00.000")
        try write(trashed, in: folder)
        var inked = note("i", title: "手書き", updated: 3)
        inked.pages[0].strokes = [Stroke(id: "s", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])]
        try write(inked, in: folder)

        let index = GlobalSearchIndex(directory: folder, pdfDirectory: pdf, ocrCache: GlobalSearchOCRCache(url: nil))

        let loaded = expectation(description: "読み込み")
        let status = Box(GlobalSearchIndexStatus())
        index.refresh(cards: [SearchableCard(deckID: "d", deckTitle: "化学", cardID: "c", front: "モル", answer: "mol")]) {
            status.value = $0
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(status.value.noteCount, 2, "ごみ箱のノートは入れない")
        XCTAssertEqual(status.value.ocrPendingNoteIDs, ["i"])
        XCTAssertEqual(status.value.ocrPendingPages, 1)

        let first = expectation(description: "検索")
        let results = Box(GlobalSearchResults.empty)
        index.search("モル", scope: .all) {
            results.value = $0
            first.fulfill()
        }
        wait(for: [first], timeout: 5)
        XCTAssertEqual(results.value.notes.map(\.noteID), ["a"])
        XCTAssertEqual(results.value.cards.map(\.cardID), ["c"])

        // 書き換えた・消したノートは、次の読み直しで変わる。
        Thread.sleep(forTimeInterval: 0.05)
        try write(note("a", title: "化学基礎", updated: 4, pages: [page("a0", txt: "化学反応式")]), in: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("i.json"))
        let reloaded = expectation(description: "読み直し")
        index.refresh(cards: []) {
            status.value = $0
            reloaded.fulfill()
        }
        wait(for: [reloaded], timeout: 5)
        XCTAssertEqual(status.value.noteCount, 1)
        XCTAssertEqual(status.value.ocrPendingPages, 0)

        let second = expectation(description: "検索2")
        index.search("モル", scope: .all) {
            results.value = $0
            second.fulfill()
        }
        wait(for: [second], timeout: 5)
        XCTAssertTrue(results.value.isEmpty)
    }

    func testIndexUsesRecognizedTextFromTheCache() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gs-\(UUID().uuidString)", isDirectory: true)
        let pdf = folder.appendingPathComponent("pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: pdf, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var photo = note("p", title: "プリント")
        photo.pages[0].imageKey = "scan.jpg"
        try write(photo, in: folder)

        let cache = GlobalSearchOCRCache(url: nil)
        cache.store(noteID: "p", pages: photo.pages, texts: [photo.pages[0].id: "三角関数の加法定理"])
        let index = GlobalSearchIndex(directory: folder, pdfDirectory: pdf, ocrCache: cache)

        let done = expectation(description: "検索")
        let results = Box(GlobalSearchResults.empty)
        index.refresh(cards: []) { _ in }
        index.search("加法定理", scope: .pages) {
            results.value = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(results.value.notes.first?.pages.first?.pageIndex, 0)
        XCTAssertTrue(results.value.notes.first?.pages.first?.snippet.contains("加法定理") ?? false)
    }

    func testOnlyTheNewestQueryIsDelivered() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(note("a", title: "abc"), in: folder)
        let index = GlobalSearchIndex(directory: folder, pdfDirectory: folder, ocrCache: GlobalSearchOCRCache(url: nil))
        index.refresh(cards: []) { _ in }

        let stale = expectation(description: "古い問い合わせは来ない")
        stale.isInverted = true
        let latest = expectation(description: "新しい問い合わせ")
        let delivered = Box([String]())
        index.search("a", scope: .all) { delivered.value.append($0.query); stale.fulfill() }
        index.search("ab", scope: .all) { delivered.value.append($0.query); latest.fulfill() }
        wait(for: [latest, stale], timeout: 1)
        XCTAssertEqual(delivered.value, ["ab"])
    }
}

/// 終わりの知らせ（メインスレッド）から値を受け取る入れ物。
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
