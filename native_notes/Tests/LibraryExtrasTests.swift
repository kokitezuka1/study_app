import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// 本棚の追加の機能: 「今日」の欄の数え方（Library/TodayDashboard.swift）・書き出しの設定（PDF/NoteExportOptions.swift）・
/// 新しいノートの線の間隔（Library/NewNotePaperViewController.swift の PageTemplate の拡張）。
final class LibraryExtrasTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    /// 余裕があれば（extra）を先に、最優先（must）を後に書いた予定。並べると最優先が先に来る。
    private func sampleAgenda() -> Agenda {
        Agenda(date: "2026-12-13", blocks: [
            AgendaBlock(id: "b1", slot: "余裕があれば", kind: "extra", items: [
                AgendaItem(id: "x1", subject: "英語", task: "単語", minutes: 10),
            ]),
            AgendaBlock(id: "b2", slot: "最優先", kind: "must", items: [
                AgendaItem(id: "m1", subject: "数学", task: "問題集 p.10", minutes: 30),
                AgendaItem(id: "m2", subject: "化学", task: "まとめ", minutes: 20),
                AgendaItem(id: "m3", subject: "世界史", task: "年表", minutes: 15),
            ]),
        ])
    }

    // MARK: 今日の欄

    func testDashboardCountsAgendaReviewsAndGoal() {
        let checked: Set<String> = ["m1"]
        let d = TodayDashboard.make(
            agenda: sampleAgenda(),
            isChecked: { checked.contains($0) },
            today: "2026-12-13",
            date: date(2026, 12, 13),
            stickersDue: 3,
            stickersDone: false,
            nextStickerReview: date(2026, 12, 20),
            cardsDue: 2,
            assignmentsTodo: 1,
            classQuestionsOpen: 4,
            goal: StudyGoal(id: "g", title: "期末考査", date: "2026-12-21"),
            calendar: calendar
        )
        XCTAssertEqual(d.dateText, "12月13日（日）")
        XCTAssertEqual(d.agendaTotal, 4)
        XCTAssertEqual(d.agendaDone, 1)
        XCTAssertEqual(d.agendaLeftMinutes, 45)
        XCTAssertEqual(d.agendaFraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(d.agendaDetail, "残り 45分")
        // 次にやる順: 最優先のまだの項目 → 余裕があれば。3つまで。
        XCTAssertEqual(d.upcoming.map(\.id), ["m2", "m3", "x1"])
        XCTAssertEqual(d.upcoming.first?.slot, "最優先")
        XCTAssertEqual(d.upcoming.first?.minutes, 20)
        XCTAssertEqual(d.stickersDue, 3)
        // 今日の復習がある日は「次の復習の日」を出さない。
        XCTAssertNil(d.nextStickerReview)
        XCTAssertEqual(d.stickerDetail(calendar: calendar), "今日の復習")
        XCTAssertEqual(d.reviewTotal, 5)
        XCTAssertEqual(d.goal, TodayDashboard.Goal(title: "期末考査", daysLeft: 8))
        XCTAssertEqual(d.goalText, "「期末考査」まで あと8日")
        XCTAssertEqual(d.collapsedSummary, "予定 1/4 ・ 復習 5 ・ 未提出 1 ・ 期末考査まで8日")
        XCTAssertEqual(d.classQuestionsOpen, 4)
    }

    func testDashboardWithoutAgendaAndWithReviewDone() {
        let d = TodayDashboard.make(
            agenda: nil,
            isChecked: { _ in false },
            today: "2026-12-13",
            date: date(2026, 12, 13),
            stickersDue: 0,
            stickersDone: false,
            nextStickerReview: date(2026, 12, 20),
            cardsDue: nil,
            assignmentsTodo: 0,
            classQuestionsOpen: 0,
            goal: StudyGoal(id: "g", title: "模試", date: "2026-12-13"),
            calendar: calendar
        )
        XCTAssertEqual(d.agendaTotal, 0)
        XCTAssertEqual(d.agendaDetail, "まだありません")
        XCTAssertTrue(d.upcoming.isEmpty)
        XCTAssertEqual(d.stickerDetail(calendar: calendar), "次は 12/20")
        XCTAssertEqual(d.goalText, "今日は「模試」")
        XCTAssertEqual(d.collapsedSummary, "予定なし ・ 復習 0 ・ 模試まで0日")

        let done = TodayDashboard.make(
            agenda: sampleAgenda(), isChecked: { _ in true }, today: "2026-12-13", date: date(2026, 12, 13),
            stickersDue: 5, stickersDone: true, nextStickerReview: nil, cardsDue: 0,
            assignmentsTodo: 0, classQuestionsOpen: 0, goal: nil, calendar: calendar
        )
        XCTAssertTrue(done.agendaAllDone)
        XCTAssertEqual(done.agendaDetail, "すべて完了")
        XCTAssertTrue(done.upcoming.isEmpty)
        // 今日の暗記マーカーを済ませたら 0 と数える。
        XCTAssertEqual(done.stickersDue, 0)
        XCTAssertEqual(done.stickerDetail(calendar: calendar), "今日は完了")
        XCTAssertNil(done.goalText)
    }

    func testDashboardPreferenceIsStoredPerDevice() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "today-dashboard-\(UUID().uuidString)"))
        XCTAssertFalse(TodayDashboardPreference.isCollapsed(defaults))
        XCTAssertFalse(TodayDashboardPreference.isHidden(defaults))
        TodayDashboardPreference.setCollapsed(true, defaults)
        TodayDashboardPreference.setHidden(true, defaults)
        XCTAssertTrue(TodayDashboardPreference.isCollapsed(defaults))
        XCTAssertTrue(TodayDashboardPreference.isHidden(defaults))
    }

    @MainActor
    func testDashboardIsShownOnlyOnAllWhenNotSearching() {
        XCTAssertTrue(NotesListViewController.showsTodayDashboard(scope: .all, searching: false, hidden: false))
        XCTAssertFalse(NotesListViewController.showsTodayDashboard(scope: .all, searching: true, hidden: false))
        XCTAssertFalse(NotesListViewController.showsTodayDashboard(scope: .all, searching: false, hidden: true))
        XCTAssertFalse(NotesListViewController.showsTodayDashboard(scope: .favorites, searching: false, hidden: false))
        XCTAssertFalse(NotesListViewController.showsTodayDashboard(scope: .folder("数学"), searching: false, hidden: false))
        XCTAssertTrue(NotesListViewController.todayDashboardIsCompact(width: 400))
        XCTAssertFalse(NotesListViewController.todayDashboardIsCompact(width: 1000))
    }

    // MARK: 書き出しの設定

    func testParsePageRange() {
        XCTAssertEqual(NoteExportOptions.parsePageRange("1-3, 5", pageCount: 10), [0, 1, 2, 4])
        XCTAssertEqual(NoteExportOptions.parsePageRange("５〜３、1", pageCount: 10), [0, 2, 3, 4])
        XCTAssertEqual(NoteExportOptions.parsePageRange("8-20", pageCount: 10), [7, 8, 9])
        XCTAssertEqual(NoteExportOptions.parsePageRange("2,2,2", pageCount: 10), [1])
        XCTAssertNil(NoteExportOptions.parsePageRange("20-30", pageCount: 10))
        XCTAssertNil(NoteExportOptions.parsePageRange("abc", pageCount: 10))
        XCTAssertNil(NoteExportOptions.parsePageRange("1-2-3", pageCount: 10))
        XCTAssertNil(NoteExportOptions.parsePageRange("", pageCount: 10))
    }

    func testRangeTextAndSelectedIndexes() {
        XCTAssertEqual(NoteExportOptions.rangeText([0, 1, 2, 4, 6, 7]), "1-3, 5, 7-8")
        XCTAssertEqual(NoteExportOptions().selectedIndexes(pageCount: 3), [0, 1, 2])
        XCTAssertEqual(NoteExportOptions(pageIndexes: [2, 9]).selectedIndexes(pageCount: 3), [2])
        // ページの外だけを選んでいたら全部。
        XCTAssertEqual(NoteExportOptions(pageIndexes: [9]).selectedIndexes(pageCount: 3), [0, 1, 2])
    }

    func testPreparedDocumentKeepsChosenPagesAndCanDropInk() {
        var document = StudyDocument.blank(title: "テスト")
        document.pages = [StudyPage.blank(id: "p1"), StudyPage.blank(id: "p2"), StudyPage.blank(id: "p3")]
        document.pages[1].strokes = [
            Stroke(id: "s1", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]),
        ]
        let chosen = NoteExportOptions(format: .png, pageIndexes: [1, 2]).prepared(document)
        XCTAssertEqual(chosen.pages.map(\.id), ["p2", "p3"])
        XCTAssertEqual(chosen.pages[0].strokes.count, 1)

        let plain = NoteExportOptions(includeAnnotations: false, includeBackground: false)
        XCTAssertTrue(plain.prepared(document).pages.allSatisfy { $0.strokes.isEmpty })
        XCTAssertNil(plain.layers(NotePDFLayers(images: { _, _ in })).images)
        XCTAssertNil(plain.background({ _ in nil }))
        XCTAssertNotNil(NoteExportOptions.standardPDF.background({ _ in nil }))
    }

    func testPNGFileNamesAndRendering() throws {
        XCTAssertEqual(NotePNGExporter.fileName(base: "英語", pageNumber: 3), "英語-3.png")
        let page = StudyPage.blank()
        let image = try XCTUnwrap(NotePNGExporter.render(page: page, layers: NotePDFLayers(), background: nil))
        XCTAssertEqual(image.width, Int((CGFloat(page.imageWidth) * NotePNGExporter.pixelScale).rounded()))
        XCTAssertNotNil(NotePNGExporter.pngData(image))
        // 大きなページは 8192 画素に収める。
        var huge = StudyPage.blank()
        huge.imageHeight = 20_000
        let tall = try XCTUnwrap(NotePNGExporter.render(page: huge, layers: NotePDFLayers(), background: nil))
        XCTAssertLessThanOrEqual(tall.height, 8192)
    }

    // MARK: 線の間隔

    func testLineSpacingIsClampedAndRoundedToHalfMillimetre() {
        XCTAssertEqual(PageTemplate.spacingRange, 4...20)
        XCTAssertEqual(PageTemplate.normalizedSpacing(2), 4)
        XCTAssertEqual(PageTemplate.normalizedSpacing(25), 20)
        XCTAssertEqual(PageTemplate.normalizedSpacing(7.2), 7)
        XCTAssertEqual(PageTemplate.normalizedSpacing(7.3), 7.5)
        XCTAssertEqual(PageTemplate.normalizedSpacing(.nan), 8)
        XCTAssertEqual(PageTemplate.spacingText(8), "8mm")
        XCTAssertEqual(PageTemplate.spacingText(6.5), "6.5mm")
    }

    func testLineSpacingIsSavedAndShownInSummary() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "paper-spacing-\(UUID().uuidString)"))
        PageTemplate(style: .grid, paper: .white, spacingMm: 6.5).saveAsNewNote(defaults)
        let loaded = PageTemplate.loadNewNote(defaults)
        XCTAssertEqual(loaded.spacingMm, 6.5)
        XCTAssertEqual(loaded.summary, "方眼・白・6.5mm")
        // 範囲の外の値は読む時に 4〜20 に収める。
        PageTemplate(style: .horizontalLines, spacingMm: 30).saveAsNewNote(defaults)
        XCTAssertEqual(PageTemplate.loadNewNote(defaults).spacingMm, 20)
    }
}
