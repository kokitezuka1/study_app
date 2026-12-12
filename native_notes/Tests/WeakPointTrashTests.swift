import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 苦手の記録に、ゴミ箱のノート・消したノートから来たもの（付箋・AI 問題・ノートの AI のカードの束）を出さない。
@MainActor
final class WeakPointTrashTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_780_000_000)

    private func weakSticker(_ id: String) -> MarkerSticker {
        var extra = MarkerSticker.newRecordFields
        extra["ok"] = .number(0)
        extra["ng"] = .number(2)
        extra["lw"] = .bool(true)
        extra["label"] = .string("付箋\(id)")
        return MarkerSticker(id: id, rect: CGRect(x: 10, y: 10, width: 50, height: 20), color: MarkerPalette.defaultColor, extra: extra)
    }

    private func document(_ id: String, subject: String = "日本史", trashed: String? = nil) -> StudyDocument {
        var doc = StudyDocument.blank(title: "ノート\(id)", now: base, id: id)
        doc.subject = subject
        var page = StudyPage.blank(id: "\(id)-p0")
        page.stickers = [weakSticker("\(id)-s")]
        doc.pages = [page]
        doc.extra["aiQuizzes"] = .array([.object(["id": .string("b"), "items": .array([
            .object(["id": .string("\(id)-q"), "q": .string("問"), "ok": .number(0), "ng": .number(1), "lw": .bool(true)]),
        ])])])
        if let trashed { doc.extra[StudyDocument.trashedKey] = .string(trashed) }
        return doc
    }

    private func deck(_ id: String, subject: String = "英語") -> DeckWeakData {
        let info = DeckInfo(id: id, title: "束\(id)", subject: subject, style: "qa", count: 1)
        return DeckWeakData(info: info, entries: [
            .init(card: Flashcard(id: "\(id):1", front: "表\(id)", answer: "裏"),
                  progress: CardProgress(stability: 2, phase: .relearning, reps: 3, lapses: 2)),
        ])
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("weak-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: 選び分け

    func testSourceNoteIDOfTheNotesAIDeck() {
        XCTAssertEqual(WeakSourceFilter.sourceNoteID(deckID: AICardDeck.deckID(noteID: "abc")), "abc")
        XCTAssertNil(WeakSourceFilter.sourceNoteID(deckID: "words"))
        XCTAssertNil(WeakSourceFilter.sourceNoteID(deckID: "chat-"))
    }

    func testTrashUsesTheLibrarysRule() {
        XCTAssertFalse(NoteWeakData.isTrashed(document("a")))
        XCTAssertTrue(NoteWeakData.isTrashed(document("a", trashed: "2026-12-01T00:00:00.000")))
        // 本棚は読めない時刻を「ゴミ箱に入っていない」として一覧に出すので、苦手の記録にも出す。
        XCTAssertFalse(NoteWeakData.isTrashed(document("a", trashed: "読めない")))
    }

    func testTrashedAndDeletedNotesAreLeftOutOfTheListAndCounts() {
        let live = document("live")
        let trashed = document("gone", subject: "世界史", trashed: "2026-12-01T00:00:00.000")
        let decks = [
            deck("words"),
            deck(AICardDeck.deckID(noteID: "live"), subject: "日本史"),
            deck(AICardDeck.deckID(noteID: "gone"), subject: "世界史"),
            deck(AICardDeck.deckID(noteID: "deleted"), subject: "化学"),
        ]
        let sources = WeakSourceFilter.sources(documents: [live, trashed], decks: decks)
        XCTAssertEqual(sources.documents.map(\.id), ["live"])
        XCTAssertEqual(Set(sources.decks.map(\.info.id)), ["words", "chat-live"],
                       "ゴミ箱・消したノートの AI のカードの束は外し、ほかの単語帳は残す")

        let report = WeakPointReport.build(notes: sources.documents.map { NoteWeakData(document: $0) },
                                           decks: sources.decks, now: base)
        XCTAssertEqual(report.weakStickers, 1)
        XCTAssertEqual(report.weakAi, 1)
        XCTAssertEqual(report.weakCards, 2)
        XCTAssertFalse(report.items.contains { $0.noteID == "gone" })
        XCTAssertFalse(report.items.contains { $0.deckID == "chat-gone" || $0.deckID == "chat-deleted" })
        XCTAssertFalse(report.bySubject.contains { $0.name == "世界史" || $0.name == "化学" }, "外したものは教科の数にも入れない")
        XCTAssertEqual(Set(report.byDeck.map(\.key)), ["words", "chat-live"])
    }

    func testWithoutANoteStoreTheNotesDecksAreKept() {
        let decks = [deck("words"), deck(AICardDeck.deckID(noteID: "x"))]
        let sources = WeakSourceFilter.sources(documents: [], decks: decks, knowsNotes: false)
        XCTAssertEqual(sources.decks.count, 2, "ノートを確かめられない時は外さない")
    }

    func testOnlyItemsOfLiveNotesCanOpenTheirNote() {
        let item = WeakItem(id: "sticker:a:p:s", kind: .sticker, title: "t", place: "", subject: "",
                            wrong: 1, correct: 0, score: 1, noteID: "a", pageID: "p", stickerID: "s")
        XCTAssertTrue(WeakSourceFilter.canOpenNote(of: item, liveNoteIDs: ["a"]))
        XCTAssertFalse(WeakSourceFilter.canOpenNote(of: item, liveNoteIDs: ["b"]))
        var card = item
        card.noteID = nil
        XCTAssertFalse(WeakSourceFilter.canOpenNote(of: card, liveNoteIDs: ["a"]))
    }

    // MARK: ファイルから

    func testLoaderAndAvailabilityFollowTheTrashMarkOnDisk() throws {
        let directory = try temporaryDirectory()
        for doc in [document("a"), document("b")] {
            try NoteJSON.encoder().encode(doc).write(to: directory.appendingPathComponent("\(doc.id).json"))
        }
        XCTAssertEqual(Set(WeakNoteLoader.load(directory: directory).map(\.id)), ["a", "b"])
        XCTAssertTrue(WeakNoteLoader.isAvailable(noteID: "b", directory: directory))

        // 本棚と同じやり方でゴミ箱に入れる。
        try LibraryFileEditor.setTrashed(base, at: directory.appendingPathComponent("b.json"))
        XCTAssertEqual(WeakNoteLoader.load(directory: directory).map(\.id), ["a"])
        XCTAssertFalse(WeakNoteLoader.isAvailable(noteID: "b", directory: directory), "ゴミ箱のノートは開かない")
        XCTAssertTrue(WeakNoteLoader.isAvailable(noteID: "a", directory: directory))

        // 消したノート（ファイルが無い）。
        try FileManager.default.removeItem(at: directory.appendingPathComponent("a.json"))
        XCTAssertFalse(WeakNoteLoader.isAvailable(noteID: "a", directory: directory))
        XCTAssertTrue(WeakNoteLoader.load(directory: directory).isEmpty)

        // ゴミ箱から出せば、また開ける。
        try LibraryFileEditor.setTrashed(nil, at: directory.appendingPathComponent("b.json"))
        XCTAssertTrue(WeakNoteLoader.isAvailable(noteID: "b", directory: directory))
    }
}
