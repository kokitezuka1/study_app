import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// フリーボード（ページの外に広げる・無限）の、保存の形と計算が今のアプリ（models.dart・freeboard_layout.dart）と合うか。
final class PageBoardTests: XCTestCase {
    private func page(width: Double = 1000, height: Double = 1400, extra: [String: FlutterJSON] = [:]) -> StudyPage {
        StudyPage(id: "p", imageKey: "", imageWidth: width, imageHeight: height, extra: extra)
    }

    private func stroke(_ id: String, _ points: [CGPoint], width: Double = 2, extra: [String: FlutterJSON] = [:]) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: width, isMarker: false, points: points, extra: extra)
    }

    // MARK: 保存の形

    func testReadsDartKeys() {
        let board = PageFreeboard(extra: [
            "boardExpansion": .number(0.3),
            "inf": .bool(true),
            "board": .array([.number(10), .number(20), .number(30), .number(40)]),
        ])
        XCTAssertEqual(board.expansion, 0.3)
        XCTAssertTrue(board.infinite)
        XCTAssertEqual([board.left, board.top, board.right, board.bottom], [10, 20, 30, 40])
    }

    func testMissingOrBrokenValuesReadAsZero() {
        let board = PageFreeboard(extra: ["inf": .string("yes"), "board": .array([.string("x")])])
        XCTAssertEqual(board, PageFreeboard())
        XCTAssertFalse(board.isExpanded)
    }

    func testWritesLikeDart() {
        var extra: [String: FlutterJSON] = ["questions": .array([])]
        PageFreeboard(expansion: 0.12345).write(into: &extra)
        // boardExpansion は毎回（小数2桁）、inf は true の時だけ、board は広がった時だけ。
        XCTAssertEqual(extra["boardExpansion"], .number(0.12))
        XCTAssertNil(extra["inf"])
        XCTAssertNil(extra["board"])
        XCTAssertEqual(extra["questions"], .array([]))

        PageFreeboard(expansion: 0, infinite: true, left: 1.234, top: 0, right: 0, bottom: 5).write(into: &extra)
        XCTAssertEqual(extra["inf"], .bool(true))
        XCTAssertEqual(extra["board"], .array([.number(1.23), .number(0), .number(0), .number(5)]))

        PageFreeboard().write(into: &extra)
        XCTAssertNil(extra["inf"])
        XCTAssertNil(extra["board"])
        XCTAssertEqual(extra["boardExpansion"], .number(0))
    }

    func testRoundTripsThroughNoteJSON() throws {
        var original = page()
        original.freeboard = PageFreeboard(expansion: 0.2, infinite: true, left: 100, top: 0, right: 0, bottom: 0)
        let data = try NoteJSON.encoder().encode(original)
        let decoded = try NoteJSON.decoder().decode(StudyPage.self, from: data)
        XCTAssertEqual(decoded.freeboard, original.freeboard)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["inf"] as? Bool, true)
        XCTAssertEqual(object["board"] as? [Double], [100, 0, 0, 0])
    }

    // MARK: 範囲

    func testBoundsMatchDartFreeboardBounds() {
        let board = PageFreeboard(expansion: 0.2, left: 50, top: 0, right: 0, bottom: 10)
        // margin = 1000 * 0.2 = 200
        XCTAssertEqual(board.margin(imageWidth: 1000), 200)
        XCTAssertEqual(board.bounds(imageWidth: 1000, imageHeight: 1400), CGRect(x: -250, y: -200, width: 1450, height: 1810))
    }

    func testBoardRectIsPaperWhenNotExpanded() {
        XCTAssertEqual(page().boardRect, CGRect(x: 0, y: 0, width: 1000, height: 1400))
        var expanded = page()
        expanded.freeboard = PageFreeboard(expansion: 0.1)
        XCTAssertEqual(expanded.boardRect, CGRect(x: -100, y: -100, width: 1200, height: 1600))
    }

    func testGrowOnlyForInfiniteBoardAndTowardsTheEdge() {
        let fixed = PageFreeboard(expansion: 0.5)
        XCTAssertNil(fixed.grown(for: CGRect(x: -490, y: 0, width: 10, height: 10), imageWidth: 1000, imageHeight: 1400))

        let infinite = PageFreeboard(infinite: true)
        // 真ん中に書いても広がらない（端から 300 より内側）。
        XCTAssertNil(infinite.grown(for: CGRect(x: 400, y: 500, width: 100, height: 100), imageWidth: 1000, imageHeight: 1400))
        // 右端の近く → 右へ 800 広がる。
        let grown = infinite.grown(for: CGRect(x: 800, y: 500, width: 50, height: 50), imageWidth: 1000, imageHeight: 1400)
        XCTAssertEqual(grown?.right, 800)
        XCTAssertEqual(grown?.left, 0)
        XCTAssertEqual(grown?.top, 0)
        XCTAssertEqual(grown?.bottom, 0)
        // 左上のずっと外 → 端から 300 の内側に入るまで何回も広がる。
        let far = infinite.grown(for: CGRect(x: -2000, y: -100, width: 10, height: 10), imageWidth: 1000, imageHeight: 1400)
        XCTAssertEqual(far?.left, 2400)
        XCTAssertEqual(far?.top, 800)
    }

    func testContentBoundsIncludeStrokeWidthAndBoxes() throws {
        var p = page()
        p.strokes = [stroke("a", [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)], width: 4)]
        p.textNotes = [TextNote(id: "t", rect: CGRect(x: 500, y: 600, width: 100, height: 50), text: "x", color: 1, fontSize: 16)]
        let bounds = try XCTUnwrap(PageContentBounds.of(p))
        XCTAssertEqual(bounds, CGRect(x: 6, y: 16, width: 594, height: 634))
        XCTAssertNil(PageContentBounds.of(page()))
    }

    // MARK: 書き出す範囲

    func testExportAreaIsPaperUnlessExpanded() {
        var p = page()
        p.strokes = [stroke("a", [CGPoint(x: -500, y: 10)])]
        XCTAssertEqual(PageExportArea.rect(for: p), CGRect(x: 0, y: 0, width: 1000, height: 1400))
    }

    func testExportAreaCoversUsedPartWithinBoard() {
        var p = page()
        p.freeboard = PageFreeboard(expansion: 1)
        // ページの左の外に書いた線（余白 20 を付けて、広げた範囲の中に収める）。
        p.strokes = [stroke("a", [CGPoint(x: -300, y: 100), CGPoint(x: -200, y: 200)], width: 0)]
        XCTAssertEqual(PageExportArea.rect(for: p), CGRect(x: -320, y: 0, width: 1320, height: 1400))
        // 広げた範囲の外は切る。
        p.strokes = [stroke("a", [CGPoint(x: -5000, y: 100)], width: 0)]
        XCTAssertEqual(PageExportArea.rect(for: p), CGRect(x: -1000, y: 0, width: 2000, height: 1400))
        // 何も書いていなければページだけ。
        p.strokes = []
        XCTAssertEqual(PageExportArea.rect(for: p), CGRect(x: 0, y: 0, width: 1000, height: 1400))
    }

    func testPaperRectInsideExportArea() {
        let area = CGRect(x: -320, y: -10, width: 1320, height: 1410)
        XCTAssertEqual(PageExportArea.paperRect(in: area, page: page()), CGRect(x: 320, y: 10, width: 1000, height: 1400))
    }

    // MARK: 並べ方

    func testPaperFrameInsideBoardFrame() {
        let board = CGRect(x: -200, y: -100, width: 1400, height: 1600)
        let boardFrame = CGRect(x: 10, y: 20, width: 700, height: 800)  // 0.5 倍
        let paper = PageBoardLayout.paperFrame(boardFrame: boardFrame, board: board, imageSize: CGSize(width: 1000, height: 1400))
        XCTAssertEqual(paper, CGRect(x: 110, y: 70, width: 500, height: 700))
        // 広げていなければ、そのまま。
        let plain = CGRect(x: 0, y: 0, width: 1000, height: 1400)
        XCTAssertEqual(PageBoardLayout.paperFrame(boardFrame: boardFrame, board: plain, imageSize: plain.size), boardFrame)
    }

    func testInkRegionReservesGrowthForInfiniteBoard() {
        let board = CGRect(x: 0, y: 0, width: 1000, height: 1400)
        XCTAssertEqual(PageBoardLayout.inkRegion(board: board, infinite: false, imageWidth: 1000), board)
        // 800 × 3 = 2400 ずつ四方へ。
        XCTAssertEqual(PageBoardLayout.inkRegion(board: board, infinite: true, imageWidth: 1000),
                       CGRect(x: -2400, y: -2400, width: 5800, height: 6200))
    }

    // MARK: フリーボードのノート

    func testFreeboardDocumentMatchesDartShape() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let document = StudyDocument.freeboard(title: "フリーボード 1/15", folder: "数学", now: now, id: "fb")
        XCTAssertEqual(document.id, "fb")
        XCTAssertEqual(document.group, "数学")
        XCTAssertEqual(document.pages.count, 1)
        let page = document.pages[0]
        XCTAssertEqual(page.imageKey, "")
        XCTAssertEqual(page.imageWidth, 2400)
        XCTAssertEqual(page.imageHeight, 1600)
        XCTAssertEqual(page.freeboard, PageFreeboard(expansion: 0, infinite: true, left: 1200, top: 1200, right: 1200, bottom: 1200))
        XCTAssertEqual(page.boardRect, CGRect(x: -1200, y: -1200, width: 4800, height: 4000))

        let data = try NoteJSON.encoder().encode(document)
        let decoded = try NoteJSON.decoder().decode(StudyDocument.self, from: data)
        XCTAssertEqual(decoded.pages[0].freeboard, page.freeboard)
    }

    func testFreeboardTitle() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9))!
        XCTAssertEqual(StudyDocument.freeboardTitle(now: date, calendar: calendar), "フリーボード 12/13")
    }
}
