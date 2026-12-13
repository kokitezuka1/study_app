import XCTest
@testable import PrintNoteNotes

/// 学びのたね用の書き出し（ManabiExport）。書き出したものを ManabiImport でそのまま読み込み直せること、
/// 「ノートで作ったカードだけ」の選び方。
@MainActor
final class ManabiExportTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_797_000_000)

    private func card(_ id: String, _ front: String, _ answer: String = "a", part: String = "main") -> Flashcard {
        Flashcard(id: id, front: front, answer: answer, part: part)
    }

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    /// ノートの束3つ（AI・単語帳・採点で×）と、本の束1つと、学びのたねから入れた束1つ。
    private func makeStore() -> CardStore {
        let store = CardStore(device: "ipad")
        AICardDeck.add([AICardDraft(front: "Q1", back: "A1"), AICardDraft(front: "Q2", back: "A2")],
                       noteID: "n1", noteTitle: "N", subject: "英語", to: store, now: day)
        store.setDeck(DeckInfo(id: "vocab-n2", title: "単語", parts: [DeckPart(part: "main")]),
                      cards: [card("vocab-n2:main:1", "apple", "りんご")])
        var grading = DeckInfo(id: "grading-数学", title: "採点で×", mistakes: true, parts: [DeckPart(part: "main")])
        grading.extra["source"] = .string("grading")
        store.setDeck(grading, cards: [card("grading-数学:main:1", "問1", "3")])
        store.setDeck(DeckInfo(id: "vintage", title: "Vintage", book: true, parts: [DeckPart(part: "0")]),
                      cards: [card("vintage:0:1", "book", part: "0")])
        var fromWeb = DeckInfo(id: "m9", title: "学びのたねの教材", parts: [DeckPart(part: "0")])
        fromWeb.extra["source"] = .string(ManabiImport.manabiSource)
        store.setDeck(fromWeb, cards: [card("m9:0:1", "web", part: "0")])
        // 中身の無い束は書き出さない。
        store.setDeck(DeckInfo(id: "chat-empty", title: "空", parts: [DeckPart(part: "main")]), cards: [])
        return store
    }

    func testOwnDecksFilter() {
        let store = makeStore()
        XCTAssertEqual(Set(ManabiExport.deckIDs(in: store, scope: .notes)), ["chat-n1", "vocab-n2", "grading-数学"])
        XCTAssertEqual(Set(ManabiExport.deckIDs(in: store, scope: .all)),
                       ["chat-n1", "vocab-n2", "grading-数学", "vintage", "m9"])
        XCTAssertFalse(ManabiExport.isMadeInNotes(DeckInfo(id: "x", title: "x")))
        var noteSource = DeckInfo(id: "x", title: "x")
        noteSource.extra["source"] = .string("note")
        XCTAssertTrue(ManabiExport.isMadeInNotes(noteSource))

        let made = ManabiExport.bundle(from: store, scope: .notes, now: day)
        let ids = (made.value["decks"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
        XCTAssertEqual(Set(ids), ["chat-n1", "vocab-n2", "grading-数学"])
        XCTAssertEqual(made.summary, ManabiExport.Summary(decks: 3, cards: 4, progressCards: 0))
    }

    func testBundleHeaderAndFileName() throws {
        let store = makeStore()
        let made = ManabiExport.bundle(from: store, scope: .all, now: day, calendar: utc())
        XCTAssertEqual(made.value["format"]?.stringValue, "manabi-cards")
        XCTAssertEqual(made.value["version"]?.numberValue, 1)
        XCTAssertEqual(made.value["scope"]?.stringValue, "all")
        XCTAssertEqual(made.value["exportedAt"]?.stringValue, "2026-12-11T14:40:00Z")
        XCTAssertNotNil(made.value["progress"]?.objectValue)
        XCTAssertEqual(ManabiExport.fileName(for: day, calendar: utc()), "manabi-cards-20261211.json")

        // 暗号化されたものと見まちがえない。
        let text = ManabiExport.text(from: store, scope: .all, now: day)
        XCTAssertFalse(ManabiEncryptionCheck.looksEncrypted(text))
        XCTAssertFalse(ManabiEncryptionCheck.looksEncrypted(Data(text.utf8)))
    }

    func testExportThenImportRoundTripsCardsAndProgress() throws {
        let store = makeStore()
        var cards = store.cardsOf("chat-n1")
        cards[0].extra["edited"] = .number(42)
        let info = try XCTUnwrap(store.decks["chat-n1"])
        store.setDeck(info, cards: cards)
        store.answer("chat-n1", "chat-n1:1", grade: .good, now: day)
        store.answer("vintage", "vintage:0:1", grade: .again, now: day)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manabi-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let written = try ManabiExport.writeFile(from: store, scope: .all, now: day, directory: root, calendar: utc())
        XCTAssertEqual(written.url.lastPathComponent, "manabi-cards-20261211.json")
        XCTAssertEqual(written.summary, ManabiExport.Summary(decks: 5, cards: 6, progressCards: 2))
        let text = try String(contentsOf: written.url, encoding: .utf8)

        // 別の端末で読み込むと、同じ束・同じカード（id・中身・edited）・同じ覚え具合になる。
        let other = CardStore(device: "mac")
        let r = ManabiImport.importText(text, into: other)
        XCTAssertEqual(r, ManabiImport.Result(decks: 5, skipped: 0, encrypted: 0, newCards: 6, progressCards: 2))
        for id in ["chat-n1", "vocab-n2", "grading-数学", "vintage", "m9"] {
            XCTAssertEqual(other.cardsOf(id), store.cardsOf(id), id)
            XCTAssertEqual(other.decks[id]?.title, store.decks[id]?.title, id)
            XCTAssertEqual(other.decks[id]?.parts.map(\.part), store.decks[id]?.parts.map(\.part), id)
        }
        XCTAssertEqual(ManabiCardMerge.edited(other.cardsOf("chat-n1")[0]), 42)
        XCTAssertEqual(other.decks["chat-n1"]?.extra["source"]?.stringValue, "chat")
        XCTAssertEqual(other.decks["grading-数学"]?.mistakes, true)
        XCTAssertEqual(other.decks["vintage"]?.book, true)
        // 覚え具合は書き出しの形（st・df は小数3けた）で同じ。
        for (deck, id) in [("chat-n1", "chat-n1:1"), ("vintage", "vintage:0:1")] {
            let mine = store.stateOf(deck, id)
            let theirs = other.stateOf(deck, id)
            XCTAssertEqual(theirs.json(calendar: utc()), mine.json(calendar: utc()), id)
            XCTAssertEqual(theirs.reps, 1, id)
            XCTAssertEqual(theirs.touched, day.millis, id)
        }
        XCTAssertEqual(other.stateOf("vintage", "vintage:0:1").lapses, store.stateOf("vintage", "vintage:0:1").lapses)

        // 同じファイルをもう一度読み込んでも増えない。
        let again = ManabiImport.importText(text, into: store)
        XCTAssertEqual(again.newCards, 0)
        XCTAssertEqual(again.progressCards, 0)
        XCTAssertEqual(store.cardsOf("chat-n1").count, 2)
    }
}
