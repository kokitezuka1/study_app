import XCTest
@testable import PrintNoteNotes

/// 単語帳をめくる流れ（段3の6）。今のアプリと同じく「もう一度」はまとめて後でやり直し、⌘Z で1つずつ戻す。
@MainActor
final class StudySessionTests: XCTestCase {
    private func cards(_ ids: String...) -> [Flashcard] {
        ids.map { Flashcard(id: "d:0:\($0)", front: "front \($0)", answer: "answer \($0)", part: "0") }
    }

    private func ids(_ s: StudySession) -> String? { s.current.map { String($0.card.id.split(separator: ":").last!) } }

    func testAgainCardsAreRedoneAfterTheRound() {
        var s = StudySession(deck: "d", cards: cards("a", "b", "c"))
        XCTAssertEqual(ids(s), "a")
        XCTAssertEqual(s.position.index, 1)
        XCTAssertEqual(s.position.total, 3)
        s.reveal()
        s.grade(.again, before: CardProgress())
        XCTAssertFalse(s.revealed, "次のカードは表から")
        XCTAssertEqual(ids(s), "b")
        s.grade(.good, before: CardProgress())
        s.grade(.easy, before: CardProgress())
        XCTAssertEqual(ids(s), "a", "全部めくってから、まちがえたカードをやり直す")
        XCTAssertTrue(s.isRedoRound)
        XCTAssertEqual(s.position.index, 1)
        XCTAssertEqual(s.position.total, 1)
        s.grade(.good, before: CardProgress())
        XCTAssertTrue(s.finished)
        XCTAssertNil(s.current)
        XCTAssertEqual(s.count(.again), 1)
        XCTAssertEqual(s.count(.good), 2)
        XCTAssertEqual(s.count(.easy), 1)
        XCTAssertEqual(s.missed, ["d:0:a"])
        XCTAssertEqual(s.history.count, 4)
    }

    func testAgainInsideARedoRoundStartsAnotherRedoRound() {
        var s = StudySession(deck: "d", cards: cards("a"))
        s.grade(.again, before: CardProgress())
        XCTAssertEqual(ids(s), "a")
        s.grade(.again, before: CardProgress())
        XCTAssertEqual(ids(s), "a")
        XCTAssertTrue(s.isRedoRound)
        s.grade(.hard, before: CardProgress())
        XCTAssertTrue(s.finished)
        XCTAssertEqual(s.count(.again), 2)
    }

    func testGradeAfterFinishingDoesNothing() {
        var s = StudySession(deck: "d", cards: cards("a"))
        s.grade(.good, before: CardProgress())
        XCTAssertNil(s.grade(.good, before: CardProgress()))
        XCTAssertEqual(s.history.count, 1)
        XCTAssertTrue(StudySession(deck: "d", cards: []).finished)
    }

    func testUndoRestoresTheCardWithItsAnswerShown() {
        var s = StudySession(deck: "d", cards: cards("a", "b"))
        var before = CardProgress()
        before.reps = 3
        s.grade(.again, before: before)
        let rating = s.undo()
        XCTAssertEqual(rating?.item.card.id, "d:0:a")
        XCTAssertEqual(rating?.before, before)
        XCTAssertEqual(ids(s), "a")
        XCTAssertTrue(s.revealed, "戻したカードは答えを見た状態")
        XCTAssertTrue(s.waiting.isEmpty)
        XCTAssertTrue(s.missed.isEmpty)
        XCTAssertEqual(s.count(.again), 0)
        XCTAssertNil(s.undo())
    }

    func testUndoAcrossTheStartOfARedoRound() {
        var s = StudySession(deck: "d", cards: cards("a", "b"))
        s.grade(.again, before: CardProgress())
        s.grade(.good, before: CardProgress())
        XCTAssertTrue(s.isRedoRound)
        _ = s.undo()
        XCTAssertFalse(s.isRedoRound)
        XCTAssertEqual(ids(s), "b")
        XCTAssertEqual(s.waiting.map(\.card.id), ["d:0:a"])
        XCTAssertEqual(s.queue.count, 2)
    }

    func testStoreAnswerAndRestoreGoBackToTheOldProgress() throws {
        let store = CardStore(device: "swift-test")
        let list = cards("a")
        store.setDeck(DeckInfo(id: "d", title: "単語"), cards: list)
        var s = StudySession(deck: "d", cards: list)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let before = store.stateOf("d", "d:0:a")
        store.answer("d", "d:0:a", grade: .good, now: now)
        XCTAssertFalse(store.stateOf("d", "d:0:a").isNew)
        s.grade(.good, before: before)
        let rating = try XCTUnwrap(s.undo())
        store.restore(rating.item.deck, rating.item.card.id, to: rating.before, now: now.addingTimeInterval(5))
        let back = store.stateOf("d", "d:0:a")
        XCTAssertTrue(back.isNew)
        XCTAssertEqual(back.touched, now.addingTimeInterval(5).millis, "ほかの端末でも戻るよう、時刻は新しくする")
        XCTAssertTrue(store.dirtyProgress.contains("d"))
    }

    // MARK: 読み込み

    func testImportDecksJS() {
        let store = CardStore(device: "swift-test")
        let js = """
        window.CARD_DECKS = window.CARD_DECKS || [];
        window.CARD_DECKS.push({"id":"m1","title":"英単語","subject":"英語","style":"vocab","parts":[{"key":"0","by":"part","from":0,"to":0}],"cards":[{"id":"m1:0:1","no":"1","part":"0","front":"apple","answer":"りんご"}]});
        """
        XCTAssertEqual(DeckFileImport.importText(js, into: store), DeckFileImport.Result(decks: 1, skipped: 0))
        XCTAssertEqual(store.cardsOf("m1").map(\.front), ["apple"])
    }

    func testImportDeckJSONListSkipsBrokenOnes() {
        let store = CardStore(device: "swift-test")
        let json = """
        [{"id":"a","title":"A","cards":[{"id":"a:0:1","front":"x","answer":"y"}]},
         {"title":"no id"},
         {"id":"b","title":"B","cards":[]}]
        """
        XCTAssertEqual(DeckFileImport.importText(json, into: store), DeckFileImport.Result(decks: 2, skipped: 1))
        XCTAssertEqual(Set(store.decks.keys), ["a", "b"])
        XCTAssertEqual(DeckFileImport.importText("not json", into: store), DeckFileImport.Result(decks: 0, skipped: 1))
    }

    func testDetailsListPointTranslationAndEtymology() throws {
        var card = Flashcard(id: "x", front: "benefit", answer: "利益", point: "動詞もある", ja: "それは皆の利益になる")
        card.etym = CardEtymology(json: try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"parts":"bene（よく）+ fit（する）","note":"よいことをする","related":[{"word":"benevolent","ja":"善意の"}]}
        """.utf8)))
        let text = StudyViewController.details(of: card).string
        XCTAssertTrue(text.contains("ポイント\n動詞もある"))
        XCTAssertTrue(text.contains("訳\nそれは皆の利益になる"))
        XCTAssertTrue(text.contains("語源\nbene（よく）+ fit（する）\nよいことをする\n仲間: benevolent 善意の"))
        XCTAssertEqual(StudyViewController.details(of: Flashcard(id: "y", front: "a", answer: "b")).length, 0)
    }
}
