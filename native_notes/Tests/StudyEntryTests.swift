import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 編集画面・本棚からの学習の入口: ノートの AI 問題を解く（選び方・採点・記録）と、
/// 教科横断の「今日の復習」（期限の来た付箋と単語帳のカードを合わせる）。
@MainActor
final class StudyEntryTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_780_000_000)
    private let day: TimeInterval = 86_400

    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()

    // MARK: 作る

    private func quiz(_ id: String, ok: Int = 0, ng: Int = 0, lastWrong: Bool = false) -> AIQuizItem {
        var item = AIQuizItem(id: id, question: "問\(id)", choices: ["ア", "イ", "ウ", "エ"], correctIndex: 2,
                              explanation: "解説", createdAt: base)
        item.correctCount = ok
        item.wrongCount = ng
        item.lastWrong = lastWrong
        return item
    }

    private func sticker(_ id: String, ng: Int = 0, due: Date? = nil) -> MarkerSticker {
        var extra = MarkerSticker.newRecordFields
        extra["ng"] = .number(Double(ng))
        if let due { extra["due"] = .string(NoteJSON.formatUTC(due)) }
        return MarkerSticker(id: id, rect: CGRect(x: 10, y: 20, width: 80, height: 20),
                             color: MarkerPalette.defaultColor, extra: extra)
    }

    private func note(_ id: String, subject: String = "", stickers: [MarkerSticker], trashed: Bool = false) -> StudyDocument {
        var doc = StudyDocument.blank(title: "ノート\(id)", now: base, id: id)
        doc.subject = subject
        var page = StudyPage.blank(id: "\(id)-p0")
        page.stickers = stickers
        doc.pages = [page]
        if trashed { doc.extra[StudyDocument.trashedKey] = .string("2026-12-01T00:00:00.000") }
        return doc
    }

    // MARK: AI 問題 — 選び方

    func testAllItemsKeepsNewestBatchFirstAndDropsDuplicateIDs() {
        let batches = [
            AIQuizBatch(id: "new", createdAt: base, items: [quiz("c"), quiz("d")]),
            AIQuizBatch(id: "old", createdAt: base.addingTimeInterval(-day), items: [quiz("a"), quiz("c")]),
        ]
        XCTAssertEqual(AIQuizPractice.allItems(batches).map(\.id), ["c", "d", "a"])
    }

    func testWeakItemsAreOrderedLikeTheWeakPointList() {
        let batches = [AIQuizBatch(id: "b", createdAt: base, items: [
            quiz("never"),
            quiz("onceWrong", ok: 3, ng: 1),
            quiz("lastWrong", ok: 3, ng: 1, lastWrong: true),
            quiz("oftenWrong", ok: 0, ng: 3),
            quiz("allRight", ok: 4),
        ])]
        XCTAssertEqual(AIQuizPractice.items(batches, scope: .weak).map(\.id), ["oftenWrong", "lastWrong", "onceWrong"])
        XCTAssertEqual(AIQuizPractice.items(batches, scope: .unanswered).map(\.id), ["never"])
        XCTAssertEqual(AIQuizPractice.items(batches, scope: .all).count, 5)
    }

    func testSummaryCountsLikeTheOldApp() {
        let s = AIQuizPractice.summary([quiz("a", ok: 2, ng: 1), quiz("b"), quiz("c", ok: 1)])
        XCTAssertEqual(s.total, 3)
        XCTAssertEqual(s.answered, 2)
        XCTAssertEqual(s.unanswered, 1)
        XCTAssertEqual(s.correct, 3)
        XCTAssertEqual(s.attempts, 4)
        XCTAssertEqual(s.weak, 1)
        XCTAssertEqual(s.accuracy ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(AIQuizPractice.detail(s), "3問・正答 3/4・苦手 1")
        XCTAssertNil(AIQuizPractice.summary([quiz("x")]).accuracy)
        XCTAssertEqual(AIQuizPractice.detail(AIQuizPractice.summary([quiz("x")])), "1問・まだ解いていない")
    }

    // MARK: AI 問題 — 採点と記録

    func testGradingComparesWithCorrectIndex() {
        let item = quiz("q")
        XCTAssertTrue(AIQuizPractice.isCorrect(item, choice: 2))
        XCTAssertFalse(AIQuizPractice.isCorrect(item, choice: 0))
        XCTAssertFalse(AIQuizPractice.isCorrect(item, choice: -1))
        XCTAssertFalse(AIQuizPractice.isCorrect(item, choice: 9))
        var broken = item
        broken.choices = ["ア"]
        XCTAssertFalse(AIQuizPractice.isCorrect(broken, choice: 2), "選択肢が無い番号は正解にしない")
    }

    func testRecordingWritesFieldsTheWeakPointListReads() throws {
        var doc = note("n", subject: "日本史", stickers: [])
        doc.extra["chat"] = .array([])
        AIStudyRecords.addQuizBatch(AIQuizBatch(id: "old", createdAt: base, items: [quiz("a")]), to: &doc)
        AIStudyRecords.addQuizBatch(AIQuizBatch(id: "new", createdAt: base, items: [quiz("b")]), to: &doc)

        let later = base.addingTimeInterval(3600)
        let wrong = AIQuizPractice.record(itemID: "a", correct: false, in: &doc, now: later)
        XCTAssertEqual(wrong?.wrongCount, 1)
        XCTAssertEqual(wrong?.lastWrong, true)
        XCTAssertEqual(wrong?.lastReviewedAt, later)
        AIQuizPractice.record(itemID: "b", correct: true, in: &doc, now: later)

        // 苦手の記録が読む形（ng・ok・lw・at）。
        let records = Dictionary(uniqueKeysWithValues: AiQuizRecord.all(in: doc.extra).map { ($0.id, $0) })
        XCTAssertEqual(records["a"]?.wrong, 1)
        XCTAssertEqual(records["a"]?.lastWrong, true)
        XCTAssertNotNil(records["a"]?.lastReviewed)
        XCTAssertEqual(records["b"]?.correct, 1)
        XCTAssertEqual(records["b"]?.wrong, 0)
        let weak = NoteWeakData(document: doc).aiItems.filter { WeakPointScore.isWeak(wrong: $0.wrong) }
        XCTAssertEqual(weak.map(\.id), ["a"])
        XCTAssertEqual(doc.extra["chat"], .array([]), "ほかの項目はそのまま")

        // 次に解く時の「まちがえた問題だけ」に入る。
        XCTAssertEqual(AIQuizPractice.items(AIStudyRecords.quizBatches(doc), scope: .weak).map(\.id), ["a"])

        // 知らない問題なら、ノートを変えない。
        let before = doc
        XCTAssertNil(AIQuizPractice.record(itemID: "none", correct: true, in: &doc, now: later))
        XCTAssertEqual(doc, before)
    }

    // MARK: 今日の復習 — 付箋

    func testDueStickersComeOldestFirstAcrossNotes() {
        let docs = [
            note("a", subject: "日本史", stickers: [
                sticker("a-late", due: base.addingTimeInterval(-day)),
                sticker("a-future", due: base.addingTimeInterval(day)),
                sticker("a-new"),
            ]),
            note("b", subject: "英語", stickers: [
                sticker("b-early", due: base.addingTimeInterval(-3 * day)),
                sticker("b-newWrong", ng: 2),
            ]),
            note("gone", stickers: [sticker("gone-1", due: base.addingTimeInterval(-9 * day))], trashed: true),
        ]
        let due = TodayReview.dueStickers(in: docs, now: base)
        // 期限の無い（まだ出していない）付箋が先で、まちがえた数の多い順。そのあと期限の古い順。
        XCTAssertEqual(due.map(\.id), ["b-newWrong", "a-new", "b-early", "a-late"])
        XCTAssertEqual(due.first?.noteID, "b")
        XCTAssertEqual(TodayReview.dueStickers(in: docs, now: base, limit: 2).map(\.id), ["b-newWrong", "a-new"])
    }

    func testDueStickersAreLimitedToThirty() {
        let many = (0..<40).map { sticker("s\($0)", due: base.addingTimeInterval(-Double($0) * 60)) }
        let due = TodayReview.dueStickers(in: [note("n", stickers: many)], now: base)
        XCTAssertEqual(due.count, TodayReview.stickerLimit)
        XCTAssertEqual(due.first?.id, "s39", "いちばん放置されている付箋から")
    }

    func testNextReviewWhenNothingIsDue() {
        let tomorrowMorning = base.addingTimeInterval(day)
        let docs = [note("a", stickers: [
            sticker("x", due: tomorrowMorning),
            sticker("y", due: tomorrowMorning.addingTimeInterval(60)),
            sticker("z", due: base.addingTimeInterval(5 * day)),
        ])]
        XCTAssertTrue(TodayReview.dueStickers(in: docs, now: base).isEmpty)
        let next = TodayReview.nextStickerReview(in: docs, calendar: calendar)
        XCTAssertEqual(next?.date, tomorrowMorning)
        XCTAssertEqual(next?.count, 2)
        XCTAssertNil(TodayReview.nextStickerReview(in: [note("e", stickers: [sticker("new")])], calendar: calendar))
    }

    // MARK: 今日の復習 — カードと合わせる

    private func cardStore() -> CardStore {
        let store = CardStore(device: "ipad")
        store.setDeck(DeckInfo(id: "words", title: "英単語", subject: "英語"), cards: [
            Flashcard(id: "words:0:1", front: "abandon", answer: "捨てる", dueFrom: "2026-01-01"),
            Flashcard(id: "words:0:2", front: "absorb", answer: "吸収する"),
        ])
        store.setDeck(DeckInfo(id: "plain", title: "教科なし"), cards: [
            Flashcard(id: "plain:0:1", front: "q", answer: "a", dueFrom: "2026-01-01"),
        ])
        // ノートの AI のカード（元のノート n があるときだけ入る）。
        store.setDeck(DeckInfo(id: AICardDeck.deckID(noteID: "n"), title: "ノートnのカード", subject: "日本史"), cards: [
            Flashcard(id: "chat-n:1", front: "鎌倉", answer: "1185", dueFrom: "2026-01-01"),
        ])
        store.setDeck(DeckInfo(id: AICardDeck.deckID(noteID: "deleted"), title: "消したノートのカード"), cards: [
            Flashcard(id: "chat-deleted:1", front: "x", answer: "y", dueFrom: "2026-01-01"),
        ])
        return store
    }

    func testDueCardsSkipDecksOfMissingNotes() {
        let store = cardStore()
        let cards = TodayReview.dueCards(store: store, liveNoteIDs: ["n"], now: base, calendar: calendar)
        XCTAssertEqual(Set(cards.map(\.card.id)), ["words:0:1", "plain:0:1", "chat-n:1"])
        let unknown = TodayReview.dueCards(store: store, liveNoteIDs: nil, now: base, calendar: calendar)
        XCTAssertEqual(unknown.count, 4, "ノートを確かめられない時は外さない")
    }

    func testPlanMergesStickersAndCardsBySubject() {
        let store = cardStore()
        let docs = [
            note("n", subject: "日本史", stickers: [sticker("n1"), sticker("n2", due: base.addingTimeInterval(day))]),
            note("e", subject: "英語", stickers: [sticker("e1", due: base.addingTimeInterval(-day))]),
            note("t", subject: "英語", stickers: [sticker("t1")], trashed: true),
        ]
        let plan = TodayReview.plan(documents: docs, store: store, now: base, calendar: calendar)
        XCTAssertEqual(plan.stickers.map(\.id), ["n1", "e1"])
        XCTAssertEqual(plan.cards.count, 3)
        XCTAssertFalse(plan.isEmpty)
        XCTAssertNil(plan.next, "今日の分がある時は次の日を出さない")
        XCTAssertEqual(plan.subjects, [
            TodayReview.SubjectCount(subject: "日本史", stickers: 1, cards: 1),
            TodayReview.SubjectCount(subject: "英語", stickers: 1, cards: 1),
            TodayReview.SubjectCount(subject: WeakPointReport.noSubject, stickers: 0, cards: 1),
        ])

        let picked = TodayReview.filter(plan, subject: "英語",
                                        noteSubjects: ["n": "日本史", "e": "英語"],
                                        deckSubjects: ["words": "英語", "plain": "", "chat-n": "日本史"])
        XCTAssertEqual(picked.stickers.map(\.id), ["e1"])
        XCTAssertEqual(picked.cards.map(\.card.id), ["words:0:1"])
        let none = TodayReview.filter(plan, subject: WeakPointReport.noSubject,
                                      noteSubjects: ["n": "日本史", "e": "英語"],
                                      deckSubjects: ["words": "英語", "plain": "", "chat-n": "日本史"])
        XCTAssertEqual(none.cards.map(\.card.id), ["plain:0:1"])
    }

    func testPlanWithoutCardsShowsNextReview() {
        let docs = [note("a", stickers: [sticker("x", due: base.addingTimeInterval(2 * day))])]
        let plan = TodayReview.plan(documents: docs, store: nil, now: base, calendar: calendar)
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.next?.count, 1)
        XCTAssertTrue(plan.subjects.isEmpty)
    }

    func testDoneMarkResetsWhenTheDayChanges() throws {
        let suite = "StudyEntryTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let done = TodayReviewDoneStore(defaults: defaults)
        XCTAssertFalse(done.isDone(now: base, calendar: calendar))
        done.markDone(now: base, calendar: calendar)
        XCTAssertTrue(done.isDone(now: base.addingTimeInterval(60), calendar: calendar))
        XCTAssertFalse(done.isDone(now: base.addingTimeInterval(day), calendar: calendar))
    }
}
