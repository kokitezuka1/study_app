import XCTest
@testable import PrintNoteNotes

/// 今日の復習の選び方: 1日の上限・教科と束ごとの出す量・忘れかけから出す順・後の日に回す分。
@MainActor
final class ReviewLimitTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()
    private let day = FsrsScheduler.day

    private var now: Date { calendar.date(from: DateComponents(year: 2030, month: 1, day: 10, hour: 9))! }

    private func defaults() -> UserDefaults {
        let name = "ReviewLimitTests"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// 期限の来たカードを count 枚入れた束。
    private func add(_ store: CardStore, _ id: String, subject: String, title: String? = nil, due count: Int, fresh: Int = 0) {
        store.setDeck(DeckInfo(id: id, title: title ?? id, subject: subject),
                      cards: (0..<(count + fresh)).map { Flashcard(id: "\(id):\($0)", front: "q\($0)", answer: "a", no: "\($0 + 1)") })
        for i in 0..<count {
            let last = now.addingTimeInterval(-Double(5 + i % 20) * day)
            store.restore(id, "\(id):\(i)", to: CardProgress(
                stability: 3, difficulty: 5, phase: .review, due: last.addingTimeInterval(3 * day).millis,
                last: last.millis, reps: 2
            ))
        }
    }

    private func counts(_ items: [StudySession.Item]) -> [String: Int] {
        items.reduce(into: [:]) { $0[$1.deck, default: 0] += 1 }
    }

    private func bigStore() -> CardStore {
        let store = CardStore(device: "ipad")
        add(store, "kobun", subject: "古文", due: 80)
        add(store, "words", subject: "英語", due: 500)
        add(store, "usage", subject: "英語", due: 500)
        add(store, "test", subject: "英語", title: "英検の単語", due: 300)
        add(store, "history", subject: "世界史", due: 250)
        add(store, "small", subject: "そのほか", due: 3)
        return store
    }

    // MARK: 上限

    func testDailyLimitAndNothingIsLost() {
        let store = bigStore()
        let before = store.mergedProgress("words")
        let picks = store.reviewPicks(limit: 60, now: now, calendar: calendar)
        XCTAssertEqual(picks.today.count, 60)
        XCTAssertEqual(picks.later, 1633 - 60)
        XCTAssertEqual(picks.more.count, ReviewLimitSettings.extraBatch)
        let today = Set(picks.today.map(StudySession.resumeKey))
        XCTAssertEqual(today.count, 60, "同じカードを二度出さない")
        XCTAssertTrue(today.isDisjoint(with: picks.more.map(StudySession.resumeKey)), "「もっとやる」は今日の分と重ならない")
        XCTAssertEqual(store.mergedProgress("words"), before, "選ぶだけで、期限も覚え具合も書き換えない")
        XCTAssertEqual(store.statsOf("words", now: now, calendar: calendar).due, 500)
        XCTAssertEqual(store.select(CardRange(deck: "words", by: .no, from: 1, to: 200), now: now, calendar: calendar).count, 200,
                       "範囲の指定は上限で減らない")
    }

    func testNoLimitGivesEverything() {
        let picks = bigStore().reviewPicks(limit: nil, now: now, calendar: calendar)
        XCTAssertEqual(picks.today.count, 1633)
        XCTAssertEqual(picks.later, 0)
        XCTAssertTrue(picks.more.isEmpty)
    }

    func testAnsweredCardsCountTowardTheLimit() {
        let store = bigStore()
        var seen: Set<String> = []
        let first = store.reviewPicks(limit: 60, now: now, calendar: calendar).today
        for (i, item) in first.prefix(25).enumerated() {
            store.answer(item.deck, item.card.id, grade: .good, now: now.addingTimeInterval(Double(i)))
            seen.insert(StudySession.resumeKey(item))
        }
        let later = now.addingTimeInterval(3600)
        let rest = store.reviewPicks(limit: 60, now: later, calendar: calendar)
        XCTAssertEqual(rest.done, 25)
        XCTAssertEqual(rest.today.count, 35, "残りだけを出す")
        XCTAssertTrue(seen.isDisjoint(with: rest.today.map(StudySession.resumeKey)))
        for item in rest.today { store.answer(item.deck, item.card.id, grade: .good, now: later) }
        let end = store.reviewPicks(limit: 60, now: later, calendar: calendar)
        XCTAssertTrue(end.today.isEmpty, "今日の分を終えたら、次の60枚は出てこない")
        XCTAssertEqual(end.more.count, 30, "続けたければ出せる")
        XCTAssertEqual(store.reviewPicks(limit: 60, now: now.addingTimeInterval(day), calendar: calendar).today.count, 60,
                       "次の日はまた上限まで")
    }

    func testNewlyLearnedAndPlannedCardsDoNotUseTheLimit() {
        let store = CardStore(device: "ipad")
        add(store, "words", subject: "英語", due: 50, fresh: 20)
        // 今日はじめて覚えたカード。
        for i in 50..<60 { store.answer("words", "words:\(i)", grade: .good, now: now) }
        XCTAssertEqual(store.reviewPicks(limit: 20, now: now, calendar: calendar).today.count, 20)
        // 今日の予定に No.1–30 が入っている: そちらで出すので、今日の復習には入れず、めくっても数えない。
        store.plannedRanges = { [CardRange(deck: "words", by: .no, from: 1, to: 30)] }
        store.answer("words", "words:0", grade: .good, now: now)
        let picks = store.reviewPicks(limit: nil, now: now, calendar: calendar)
        XCTAssertEqual(Set(picks.today.compactMap(\.card.number)), Set(31...50))
        XCTAssertEqual(picks.done, 0)
        // 「全部」や「今日の復習」の指定は、範囲ではないので外さない。
        store.plannedRanges = { [CardRange(deck: "words", by: .due), CardRange(deck: "words")] }
        XCTAssertEqual(store.reviewPicks(limit: nil, now: now, calendar: calendar).today.count, 49)
    }

    // MARK: 教科と束の配分

    func testPrioritySubjectsComeFirstAndGetMore() {
        let picks = bigStore().reviewPicks(limit: 60, now: now, calendar: calendar)
        let c = counts(picks.today)
        XCTAssertEqual(picks.today.first?.deck, "kobun", "優先の教科から出す")
        XCTAssertGreaterThanOrEqual(c["kobun"] ?? 0, 30, "優先の教科が半分以上")
        let english = (c["words"] ?? 0) + (c["usage"] ?? 0) + (c["test"] ?? 0)
        XCTAssertLessThanOrEqual(abs(english - (c["history"] ?? 0)), 1, "束の多い教科に偏らない")
        XCTAssertGreaterThan(c["words"] ?? 0, c["test"] ?? 0, "少なめの束は同じ教科の中でも少ない")
        XCTAssertGreaterThan(c["test"] ?? 0, 0, "少なめでも少しずつ出す")
        XCTAssertEqual(c["small"], 3)
    }

    func testSpareRoomGoesToOtherSubjects() {
        let store = CardStore(device: "ipad")
        add(store, "kobun", subject: "古文", due: 5)
        add(store, "words", subject: "英語", due: 100)
        XCTAssertEqual(counts(store.reviewPicks(limit: 60, now: now, calendar: calendar).today), ["kobun": 5, "words": 55])
    }

    func testShareNeverTakesBackWhenTotalGrows() {
        let groups = [ReviewAllocation.Group(weight: 6, given: 3, left: 20), .init(weight: 2, given: 0, left: 50),
                      .init(weight: 1, given: 10, left: 50), .init(weight: 0, given: 0, left: 9)]
        var last = [0, 0, 0, 0]
        for total in 0...130 {
            let now = ReviewAllocation.share(total, among: groups)
            XCTAssertEqual(now.reduce(0, +), min(total, 120))
            XCTAssertTrue(zip(now, last).allSatisfy { $0 >= $1 })
            last = now
        }
        XCTAssertEqual(last, [20, 50, 50, 0])
    }

    func testPrioritySettings() {
        let d = defaults()
        let kobun = DeckInfo(id: "k", title: "単語", subject: "古文")
        let exam = DeckInfo(id: "e", title: "英検 単語", subject: "英語")
        func p(_ info: DeckInfo) -> ReviewPriority { ReviewLimitSettings.priority(for: info.id, info: info, defaults: d) }
        XCTAssertEqual(p(kobun), .high)
        XCTAssertEqual(p(exam), .low)
        XCTAssertEqual(p(DeckInfo(id: "w", title: "単語", subject: "英語")), .normal)
        XCTAssertEqual(p(DeckInfo(id: "miss-1", title: "間違えた問題", subject: "英語")), .top)
        XCTAssertEqual(p(DeckInfo(id: "c", title: "古文単語", subject: "古文")), .top)
        ReviewLimitSettings.setSubjectOverride(.high, for: "英語", defaults: d)
        XCTAssertEqual(p(DeckInfo(id: "w", title: "単語", subject: "英語")), .high)
        XCTAssertEqual(p(exam), .low, "題で決まる束は、教科の設定より先")
        ReviewLimitSettings.setDeckOverride(.rest, for: "e", defaults: d)
        XCTAssertEqual(p(exam), .rest)
        ReviewLimitSettings.setDeckOverride(nil, for: "e", defaults: d)
        XCTAssertEqual(p(exam), .low)

        XCTAssertEqual(ReviewLimitSettings.limit(defaults: d), ReviewLimitSettings.defaultLimit)
        ReviewLimitSettings.setLimit(100, defaults: d)
        XCTAssertEqual(ReviewLimitSettings.limit(defaults: d), 100)
        ReviewLimitSettings.setLimit(nil, defaults: d)
        XCTAssertNil(ReviewLimitSettings.limit(defaults: d))
    }

    func testTopDeckTakesItsCardsFirst() {
        let store = CardStore(device: "ipad")
        add(store, "core", subject: "古文", title: "古文単語", due: 60)
        add(store, "kobunGrammar", subject: "古文", due: 300)
        add(store, "kanbun", subject: "漢文", due: 300)
        add(store, "words", subject: "英語", due: 500)
        let picks = store.reviewPicks(limit: 100, now: now, calendar: calendar)
        let c = counts(picks.today)
        XCTAssertEqual(picks.today.count, 100)
        XCTAssertEqual(c["core"], 60, "最優先の束は、期限が来た分を全部")
        XCTAssertEqual(picks.today.first?.deck, "core")
        XCTAssertEqual(c["kobunGrammar"], c["kanbun"], "残りの枠は、今までどおり教科で分ける")
        XCTAssertGreaterThan(c["words"] ?? 0, 0)
        XCTAssertEqual(counts(store.reviewPicks(limit: 40, now: now, calendar: calendar).today), ["core": 40], "上限は超えない")
        // 最優先を途中までめくっても、残りはまだ先に出る。
        for item in picks.today.prefix(20) { store.answer(item.deck, item.card.id, grade: .good, now: now) }
        let rest = store.reviewPicks(limit: 100, now: now.addingTimeInterval(60), calendar: calendar)
        XCTAssertEqual(rest.today.count, 80)
        XCTAssertEqual(counts(rest.today)["core"], 40)
        XCTAssertTrue(Set(rest.today.map(StudySession.resumeKey)).isDisjoint(with: rest.more.map(StudySession.resumeKey)))
    }

    func testCardsNeverOpenedComeAfterReviews() {
        let store = CardStore(device: "ipad")
        add(store, "words", subject: "英語", due: 20)
        let old = store.cardsOf("words")
        store.setDeck(DeckInfo(id: "words", title: "words", subject: "英語"), cards:
            (0..<30).map { Flashcard(id: "new:\($0)", front: "n\($0)", answer: "a", dueFrom: "2030-01-01") } + old)
        let ids = store.reviewPicks(limit: 25, now: now, calendar: calendar).today.map(\.card.id)
        XCTAssertTrue(ids.prefix(20).allSatisfy { $0.hasPrefix("words:") }, "めくったことのあるカードが先")
        XCTAssertTrue(ids.suffix(5).allSatisfy { $0.hasPrefix("new:") })
    }

    func testRestDeckIsLeftOut() {
        let pools = [
            ReviewDeckPool(deck: "a", subject: "英語", priority: .rest, cards: [Flashcard(id: "a1", front: "x", answer: "y")], done: 4),
            ReviewDeckPool(deck: "b", subject: "英語", priority: .low, cards: [Flashcard(id: "b1", front: "x", answer: "y")], done: 1),
        ]
        let picks = ReviewPicks.choose(pools, limit: 10)
        XCTAssertEqual(picks.today.map(\.deck), ["b"])
        XCTAssertEqual(picks.done, 1)
        XCTAssertEqual(picks.later, 0)
    }

    // MARK: 束の中の順

    func testFadingCardsComeFirstWithOneInThreeWaiting() {
        func c(_ margin: Double, due: Int64, weak: Bool = false, urgent: Bool = false) -> ReviewCandidate {
            ReviewCandidate(urgent: urgent, weak: weak, margin: margin, due: due)
        }
        let list = [
            c(-0.5, due: 1), c(-0.01, due: 50), c(-0.02, due: 40), c(-0.4, due: 2),
            c(-0.03, due: 30), c(-0.1, due: 20, weak: true), c(-0.6, due: 60, urgent: true),
        ]
        // 急ぐもの(6) → 忘れかけ(1) → 苦手(5) → 忘れかけ(2, 4) → 長く待っているもの(0) → 残り(3)
        XCTAssertEqual(ReviewCandidate.order(list), [6, 1, 5, 2, 4, 0, 3])
        XCTAssertEqual(ReviewCandidate.order([]), [])
    }

    func testTestRangeComesFirst() {
        let store = CardStore(device: "ipad")
        add(store, "words", subject: "英語", due: 200)
        add(store, "kobun", subject: "古文", due: 200)
        store.setTestRange("words", CardTestRange(deck: "words", from: 150, to: 159), now: now)
        let undated = store.reviewPicks(limit: 60, now: now, calendar: calendar).today
        XCTAssertEqual(Set(undated.filter { $0.deck == "words" }.prefix(10).compactMap(\.card.number)), Set(150...159))
        XCTAssertGreaterThan(counts(undated)["kobun"] ?? 0, 40, "日付の無い範囲は、束の中の順だけを変える")
        store.setTestRange("words", CardTestRange(deck: "words", from: 150, to: 159, date: "2030-01-15"), now: now)
        let soon = counts(store.reviewPicks(limit: 60, now: now, calendar: calendar).today)
        XCTAssertEqual(soon["words"], 30, "テストが7日以内なら、その束も優先と同じ量")
        store.setTestRange("words", CardTestRange(deck: "words", from: 150, to: 159, date: "2030-01-20"), now: now)
        XCTAssertEqual(counts(store.reviewPicks(limit: 60, now: now, calendar: calendar).today)["words"], 12)
    }

    // MARK: 間隔

    func testPriorityChangesTheNextInterval() {
        let p = CardProgress(stability: 20, difficulty: 5, phase: .review, due: now.millis,
                             last: now.addingTimeInterval(-20 * day).millis, reps: 4)
        for pace in ReviewPace.allCases {
            func days(_ priority: ReviewPriority) -> Double {
                Double(CardScheduling.schedule(p, grade: .good, now: now, pace: pace, priority: priority).due - now.millis) / (day * 1000)
            }
            XCTAssertLessThan(days(.high), days(.normal))
            XCTAssertLessThan(days(.normal), days(.low))
            XCTAssertEqual(CardScheduling.schedule(p, grade: .good, now: now, pace: pace),
                           CardScheduling.schedule(p, grade: .good, now: now, pace: pace, priority: .normal))
            // 覚え具合（安定度・難しさ）は、出す量で変わらない。変わるのは次に出す日だけ。
            XCTAssertEqual(CardScheduling.schedule(p, grade: .good, now: now, pace: pace, priority: .high).stability,
                           CardScheduling.schedule(p, grade: .good, now: now, pace: pace, priority: .low).stability)
        }
    }

    // MARK: 続き・見通し

    func testOldSessionIsNotContinuedOnAnotherDay() {
        let saved = JSONValue.object(["left": .array([]), "at": .number(Double(now.millis))])
        XCTAssertTrue(StudySession.isSameDay(saved, as: now.addingTimeInterval(3600), calendar: calendar))
        XCTAssertFalse(StudySession.isSameDay(saved, as: now.addingTimeInterval(day), calendar: calendar))
    }

    func testForecastCatchesUpFasterWithAHigherLimit() throws {
        let forecast = bigStore().forecast()
        XCTAssertEqual(forecast.cards.count, 1633)
        let slow = forecast.run(limit: 100, from: now)
        let fast = forecast.run(limit: 200, from: now)
        let all = forecast.run(limit: nil, from: now)
        XCTAssertEqual(all.days, 1)
        XCTAssertEqual(fast.perDay, 200)
        XCTAssertGreaterThan(fast.minutes, slow.minutes)
        XCTAssertLessThan(try XCTUnwrap(fast.days), slow.days ?? .max)
    }

    func testPlanUsesTheLimit() {
        let store = bigStore()
        let plan = TodayReview.plan(documents: [], store: store, cardLimit: 60, now: now, calendar: calendar)
        XCTAssertEqual(plan.cards.count, 60)
        XCTAssertEqual(plan.moreCards.count, 30)
        XCTAssertEqual(plan.cardsLater, 1573)
        XCTAssertEqual(plan.subjects.reduce(0) { $0 + $1.cards }, 60, "教科別の数も、今日の分だけ")
        XCTAssertEqual(TodayReview.dueCards(store: store, liveNoteIDs: nil, now: now, calendar: calendar).count, 1633)
    }
}
