import XCTest
@testable import PrintNoteNotes

/// アプリの動きの記録（数え方・まとめ方・ファイル・文字にした一覧）。
@MainActor
final class ActivityTests: XCTestCase {
    /// 2026-12-12 12:00:00（日本時間）。
    private let base = Date(timeIntervalSince1970: 1_797_044_400)
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func stroke(_ id: String, marker: Bool = false, points: Int = 3, width: Double = 2) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: width, isMarker: marker, points: (0..<points).map { CGPoint(x: $0, y: $0) })
    }

    /// その時刻に書いた線の id（NoteID.make() と同じ形）。
    private func id(_ date: Date, _ tail: String = "ab") -> String {
        String(UInt64((date.timeIntervalSince1970 * 1_000_000).rounded()), radix: 36) + tail
    }

    private func entry(_ offset: TimeInterval, note: String = "n1", page: String = "p1", number: Int = 1, author: ActivityAuthor = .me,
                       detail: String = "", _ counts: [ActivityKind: Int]) -> ActivityEntry {
        ActivityEntry(start: base.addingTimeInterval(offset), author: author, note: note, title: "数学", page: page, number: number,
                      counts: counts, detail: detail)
    }

    // MARK: 線の数え方

    func testAddedStrokesAreCountedByPen() {
        let old = [stroke("a")]
        XCTAssertEqual(ActivityInk.changes(from: old, to: old + [stroke("b"), stroke("c", marker: true)]), [.write: 1, .marker: 1])
        XCTAssertEqual(ActivityInk.changes(from: old, to: old), [:])
        XCTAssertEqual(ActivityInk.changes(from: [], to: []), [:])
    }

    func testErasingAndMoving() {
        let strokes = [stroke("a"), stroke("b"), stroke("c")]
        XCTAssertEqual(ActivityInk.changes(from: strokes, to: [strokes[0], strokes[2]]), [.erase: 1])
        XCTAssertEqual(ActivityInk.changes(from: strokes, to: []), [.erase: 3])
        XCTAssertEqual(ActivityInk.changes(from: strokes, to: [strokes[0], stroke("b", width: 5), strokes[2]]), [.move: 1])
    }

    func testPartialEraseIsNotWriting() {
        let long = stroke("b", points: 20)
        // 真ん中を消すと、残りは b と新しい id の2本になる。
        let split = [stroke("a"), stroke("b", points: 8), stroke("new", points: 8)]
        XCTAssertEqual(ActivityInk.changes(from: [stroke("a"), long], to: split), [.erase: 1])
    }

    // MARK: 線の id の時刻

    func testInkClockReadsTheTimeInTheID() throws {
        let made = NoteID.make()
        let read = try XCTUnwrap(InkClock.date(ofID: made))
        XCTAssertLessThan(abs(read.timeIntervalSinceNow), 2)
        XCTAssertEqual(try XCTUnwrap(InkClock.date(ofID: id(base))).timeIntervalSince(base), 0, accuracy: 0.001)
        XCTAssertNil(InkClock.date(ofID: "c-20261212-1200-ab"))
        XCTAssertNil(InkClock.date(ofID: "s1"))
    }

    func testPagesWrittenBeforeTheLogAreFoundFromInk() {
        var doc = StudyDocument.blank(title: "数学", now: base.addingTimeInterval(7200), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1"), StudyPage.blank(id: "p2")]
        doc.pages[1].strokes = [stroke(id(base)), stroke(id(base.addingTimeInterval(30))),
                                stroke(id(base.addingTimeInterval(3600)), marker: true)]
        // ページの複製・取り込みは、id が同じ瞬間にまとめて付く。
        doc.pages[2].strokes = (0..<30).map { stroke(id(base.addingTimeInterval(Double($0) * 0.0001))) }
        let found = InkClock.entries(in: [doc], from: base.addingTimeInterval(-60), to: base.addingTimeInterval(4000))
        XCTAssertEqual(found.map(\.page), ["p1", "p1"], "間が空いたら2行")
        XCTAssertEqual(found.map(\.counts), [[.write: 2], [.marker: 1]])
        XCTAssertEqual(found.map(\.number), [2, 2])
        XCTAssertTrue(InkClock.entries(in: [doc], from: base.addingTimeInterval(5000), to: base.addingTimeInterval(6000)).isEmpty)
        // 更新日より後を聞かれたノートは見ない。
        XCTAssertTrue(InkClock.entries(in: [doc], from: base.addingTimeInterval(9000), to: base.addingTimeInterval(9999)).isEmpty)
    }

    func testGeneratedStrokesAreNotTheirWriting() {
        var made = stroke(id(base))
        made.pressures = [0.5, 0.5, 0.5]
        XCTAssertTrue(InkClock.looksGenerated(made))
        made.pressures = [0.5, 0.61, 0.5]
        XCTAssertFalse(InkClock.looksGenerated(made))
        XCTAssertFalse(InkClock.looksGenerated(stroke("a")))
    }

    // MARK: 1行の文字

    func testLineRoundTripKeepsEverythingAndSurvivesTabs() throws {
        var one = entry(0, [.write: 12, .marker: 3, .view: 340])
        one.end = base.addingTimeInterval(400)
        one.title = "数\t学\nII"
        one.detail = "note_append"
        let read = try XCTUnwrap(ActivityEntry(line: Substring(one.line)))
        XCTAssertEqual(read.counts, one.counts)
        XCTAssertEqual(read.end, one.end)
        XCTAssertEqual(read.title, "数 学 II")
        XCTAssertEqual(read.detail, "note_append")
        XCTAssertNil(ActivityEntry(line: "こわれた行"))
        XCTAssertEqual(one.summary(), "見た6分・書いた12本・蛍光ペン3本")
    }

    // MARK: 記録

    func testLogMergesTheSamePageAndKeepsOthersApart() async {
        let log = ActivityLog(directory: folder)
        for i in 0..<200 { log.add(entry(Double(i), [.write: 1])) }
        log.add(entry(210, page: "p2", number: 2, [.write: 5]))
        log.add(entry(220, [.erase: 2]))
        log.add(entry(230, author: .duet, detail: "解説", [.write: 40]))
        log.add(entry(230 + 11 * 60, [.write: 1])) // 10分より間が空いた
        let read = await log.read(from: base, to: base.addingTimeInterval(3600))
        XCTAssertEqual(read.entries.count, 4)
        XCTAssertEqual(read.entries[0].counts, [.write: 200, .erase: 2])
        XCTAssertEqual(read.since, base)
    }

    func testLogSurvivesARestartAndSplitsDays() async {
        let first = ActivityLog(directory: folder)
        first.add(entry(0, [.write: 3]))
        first.add(entry(86_400, [.write: 4]))
        first.flush()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        XCTAssertEqual(names, ["2026-12-12.log", "2026-12-13.log"])
        let again = ActivityLog(directory: folder)
        again.add(entry(86_401, [.write: 1]))
        let read = await again.read(from: base.addingTimeInterval(-3600), to: base.addingTimeInterval(200_000))
        XCTAssertEqual(read.entries.map { $0.counts[.write] }, [3, 5])
    }

    func testLogStaysSmall() async throws {
        let log = ActivityLog(directory: folder, maxBytes: 4000)
        for day in 0..<20 {
            for page in 0..<10 { log.add(entry(Double(day) * 86_400 + Double(page), page: "p\(page)", [.write: 1])) }
        }
        log.flush()
        _ = await log.read(from: base, to: base)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        let total = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        XCTAssertLessThan(total, 6000)
        XCTAssertTrue(files.contains { $0.lastPathComponent == "2026-12-31.log" }, "新しい日が残る")

        let busy = ActivityLog(directory: folder.appendingPathComponent("busy"))
        for i in 0..<5000 { busy.add(entry(Double(i), page: "p\(i)", [.write: 1])) }
        let read = await busy.read(from: base, to: base.addingTimeInterval(9000))
        XCTAssertLessThanOrEqual(read.entries.count, ActivityLog.hardLimit)
    }

    // MARK: 編集画面の記録係

    func testEditorActivityMeasuresViewingAndStopsInTheBackground() async {
        let log = ActivityLog(directory: folder)
        var now = base
        let editor = EditorActivity(log: log, clock: { now })
        var doc = StudyDocument.blank(title: "数学", now: base, id: "n1")
        doc.pages = [StudyPage.blank(id: "p1"), StudyPage.blank(id: "p2"), StudyPage.blank(id: "p3")]
        editor.opened(doc, at: 0)
        now += 60
        editor.shown(doc, at: 1) // 1ページ目を60秒
        now += 1
        editor.shown(doc, at: 2) // 2ページ目は通り過ぎただけ
        now += 30
        EditorActivity.pauseAll() // 3ページ目を30秒見て、裏へ
        now += 3000
        EditorActivity.resumeAll()
        now += 10
        editor.closed()
        ActivityScope.by(.duet) { editor.ink(doc, at: 0, from: [], to: [stroke("a")]) }
        let read = await log.read(from: base, to: base.addingTimeInterval(5000))
        XCTAssertEqual(read.entries.filter { $0.page == "p1" && $0.author == .me }.first?.counts, [.open: 1, .view: 60])
        XCTAssertNil(read.entries.first { $0.page == "p2" })
        XCTAssertEqual(read.entries.filter { $0.page == "p3" }.compactMap { $0.counts[.view] }.reduce(0, +), 40)
        XCTAssertEqual(read.entries.first { $0.author == .duet }?.counts, [.write: 1])
    }

    func testLeavingANoteOpenDoesNotCountAsReading() async {
        let log = ActivityLog(directory: folder)
        var now = base
        let editor = EditorActivity(log: log, clock: { now })
        let doc = StudyDocument.blank(title: "数学", now: base, id: "n1")
        editor.opened(doc, at: 0)
        now += 3 * 3600
        editor.closed()
        let read = await log.read(from: base, to: base.addingTimeInterval(90_000))
        XCTAssertEqual(read.entries.compactMap { $0.counts[.view] }, [Int(EditorActivity.idleLimit)])
    }

    // MARK: 文字の一覧

    private func report(_ form: ActivityReport.Form = .pages) -> ActivityReport {
        ActivityReport(from: base, to: base.addingTimeInterval(3600), form: form)
    }

    func testReportShowsCurrentTitleAndPageNumberAndWhoDidIt() {
        let places = ["n1": ActivityReport.Place(title: "数学II", numbers: ["p1": 4, "p2": 5])]
        let rows = [entry(0, [.write: 12]), entry(60, page: "p2", number: 2, [.write: 3]),
                    entry(120, author: .duet, detail: "解説", [.write: 30])]
        let result = report().make(rows, places: places)
        XCTAssertEqual(result.text, "12:02 「数学II」4ページ目: 書いた12本 / Duet: 書いた30本（解説）\n12:01 「数学II」5ページ目: 書いた3本")
        XCTAssertEqual(result.summary, "12/12 に書いたページは 2 つ。いちばん新しいのは「数学II」5ページ目（12:01）", "Duetの書き込みは数えない")
        XCTAssertEqual(result.latest?.page, "p2")
        XCTAssertEqual(report(.timeline).make(rows, places: places).rows, 3)
        XCTAssertTrue(report(.days).make(rows, places: places).text.hasPrefix("12/12 書いたページ2・書いた15本"))
    }

    func testReportFiltersAndLimits() {
        let rows = [entry(0, [.write: 1, .view: 60]), entry(10, note: "n2", page: "q", [.view: 30]),
                    entry(20, note: "", page: "", number: 0, detail: "単語", [.cards: 20, .missed: 3])]
        var one = report()
        one.kinds = [.write]
        XCTAssertEqual(one.make(rows, places: [:]).rows, 1)
        one = report()
        one.note = "n2"
        XCTAssertEqual(one.make(rows, places: [:]).rows, 1)
        one = report()
        one.limit = 1
        let cut = one.make(rows, places: [:])
        XCTAssertEqual(cut.shown, 1)
        XCTAssertTrue(cut.text.hasSuffix("…ほか 2 行"))
        XCTAssertTrue(cut.text.hasPrefix("12:00 単語カード「単語」: カード20枚・間違い3枚"))
        XCTAssertFalse(report().make(rows, places: [:], locked: ["n1"]).text.contains("数学（今は無いノート）\"1"))
        XCTAssertEqual(report().make([], places: [:]).summary, "12/12 にあった記録はありません")
    }

    func testInkIsAddedOnlyWhereTheLogHasNothing() {
        let log = [entry(0, [.write: 5])]
        let ink = [entry(30, [.write: 5]), entry(30, page: "p9", [.write: 2]), entry(3000, [.write: 1])]
        XCTAssertEqual(ActivityReport.combined(log: log, ink: ink).count, 3)
    }
}
