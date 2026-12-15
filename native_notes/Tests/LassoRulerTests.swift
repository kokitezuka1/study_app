import CoreGraphics
import PencilKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 投げ縄と定規（段2a）。道具の切り替えが PencilKit のキャンバスに届くこと、
/// 投げ縄で動かした線が保存の形に正しく戻ること。
@MainActor
final class LassoRulerTests: XCTestCase {
    private let pen = InkTool.pen(PenSettings(color: 0xFF000000, width: 3))

    private func sample(id: String) -> Stroke {
        Stroke(
            id: id,
            color: 0xFF1E63D6,
            width: 3,
            isMarker: false,
            points: [CGPoint(x: 10, y: 20), CGPoint(x: 55.5, y: 80.25), CGPoint(x: 120, y: 100)],
            pressures: [0.2, 0.6, 0.9]
        )
    }

    private func makePage(strokes: [Stroke] = [], tool: InkTool) -> PageCanvasView {
        let page = PageCanvasView(
            pageID: "p",
            imageSize: CGSize(width: 1240, height: 1754),
            strokes: strokes,
            tool: tool
        )
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        return page
    }

    func testLassoToolIsPencilKitLassoOnTheCanvas() throws {
        let page = makePage(tool: .lasso)
        page.attachCanvas(undoManager: UndoManager())
        XCTAssertTrue(try XCTUnwrap(page.canvas).tool is PKLassoTool)
    }

    func testSwitchingToolsUpdatesTheAttachedCanvas() throws {
        let page = makePage(tool: pen)
        page.attachCanvas(undoManager: UndoManager())
        let canvas = try XCTUnwrap(page.canvas)
        XCTAssertTrue(canvas.tool is PKInkingTool)

        page.tool = .lasso
        XCTAssertTrue(canvas.tool is PKLassoTool)
        page.tool = .eraser
        XCTAssertTrue(canvas.tool is PKEraserTool)
        page.tool = pen
        XCTAssertTrue(canvas.tool is PKInkingTool)
    }

    func testRulerReachesCanvasWhetherSetBeforeOrAfterAttaching() throws {
        let page = makePage(tool: pen)
        page.isRulerOn = true
        page.attachCanvas(undoManager: UndoManager())
        XCTAssertTrue(try XCTUnwrap(page.canvas).isRulerActive, "載せる時に定規の状態が届く")

        page.isRulerOn = false
        XCTAssertFalse(try XCTUnwrap(page.canvas).isRulerActive, "載せた後の切り替えも届く")

        page.isRulerOn = true
        page.detachCanvas()
        page.attachCanvas(undoManager: UndoManager())
        XCTAssertTrue(try XCTUnwrap(page.canvas).isRulerActive, "外して載せ直しても定規の状態を保つ")
    }

    /// 投げ縄で線を動かすと、PencilKit のキャンバスは線の位置（transform）を変える。
    /// 書き出すと、動いた位置の点になり、色と太さは保たれる。
    func testStrokeMovedWithLassoIsSavedAtItsNewPlace() throws {
        let undo = UndoManager()
        let original = sample(id: "a")
        let page = makePage(strokes: [original], tool: .lasso)
        page.attachCanvas(undoManager: undo)
        let canvas = try XCTUnwrap(page.canvas)

        // 投げ縄で動かした結果を再現する（右へ100、下へ50）。
        let moved = PKStroke(
            ink: canvas.drawing.strokes[0].ink,
            path: canvas.drawing.strokes[0].path,
            // キャンバスの座標は画像の座標 × inkScale（PencilKit は今の transform に動きを掛ける）。
            transform: canvas.drawing.strokes[0].transform
                .concatenating(CGAffineTransform(translationX: 100 * page.inkScale, y: 50 * page.inkScale))
        )
        canvas.drawing = PKDrawing(strokes: [moved])
        page.syncStrokesFromCanvas()

        XCTAssertEqual(page.strokes.count, 1)
        let back = try XCTUnwrap(page.strokes.first)
        XCTAssertEqual(back.color, original.color)
        XCTAssertEqual(back.width, original.width, accuracy: 0.001)
        XCTAssertEqual(back.points.count, original.points.count)
        for (p, q) in zip(original.points, back.points) {
            XCTAssertEqual(q.x, p.x + 100, accuracy: 0.001)
            XCTAssertEqual(q.y, p.y + 50, accuracy: 0.001)
        }
        // 投げ縄で動かした線は、点の並び（作った時刻・点）が前と同じなので、前の id を引き継ぐ（同期で別の線にならない）。
        XCTAssertEqual(back.id, "a")
        XCTAssertTrue(page.isPinned)
    }

    /// 投げ縄で線を消した（キャンバスから消えた）時は、保存する線も減る。
    func testStrokeRemovedWithLassoIsRemovedFromSaving() throws {
        let kept = sample(id: "a")
        var removed = sample(id: "b")
        removed.color = 0xFFE53935
        removed.points = [CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 320)]
        let page = makePage(strokes: [kept, removed], tool: .lasso)
        page.attachCanvas(undoManager: UndoManager())
        let canvas = try XCTUnwrap(page.canvas)
        XCTAssertEqual(canvas.drawing.strokes.count, 2)

        canvas.drawing = PKDrawing(strokes: [canvas.drawing.strokes[0]])
        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes.map(\.id), ["a"], "消えた線は保存から外れ、残った線は id を保つ")
        XCTAssertEqual(page.strokes.first?.points, kept.points)
    }

    /// レイヤーのあるページで、ページの線の番号（レイヤーの順）とレイヤーごとのキャンバスの番号を行き来できる
    /// （囲んで選んだ線の色の変更・削除・貼り付けで使う。Canvas/PageCanvasView+Board.swift）。
    func testStrokeIndicesMapToLayerCanvases() throws {
        var top = sample(id: "t1")
        top.extra[PageLayerSettings.strokeLayerKey] = .string("top")
        let strokes = [sample(id: "b1"), sample(id: "b2"), top]
        var model = StudyPage(id: "p", imageKey: "", imageWidth: 1240, imageHeight: 1754, strokes: strokes)
        model.layerSettings = PageLayerSettings(
            inkLayers: [PageLayerSettings.baseLayer, InkLayer(id: "top", name: "2")], active: "top"
        )
        let page = makePage(strokes: strokes, tool: pen)
        page.configureBoardAndLayers(from: model)
        page.attachCanvas(undoManager: UndoManager())
        XCTAssertEqual(page.inkCanvases["base"]?.drawing.strokes.count, 2)
        XCTAssertEqual(page.inkCanvases["top"]?.drawing.strokes.count, 1)
        XCTAssertEqual(page.canvasStrokeIndices([1, 2]), ["base": [1], "top": [0]])
        XCTAssertEqual(page.canvasStrokeIndices([0, 99]), ["base": [0]])
        XCTAssertEqual(page.pageStrokeIndices(layerID: "top", canvasIndices: 0..<1), [2])
        XCTAssertEqual(page.pageStrokeIndices(layerID: "base", canvasIndices: 1..<2), [1])
        XCTAssertEqual(page.pageStrokeIndices(layerID: "top", canvasIndices: 1..<1), [])
    }
}
