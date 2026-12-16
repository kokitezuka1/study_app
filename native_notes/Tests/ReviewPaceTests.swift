import XCTest
@testable import PrintNoteNotes

/// カードの中身・束の種類で復習の間隔が変わること。同じ日に覚えたカードが同じ日に固まらないこと。
@MainActor
final class ReviewPaceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    private func days(_ p: CardProgress) -> Double {
        (TimeInterval(p.due - p.last) / 1000) / FsrsScheduler.day
    }

    func testCardContentPicksPace() {
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "a", front: "abandon", answer: "捨てる")), .words)
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "b", front: "look forward to", answer: "楽しみに待つ")), .words)
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "c", front: "I wish I （　） a bird.", answer: "were")), .grammar)
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "d", front: "He is", answer: "x", choices: ["a", "b", "c"])), .grammar)
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "e", front: "x", answer: "y", kind: "文法")), .grammar)
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "f", front: "なぜ？", answer: "y")), nil)
        let long = String(repeating: "長い説明の文です。", count: 6)
        XCTAssertEqual(ReviewPace.detect(card: Flashcard(id: "g", front: long, answer: "y")), .grammar)
    }

    func testDeckNamePicksPace() {
        XCTAssertEqual(ReviewPace.detect(DeckInfo(id: "1", title: "ターゲット1900")), .words)
        XCTAssertEqual(ReviewPace.detect(DeckInfo(id: "2", title: "Vintage 英文法・語法")), .grammar)
        XCTAssertEqual(ReviewPace.detect(DeckInfo(id: "3", title: "世界史の流れ")), .standard)
    }

    func testOverrideWinsOverCard() {
        let defaults = UserDefaults(suiteName: "ReviewPaceTests")!
        defaults.removePersistentDomain(forName: "ReviewPaceTests")
        let card = Flashcard(id: "a", front: "abandon", answer: "捨てる")
        XCTAssertEqual(ReviewPaceSettings.pace(for: "d", info: nil, card: card, defaults: defaults), .words)
        ReviewPaceSettings.setOverride(.grammar, for: "d", defaults: defaults)
        XCTAssertEqual(ReviewPaceSettings.pace(for: "d", info: nil, card: card, defaults: defaults), .grammar)
        ReviewPaceSettings.setOverride(nil, for: "d", defaults: defaults)
        XCTAssertNil(ReviewPaceSettings.override(for: "d", defaults: defaults))
    }

    func testWordsComeBackSoonerThanGrammar() {
        // 新しい単語は次の日にもう一度。
        let firstWord = CardScheduling.schedule(CardProgress(), grade: .good, now: now, pace: .words)
        XCTAssertEqual(days(firstWord), 1, accuracy: 0.01)
        // 何度か「正解」したあと、単語のほうが文法より短い。
        var w = CardProgress(), g = CardProgress()
        var tw = now, tg = now
        for _ in 0..<4 {
            w = CardScheduling.schedule(w, grade: .good, now: tw, pace: .words)
            g = CardScheduling.schedule(g, grade: .good, now: tg, pace: .grammar)
            tw = Date(millis: w.due)
            tg = Date(millis: g.due)
        }
        XCTAssertLessThan(days(w), days(g))
    }

    func testStandardWithoutCardIdIsUnchanged() {
        let before = FsrsScheduler().review(memory: nil, state: .newCard, elapsed: 0, grade: .good)
        let after = CardScheduling.schedule(CardProgress(), grade: .good, now: now)
        XCTAssertEqual(days(after), before.interval / FsrsScheduler.day, accuracy: 0.01)
    }

    func testFuzzSpreadsCardsAndIsStable() {
        let spread = Set((0..<40).map { ReviewPace.fuzzedDays(20, cardId: "card\($0)", reps: 3, maximum: 365) })
        XCTAssertGreaterThan(spread.count, 1)
        XCTAssertTrue(spread.allSatisfy { (19...21).contains($0) })
        XCTAssertEqual(ReviewPace.fuzzedDays(20, cardId: "x", reps: 3, maximum: 365),
                       ReviewPace.fuzzedDays(20, cardId: "x", reps: 3, maximum: 365))
        XCTAssertEqual(ReviewPace.fuzzedDays(2, cardId: "x", reps: 1, maximum: 365), 2)
    }

    func testPreviewMatchesSchedule() {
        let p = CardScheduling.schedule(CardProgress(), grade: .good, now: now, pace: .grammar, cardId: "k")
        let later = Date(millis: p.due)
        let preview = CardScheduling.preview(p, now: later, pace: .grammar, cardId: "k")
        let next = CardScheduling.schedule(p, grade: .good, now: later, pace: .grammar, cardId: "k")
        XCTAssertEqual(preview[.good] ?? 0, TimeInterval(next.due - next.last) / 1000, accuracy: 1)
    }
}
