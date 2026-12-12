import CoreGraphics
import PencilKit
import XCTest
@testable import PrintNoteNotes

/// 「描いて止める」の図形判定（Pens/StrokeShapeRecognizer.swift）。点の幾何だけで判定する。
final class StrokeShapeRecognizerTests: XCTestCase {
    /// Dart と同じ最小の大きさ（ページ幅 × 0.045）。
    private let minimumLength = StudyPage.blankWidth * 0.045
    private let recognizer = StrokeShapeRecognizer()

    // MARK: 線を作る補助（手の揺れを少し入れる）

    private func stroke(_ points: [CGPoint]) -> Stroke {
        Stroke(id: "s", color: 0xFF00_0000, width: 3, isMarker: false, points: points, pressures: points.map { _ in 0.5 })
    }

    private func wobble(_ points: [CGPoint], amplitude: Double = 1.5) -> [CGPoint] {
        points.enumerated().map { i, p in
            CGPoint(x: Double(p.x) + amplitude * sin(Double(i) * 1.7), y: Double(p.y) + amplitude * cos(Double(i) * 2.3))
        }
    }

    /// 頂点を順に結んだ折れ線（step ごとに点を打つ）。
    private func path(_ vertices: [CGPoint], step: Double = 8) -> [CGPoint] {
        var result: [CGPoint] = []
        for (a, b) in zip(vertices, vertices.dropFirst()) {
            let length = hypot(Double(b.x - a.x), Double(b.y - a.y))
            let n = max(1, Int((length / step).rounded(.up)))
            for i in 0..<n {
                let t = Double(i) / Double(n)
                result.append(CGPoint(x: Double(a.x) + Double(b.x - a.x) * t, y: Double(a.y) + Double(b.y - a.y) * t))
            }
        }
        if let last = vertices.last { result.append(last) }
        return result
    }

    private func ellipsePoints(cx: Double, cy: Double, rx: Double, ry: Double, count: Int, turn: Double) -> [CGPoint] {
        (0..<count).map { i in
            let a = 2 * Double.pi * turn * Double(i) / Double(count - 1)
            return CGPoint(x: cx + rx * cos(a), y: cy + ry * sin(a))
        }
    }

