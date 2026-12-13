import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// 本棚のホームの並び（Library/HomeLayout.swift）。今のアプリ（library_screen.dart）の決まりと同じか確かめる。
final class HomeLayoutTests: XCTestCase {
    // MARK: 並べ方

    func testPhoneWindowUsesThePhoneHome() {
        // iPhone（縦）: 今日のタスク → 復習 → 目標。次にやる予定は3行。
        let layout = HomeLayout.make(windowWidth: 390, contentWidth: 390)
        XCTAssertEqual(layout.arrangement, .phone)
        XCTAssertEqual(layout.metricsPerRow, 2)
        XCTAssertEqual(layout.upcomingLimit, 3)
    }

    func testWideIPadPutsTheGoalBesideTheTodayPanel() {
        // iPad 横（1194）でサイドバーを出した時: 一覧の幅は 760 以上 → 横並び、数字の帯は1行、予定は3行。
        let layout = HomeLayout.make(windowWidth: 1194, contentWidth: 874)
        XCTAssertEqual(layout.arrangement, .sideBySide)
        XCTAssertNil(layout.metricsPerRow)
        XCTAssertEqual(layout.upcomingLimit, 3)
    }

    func testPortraitIPadStacksAndUsesTwoByTwo() {
        // iPad 縦（834）: 窓が 1100 より狭いので 2×2・予定2行。一覧の幅が 760 より狭いので縦に積む。
        let layout = HomeLayout.make(windowWidth: 834, contentWidth: 514)
        XCTAssertEqual(layout.arrangement, .stacked)
        XCTAssertEqual(layout.metricsPerRow, 2)
        XCTAssertEqual(layout.upcomingLimit, 2)
    }

    func testBoundaries() {
        // 600 ちょうどは iPhone の並びではない。760 ちょうどは横並び。1100 ちょうどは1行。
        XCTAssertNotEqual(HomeLayout.make(windowWidth: 600, contentWidth: 600).arrangement, .phone)
        XCTAssertEqual(HomeLayout.make(windowWidth: 599, contentWidth: 599).arrangement, .phone)
        XCTAssertEqual(HomeLayout.make(windowWidth: 900, contentWidth: 760).arrangement, .sideBySide)
        XCTAssertEqual(HomeLayout.make(windowWidth: 900, contentWidth: 759).arrangement, .stacked)
        XCTAssertNil(HomeLayout.make(windowWidth: 1100, contentWidth: 800).metricsPerRow)
        XCTAssertEqual(HomeLayout.make(windowWidth: 1099, contentWidth: 800).metricsPerRow, 2)
    }

    func testRowsSplitTheMetricStrip() {
        let twoByTwo = HomeLayout.make(windowWidth: 834, contentWidth: 514)
        XCTAssertEqual(twoByTwo.rows(of: [1, 2, 3, 4]), [[1, 2], [3, 4]])
        XCTAssertEqual(twoByTwo.rows(of: [1, 2, 3]), [[1, 2], [3]])
        let wide = HomeLayout.make(windowWidth: 1366, contentWidth: 1000)
        XCTAssertEqual(wide.rows(of: [1, 2, 3, 4]), [[1, 2, 3, 4]])
        XCTAssertEqual(wide.rows(of: [Int]()), [[Int]]())
    }

    func testMetricOrderMatchesTheOriginal() {
        // iPad: 今日の予定・暗記マーカー・カード・問題。iPhone の復習: カード・暗記マーカー・問題。
        XCTAssertEqual(HomeLayout.metrics(hasCards: true), [.agenda, .stickers, .cards, .problems])
        XCTAssertEqual(HomeLayout.metrics(hasCards: false), [.agenda, .stickers, .problems])
        XCTAssertEqual(HomeLayout.phoneReviewMetrics(hasCards: true), [.cards, .stickers, .problems])
        XCTAssertEqual(HomeLayout.phoneReviewMetrics(hasCards: false), [.stickers, .problems])
    }

    // MARK: 文

