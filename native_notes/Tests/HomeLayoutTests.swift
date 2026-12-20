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

/// ホームの Swift だけの欄（今からやること・最近開いたノート）の選び方（Library/HomeLayout.swift）。
final class HomeNowRecentTests: XCTestCase {
    private let today = "2026-12-13"

    private func timedAgenda() -> Agenda {
        Agenda(date: today, blocks: [
            AgendaBlock(id: "m", slot: "朝", start: "6:30", end: "7:30", items: [
                AgendaItem(id: "m1", subject: "英語", task: "単語", minutes: 15),
            ]),
            AgendaBlock(id: "c", slot: "放課後", start: "16:00", end: "17:00", items: [
                AgendaItem(id: "c1", subject: "数学", task: "問題集 p.10", minutes: 30),
            ]),
            AgendaBlock(id: "n", slot: "夜", start: "20:00", end: "21:00", items: [
                AgendaItem(id: "n1", task: "見直し", minutes: 20),
            ]),
        ])
    }

    private func select(
        agenda: Agenda?, checked: Set<String> = [], assignments: [Assignment] = [], questions: [ClassQuestion] = [],
        stickers: Int = 0, cards: Int = 0, now: Int, limit: Int = HomeNow.limit
    ) -> [HomeNowItem] {
        HomeNow.select(
            agenda: agenda, isChecked: { checked.contains($0) }, assignments: assignments, classQuestions: questions,
            stickersDue: stickers, cardsDue: cards, today: today, nowMinutes: now, limit: limit
        )
    }

    private func agendaID(_ item: HomeNowItem) -> String? {
        if case .agenda(let id, _, _, _) = item.kind { return id }
        return nil
    }

    // MARK: 今からやること

    func testCurrentSlotComesFirstThenOverdue() {
        // 16:20: 放課後の時間帯が「今」、朝の項目は「遅れ」、取り組む日が昨日の問題も「遅れ」。夜の項目は先なので入らない。
        let late = Assignment(assignmentId: "A", title: "小テスト対策", forDate: "2026-12-12")
        let items = select(agenda: timedAgenda(), assignments: [late], now: 16 * 60 + 20)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(agendaID(items[0]), "c1")
        XCTAssertEqual(items[0].badge, "今")
        XCTAssertEqual(items[0].urgency, .now)
        XCTAssertEqual(items[0].detail, "16:00〜17:00 ・ 30分")
        XCTAssertTrue(items[0].canComplete)
        XCTAssertEqual(agendaID(items[1]), "m1")
        XCTAssertEqual(items[1].badge, "遅れ")
        XCTAssertEqual(items[2].kind, .assignment(id: "A", noteID: ""))
        XCTAssertEqual(items[2].urgency, .overdue)
        XCTAssertEqual(items[2].actionTitle, "解く")
        XCTAssertEqual(items[2].detail, "問題 ・ 12/12に取り組む予定")
        XCTAssertFalse(items[2].canComplete)
    }

    func testCheckedItemsAreSkipped() {
        let items = select(agenda: timedAgenda(), checked: ["c1", "m1"], now: 16 * 60 + 20)
        XCTAssertEqual(items.map { agendaID($0) }, ["n1"])
        XCTAssertEqual(items[0].urgency, .later)
        XCTAssertEqual(items[0].badge, "")
    }

    func testSlotStartingSoonIsNow() {
        // 15:10 は 16:00 の 50分前 → 「まもなく」。
        let items = select(agenda: timedAgenda(), checked: ["m1"], now: 15 * 60 + 10)
        XCTAssertEqual(agendaID(items[0]), "c1")
        XCTAssertEqual(items[0].badge, "まもなく")
        XCTAssertEqual(items[0].urgency, .now)
        // 14:30 は 90分前 → まだ先。
        let earlier = select(agenda: timedAgenda(), checked: ["m1"], now: 14 * 60 + 30)
        XCTAssertEqual(earlier[0].urgency, .later)
    }

