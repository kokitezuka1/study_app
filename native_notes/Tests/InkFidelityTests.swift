import CoreGraphics
import PencilKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 線の見た目を保つ（点ごとの太さ・濃さ・向き・傾き・時刻）、変わった線だけを直す書き出し、
/// 元に戻す履歴のあるページのキャンバスを画面から下ろすこと（Canvas/InkBridge.swift・Canvas/PageCanvasView.swift）。
@MainActor
final class InkFidelityTests: XCTestCase {
    private let pen = InkTool.pen(PenSettings(color: 0xFF000000, width: 3))

    private func sample(id: String, x: CGFloat = 10) -> Stroke {
        Stroke(
            id: id,
            color: 0xFF1E63D6,
            width: 3,
            isMarker: false,
            points: [CGPoint(x: x, y: 20), CGPoint(x: x + 45.5, y: 80.25), CGPoint(x: x + 110, y: 100)],
            pressures: [0.2, 0.6, 0.9]
        )
    }

    private func makePage(strokes: [Stroke] = [], tool: InkTool? = nil) -> PageCanvasView {
        let page = PageCanvasView(pageID: "p", imageSize: CGSize(width: 1240, height: 1754), strokes: strokes, tool: tool ?? pen)
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        return page
    }

    /// 筆圧で太さが変わり、鉛筆のように傾けた線（PencilKit が描いた線と同じ形の点）。
    private func pressureStroke(at origin: CGPoint = CGPoint(x: 40, y: 60)) -> PKStroke {
        let points = (0..<8).map { i -> PKStrokePoint in
            let t = CGFloat(i)
            return PKStrokePoint(
                location: CGPoint(x: origin.x + t * 12, y: origin.y + t * 5),
                timeOffset: TimeInterval(i) * 0.016 + 0.003,
                size: CGSize(width: 2 + t * 0.5, height: 2 + t * 0.5),
                opacity: 0.6 + t * 0.05,
                force: 0.3 + t * 0.08,
                azimuth: 0.4 + t * 0.1,
                altitude: 0.9 + t * 0.02
            )
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        return PKStroke(ink: PKInk(.pencil, color: .black), path: path, transform: .identity, mask: nil)
    }

    private func roundTripJSON(_ stroke: Stroke) throws -> Stroke {
        try NoteJSON.decoder().decode(Stroke.self, from: try NoteJSON.encoder().encode(stroke))
    }

    // MARK: 点ごとの値の往復

    /// PencilKit の線 → 保存の線 → JSON → 保存の線 → PencilKit の線で、点ごとの値が変わらない。
    func testPerPointValuesSurviveSavingAndReloading() throws {
        let original = pressureStroke()
        let saved = InkBridge.stroke(from: original, id: "s")
        XCTAssertNotNil(saved.pointDetail, "太さ・濃さ・向きの変わる線は、点ごとの値を持つ")
        let reloaded = try roundTripJSON(saved)
        let rebuilt = try XCTUnwrap(InkBridge.makePKStroke(reloaded))

        let before = Array(original.path), after = Array(rebuilt.path)
        XCTAssertEqual(before.count, after.count)
        for (p, q) in zip(before, after) {
            XCTAssertEqual(q.location.x, p.location.x, accuracy: 0.01)
            XCTAssertEqual(q.location.y, p.location.y, accuracy: 0.01)
            XCTAssertEqual(q.size.width, p.size.width, accuracy: 0.01, "点ごとの太さ")
            XCTAssertEqual(q.size.height, p.size.height, accuracy: 0.01)
            XCTAssertEqual(q.opacity, p.opacity, accuracy: 0.01, "点ごとの濃さ")
            XCTAssertEqual(q.force, p.force, accuracy: 0.01)
            XCTAssertEqual(q.azimuth, p.azimuth, accuracy: 0.01, "ペンの向き")
            XCTAssertEqual(q.altitude, p.altitude, accuracy: 0.01, "ペンの傾き")
            XCTAssertEqual(q.timeOffset, p.timeOffset, accuracy: 0.001, "時刻")
        }
        XCTAssertEqual(rebuilt.ink.inkType, .pencil)
    }

    /// 横と縦の太さが違う点（蛍光ペンなど）と、万年筆の副軸の倍率も保つ。
    func testNonSquareSizeAndSecondaryScaleRoundTrip() throws {
        let points = (0..<4).map { i in
            PKStrokePoint(location: CGPoint(x: CGFloat(i) * 10, y: 5), timeOffset: TimeInterval(i) * 0.01,
                          size: CGSize(width: 8, height: 3 + CGFloat(i)), opacity: 1, force: 0.5,
                          azimuth: 0, altitude: .pi / 2, secondaryScale: 0.5 + CGFloat(i) * 0.1)
        }
        let pk = PKStroke(ink: PKInk(.fountainPen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()),
                          transform: .identity, mask: nil)
        let reloaded = try roundTripJSON(InkBridge.stroke(from: pk, id: "f"))
        let rebuilt = Array(try XCTUnwrap(InkBridge.makePKStroke(reloaded)).path)
        for (p, q) in zip(points, rebuilt) {
            XCTAssertEqual(q.size.width, p.size.width, accuracy: 0.01)
            XCTAssertEqual(q.size.height, p.size.height, accuracy: 0.01)
            XCTAssertEqual(q.secondaryScale, p.secondaryScale, accuracy: 0.01)
        }
    }

    /// 線の transform（キャンバスの座標 → 画像の座標）の大きさは太さに、回りはペンの向きに掛かる。
    func testTransformScalesWidthsAndRotatesAzimuth() {
        var pk = pressureStroke()
        pk.transform = CGAffineTransform(rotationAngle: .pi / 2).scaledBy(x: 2, y: 2)
        let saved = InkBridge.stroke(from: pk, id: "t")
        let sizes = Array(pk.path).map(\.size.width)
        let ratios = saved.pointDetail?.widthRatios ?? []
        XCTAssertEqual(ratios.count, sizes.count)
        for (size, ratio) in zip(sizes, ratios) {
            XCTAssertEqual(ratio * saved.width, Double(size) * 2, accuracy: 0.001)
        }
        let first = Double(pk.path.first?.azimuth ?? 0)
        XCTAssertEqual(saved.pointDetail?.azimuths?.first ?? -1, first + .pi / 2, accuracy: 0.001)
    }

    /// 一定の太さ・垂直のペンで描いた線（今までの線と同じ）は、点ごとの値を持たない（ファイルを大きくしない）。
    func testPlainStrokeHasNoPointDetail() throws {
        let plain = sample(id: "p")
        let pk = try XCTUnwrap(InkBridge.makePKStroke(plain))
        XCTAssertNil(InkBridge.stroke(from: pk, id: "p").pointDetail)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: try NoteJSON.encoder().encode(plain)) as? [String: Any])
        for key in ["ws", "hs", "op", "az", "al", "ts", "ss"] {
            XCTAssertNil(encoded[key], "\(key) は書かない")
        }
    }

    /// 今のアプリの JSON（点ごとの値の無い線）は、今までどおり読めて、一定の太さで描く。
    func testLegacyJSONWithoutPointDetailDecodes() throws {
        let json = #"{"id":"m1","color":4278190080,"width":2.5,"marker":false,"pts":[10.0,20.0,30.5,40.25],"prs":[0.5,0.75],"ink":{"pw":2.5}}"#
        let stroke = try NoteJSON.decoder().decode(Stroke.self, from: Data(json.utf8))
        XCTAssertNil(stroke.pointDetail)
        XCTAssertEqual(stroke.extra["ink"], FlutterJSON.object(["pw": .number(2.5)]))
        let pk = try XCTUnwrap(InkBridge.makePKStroke(stroke))
        for point in pk.path {
            XCTAssertEqual(point.size.width, 2.5, accuracy: 0.0001)
            XCTAssertEqual(point.altitude, .pi / 2, accuracy: 0.0001)
        }
    }

    /// 点ごとの値の数が点の数と合わない線（点を足した・減らした線）は、その値を使わず、書きもしない。図形の線も同じ。
    func testMismatchedOrShapeDetailIsIgnored() throws {
        var stroke = sample(id: "x")
        stroke.pointDetail = StrokePointDetail(widthRatios: [1, 2], azimuths: [0.5, 0.5, 0.5])
        XCTAssertEqual(stroke.usablePointDetail, StrokePointDetail(azimuths: [0.5, 0.5, 0.5]))
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: try NoteJSON.encoder().encode(stroke)) as? [String: Any])
        XCTAssertNil(encoded["ws"])
        XCTAssertNotNil(encoded["az"])

        stroke.shape = "line"
        XCTAssertNil(stroke.usablePointDetail)
        let shapeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try NoteJSON.encoder().encode(stroke)) as? [String: Any])
        XCTAssertNil(shapeJSON["az"], "図形の線は点ごとの値を書かない")
    }

    /// 点ごとの太さは Stroke.width に対する割合なので、width を掛け直すと（貼り付けの拡大など）全部の点が同じ割合で変わる。
    func testScalingWidthScalesPerPointWidths() throws {
        var stroke = InkBridge.stroke(from: pressureStroke(), id: "w")
        let before = Array(try XCTUnwrap(InkBridge.makePKStroke(stroke)).path).map(\.size.width)
        stroke.width *= 2
        let after = Array(try XCTUnwrap(InkBridge.makePKStroke(stroke)).path).map(\.size.width)
        for (b, a) in zip(before, after) {
            XCTAssertEqual(a, b * 2, accuracy: 0.0001)
        }
    }

    /// ページを回すと、ペンの向きも時計回りに90°回る。
    func testRotatingDetailTurnsAzimuths() {
        let detail = StrokePointDetail(azimuths: [0, .pi])
        let turned = detail.rotated(by: .pi / 2).azimuths ?? []
        XCTAssertEqual(turned.count, 2)
        XCTAssertEqual(turned[0], .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(turned[1], 1.5 * .pi, accuracy: 1e-9)
        XCTAssertEqual(StrokePointDetail.normalizedAngle(-0.5), 2 * .pi - 0.5, accuracy: 1e-9, "0..<2π にそろえる")
        XCTAssertNil(StrokePointDetail(widthRatios: [1]).rotated(by: 1).azimuths)
    }

    // MARK: 前と今の線の対応（純粋な関数）

    func testDiffMatchesAppendedStroke() {
        XCTAssertEqual(InkStrokeDiff.match(old: ["a", "b"], new: ["a", "b", "c"]), [0, 1, nil])
    }

    func testDiffMatchesRemovedAndReorderedStrokes() {
        XCTAssertEqual(InkStrokeDiff.match(old: ["a", "b", "c"], new: ["a", "c"]), [0, 2])
        XCTAssertEqual(InkStrokeDiff.match(old: ["a", "b", "c"], new: ["c", "a"]), [2, 0])
        XCTAssertEqual(InkStrokeDiff.match(old: ["a", "b"], new: []), [])
        XCTAssertEqual(InkStrokeDiff.match(old: [String](), new: ["x"]), [nil])
    }

    func testDiffUsesEachOldStrokeOnce() {
        XCTAssertEqual(InkStrokeDiff.match(old: ["a", "a", "b"], new: ["b", "a", "a", "a"]), [2, 0, 1, nil])
    }

    /// 部分消しで分かれた線（キャンバスでは1本）とページの線の番号の対応。
    func testCanvasIndexMapWithSplitStrokes() {
        XCTAssertEqual(PageCanvasView.canvasIndexMap(pageCount: 4, canvasCount: 3, pieces: [1, 2, 1]), [0, 1, 1, 2])
        XCTAssertEqual(PageCanvasView.canvasIndexMap(pageCount: 2, canvasCount: 2, pieces: nil), [0, 1])
        XCTAssertNil(PageCanvasView.canvasIndexMap(pageCount: 3, canvasCount: 2, pieces: nil))
        XCTAssertEqual(PageCanvasView.canvasIndexMap(pageCount: 2, canvasCount: 3, pieces: [1, 0, 1]), [0, 2])
    }

    // MARK: キャンバスの書き出し（変わった線だけ直す）

    func testAppendedStrokeGetsNewIDAndOthersAreKept() throws {
        let a = sample(id: "a"), b = sample(id: "b", x: 300)
        let page = makePage(strokes: [a, b])
        page.attachCanvas(undoManager: UndoManager())
        let canvas = try XCTUnwrap(page.canvas)
        var drawing = canvas.drawing
        drawing.strokes.append(contentsOf: page.canvasDrawing(from: [sample(id: "", x: 600)]).strokes)
        canvas.drawing = drawing
        page.syncStrokesFromCanvas()

        XCTAssertEqual(page.strokes.count, 3)
        XCTAssertEqual(Array(page.strokes.prefix(2)), [a, b], "前の線はそのまま（id も中身も）")
        let added = try XCTUnwrap(page.strokes.last)
        XCTAssertFalse(added.id.isEmpty)
        XCTAssertFalse(["a", "b"].contains(added.id))
        XCTAssertEqual(page.inkPieceCounts(layerID: page.layerSettings.activeInkLayerID), [1, 1, 1])
    }

    func testRecoloredStrokeKeepsItsID() throws {
        let page = makePage(strokes: [sample(id: "a"), sample(id: "b", x: 300)])
        page.attachCanvas(undoManager: UndoManager())
        let canvas = try XCTUnwrap(page.canvas)
        var drawing = canvas.drawing
        let inkType = drawing.strokes[1].ink.inkType
        drawing.strokes[1].ink = PKInk(inkType, color: InkBridge.uiColor(0xFFE53935))
        canvas.drawing = drawing
        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes.map(\.id), ["a", "b"])
        XCTAssertEqual(page.strokes[1].color, 0xFFE53935)
        XCTAssertEqual(page.strokes[0].color, 0xFF1E63D6)
    }

    /// 描いた線（点ごとの値のある線）をキャンバスから保存し、開き直す（新しいキャンバスに読む）と、同じ点ごとの値に戻る。
    func testDrawnStrokeLooksTheSameAfterReopening() throws {
        let page = makePage()
        page.attachCanvas(undoManager: UndoManager())
        let canvas = try XCTUnwrap(page.canvas)
        let drawn = pressureStroke()
        canvas.drawing = PKDrawing(strokes: [drawn])
        page.syncStrokesFromCanvas()
        let saved = try roundTripJSON(try XCTUnwrap(page.strokes.first))

        let reopened = makePage(strokes: [saved])
        reopened.attachCanvas(undoManager: UndoManager())
        let back = Array(try XCTUnwrap(reopened.canvas?.drawing.strokes.first).path)
        XCTAssertEqual(back.count, drawn.path.count)
        // 描いた線はキャンバスの座標（画像の座標 × inkScale）。読み直した線の点は画像の座標で、拡大は線の transform が持つ。
        let k = reopened.inkScale
        XCTAssertEqual(k, page.inkScale, accuracy: 0.0001)
        for (p, q) in zip(Array(drawn.path), back) {
            XCTAssertEqual(q.location.x * k, p.location.x, accuracy: 0.01)
            XCTAssertEqual(q.location.y * k, p.location.y, accuracy: 0.01)
            XCTAssertEqual(q.size.width * k, p.size.width, accuracy: 0.01)
            XCTAssertEqual(q.opacity, p.opacity, accuracy: 0.01)
            XCTAssertEqual(q.azimuth, p.azimuth, accuracy: 0.01)
            XCTAssertEqual(q.altitude, p.altitude, accuracy: 0.01)
        }
        reopened.syncStrokesFromCanvas()
        XCTAssertFalse(reopened.isPinned, "開き直しただけでは線は変わらない")
    }

    // MARK: 元に戻す履歴のあるページのキャンバス

    func testPinnedPageIsParkedAndReleasedOnceHistoryIsEmpty() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let page = makePage(strokes: [sample(id: "a"), sample(id: "b", x: 300)])
        page.attachCanvas(undoManager: undo)
        let canvas = try XCTUnwrap(page.canvas)
        canvas.drawing = PKDrawing(strokes: [canvas.drawing.strokes[0]])
        page.syncStrokesFromCanvas()
        XCTAssertTrue(page.isPinned)
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: page) { _ in }
        undo.endUndoGrouping()
        XCTAssertTrue(undo.canUndo)

        page.detachCanvas()
        XCTAssertTrue(page.isAttached, "元に戻す履歴が指しているので、キャンバスは捨てない")
        XCTAssertTrue(page.isParked)
        XCTAssertNil(canvas.superview, "画面からは下ろす")

        page.attachCanvas(undoManager: undo)
        XCTAssertFalse(page.isParked)
        XCTAssertTrue(page.canvas === canvas, "同じキャンバスを載せ直す")
        XCTAssertTrue(canvas.superview === page)

        undo.removeAllActions()
        page.detachCanvas()
        XCTAssertFalse(page.isAttached, "履歴が空になれば捨てる")
        XCTAssertFalse(page.isPinned)
        XCTAssertEqual(page.strokes.map(\.id), ["a"])
    }
}
