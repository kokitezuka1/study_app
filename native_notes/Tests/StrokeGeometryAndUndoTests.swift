import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 消しゴムの当たり判定と、元に戻す／やり直しの履歴。
final class StrokeGeometryTests: XCTestCase {
    private func line(_ id: String, _ points: [CGPoint], width: Double = 2) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: width, isMarker: false, points: points)
    }

    func testPointNearSegmentIsHit() {
        let s = line("a", [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], width: 2)
        XCTAssertTrue(StrokeGeometry.isHit(s, at: CGPoint(x: 50, y: 5), radius: 6))
        XCTAssertFalse(StrokeGeometry.isHit(s, at: CGPoint(x: 50, y: 20), radius: 6))
    }

    func testHitIncludesHalfStrokeWidth() {
        let s = line("a", [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], width: 10)
        // 半径 4 + 線の太さの半分 5 = 9 まで届く。
        XCTAssertTrue(StrokeGeometry.isHit(s, at: CGPoint(x: 50, y: 8.5), radius: 4))
        XCTAssertFalse(StrokeGeometry.isHit(s, at: CGPoint(x: 50, y: 9.5), radius: 4))
    }

    func testEndpointsAreClampedToSegment() {
        let s = line("a", [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], width: 2)
        XCTAssertFalse(StrokeGeometry.isHit(s, at: CGPoint(x: 120, y: 0), radius: 5))
        XCTAssertTrue(StrokeGeometry.isHit(s, at: CGPoint(x: 103, y: 0), radius: 5))
    }

    func testSinglePointStrokeIsADot() {
        let s = line("dot", [CGPoint(x: 10, y: 10)], width: 2)
        XCTAssertTrue(StrokeGeometry.isHit(s, at: CGPoint(x: 12, y: 10), radius: 2))
        XCTAssertFalse(StrokeGeometry.isHit(s, at: CGPoint(x: 30, y: 10), radius: 2))
    }

    func testErasingRemovesWholeStrokeOnly() {
        let top = line("top", [CGPoint(x: 0, y: 10), CGPoint(x: 100, y: 10)])
        let bottom = line("bottom", [CGPoint(x: 0, y: 200), CGPoint(x: 100, y: 200)])
        let remaining = StrokeGeometry.erasing(at: CGPoint(x: 50, y: 12), radius: 5, from: [top, bottom])
        XCTAssertEqual(remaining.map(\.id), ["bottom"])
    }

    func testBoundsIncludeWidth() {
        let s = line("a", [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 60)], width: 4)
        let box = StrokeGeometry.bounds(of: s)
        XCTAssertEqual(box, CGRect(x: 8, y: 18, width: 24, height: 44))
    }
}

@MainActor
final class UndoHistoryTests: XCTestCase {
    private func stroke(_ id: String) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 1)])
    }

    func testRecordUndoRedo() {
        var history = UndoHistory()
        let change = StrokeChange(pageID: "p", before: [], after: [stroke("a")])
        history.record(change)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)

        XCTAssertEqual(history.popUndo(), change)
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.canRedo)

        XCTAssertEqual(history.popRedo(), change)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)
    }

    func testNewChangeClearsRedo() {
        var history = UndoHistory()
        history.record(StrokeChange(pageID: "p", before: [], after: [stroke("a")]))
        _ = history.popUndo()
        history.record(StrokeChange(pageID: "p", before: [], after: [stroke("b")]))
        XCTAssertFalse(history.canRedo)
    }

    func testNoChangeIsNotRecorded() {
        var history = UndoHistory()
        let same = [stroke("a")]
        history.record(StrokeChange(pageID: "p", before: same, after: same))
        XCTAssertFalse(history.canUndo)
    }

    func testLimitDropsOldest() {
        var history = UndoHistory(limit: 2)
        for i in 0..<3 {
            history.record(StrokeChange(pageID: "p", before: [], after: [stroke("\(i)")]))
        }
        XCTAssertEqual(history.undoStack.count, 2)
        XCTAssertEqual(history.undoStack.first?.after.first?.id, "1")
    }
}