    func testPriorityAgendaReviewsAndQuestions() {
        // 時刻の無い予定（最優先・できれば今日）: 最初のまだの項目が「次」。今日の問題・先の項目・復習・わからなかったことの順。
        let agenda = Agenda(date: today, blocks: [
            AgendaBlock(id: "s", slot: "できれば今日", kind: "should", items: [AgendaItem(id: "z", task: "音読", minutes: 10)]),
            AgendaBlock(id: "must", slot: "最優先", kind: "must", items: [
                AgendaItem(id: "x", task: "宿題"), AgendaItem(id: "y", subject: "化学", task: "プリント", minutes: 20),
            ]),
        ])
        let todayTask = Assignment(assignmentId: "T", kind: "daily", subject: "数学", title: "")
        let questions = [
            ClassQuestion(id: "q2", text: "後の質問", date: "2026-12-12", at: 2),
            ClassQuestion(id: "q1", text: "前の質問", date: "2026-12-11", at: 1),
            ClassQuestion(id: "q0", text: "解決済み", date: "2026-12-10", resolved: true),
        ].sorted { ($0.date, $0.at) < ($1.date, $1.at) }
        let items = select(agenda: agenda, checked: ["x"], assignments: [todayTask], questions: questions,
                           stickers: 3, cards: 12, now: 9 * 60, limit: 6)
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(agendaID(items[0]), "y")
        XCTAssertEqual(items[0].badge, "次")
        XCTAssertEqual(items[0].detail, "最優先 ・ 20分")
        XCTAssertEqual(items[1].kind, .assignment(id: "T", noteID: ""))
        XCTAssertEqual(items[1].badge, "今日")
        XCTAssertEqual(items[1].title, "数学 今日の問題")
        XCTAssertEqual(agendaID(items[2]), "z")
        XCTAssertEqual(items[3].kind, .review)
        XCTAssertEqual(items[3].detail, "暗記マーカー 3問 ・ カード 12枚")
        XCTAssertEqual(items[3].actionTitle, "復習")
        // わからなかったことは、まだのものの古い方を1つ（件数は全部）。
        XCTAssertEqual(items[4].title, "前の質問")
        XCTAssertEqual(items[4].detail, "わからなかったこと 2件")
        // 3件までに切ると、復習・わからなかったことは入らない。
        let three = select(agenda: agenda, checked: ["x"], assignments: [todayTask], questions: questions,
                           stickers: 3, cards: 12, now: 9 * 60)
        XCTAssertEqual(three.count, 3)
    }

    func testAgendaRowsAreCappedSoOtherWorkShows() {
        let agenda = Agenda(date: today, blocks: [
            AgendaBlock(id: "c", slot: "放課後", start: "16:00", end: "18:00", items: [
                AgendaItem(id: "a"), AgendaItem(id: "b"), AgendaItem(id: "c"),
            ]),
        ])
        let items = select(agenda: agenda, stickers: 1, now: 16 * 60 + 5)
        XCTAssertEqual(items.map { agendaID($0) }, ["a", "b", nil])
        XCTAssertEqual(items[2].kind, .review)
        XCTAssertEqual(items[2].detail, "暗記マーカー 1問")
    }

    func testNoDuplicatesForLinkedAssignmentsAndQuestions() {
        // 予定の項目に付いた問題・わからなかったことは、別の行に出さない。
        var linked = AgendaItem(id: "i1", task: "小テスト対策を解く", assignmentId: "A1")
        linked.classQuestion = "q1"
        let agenda = Agenda(date: today, blocks: [
            AgendaBlock(id: "c", slot: "放課後", start: "16:00", end: "17:00", items: [linked]),
        ])
        let assignment = Assignment(assignmentId: "A1", forDate: "2026-12-12")
        let questions = [
            ClassQuestion(id: "q1", text: "付いている質問", date: "2026-12-10"),
            ClassQuestion(id: "q2", text: "別の質問", date: "2026-12-11"),
        ]
        let items = select(agenda: agenda, assignments: [assignment], questions: questions, now: 16 * 60, limit: 5)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(agendaID(items[0]), "i1")
        XCTAssertEqual(items[0].actionTitle, "解く")
        XCTAssertEqual(items[1].title, "別の質問")
    }

    func testFutureAndFinishedAssignmentsAreLeftOut() {
        let future = Assignment(assignmentId: "F", forDate: "2026-12-14")
        let submitted = Assignment(assignmentId: "S", forDate: "2026-12-12", status: "submitted")
        XCTAssertTrue(select(agenda: nil, assignments: [future, submitted], now: 600).isEmpty)
    }

    func testNothingToDo() {
        XCTAssertTrue(select(agenda: nil, now: 600).isEmpty)
        XCTAssertTrue(select(agenda: timedAgenda(), checked: ["m1", "c1", "n1"], now: 600).isEmpty)
    }

