import CoreGraphics
import PencilKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 保存の形（Stroke）と PencilKit の線（PKStroke）の往復、キャンバスへの読み込みと書き出し、
/// 読み込みが元に戻す履歴に入らないこと。
@MainActor
final class PencilKitBridgeTests: XCTestCase {
    private func sample(id: String, color: Int = 0xFF1E63D6, width: Double = 3, marker: Bool = false) -> Stroke {
        Stroke(
            id: id,
            color: color,
            width: width,
            isMarker: marker,
            points: [CGPoint(x: 10, y: 20), CGPoint(x: 55.5, y: 80.25), CGPoint(x: 120, y: 100), CGPoint(x: 130, y: 104.5)],
            pressures: [0.2, 0.6, 0.9, 0.5]
        )
    }

    private func assertSameGeometry(_ a: Stroke, _ b: Stroke, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.color, b.color, file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(a.isMarker, b.isMarker, file: file, line: line)
        XCTAssertEqual(a.points.count, b.points.count, file: file, line: line)
        for (p, q) in zip(a.points, b.points) {
            XCTAssertEqual(p.x, q.x, accuracy: 0.001, file: file, line: line)
            XCTAssertEqual(p.y, q.y, accuracy: 0.001, file: file, line: line)
        }
        XCTAssertEqual(a.pressures?.count, b.pressures?.count, file: file, line: line)
        for (p, q) in zip(a.pressures ?? [], b.pressures ?? []) {
            XCTAssertEqual(p, q, accuracy: 0.001, file: file, line: line)
        }
    }

