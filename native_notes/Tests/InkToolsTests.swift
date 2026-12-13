import CoreGraphics
import PencilKit
import XCTest
@testable import PrintNoteNotes

/// 書く道具の決まり: 線の種類（破線・点線）の分け方、こすって消す・丸で囲んで選ぶの判定、
/// 囲んで選ぶの設定、色の変更、ツールバーのカスタマイズ。画面を出さずに確かめる。
@MainActor
final class InkToolsTests: XCTestCase {
    /// テストごとの空の設定（ほかのテスト・アプリの設定に触れない）。
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "InkToolsTests-\(UUID().uuidString)")!
    }

    // MARK: 線の種類

    func testSolidKeepsWholeStroke() {
        XCTAssertEqual(InkPatternGeometry.intervals(totalLength: 50, pattern: .solid, width: 2), [0...50])
    }

    func testDashedIntervalsFollowOldAppLengths() {
        // 太さ2: 線6・すき間4.4（今のアプリと同じ 3倍・2.2倍）。
        let intervals = InkPatternGeometry.intervals(totalLength: 50, pattern: .dashed, width: 2)
        XCTAssertEqual(intervals.count, 5)
        XCTAssertEqual(intervals.first?.lowerBound ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(intervals.first?.upperBound ?? -1, 6, accuracy: 1e-9)
        XCTAssertEqual(intervals[1].lowerBound, 10.4, accuracy: 1e-9)
        XCTAssertEqual(intervals.last?.upperBound ?? -1, 47.6, accuracy: 1e-9)
    }

    func testDashedDropsTinyTailAndKeepsShortStroke() {
        // 終わりのかけらが短すぎれば足さない。
        let intervals = InkPatternGeometry.intervals(totalLength: 10.9, pattern: .dashed, width: 2)
        XCTAssertEqual(intervals.count, 1)
        XCTAssertEqual(intervals[0].upperBound, 6, accuracy: 1e-9)
        // 1本の線より短い線は、そのまま。
        XCTAssertEqual(InkPatternGeometry.intervals(totalLength: 5, pattern: .dashed, width: 2), [0...5])
    }

    func testDottedIntervalsAreDots() {
        let intervals = InkPatternGeometry.intervals(totalLength: 10, pattern: .dotted, width: 2)
        XCTAssertEqual(intervals.count, 3)
        XCTAssertTrue(intervals.allSatisfy { $0.lowerBound == $0.upperBound })
        XCTAssertEqual(intervals[2].lowerBound, 8.8, accuracy: 1e-9)
    }

    func testArcLengthsAndSampleRanges() {
        let points = (0...10).map { CGPoint(x: CGFloat($0), y: 0) }
        let arcs = InkPatternGeometry.arcLengths(points)
        XCTAssertEqual(arcs.count, 11)
        XCTAssertEqual(arcs.last ?? 0, 10, accuracy: 1e-9)
        let ranges = InkPatternGeometry.sampleRanges(arcLengths: arcs, intervals: [0...3, 5...5.5, 9.5...20, 30...31])
        XCTAssertEqual(ranges, [0...3, 5...5, 10...10])
    }

    func testSplitterMakesDashesWithSameCreationDate() {
        let date = Date(timeIntervalSince1970: 1000)
        let points = (0...20).map { i in
            PKStrokePoint(location: CGPoint(x: CGFloat(i) * 10, y: 50), timeOffset: TimeInterval(i) * 0.01,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: date),
                              transform: .identity, mask: nil)
        let dashes = InkPatternSplitter.split(stroke, pattern: .dashed)
        XCTAssertGreaterThan(dashes.count, 5)
        XCTAssertTrue(dashes.allSatisfy { $0.path.creationDate == date })
        let dots = InkPatternSplitter.split(stroke, pattern: .dotted)
        XCTAssertGreaterThan(dots.count, dashes.count)
        XCTAssertTrue(dots.allSatisfy { $0.path.count >= 2 })
        XCTAssertEqual(InkPatternSplitter.split(stroke, pattern: .solid).count, 1)
    }

    func testPatternStoreIsPerPen() {
        let defaults = freshDefaults()
        XCTAssertEqual(InkPatternStore.pattern(forPen: "a", defaults), .solid)
        InkPatternStore.set(.dashed, forPen: "a", defaults)
        InkPatternStore.set(.dotted, forPen: "b", defaults)
        XCTAssertEqual(InkPatternStore.pattern(forPen: "a", defaults), .dashed)
        XCTAssertEqual(InkPatternStore.pattern(forPen: "b", defaults), .dotted)
        InkPatternStore.set(.solid, forPen: "a", defaults)
        XCTAssertEqual(InkPatternStore.pattern(forPen: "a", defaults), .solid)
    }

    // MARK: こすって消す

    private func zigzag(passes: Int) -> [CGPoint] {
        var points: [CGPoint] = []
        for pass in 0..<passes {
            for t in 0...10 {
                let x = pass.isMultiple(of: 2) ? CGFloat(t) * 10 : 100 - CGFloat(t) * 10
                points.append(CGPoint(x: x, y: CGFloat(pass) * 2 + CGFloat(t) * 0.2))
            }
        }
        return points
    }

    func testScrubDetection() {
        XCTAssertTrue(ScrubGesture.isScrub(zigzag(passes: 6)))
        // 往復が少ない・まっすぐな線・丸は、こすったとみなさない。
        XCTAssertFalse(ScrubGesture.isScrub(zigzag(passes: 3)))
        XCTAssertFalse(ScrubGesture.isScrub((0...40).map { CGPoint(x: CGFloat($0) * 3, y: 0) }))
        XCTAssertFalse(ScrubGesture.isScrub(circle(radius: 50, count: 40)))
    }

    func testScrubTargetsStrokesMostlyUnderneath() {
        let inside = [CGPoint(x: 20, y: 5), CGPoint(x: 60, y: 6)]
        let far = [CGPoint(x: 400, y: 400), CGPoint(x: 410, y: 410)]
        let half = [CGPoint(x: 50, y: 5), CGPoint(x: 500, y: 5)]
        let mostlyOut = [CGPoint(x: 50, y: 5), CGPoint(x: 500, y: 5), CGPoint(x: 600, y: 5)]
        let hits = ScrubGesture.targets(scrub: zigzag(passes: 6), scrubWidth: 4, strokes: [inside, far, half, mostlyOut, []])
        XCTAssertEqual(hits, [0, 2])
    }

    // MARK: 丸で囲んで選ぶ

    private func circle(radius: CGFloat, count: Int, sweep: CGFloat = 2 * .pi) -> [CGPoint] {
        (0...count).map { i in
            let a = sweep * CGFloat(i) / CGFloat(count)
            return CGPoint(x: 200 + radius * cos(a), y: 200 + radius * sin(a))
        }
    }

    func testClosedStroke() {
        XCTAssertTrue(ClosedStroke.isClosed(circle(radius: 50, count: 40)))
        XCTAssertFalse(ClosedStroke.isClosed(circle(radius: 50, count: 40, sweep: .pi)))
        XCTAssertFalse(ClosedStroke.isClosed(circle(radius: 50, count: 40), minSize: 200))
        // 行って戻るだけの線は閉じていない。
        let back = (0...10).map { CGPoint(x: CGFloat($0) * 10, y: 0) } + (0...10).reversed().map { CGPoint(x: CGFloat($0) * 10, y: 1) }
        XCTAssertFalse(ClosedStroke.isClosed(back))
    }

    func testDistanceToPolyline() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]
        XCTAssertEqual(ClosedStroke.distance(from: CGPoint(x: 50, y: 10), toPolyline: line), 10, accuracy: 1e-9)
        XCTAssertEqual(ClosedStroke.distance(from: CGPoint(x: 130, y: 40), toPolyline: line), 50, accuracy: 1e-9)
        XCTAssertEqual(ClosedStroke.distance(from: .zero, toPolyline: []), .infinity)
    }

    // MARK: 囲んで選ぶの設定・色の変更

    func testLassoSettingsKeepLastPickAndSave() {
        var settings = LassoSettings()
        settings.toggle(.images)
        settings.toggle(.texts)
        settings.toggle(.stickers)
        XCTAssertEqual(settings.picks, [.strokes])
        settings.toggle(.strokes)
        XCTAssertEqual(settings.picks, [.strokes], "最後の1つは外さない")
        settings.rectangle = true
        let defaults = freshDefaults()
        settings.save(defaults)
        XCTAssertEqual(LassoSettings.load(defaults), settings)
        XCTAssertEqual(LassoSettings.load(freshDefaults()).picks.count, LassoPickKind.allCases.count)
    }

    func testLassoRectanglePolygon() {
        let settings = LassoSettings(rectangle: true)
        let polygon = settings.polygon(from: [CGPoint(x: 50, y: 10), CGPoint(x: 70, y: 90), CGPoint(x: 10, y: 60)])
        XCTAssertEqual(polygon, [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 10), CGPoint(x: 50, y: 60), CGPoint(x: 10, y: 60)])
        let free = LassoSettings().polygon(from: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
        XCTAssertEqual(free, [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
    }

    func testSelectRespectsPicks() {
        var page = StudyPage(id: "p", imageKey: "", imageWidth: 1000, imageHeight: 1400)
        page.strokes = [Stroke(id: "s", color: 0xFF00_0000, width: 4, isMarker: false,
                               points: [CGPoint(x: 150, y: 150)], pressures: nil, shape: nil)]
        page.imageNotes = [ImageNote(id: "img", rect: CGRect(x: 120, y: 120, width: 60, height: 60), imageKey: "a.png")]
        let square = LassoSettings.rectanglePolygon(from: .zero, to: CGPoint(x: 300, y: 300))
        let all = NoteClipboard.select(in: page, polygon: square)
        XCTAssertEqual(all.strokeIndices, [0])
        XCTAssertEqual(all.imageIDs, ["img"])
        let imagesOnly = NoteClipboard.select(in: page, polygon: square, picks: [.images])
        XCTAssertEqual(imagesOnly.strokeIndices, [])
        XCTAssertEqual(imagesOnly.imageIDs, ["img"])
    }

    func testRecolorKeepsAlpha() {
        XCTAssertEqual(SelectionRecolor.color(0xFFE5_3935, keepingAlphaOf: 0x8000_0000), 0x80E5_3935)
        XCTAssertEqual(SelectionRecolor.color(0x40FF_FFFF, keepingAlphaOf: 0xFF12_3456), 0xFFFF_FFFF)
    }

    // MARK: ツールバーのカスタマイズ

    func testToolbarLayoutStandardAndPens() {
        let standard = EditorToolbarLayout.standard
        XCTAssertEqual(standard.items, [.pens, .eraser, .lasso, .text, .marker, .reveal])
        XCTAssertEqual(standard.visiblePenCount(total: 4), 4)
        XCTAssertFalse(standard.hiddenItems.contains(.eraser))
        XCTAssertTrue(standard.hiddenItems.contains(.laser))
        var layout = EditorToolbarLayout(items: [.eraser, .pens, .eraser], penCount: 2)
        XCTAssertEqual(layout.items, [.eraser, .pens], "重なりは除く")
        XCTAssertEqual(layout.visiblePenCount(total: 5), 2)
        XCTAssertEqual(layout.visiblePenCount(total: 1), 1)
        layout.toggle(.pens)
        XCTAssertEqual(layout.visiblePenCount(total: 5), 0)
        layout.toggle(.laser)
        XCTAssertEqual(layout.items, [.eraser, .laser])
        layout.move(from: 1, to: 0)
        XCTAssertEqual(layout.items, [.laser, .eraser])
        layout.move(from: 5, to: 0)
        XCTAssertEqual(layout.items, [.laser, .eraser])
    }

    func testToolbarLayoutSavesAndSkipsUnknownNames() throws {
        let defaults = freshDefaults()
        let layout = EditorToolbarLayout(items: [.select, .pens, .ruler], penCount: 1)
        layout.save(defaults)
        XCTAssertEqual(EditorToolbarLayout.load(defaults), layout)
        let json = Data(#"{"items":["eraser","rocket","laser"],"penCount":-3}"#.utf8)
        let decoded = try JSONDecoder().decode(EditorToolbarLayout.self, from: json)
        XCTAssertEqual(decoded.items, [.eraser, .laser])
        XCTAssertEqual(decoded.penCount, 0)
        defaults.set(Data("x".utf8), forKey: EditorToolbarLayout.key)
        XCTAssertEqual(EditorToolbarLayout.load(defaults), .standard)
        EditorToolbarLayout.reset(defaults)
        XCTAssertEqual(EditorToolbarLayout.load(defaults), .standard)
    }

    func testToolbarOverlayTools() {
        XCTAssertEqual(EditorToolbarItemID.shape.overlayTool, .shape)
        XCTAssertEqual(EditorToolbarItemID.select.overlayTool, .select)
        XCTAssertNil(EditorToolbarItemID.ruler.overlayTool)
    }
}