    private func assertPoint(_ p: CGPoint?, _ x: Double, _ y: Double, accuracy: Double = 4, file: StaticString = #filePath, line: UInt = #line) {
        guard let p else { return XCTFail("点が無い", file: file, line: line) }
        XCTAssertEqual(Double(p.x), x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(Double(p.y), y, accuracy: accuracy, file: file, line: line)
    }

    // MARK: 判定

    func testAlmostStraightStrokeBecomesALineBetweenItsEnds() throws {
        let points = wobble((0..<30).map { i in CGPoint(x: 100 + 500 * Double(i) / 29, y: 100 + 40 * Double(i) / 29) })
        let shape = try XCTUnwrap(recognizer.correct(stroke(points), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "line")
        XCTAssertEqual(shape.points.count, 2)
        XCTAssertEqual(shape.points.first, points.first)
        XCTAssertEqual(shape.points.last, points.last)
        XCTAssertEqual(shape.id, "s", "id・色・太さは描いた線のまま")
        XCTAssertEqual(shape.width, 3)
        XCTAssertNil(shape.pressures, "図形は筆圧を持たない")
    }

    func testRoundLoopBecomesAPerfectCircle() throws {
        let points = wobble(ellipsePoints(cx: 500, cy: 500, rx: 200, ry: 200, count: 60, turn: 0.97))
        let shape = try XCTUnwrap(recognizer.correct(stroke(points), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "ellipse")
        let a = try XCTUnwrap(shape.points.first), b = try XCTUnwrap(shape.points.last)
        XCTAssertEqual(Double(b.x - a.x), Double(b.y - a.y), accuracy: 0.001, "ほぼ丸い楕円は真円にする")
        assertPoint(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), 500, 500, accuracy: 3)
        XCTAssertEqual(Double(b.x - a.x), 400, accuracy: 4)
    }

    func testWideLoopBecomesAnEllipseInItsBounds() throws {
        let points = wobble(ellipsePoints(cx: 600, cy: 500, rx: 300, ry: 150, count: 80, turn: 0.97))
        let shape = try XCTUnwrap(recognizer.correct(stroke(points), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "ellipse")
        assertPoint(shape.points.first, 300, 350)
        assertPoint(shape.points.last, 900, 650)
    }

    func testBoxBecomesARectangle() throws {
        let points = wobble(path([CGPoint(x: 450, y: 200), CGPoint(x: 700, y: 200), CGPoint(x: 700, y: 500),
                                  CGPoint(x: 200, y: 500), CGPoint(x: 200, y: 200), CGPoint(x: 440, y: 200)]))
        let shape = try XCTUnwrap(recognizer.correct(stroke(points), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "rectangle")
        assertPoint(shape.points.first, 200, 200)
        assertPoint(shape.points.last, 700, 500)
    }

    func testTriangleBecomesAThreeCornerPolygon() throws {
        let points = wobble(path([CGPoint(x: 300, y: 600), CGPoint(x: 700, y: 600), CGPoint(x: 500, y: 250), CGPoint(x: 305, y: 595)]))
        let shape = try XCTUnwrap(recognizer.correct(stroke(points), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "polygon")
        XCTAssertEqual(shape.points.count, 3)
        assertPoint(shape.points[0], 300, 600)
        assertPoint(shape.points[1], 700, 600)
        assertPoint(shape.points[2], 500, 250)
    }

    func testTiltedSquareKeepsItsTilt() throws {
        let center = CGPoint(x: 450, y: 450)
        func rotate(_ p: CGPoint) -> CGPoint {
            let a = 30 * Double.pi / 180
            let dx = Double(p.x - center.x), dy = Double(p.y - center.y)
            return CGPoint(x: Double(center.x) + dx * cos(a) - dy * sin(a), y: Double(center.y) + dx * sin(a) + dy * cos(a))
        }
        let corners = [CGPoint(x: 300, y: 300), CGPoint(x: 600, y: 300), CGPoint(x: 600, y: 600), CGPoint(x: 300, y: 600),
                       CGPoint(x: 310, y: 300)].map(rotate)
        let shape = try XCTUnwrap(recognizer.correct(stroke(wobble(path(corners))), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "polygon", "傾いた四角は頂点の多角形")
        XCTAssertEqual(shape.points.count, 4)
        // 辺の長さはどれも 300 くらい。
        for i in 0..<4 {
            let a = shape.points[i], b = shape.points[(i + 1) % 4]
            XCTAssertEqual(hypot(Double(b.x - a.x), Double(b.y - a.y)), 300, accuracy: 6)
        }
    }

    func testOpenCurveBecomesAnArc() throws {
        let points = wobble(ellipsePoints(cx: 500, cy: 500, rx: 200, ry: 200, count: 40, turn: 0.5))
        let shape = try XCTUnwrap(recognizer.correct(stroke(points), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "curve")
        XCTAssertGreaterThan(shape.points.count, 8)
        for p in shape.points {
            XCTAssertEqual(hypot(Double(p.x) - 500, Double(p.y) - 500), 200, accuracy: 3, "円弧の点は同じ半径")
        }
    }

    func testArrowDrawnInOneStroke() throws {
        // 軸 → 片方の矢じり → 先端へ戻る → もう片方。
        let back = wobble(path([CGPoint(x: 100, y: 500), CGPoint(x: 600, y: 500), CGPoint(x: 540, y: 460),
                                CGPoint(x: 600, y: 500), CGPoint(x: 540, y: 540)]))
        let shape = try XCTUnwrap(recognizer.correct(stroke(back), minimumLength: minimumLength))
        XCTAssertEqual(shape.shape, "arrow")
        assertPoint(shape.points.first, 100, 500)
        assertPoint(shape.points.last, 600, 500)

        // 軸 → 片方の矢じり → もう片方（三角の頭）。
        let across = wobble(path([CGPoint(x: 100, y: 500), CGPoint(x: 600, y: 500), CGPoint(x: 540, y: 455), CGPoint(x: 545, y: 545)]))
        XCTAssertEqual(recognizer.correct(stroke(across), minimumLength: minimumLength)?.shape, "arrow")
    }

    func testScribblesAndTinyStrokesStayHandwritten() {
        let zigzag = wobble(path([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 300), CGPoint(x: 300, y: 100),
                                  CGPoint(x: 400, y: 300), CGPoint(x: 500, y: 100), CGPoint(x: 600, y: 300)]))
        XCTAssertNil(recognizer.correct(stroke(zigzag), minimumLength: minimumLength))
        let tiny = wobble(ellipsePoints(cx: 100, cy: 100, rx: 20, ry: 20, count: 20, turn: 0.95), amplitude: 0.2)
        XCTAssertNil(recognizer.correct(stroke(tiny), minimumLength: minimumLength), "小さすぎる線は直さない")
        let check = wobble(path([CGPoint(x: 100, y: 400), CGPoint(x: 160, y: 470), CGPoint(x: 330, y: 220)]))
        XCTAssertNil(recognizer.correct(stroke(check), minimumLength: minimumLength), "チェックの印は矢印にしない")
        XCTAssertNil(recognizer.correct(stroke([CGPoint(x: 0, y: 0), CGPoint(x: 300, y: 0)]), minimumLength: minimumLength),
                     "3点未満は判定しない")
    }

    func testStraightLineForHighlighter() throws {
        let line = try XCTUnwrap(StrokeShapeRecognizer.straightLine(stroke([CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 80), CGPoint(x: 200, y: 20)])))
        XCTAssertEqual(line.points, [CGPoint(x: 10, y: 10), CGPoint(x: 200, y: 20)])
        XCTAssertEqual(line.shape, "line")
        XCTAssertNil(StrokeShapeRecognizer.straightLine(stroke([CGPoint(x: 10, y: 10), CGPoint(x: 10.2, y: 10.1)])))
    }

    // MARK: 輪郭（保存する線の点）

    func testRectangleOutlineIsClosedAndDense() {
        var rect = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)])
        rect.shape = "rectangle"
        let (outline, closed) = StrokeShapeGeometry.polyline(rect)
        XCTAssertTrue(closed)
        XCTAssertEqual(outline, [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200)])

        let dense = StrokeShapeGeometry.densePolyline(rect, spacing: 4)
        XCTAssertEqual(dense.first, CGPoint(x: 100, y: 100))
        XCTAssertEqual(dense.last, CGPoint(x: 100, y: 100), "閉じた図形は始点に戻る")
        XCTAssertEqual(dense.count, 1 + 50 + 25 + 50 + 25)
        XCTAssertTrue(dense.contains(CGPoint(x: 300, y: 100)), "角の点はそのまま入る")
        for (a, b) in zip(dense, dense.dropFirst()) {
            XCTAssertLessThanOrEqual(hypot(Double(b.x - a.x), Double(b.y - a.y)), 4.0001)
        }
    }

    func testArrowOutlineHasTwoBarbsAtTheTip() {
        var arrow = stroke([CGPoint(x: 100, y: 500), CGPoint(x: 600, y: 500)])
        arrow.shape = "arrow"
        let (outline, closed) = StrokeShapeGeometry.polyline(arrow, imageWidth: 1240)
        XCTAssertFalse(closed)
        XCTAssertEqual(outline.count, 5)
        XCTAssertEqual(outline[1], CGPoint(x: 600, y: 500))
        XCTAssertEqual(outline[3], CGPoint(x: 600, y: 500))
        // 矢じりの長さは 長さ×0.14 = 70（上限 1240×0.045 = 55.8）→ 55.8。
        XCTAssertEqual(Double(outline[2].x), 600 - 55.8, accuracy: 0.01)
        XCTAssertEqual(Double(outline[2].y), 500 + 55.8 * 0.48, accuracy: 0.01)
        XCTAssertEqual(Double(outline[4].y), 500 - 55.8 * 0.48, accuracy: 0.01)
    }

    // MARK: PencilKit とのつながり

    /// 今のアプリの図形の線（四角は2点）を読み込むと、輪郭の点の並びで描く。
    func testFlutterShapeStrokeIsDrawnAsItsOutline() throws {
        var rect = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)])
        rect.shape = "rectangle"
        let pk = try XCTUnwrap(InkBridge.makePKStroke(rect))
        XCTAssertEqual(pk.path.count, StrokeShapeGeometry.densePolyline(rect).count)
        let xs = pk.path.map(\.location.x), ys = pk.path.map(\.location.y)
        XCTAssertEqual(xs.min(), 100)
        XCTAssertEqual(xs.max(), 300)
        XCTAssertEqual(ys.min(), 100)
        XCTAssertEqual(ys.max(), 200)
    }

    /// 今のアプリの図形の線は、触らなければ図形のまま（shape と2点のまま）書き戻す。
    func testUntouchedFlutterShapeKeepsItsShapeAndID() {
        var rect = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)])
        rect.id = "rect"
        rect.shape = "rectangle"
        rect.pressures = nil
        let bridge = InkBridge()
        let back = bridge.strokes(from: PKDrawing(strokes: bridge.makePKStrokes([rect])), previous: [rect])
        XCTAssertEqual(back, [rect])
    }

    /// ペンの種類は、保存の `k` と PencilKit のインクで行き来する。
    func testPenKindRoundTripsThroughPencilKit() throws {
        let cases: [(String, PKInk.InkType)] = [("pencil", .pencil), ("brush", .fountainPen), ("ball", .monoline)]
        for (kind, ink) in cases {
            var s = stroke([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 5)])
            s.kind = kind
            let pk = try XCTUnwrap(InkBridge.makePKStroke(s))
            XCTAssertEqual(pk.ink.inkType, ink)
            XCTAssertEqual(InkBridge.stroke(from: pk, id: "x").kind, kind)
        }
        let plain = try XCTUnwrap(InkBridge.makePKStroke(stroke([CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 5)])))
        XCTAssertEqual(plain.ink.inkType, .pen, "k の無い線は今までどおり普通のペン")
        XCTAssertNil(InkBridge.stroke(from: plain, id: "x").kind)
        XCTAssertEqual(InkKind.inkType(kind: "fountain", isMarker: false), .pen, "今のアプリの万年筆（fountain）は普通のペン")
        XCTAssertEqual(InkKind.inkType(kind: "pencil", isMarker: true), .marker)
    }

    /// 形の変わらない線は、書き出しても前の線をそのまま使う（今のアプリの ink などの項目を落とさない）。
    func testUnchangedStrokesKeepTheirExtraKeys() {
        var original = stroke([CGPoint(x: 10, y: 20), CGPoint(x: 55.5, y: 80.25), CGPoint(x: 120, y: 100)])
        original.kind = "fountain"
        original.extra = ["ink": .object(["op": .number(1)])]
        let bridge = InkBridge()
        let back = bridge.strokes(from: PKDrawing(strokes: bridge.makePKStrokes([original])), previous: [original])
        XCTAssertEqual(back, [original])
    }
}
