import XCTest
@testable import PrintNoteNotes

/// 次のテストの範囲（今のアプリの TestRange と同じ kv `testRanges`）。
@MainActor
final class CardTestRangeTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 9))!
    }

    private func value(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    func testReadsAndWritesTheServerShape() throws {
        let r = try XCTUnwrap(CardTestRange(deck: "ge", json: value("""
        {"by":"no","from":1,"to":50,"ranges":[[1,50],[494,509]],"label":"GE小テスト","date":"2026-12-18","source":"calendar","updated":5}
        """)))
        XCTAssertEqual(r.by, .no)
        XCTAssertEqual(r.from, 1)
        XCTAssertEqual(r.to, 50)
        XCTAssertEqual(r.more, [CardTestRange.Span(from: 494, to: 509)])
        XCTAssertEqual(r.label, "GE小テスト")
        XCTAssertEqual(r.date, "2026-12-18")
        XCTAssertEqual(r.source, "calendar")
        XCTAssertEqual(r.rangeLabel, "No.1–50, 494–509")
        XCTAssertEqual(r.ranges.count, 2)
        XCTAssertEqual(r.dateLabel(calendar: calendar), "12/18（金）")

        let o = try XCTUnwrap(r.json(updated: 9).objectValue)
        XCTAssertEqual(o["by"], .string("no"))
        XCTAssertEqual(o["ranges"], .array([.array([.number(1), .number(50)]), .array([.number(494), .number(509)])]))
        XCTAssertEqual(o["updated"], .number(9))
        XCTAssertEqual(o["date"], .string("2026-12-18"))

        XCTAssertNil(CardTestRange(deck: "x", json: try value(#"{"by":"page"}"#)), "from と to が無ければ読まない")
        let page = try XCTUnwrap(CardTestRange(deck: "x", json: value(#"{"by":"page","from":10,"to":12,"date":"bad"}"#)))
        XCTAssertEqual(page.by, .page)
        XCTAssertEqual(page.date, "")
        XCTAssertEqual(page.rangeLabel, "p.10–12")
    }

    func testActiveUntilTheTestDay() {
        let r = CardTestRange(deck: "d", from: 1, to: 5, date: "2026-12-18")
        XCTAssertTrue(r.isActive(on: date(2026, 12, 18), calendar: calendar))
        XCTAssertFalse(r.isActive(on: date(2026, 12, 19), calendar: calendar))
        XCTAssertTrue(CardTestRange(deck: "d", from: 1, to: 5).isActive(on: date(2030, 1, 1), calendar: calendar))
    }

    func testParseSpansAndSwapsReversedRanges() {
        XCTAssertEqual(CardTestRange.parseSpans("494-509, 530〜520 / x"),
                       [.init(from: 494, to: 509), .init(from: 520, to: 530)])
        let r = CardTestRange(deck: "d", from: 9, to: 3)
        XCTAssertEqual(r.from, 3)
        XCTAssertEqual(r.to, 9)
    }

    func testStoreCardsStatsAndSync() throws {
        let store = CardStore(device: "swift-test")
        let cards = (1...6).map { n in
            Flashcard(id: "d:0:\(n)", front: "w\(n)", answer: "a\(n)", no: "\(n)", page: n <= 3 ? 10 : 11, part: "0")
        }
        store.setDeck(DeckInfo(id: "d", title: "単語"), cards: cards)
        let now = date(2026, 12, 12)
        let range = CardTestRange(deck: "d", from: 1, to: 2, more: [.init(from: 2, to: 4)])
        let list = store.testRangeCards(range, now: now, calendar: calendar)
        XCTAssertEqual(list.map(\.id), ["d:0:1", "d:0:2", "d:0:3", "d:0:4"], "重なりは1回だけ")

        store.answer("d", "d:0:1", grade: .easy, now: now)
        let stats = store.testRangeStats(range, now: now, calendar: calendar)
        XCTAssertEqual(stats.total, 4)
        XCTAssertEqual(stats.fresh, 3)
        XCTAssertEqual(stats.left, 3, "正解して次がまだ先のカードは今めくらない")

        XCTAssertNil(store.pendingTestRangesKv())
        store.setTestRange("d", range, now: now)
        XCTAssertEqual(store.testRangeOf("d", now: now, calendar: calendar)?.from, 1)
        let kv = try XCTUnwrap(store.pendingTestRangesKv())
        XCTAssertEqual(kv.key, "testRanges")
        store.markTestRangesSent()
        XCTAssertNil(store.pendingTestRangesKv())

        // ほかの端末から届いた範囲で置き換わる。
        let other = CardStore(device: "swift-other")
        XCTAssertTrue(other.applyKv(key: "testRanges", value: kv.value))
        XCTAssertEqual(other.testRanges["d"]?.more, [.init(from: 2, to: 4)])
        XCTAssertFalse(other.testRangesDirty)

        // 端末の中に保存して読み直せる。
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(to: folder)
        let loaded = CardStore(device: "swift-test")
        try loaded.load(from: folder)
        XCTAssertEqual(loaded.testRanges["d"]?.to, 2)
        XCTAssertFalse(loaded.testRangesDirty)

        store.setTestRange("d", nil, now: now)
        XCTAssertNil(store.testRangeOf("d", now: now, calendar: calendar))
    }
}