    func testMinutesOfDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 16, minute: 20)))
        XCTAssertEqual(HomeNow.minutes(of: date, calendar: calendar), 980)
    }

    // MARK: 最近開いたノート

    func testRecentNotesPreferOpenedDate() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func doc(_ id: String, updated: TimeInterval, trashed: Bool = false) -> StudyDocument {
            var d = StudyDocument(id: id, title: "ノート\(id)", createdAt: t0, updatedAt: t0.addingTimeInterval(updated))
            if trashed { d.extra[StudyDocument.trashedKey] = .string("2026-12-01T00:00:00.000") }
            return d
        }
        let documents = [doc("a", updated: 0), doc("b", updated: 100), doc("c", updated: 200),
                         doc("d", updated: 300, trashed: true), doc("e", updated: 50)]
        let opened = ["a": t0.addingTimeInterval(1000), "e": t0.addingTimeInterval(500), "d": t0.addingTimeInterval(2000),
                      "gone": t0.addingTimeInterval(3000)]
        let recent = HomeRecent.select(documents: documents, openedAt: opened, lockedIDs: ["e"])
        // 開いた順（a・e）→ 記録の無いノートは更新日の新しい順（c・b）。ゴミ箱・消えたノートは出さない。
        XCTAssertEqual(recent.map(\.id), ["a", "e", "c", "b"])
        XCTAssertEqual(recent[0].openedAt, t0.addingTimeInterval(1000))
        XCTAssertNil(recent[2].openedAt)
        XCTAssertTrue(recent[1].isLocked)
        XCTAssertFalse(recent[0].isLocked)
        XCTAssertEqual(HomeRecent.select(documents: documents, openedAt: opened, lockedIDs: [], limit: 2).map(\.id), ["a", "e"])
        XCTAssertTrue(HomeRecent.select(documents: [], openedAt: opened, lockedIDs: []).isEmpty)
    }

    func testRelativeText() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }
        let now = try at(13, 15)
        XCTAssertEqual(HomeText.relative(now.addingTimeInterval(-30), now: now, calendar: calendar), "たった今")
        XCTAssertEqual(HomeText.relative(now.addingTimeInterval(60), now: now, calendar: calendar), "たった今")
        XCTAssertEqual(HomeText.relative(try at(13, 14, 55), now: now, calendar: calendar), "5分前")
        XCTAssertEqual(HomeText.relative(try at(13, 12), now: now, calendar: calendar), "3時間前")
        XCTAssertEqual(HomeText.relative(try at(12, 23), now: now, calendar: calendar), "昨日")
        XCTAssertEqual(HomeText.relative(try at(10, 9), now: now, calendar: calendar), "3日前")
        XCTAssertEqual(HomeText.relative(try at(1, 9), now: now, calendar: calendar), "12/1")

        let note = HomeRecentNote(id: "a", title: "a", openedAt: nil, updatedAt: try at(13, 14, 55))
        XCTAssertEqual(HomeText.recentSubtitle(note, now: now, calendar: calendar), "更新 5分前")
        var opened = note
        opened.openedAt = try at(13, 12)
        XCTAssertEqual(HomeText.recentSubtitle(opened, now: now, calendar: calendar), "3時間前")
    }

    func testOpenedMemoryKeepsTheNewest() throws {
        let suite = "opened-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(NoteOpenedMemory.all(defaults: defaults).isEmpty)
        NoteOpenedMemory.record(noteID: "a", at: t0, defaults: defaults)
        NoteOpenedMemory.record(noteID: "", at: t0, defaults: defaults)
        XCTAssertEqual(NoteOpenedMemory.all(defaults: defaults), ["a": t0])
        // 開き直すと時刻が新しくなる。
        NoteOpenedMemory.record(noteID: "a", at: t0.addingTimeInterval(10), defaults: defaults)
        XCTAssertEqual(NoteOpenedMemory.all(defaults: defaults)["a"], t0.addingTimeInterval(10))
        // 多すぎる時は古いものから消す。
        for index in 0..<NoteOpenedMemory.maxEntries {
            NoteOpenedMemory.record(noteID: "n\(index)", at: t0.addingTimeInterval(100 + Double(index)), defaults: defaults)
        }
        let all = NoteOpenedMemory.all(defaults: defaults)
        XCTAssertEqual(all.count, NoteOpenedMemory.maxEntries)
        XCTAssertNil(all["a"])
        XCTAssertNotNil(all["n0"])
        NoteOpenedMemory.forget(noteID: "n0", defaults: defaults)
        XCTAssertNil(NoteOpenedMemory.all(defaults: defaults)["n0"])
    }

    // MARK: 出す・隠す・大きさ

    func testSectionPreferences() throws {
        let suite = "home-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Swift だけの欄は、ふだん隠れている（今のアプリと同じホーム）。
        XCTAssertTrue(HomeSectionPreference.isNowHidden(defaults))
        XCTAssertTrue(HomeSectionPreference.isRecentHidden(defaults))
        XCTAssertFalse(HomeSectionPreference.allHidden(defaults), "今日の欄は出ている")
        HomeSectionPreference.setNowHidden(false, defaults)
        HomeSectionPreference.setRecentHidden(false, defaults)
        XCTAssertFalse(HomeSectionPreference.isNowHidden(defaults))
        TodayDashboardPreference.setHidden(true, defaults)
        HomeSectionPreference.setNowHidden(true, defaults)
        XCTAssertFalse(HomeSectionPreference.allHidden(defaults), "最近開いたノートがまだ出ている")
        HomeSectionPreference.setRecentHidden(true, defaults)
        XCTAssertTrue(HomeSectionPreference.allHidden(defaults))
    }

    func testRecentCardWidth() {
        XCTAssertEqual(HomeLayout.make(windowWidth: 390, contentWidth: 390).recentCardWidth, 100)
        XCTAssertEqual(HomeLayout.make(windowWidth: 1194, contentWidth: 874).recentCardWidth, 120)
    }

    func testHomeTopDefaultsKeepTheOldHome() {
        // apply の既定値（HomeTop()）は、前と同じ「今日」の欄だけ。
        let top = HomeTop()
        XCTAssertTrue(top.showsToday)
        XCTAssertNil(top.now)
        XCTAssertTrue(top.recent.isEmpty)
    }
}
