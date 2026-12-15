import Foundation
import XCTest
@testable import PrintNoteNotes

/// ホームの「今日の復習を始める」（Cards/TodayReviewStart.swift）: 最初に開く段・枠の字・通知の目印・クイックアクション。
final class TodayReviewStartTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 9))!
    }

    // MARK: 最初に開く段

    func testStickersComeFirstThenCards() {
        XCTAssertEqual(TodayReviewStart.firstStep(stickers: 3, stickersDone: false, cards: 9), .stickers)
        XCTAssertEqual(TodayReviewStart.firstStep(stickers: 3, stickersDone: false, cards: 0), .stickers)
        // 暗記マーカーが無い・今日の分を済ませた日は、カードから。
        XCTAssertEqual(TodayReviewStart.firstStep(stickers: 0, stickersDone: false, cards: 9), .cards)
        XCTAssertEqual(TodayReviewStart.firstStep(stickers: 3, stickersDone: true, cards: 9), .cards)
    }

    func testNothingDueShowsOnlyTheOverview() {
        XCTAssertEqual(TodayReviewStart.firstStep(stickers: 0, stickersDone: false, cards: 0), .overview)
        XCTAssertEqual(TodayReviewStart.firstStep(stickers: 4, stickersDone: true, cards: 0), .overview)
    }

    // MARK: 枠の字

    func testActiveButtonShowsTotalAndBreakdown() {
        var d = TodayDashboard()
        d.stickersDue = 3
        d.cardsDue = 9
        XCTAssertTrue(d.canStartReview)
        XCTAssertEqual(d.reviewTotal, 12)
        XCTAssertEqual(d.reviewStartTitle, "今日の復習を始める")
        XCTAssertEqual(d.reviewStartHeading, "今日の復習")
        XCTAssertEqual(d.reviewUnit, "件")
        XCTAssertEqual(d.reviewStartDetail(calendar: calendar), "暗記マーカー 3問 ・ カード 9枚")
        XCTAssertEqual(d.reviewStartSpoken(calendar: calendar), "今日の復習を始める、12件、暗記マーカー 3問 ・ カード 9枚")
    }

    func testUnitFollowsWhatIsDue() {
        var cardsOnly = TodayDashboard()
        cardsOnly.cardsDue = 12
        XCTAssertEqual(cardsOnly.reviewUnit, "枚")
        XCTAssertEqual(cardsOnly.reviewStartDetail(calendar: calendar), "カード 12枚")

        var stickersOnly = TodayDashboard()
        stickersOnly.stickersDue = 5
        stickersOnly.cardsDue = nil
        XCTAssertEqual(stickersOnly.reviewUnit, "問")
        XCTAssertEqual(stickersOnly.reviewStartDetail(calendar: calendar), "暗記マーカー 5問")
    }

    func testFinishedDayIsCalm() {
        // 今日の暗記マーカーを済ませ、カードも無い: 「今日の復習は終わり」。
        let done = TodayDashboard.make(
            agenda: nil, isChecked: { _ in false }, today: "2026-12-15", date: date(2026, 12, 15),
            stickersDue: 5, stickersDone: true, nextStickerReview: nil, cardsDue: 0,
            assignmentsTodo: 0, classQuestionsOpen: 0, goal: nil, calendar: calendar
        )
        XCTAssertFalse(done.canStartReview)
        XCTAssertEqual(done.reviewStartHeading, "今日の復習は終わり")
        XCTAssertEqual(done.reviewStartTitle, "今日の復習は終わり")
        XCTAssertEqual(done.reviewStartDetail(calendar: calendar), "今日の分はすべて済みました")
        XCTAssertEqual(done.reviewStartSpoken(calendar: calendar), "今日の復習は終わり、今日の分はすべて済みました")

        // 済ませても、カードが残っていれば押せる。
        var withCards = done
        withCards.cardsDue = 4
        XCTAssertTrue(withCards.canStartReview)
        XCTAssertEqual(withCards.reviewStartDetail(calendar: calendar), "カード 4枚")
    }

    func testNoReviewTodayTellsTheNextDay() {
        let d = TodayDashboard.make(
            agenda: nil, isChecked: { _ in false }, today: "2026-12-15", date: date(2026, 12, 15),
            stickersDue: 0, stickersDone: false, nextStickerReview: date(2026, 12, 18), cardsDue: 0,
            assignmentsTodo: 0, classQuestionsOpen: 0, goal: nil, calendar: calendar
        )
        XCTAssertFalse(d.canStartReview)
        XCTAssertEqual(d.reviewStartDetail(calendar: calendar), "次の復習は 12/18")

        let empty = TodayDashboard()
        XCTAssertEqual(empty.reviewStartDetail(calendar: calendar), "復習の日が来たものはありません")
    }

    // MARK: 入口

    func testReviewNotificationPayload() {
        XCTAssertTrue(TodayReviewStart.isReviewNotification("review"))
        XCTAssertFalse(TodayReviewStart.isReviewNotification("agenda:2026-12-15:b1"))
        // 予定の通知の目印としては読まない（予定の画面を開かない）。
        XCTAssertNil(AgendaNotificationTarget(payload: TodayReviewStart.notificationPayload))
    }

    func testQuickActionStartsTodayReview() {
        let specs = QuickAction.specs(recent: nil, scanAvailable: true)
        XCTAssertEqual(specs.map(\.action), [.newNote, .todayReview, .scan, .agenda, .secretary])
        let review = specs.first { $0.action == .todayReview }
        XCTAssertEqual(review?.title, "今日の復習")
        XCTAssertEqual(QuickAction(type: "printnote.quick.todayReview"), .todayReview)
    }
}
