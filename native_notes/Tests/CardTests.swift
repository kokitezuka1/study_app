import XCTest
@testable import PrintNoteNotes

/// 単語帳・クイズのカード（段3の6）。今のアプリと同じ FSRS・同じ JSON で、
/// 学びのたねの decks.js と同じカード id を使い、覚え具合を共有できること。
@MainActor
final class CardTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func value(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private let day = FsrsScheduler.day

    // MARK: FSRS（今のアプリの fsrs_test.dart と同じ確かめ方）

    func testNewCardIntervalsMatchFSRS5() {
        let p = FsrsScheduler().preview(memory: nil, state: .newCard, elapsed: 0)
        XCTAssertEqual(p[.again], 10 * 60)
        XCTAssertEqual(p[.hard], 1 * day)
        XCTAssertEqual(p[.good], 3 * day)
        XCTAssertEqual(p[.easy], 16 * day)
    }

    func testRetrievabilityIsNinetyPercentAfterStabilityDays() {
        let s = FsrsScheduler()
        let m = FsrsMemory(stability: 12, difficulty: 5)
        XCTAssertEqual(s.retrievability(m, elapsedDays: 12), 0.9, accuracy: 1e-9)
        XCTAssertEqual(s.retrievability(m, elapsedDays: 0), 1)
        XCTAssertLessThan(s.retrievability(m, elapsedDays: 60), 0.9)
        XCTAssertEqual(s.intervalDays(12), 12, accuracy: 1e-9)
    }

    func testReviewIntervalsAreOrdered() {
        let p = FsrsScheduler().preview(memory: FsrsMemory(stability: 8, difficulty: 6), state: .review, elapsed: 8 * day)
        XCTAssertLessThanOrEqual(p[.hard]!, p[.good]!)
        XCTAssertLessThan(p[.good]!, p[.easy]!)
        XCTAssertEqual(p[.again], 10 * 60)
    }

    func testIntervalsGrowWhenAnsweredOnTime() {
        var p = CardProgress()
        var now = date(2026, 10, 1)
        var intervals: [Int] = []
        for _ in 0..<5 {
            p = CardScheduling.schedule(p, grade: .good, now: now)
            let next = Date(millis: p.due)
            intervals.append(Int(next.timeIntervalSince(now) / day))
            now = next
        }
        for i in 1..<intervals.count { XCTAssertGreaterThan(intervals[i], intervals[i - 1]) }
        XCTAssertEqual(p.reps, 5)
        XCTAssertEqual(p.phase, .review)
    }

    func testForgettingLowersStabilityAndRelearns() {
        let start = date(2026, 10, 1)
        let first = CardScheduling.schedule(CardProgress(), grade: .good, now: start)
        let reviewAt = Date(millis: first.due)
        let second = CardScheduling.schedule(first, grade: .again, now: reviewAt)
        XCTAssertLessThan(second.stability, first.stability)
        XCTAssertEqual(second.phase, .relearning)
        XCTAssertEqual(second.lapses, 1)
        XCTAssertEqual(Date(millis: second.due).timeIntervalSince(reviewAt), 600, accuracy: 0.01)
    }

    func testFormatsIntervalsInJapanese() {
        XCTAssertEqual(formatReviewInterval(600), "10分後")
        XCTAssertEqual(formatReviewInterval(5 * 3600), "5時間後")
        XCTAssertEqual(formatReviewInterval(3 * day), "3日後")
        XCTAssertEqual(formatReviewInterval(60 * day), "2か月後")
        XCTAssertEqual(formatReviewInterval(547 * day), "1.5年後")
    }

    // MARK: 覚え具合の JSON

    func testProgressUsesDartShortKeys() throws {
        let p = CardScheduling.schedule(CardProgress(), grade: .good, now: date(2026, 12, 12, 10))
        guard case .object(let o) = p.json(calendar: calendar) else { return XCTFail() }
        XCTAssertEqual(Set(o.keys), ["st", "df", "ph", "due", "d", "last", "t", "n", "w"])
        XCTAssertEqual(o["d"], .string("2026-12-15"))
        XCTAssertEqual(o["ph"], .number(2))
        XCTAssertEqual(o["n"], .number(1))
        let back = CardProgress(json: p.json(calendar: calendar))
        XCTAssertEqual(back.due, p.due)
        XCTAssertEqual(back.stability, p.stability, accuracy: 1e-3)
        XCTAssertEqual(back.phase, .review)
    }

    func testProgressKeepsUnknownKeysAndClampsPhase() throws {
        let p = CardProgress(json: try value(#"{"st":3.2,"df":5,"ph":9,"due":1,"t":5,"n":2,"w":0,"x":"keep"}"#))
        XCTAssertEqual(p.phase, .relearning)
        XCTAssertEqual(p.extra["x"], .string("keep"))
        XCTAssertEqual(p.json().objectValue?["x"], .string("keep"))
    }

    func testDueRules() {
        let now = date(2026, 12, 12, 9)
        // 復習段階は、その日の終わりまでに来るものを含める。
        let review = CardProgress(stability: 3, difficulty: 5, phase: .review, due: date(2026, 12, 12, 22).millis, reps: 1)
        XCTAssertTrue(review.isDue(now, calendar: calendar))
        XCTAssertFalse(CardProgress(stability: 3, difficulty: 5, phase: .review, due: date(2026, 12, 13, 1).millis, reps: 1)
            .isDue(now, calendar: calendar))
        // 学び直しは、その時刻が来るまで出さない。
        let relearn = CardProgress(stability: 1, difficulty: 5, phase: .relearning, due: date(2026, 12, 12, 10).millis, reps: 2)
        XCTAssertFalse(relearn.isDue(now, calendar: calendar))
        XCTAssertTrue(relearn.isDue(date(2026, 12, 12, 10), calendar: calendar))
        XCTAssertFalse(CardProgress().isDue(now, calendar: calendar))
    }

    func testDeviceProgressMergesNewestPerCard() throws {
        var a = DeviceCardProgress(json: try value(#"{"cards":{"d:0:1":{"t":10,"n":1},"d:0:2":{"t":50,"n":3}}}"#))
        a.merge(DeviceCardProgress(json: try value(#"{"cards":{"d:0:1":{"t":20,"n":2},"d:0:2":{"t":40,"n":9}}}"#)))
        XCTAssertEqual(a.cards["d:0:1"]?.reps, 2)
        XCTAssertEqual(a.cards["d:0:2"]?.reps, 3)
    }

    // MARK: カードと束の JSON

    func testFlashcardReadsBothShapesAndKeepsUnknownKeys() throws {
        let c = try XCTUnwrap(Flashcard(json: try value(
            #"{"id":"target:0:1","no":"1","page":12,"part":0,"front":"create","answer":"創造する","choices":["a","b"],"etym":{"parts":"cre(作る)","related":[{"word":"creature","ja":"生き物"},{"word":" "}]},"audio":"x.mp3"}"#
        )))
        XCTAssertEqual(c.part, "0")
        XCTAssertEqual(c.number, 1)
        XCTAssertEqual(c.page, 12)
        XCTAssertEqual(c.choices, ["a", "b"])
        XCTAssertEqual(c.etym?.related.map(\.word), ["creature"])
        XCTAssertEqual(c.extra["audio"], .string("x.mp3"))
        guard case .object(let o) = c.json(includePart: false) else { return XCTFail() }
        XCTAssertNil(o["part"])
        XCTAssertNil(o["section"])
        XCTAssertEqual(o["audio"], .string("x.mp3"))
        XCTAssertNil(Flashcard(json: try value(#"{"id":"x","front":""}"#)))
        XCTAssertEqual(Flashcard(json: try value(#"{"id":"x","front":"f"}"#), fallbackPart: "3")?.part, "3")
    }

    func testDeckInfoReadsServerMapAndManabiArray() throws {
        let server = DeckInfo(id: "v", json: try value(
            #"{"title":"Vintage","style":"grammar","count":5,"parts":{"280":{"from":280,"to":301,"by":"page"},"10":{"from":10,"to":20,"by":"page"}}}"#
        ).objectValue!)
        XCTAssertEqual(server.parts.map(\.part), ["10", "280"])
        XCTAssertEqual(server.parts[0].label, "p.10–20")
        XCTAssertEqual(server.styleLabel, "文法・語法")
        let manabi = DeckInfo(id: "t", json: try value(
            #"{"id":"t","title":"ターゲット","parts":[{"key":"1","label":"101-200","by":"part","from":1,"to":1},{"key":"0","by":"part","from":0,"to":0}]}"#
        ).objectValue!)
        XCTAssertEqual(manabi.parts.map(\.part), ["0", "1"])
        XCTAssertEqual(manabi.parts[1].label, "101-200")
        XCTAssertNil(manabi.extra["id"])
    }

    func testRangeDescribe() {
        let info = DeckInfo(id: "k", title: "古文")
        XCTAssertEqual(CardRange(deck: "k", by: .part, from: 20_261_124, to: 20_261_124).describe(info), "古文 11/24")
        XCTAssertEqual(CardRange(deck: "k", by: .part, from: 0, to: 2).describe(info), "古文 1–3")
        XCTAssertEqual(CardRange(deck: "k", by: .due).describe(nil), "k 今日の復習")
    }

    // MARK: 学びのたねの decks.js

    private let manabiScript = """
    window.CARD_DECKS = window.CARD_DECKS || [];
    window.CARD_DECKS.push({"id":"m1","title":"福本プリント","subject":"英語","style":"term",
      "parts":[{"key":"0","label":"10月","by":"part","from":0,"to":0},{"key":"1","by":"part","from":1,"to":1}],
      "cards":[{"id":"m1:0:1","no":"1","page":3,"part":"0","front":"括弧 } と { を含む","answer":"a"},
               {"id":"m1:1:1","part":"1","front":"q2","answer":"b"},
               {"id":"m1:0:2","no":"2","page":3,"part":"0","front":"q3","answer":"c"}]});
    window.CARD_DECKS.push({id: "broken"});
    window.CARD_DECKS.push({"id":"m2","title":"漢字","cards":[]});
    """

    func testParsesManabiDecks() {
        let r = ManabiDeckFormat.parse(manabiScript)
        XCTAssertEqual(r.decks.map(\.info.id), ["m1", "m2"])
        XCTAssertEqual(r.skipped, 1)
        let m1 = r.decks[0]
        XCTAssertEqual(m1.cards.count, 3)
        XCTAssertEqual(m1.cards[0].front, "括弧 } と { を含む")
        XCTAssertEqual(m1.info.count, 3)
        XCTAssertEqual(m1.info.parts.map(\.count), [2, 1])
        XCTAssertEqual(m1.info.parts[0].title, "10月")
    }

    func testManabiExportRoundTrips() {
        let first = ManabiDeckFormat.parse(manabiScript).decks
        let script = ManabiDeckFormat.script(for: first)
        XCTAssertTrue(script.hasPrefix("window.CARD_DECKS = window.CARD_DECKS || [];"))
        let again = ManabiDeckFormat.parse(script)
        XCTAssertEqual(again.skipped, 0)
        XCTAssertEqual(again.decks, first)
    }

    // MARK: 持つところ

    func testStoreSharesProgressByCardId() throws {
        let store = CardStore(device: "ipad")
        store.importManabi(manabiScript)
        XCTAssertEqual(store.cardsOf("m1").map(\.id), ["m1:0:1", "m1:0:2", "m1:1:1"])
        let now = date(2026, 12, 12)
        store.answer("m1", "m1:0:1", grade: .good, now: now)
        XCTAssertEqual(store.stateOf("m1", "m1:0:1").reps, 1)
        XCTAssertEqual(store.pendingProgressKv().map(\.key), ["cardProgress:m1:ipad"])

        // ほかの端末（学びのたねなど）で、あとから答えた分が届く。
        let later = now.addingTimeInterval(3600).millis
        store.applyKv(key: "cardProgress:m1:web", value: try value(#"{"cards":{"m1:0:1":{"st":9,"df":4,"ph":2,"due":1,"t":\#(later),"n":4}}}"#))
        XCTAssertEqual(store.stateOf("m1", "m1:0:1").reps, 4)
        XCTAssertEqual(store.mergedProgress("m1").cards["m1:0:1"]?.reps, 4)

        // 家のサーバーの形でカードが届いても、id が同じなら同じ覚え具合を見る。
        store.applyKv(key: "decks", value: try value(#"{"m1":{"title":"福本プリント","parts":{"0":{"from":0,"to":0}}}}"#))
        store.applyKv(key: "deck:m1:0", value: try value(#"{"cards":[{"id":"m1:0:1","front":"q","answer":"a"}]}"#))
        XCTAssertEqual(store.cardsOf("m1").map(\.id), ["m1:0:1"])
        XCTAssertEqual(store.stateOf("m1", "m1:0:1").reps, 4)
        XCTAssertNil(store.decks["m2"])
    }

    func testSelectByNumberIncludesSamePageCardsAndDueFrom() throws {
        let store = CardStore(device: "ipad")
        let info = DeckInfo(id: "v", title: "V", parts: [DeckPart(part: "0")])
        store.setDeck(info, cards: [
            Flashcard(id: "v:0:1", front: "a", answer: "", no: "1", page: 5, part: "0"),
            Flashcard(id: "v:0:2", front: "idiom", answer: "", page: 5, part: "0"),
            Flashcard(id: "v:0:3", front: "c", answer: "", no: "9", page: 7, part: "0", dueFrom: "2026-12-12"),
        ])
        XCTAssertEqual(store.select(CardRange(deck: "v", by: .no, from: 1, to: 2)).map(\.id), ["v:0:1", "v:0:2"])
        let now = date(2026, 12, 12)
        XCTAssertEqual(store.select(CardRange(deck: "v", by: .due), now: now, calendar: calendar).map(\.id), ["v:0:3"])
        XCTAssertEqual(store.select(CardRange(deck: "v", by: .new), now: now, newLimit: 1, calendar: calendar).map(\.id), ["v:0:1"])
        let stats = store.statsOf("v", now: now, calendar: calendar)
        XCTAssertEqual(stats.due, 1)
        XCTAssertEqual(stats.fresh, 2)
    }

    func testSaveAndLoadKeepsDecksCardsAndProgress() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CardStore(device: "ipad")
        store.importManabi(manabiScript)
        store.answer("m1", "m1:1:1", grade: .easy, now: date(2026, 12, 12))
        try store.save(to: folder)

        let back = CardStore(device: "ipad")
        try back.load(from: folder)
        XCTAssertEqual(back.decks, store.decks)
        XCTAssertEqual(back.cardsOf("m1"), store.cardsOf("m1"))
        XCTAssertEqual(back.stateOf("m1", "m1:1:1").reps, 1)
        XCTAssertTrue(back.dirtyProgress.isEmpty)
        XCTAssertEqual(CardStore.fileName(forKey: "deck:m1:0"), "deck~m1~0.json")
    }
}