    func testStrokesSurviveTheTripThroughPencilKit() {
        let bridge = InkBridge()
        let original = [sample(id: "a"), sample(id: "b", color: 0xFFE53935, width: 6)]
        let drawing = PKDrawing(strokes: bridge.makePKStrokes(original))
        let back = bridge.strokes(from: drawing, previous: original)

        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back.map(\.id), ["a", "b"], "読み込んだ線の id は書き出しても変わらない")
        for (before, after) in zip(original, back) {
            assertSameGeometry(before, after)
        }
    }

    func testMarkerFlagAndNewStrokeIDsAreKept() {
        let bridge = InkBridge()
        let marker = sample(id: "m", color: 0xFFFFEB3B, width: 8, marker: true)
        let drawing = PKDrawing(strokes: bridge.makePKStrokes([marker]))
        XCTAssertEqual(bridge.strokes(from: drawing, previous: [marker]).first?.isMarker, true)
    }

    func testStrokeWithoutPointsIsSkipped() {
        let empty = Stroke(id: "e", color: 0xFF000000, width: 2, isMarker: false, points: [])
        XCTAssertTrue(InkBridge().makePKStrokes([empty]).isEmpty)
    }

    func testSinglePointStrokeIsKept() {
        let dot = Stroke(id: "dot", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 5, y: 6)])
        let bridge = InkBridge()
        let back = bridge.strokes(from: PKDrawing(strokes: bridge.makePKStrokes([dot])), previous: [dot])
        XCTAssertEqual(back.map(\.id), ["dot"])
        XCTAssertEqual(back.first?.points, [CGPoint(x: 5, y: 6)])
    }

    func testColorConversionMatchesARGBExactly() {
        for argb in [0xFF000000, 0xFF1E63D6, 0xFFE53935, 0xFF2E7D32] {
            XCTAssertEqual(InkBridge.argb(from: InkBridge.uiColor(argb)), argb)
        }
    }

    func testPageLoadsIntoCanvasWithoutRegisteringUndo() {
        let undo = UndoManager()
        let original = sample(id: "a")
        let page = PageCanvasView(
            pageID: "p",
            imageSize: CGSize(width: 1240, height: 1754),
            strokes: [original],
            tool: .pen(PenSettings(color: 0xFF000000, width: 3))
        )
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)

        page.attachCanvas(undoManager: undo)
        XCTAssertTrue(page.isAttached)
        XCTAssertEqual(page.canvas?.drawing.strokes.count, 1)
        XCTAssertFalse(undo.canUndo, "読み込みは元に戻す履歴に入らない")

        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes, [original], "読み込んだだけでは線は変わらない")
        XCTAssertFalse(page.isPinned)

        page.detachCanvas()
        XCTAssertFalse(page.isAttached)
        XCTAssertEqual(page.strokes, [original], "外しても線は残る")
    }

    func testUnchangedPageKeepsItsIDsAfterReattach() {
        let undo = UndoManager()
        let page = PageCanvasView(
            pageID: "p",
            imageSize: CGSize(width: 1240, height: 1754),
            strokes: [sample(id: "x"), sample(id: "y")],
            tool: .eraser
        )
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        page.attachCanvas(undoManager: undo)
        page.detachCanvas()
        page.attachCanvas(undoManager: undo)
        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes.map(\.id), ["x", "y"])
    }

    /// 拡大率を変えても、保存される線の座標は変わらない（ページ座標のまま）。
    /// 拡大は PencilKit の zoomScale で掛かり、キャンバスの大きさは枠に合う。
    func testZoomKeepsSavedCoordinatesAndFitsTheFrame() throws {
        let undo = UndoManager()
        let original = [sample(id: "a"), sample(id: "b", color: 0xFFE53935, width: 6)]
        let page = PageCanvasView(
            pageID: "p",
            imageSize: CGSize(width: 1240, height: 1754),
            strokes: original,
            tool: .pen(PenSettings(color: 0xFF000000, width: 3))
        )
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        page.attachCanvas(undoManager: undo)

        for scale in [CGFloat(1), 3, 0.5, 5] {
            page.frame = CGRect(x: 0, y: 0, width: 620 * scale, height: 877 * scale)
            page.layoutIfNeeded()
            let canvas = try XCTUnwrap(page.canvas)
            XCTAssertEqual(canvas.frame.width, 620 * scale, accuracy: 0.001, "拡大率 \(scale)")
            // 線はキャンバスに画面の大きさに近い座標（inkScale = 載せた時の 0.5）で載るので、zoomScale は拡大率そのもの。
            XCTAssertEqual(page.inkScale, 0.5, accuracy: 0.001)
            XCTAssertEqual(canvas.zoomScale, scale, accuracy: 0.001, "拡大率 \(scale)")

            page.syncStrokesFromCanvas()
            XCTAssertEqual(page.strokes.map(\.id), ["a", "b"], "拡大率 \(scale)")
            for (before, after) in zip(original, page.strokes) {
                assertSameGeometry(before, after)
            }
        }
        XCTAssertFalse(page.isPinned, "拡大しただけでは線は変わらない")
        XCTAssertFalse(undo.canUndo, "拡大は元に戻す履歴に入らない")
    }

    /// キャンバスに描いた線（キャンバスの座標）は、画像の座標・太さに直して保存する。
    func testStrokeDrawnOnScaledCanvasIsSavedInImageCoordinates() throws {
        let page = PageCanvasView(pageID: "p", imageSize: CGSize(width: 1240, height: 1754), strokes: [],
                                  tool: .pen(PenSettings(color: 0xFF000000, width: 3)))
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        page.attachCanvas(undoManager: UndoManager())
        let canvas = try XCTUnwrap(page.canvas)
        let drawn = try XCTUnwrap(InkBridge.makePKStroke(sample(id: "n", width: 2)))
        canvas.drawing = PKDrawing(strokes: [drawn])
        page.syncStrokesFromCanvas()
        let saved = try XCTUnwrap(page.strokes.first)
        XCTAssertEqual(saved.width, 4, accuracy: 0.001, "キャンバスで 2 の太さは、画像の座標で 4")
        for (p, q) in zip(drawn.path.map(\.location), saved.points) {
            XCTAssertEqual(q.x, p.x * 2, accuracy: 0.001)
            XCTAssertEqual(q.y, p.y * 2, accuracy: 0.001)
        }
    }
}