    func testPhoneSummaryText() {
        var d = TodayDashboard()
        XCTAssertEqual(HomeText.phoneSummary(d), "今日の予定はまだありません")
        d.agendaTotal = 5
        d.agendaDone = 2
        d.agendaLeftMinutes = 45
        XCTAssertEqual(HomeText.phoneSummary(d), "2/5完了・残り45分")
        d.agendaDone = 5
        XCTAssertEqual(HomeText.phoneSummary(d), "すべて完了しました")
    }

    func testGoalPillText() {
        XCTAssertEqual(HomeText.goalPill(nil), "目標の日")
        XCTAssertEqual(HomeText.goalPill(TodayDashboard.Goal(title: "期末考査", daysLeft: 8)), "期末考査まで 8日")
        XCTAssertEqual(HomeText.goalPill(TodayDashboard.Goal(title: "模試", daysLeft: 0)), "模試 当日")
    }

    // MARK: 今日の一言

    func testBriefKeepsThreeLinesEach() {
        let brief = DailyBrief(
            date: "2026-12-13", headline: "よく続いています",
            praise: ["a", "b", "c", "d"], warnings: ["w1", "w2", "w3", "w4", "w5"]
        )
        let home = HomeBrief.make(brief: brief, change: nil)
        XCTAssertTrue(home.hasBrief)
        XCTAssertEqual(home.headline, "よく続いています")
        XCTAssertEqual(home.praise, ["a", "b", "c"])
        XCTAssertEqual(home.warnings, ["w1", "w2", "w3"])
        XCTAssertNil(home.changeReason)
        XCTAssertFalse(home.isEmpty)
    }

    func testBriefShowsTheChangeEvenWithoutABrief() {
        let change = BriefChange(reason: "6限が休講", at: Date(timeIntervalSince1970: 1_800_000_000))
        let home = HomeBrief.make(brief: nil, change: change)
        XCTAssertFalse(home.hasBrief)
        XCTAssertEqual(home.changeReason, "6限が休講")
        XCTAssertFalse(home.isEmpty)
        XCTAssertEqual(HomeText.changeBanner("6限が休講"), "学校からの連絡で予定に影響がありそうです: 6限が休講")
    }

    func testEmptyBriefShowsNothing() {
        XCTAssertTrue(HomeBrief.make(brief: nil, change: nil).isEmpty)
        // 中身の無いブリーフは出さない。
        XCTAssertTrue(HomeBrief.make(brief: DailyBrief(date: "2026-12-13"), change: nil).isEmpty)
    }

    // MARK: ホームの欄を出す時

    @MainActor
    func testDashboardIsHiddenWhenTheLibraryIsEmpty() {
        // ノートもフォルダも無い時は「最初のノートを作成」だけ（今のアプリと同じ）。
        XCTAssertTrue(NotesListViewController.showsTodayDashboard(scope: .all, searching: false, hidden: false, isEmpty: false))
        XCTAssertFalse(NotesListViewController.showsTodayDashboard(scope: .all, searching: false, hidden: false, isEmpty: true))
    }

    // MARK: サイドバーの数

    @MainActor
    func testSidebarCountsOnlyOnStudyRows() {
        let counts = LibrarySidebarViewController.StudyCounts(agendaLeft: 3, secretary: 1, assignments: 2, cardsDue: 12)
        XCTAssertEqual(counts.count(for: .agenda), 3)
        XCTAssertEqual(counts.count(for: .secretary), 1)
        XCTAssertEqual(counts.count(for: .assignments), 2)
        XCTAssertEqual(counts.count(for: .decks), 12)
        XCTAssertEqual(counts.count(for: .sapuri), 0)
        XCTAssertEqual(counts.count(for: .morningAudio), 0)
        XCTAssertTrue(LibrarySidebarViewController.highlightsCount(.agenda))
        XCTAssertTrue(LibrarySidebarViewController.highlightsCount(.decks))
        XCTAssertFalse(LibrarySidebarViewController.highlightsCount(.scope(.all)))
        XCTAssertFalse(LibrarySidebarViewController.highlightsCount(.todayReview))
    }
}
