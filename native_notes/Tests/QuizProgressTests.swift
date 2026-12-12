import XCTest
@testable import PrintNoteNotes

/// 暗記の途中経過（今のアプリの quiz_progress.dart と同じ決まり）と、暗記の1回分の流れ。
@MainActor
final class QuizProgressTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_780_000_000)

    func testJSONRoundTripAndBrokenValues() {
        let p = QuizProgress(round: ["a", "b", "c"], answers: ["a": true, "b": false], wrong: ["b"], index: 2,
                             roundNo: 1, savedAt: t0)
        XCTAssertEqual(QuizProgress(json: p.json), p)
        XCTAssertEqual(p.json.objectValue?["savedAt"], .number(Double(t0.millis)))
        XCTAssertNil(QuizProgress(json: .object(["round": .array([])])), "欠けていれば捨てる")
        XCTAssertNil(QuizProgress(json: .object([
            "round": .array([.number(1)]), "answers": .object([:]), "wrong": .array([]),
            "index": .number(0), "roundNo": .number(0), "savedAt": .number(0),
        ])), "id が文字でなければ捨てる")
    }

    func testFreshnessAndKeys() {
        let p = QuizProgress(round: ["a"], savedAt: t0)
        XCTAssertTrue(p.isFresh(now: t0.addingTimeInterval(23 * 3600)))
        XCTAssertFalse(p.isFresh(now: t0.addingTimeInterval(25 * 3600)))
        XCTAssertEqual(QuizProgress.keyForNote("n1", weak: true), "quizProgress:n1:weak")
        XCTAssertEqual(QuizProgress.keyForNote("n1", weak: false), "quizProgress:n1:all")
        XCTAssertEqual(QuizProgress.kvKey("quizProgress:n1:all"), "quiz:n1:all")
        XCTAssertEqual(QuizProgress.kvKey("other"), "quiz:other")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9)) ?? t0
        XCTAssertEqual(QuizProgress.keyForToday(day, calendar: calendar), "quizProgress:today:2026-12-12")
    }

    func testMergeTakesNewerAndUnitesAnswersInTheSameRound() {
        let a = QuizProgress(round: ["a", "b", "c", "d"], answers: ["a": true, "x": false], wrong: ["x"], index: 1,
                             roundNo: 0, savedAt: t0)
        let b = QuizProgress(round: ["a", "b", "c", "d"], answers: ["b": false, "c": true], wrong: ["b"], index: 3,
                             roundNo: 0, savedAt: t0.addingTimeInterval(60))
        let m = QuizProgress.merge(a, b)
        XCTAssertEqual(m.answers, ["a": true, "b": false, "c": true, "x": false])
        XCTAssertEqual(m.wrong, ["b", "x"], "周の順、周に無い×は後ろ")
        XCTAssertEqual(m.index, 3)
        XCTAssertEqual(m.savedAt, b.savedAt)
        XCTAssertEqual(QuizProgress.merge(b, a), m, "どちらから合わせても同じ")

        let retry = QuizProgress(round: ["b"], answers: [:], wrong: [], index: 0, roundNo: 1, savedAt: t0.addingTimeInterval(120))
        XCTAssertEqual(QuizProgress.merge(a, retry), retry, "周が違えば新しいほうだけ")
    }

    func testResolveDropsRemovedAndAppendsNewInFirstRound() {
        let p = QuizProgress(round: ["a", "b", "c"], answers: ["a": true, "c": false], wrong: ["c"], index: 2,
                             roundNo: 0, savedAt: t0)
        let r = p.resolve(["a", "c", "d"])
        XCTAssertEqual(r?.round, ["a", "c", "d"])
        XCTAssertEqual(r?.answers, ["a": true, "c": false])
        XCTAssertEqual(r?.wrong, ["c"])
        XCTAssertEqual(r?.index, 2, "保存の位置から巡回して、次の未回答（d）")
        XCTAssertEqual(r?.remaining, 1)
        XCTAssertEqual(r?.finished, false)

        let retry = QuizProgress(round: ["b", "c"], answers: ["c": true], wrong: [], index: 0, roundNo: 1, savedAt: t0)
        XCTAssertEqual(retry.resolve(["a", "b", "c", "d"])?.round, ["b", "c"], "やり直しの周には新しい付箋を足さない")
        XCTAssertEqual(retry.resolve(["a", "b", "c", "d"])?.index, 0)
        XCTAssertNil(retry.resolve(["z"]), "残る付箋が無ければ nil")

        let done = QuizProgress(round: ["a"], answers: ["a": false], wrong: ["a"], index: 0, roundNo: 0, savedAt: t0)
        XCTAssertEqual(done.resolve(["a"])?.finished, true)
    }

    func testFromReviewsUsesTheLastBurst() {
        let targets = ["a", "b", "c", "d"]
        let reviews = [
            // 2時間前のかたまり（30分以上あいているので使わない）。
            NoteReviewRecord(stickerID: "d", pageID: "p", at: t0.addingTimeInterval(-7_200), correct: false),
            NoteReviewRecord(stickerID: "a", pageID: "p", at: t0.addingTimeInterval(-600), correct: false),
            NoteReviewRecord(stickerID: "b", pageID: "p", at: t0.addingTimeInterval(-500), correct: true),
            NoteReviewRecord(stickerID: "a", pageID: "p", at: t0.addingTimeInterval(-400), correct: true),
            NoteReviewRecord(stickerID: "zz", pageID: "p", at: t0.addingTimeInterval(-300), correct: false),
        ]
        let p = QuizProgress.fromReviews(reviews, targets: targets, now: t0)
        XCTAssertEqual(p?.answers, ["a": true, "b": true], "同じ付箋は最新の判定")
        XCTAssertEqual(p?.wrong, [])
        XCTAssertEqual(p?.index, 2)
        XCTAssertEqual(p?.round, targets)
        XCTAssertNil(QuizProgress.fromReviews([], targets: targets, now: t0))
        let all = targets.map { NoteReviewRecord(stickerID: $0, pageID: "p", at: t0.addingTimeInterval(-60), correct: true) }
        XCTAssertNil(QuizProgress.fromReviews(all, targets: targets, now: t0), "全部答えていれば nil")
        let old = [NoteReviewRecord(stickerID: "a", pageID: "p", at: t0.addingTimeInterval(-7 * 3600), correct: true)]
        XCTAssertNil(QuizProgress.fromReviews(old, targets: targets, now: t0), "6時間より前は使わない")
    }

    func testSessionFlowAndRetry() {
        var s = StickerQuizSession(targets: ["a", "b", "c"])
        XCTAssertEqual(s.current, "a")
        XCTAssertTrue(s.select("c"))
        XCTAssertTrue(s.revealed)
        XCTAssertEqual(s.answer(.again), "c")
        XCTAssertEqual(s.current, "a", "c の次から巡回して、次の未回答")
        XCTAssertFalse(s.revealed)
        XCTAssertFalse(s.select("c"), "答えた付箋は選べない")
        s.answer(.good)
        s.answer(.hard)
        XCTAssertTrue(s.finished)
        XCTAssertNil(s.current)
        XCTAssertEqual(s.wrong, ["c"])
        XCTAssertEqual(s.correctCount, 2)
        XCTAssertEqual(s.progress(now: t0)?.wrong, ["c"], "×があれば保存は残す")

        s.startRound(retry: true)
        XCTAssertEqual(s.round, ["c"])
        XCTAssertEqual(s.roundNo, 1)
        s.answer(.good)
        XCTAssertTrue(s.finished)
        XCTAssertNil(s.progress(now: t0), "全部終わって×も無ければ保存を消す")

        s.startRound(retry: false)
        XCTAssertEqual(s.round, ["a", "b", "c"])
        XCTAssertEqual(s.roundNo, 0)
        XCTAssertTrue(StickerQuizSession(targets: []).finished)
    }

    func testSessionRestore() {
        var s = StickerQuizSession(targets: ["a", "b", "c"])
        let p = QuizProgress(round: ["a", "b", "c"], answers: ["a": false], wrong: ["a"], index: 1, roundNo: 0, savedAt: t0)
        s.restore(p.resolve(["a", "b", "c"])!)
        XCTAssertEqual(s.current, "b")
        XCTAssertEqual(s.answeredCount, 1)
        XCTAssertEqual(s.wrong, ["a"])
    }

    func testStoreReadsWritesAndAppliesKv() throws {
        let suite = "quiz-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = QuizProgressStore(defaults: defaults)
        let key = QuizProgress.keyForNote("n", weak: false)
        let p = QuizProgress(round: ["a", "b"], answers: ["a": true], wrong: [], index: 1, roundNo: 0, savedAt: t0)
        store.write(key, p)
        XCTAssertEqual(store.read(key, now: t0), p)
        XCTAssertNil(store.read(key, now: t0.addingTimeInterval(25 * 3600)), "24時間を過ぎたら使わない")
        XCTAssertEqual(store.pendingKv().map { $0.key }, ["quiz:n:all"])

        // ほかの端末の新しい進み具合を合わせる。
        let remote = QuizProgress(round: ["a", "b"], answers: ["b": false], wrong: ["b"], index: 0, roundNo: 0,
                                  savedAt: t0.addingTimeInterval(60))
        store.applyKv(key: "quiz:n:all", value: remote.json, edited: remote.savedAt.millis)
        XCTAssertEqual(store.read(key, now: t0)?.answers, ["a": true, "b": false])

        // ほかの端末で終わった（こちらの保存のほうが古い）なら消す。
        store.applyKv(key: "quiz:n:all", value: nil, edited: t0.addingTimeInterval(120).millis)
        XCTAssertNil(store.read(key, now: t0))

        store.write(key, p)
        store.applyKv(key: "quiz:n:all", value: .null, edited: t0.addingTimeInterval(-60).millis)
        XCTAssertNotNil(store.read(key, now: t0), "こちらのほうが新しければ残す")

        store.clear(key)
        XCTAssertNil(store.read(key, now: t0))
        XCTAssertEqual(store.pendingKv().first?.value, .null)
        store.markSent()
        XCTAssertTrue(store.pendingKv().isEmpty)
    }
}
