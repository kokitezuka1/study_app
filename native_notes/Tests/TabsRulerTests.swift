import CoreGraphics
import UIKit
import XCTest
@testable import PrintNoteNotes

/// ノートのタブ（Windows/NoteTabs.swift）・定規（EditorTools/RulerTools.swift）・
/// 描いて止めて直した図形のつまみ（EditorTools/SnappedShapeEditing.swift）の決まり。画面を出さずに確かめる。
@MainActor
final class TabsRulerTests: XCTestCase {
    private func assertPoint(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 0.01,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, file: file, line: line)
    }

    // MARK: タブの並び

    func testTabOpenAddsOnceAtEnd() {
        var list = NoteTabList()
        list.open("a")
        list.open("b")
        list.open("a")
        XCTAssertEqual(list.ids, ["a", "b"])
        list.open("")
        XCTAssertEqual(list.ids, ["a", "b"])
    }

    func testTabInitDropsDuplicatesAndEmpty() {
        XCTAssertEqual(NoteTabList(ids: ["a", "", "b", "a"]).ids, ["a", "b"])
    }

    func testTabOpenTrimsOldestButKeepsOpened() {
        var list = NoteTabList()
        for i in 0..<NoteTabList.maxTabs { list.open("n\(i)") }
        XCTAssertEqual(list.count, NoteTabList.maxTabs)
        list.open("new")
        XCTAssertEqual(list.count, NoteTabList.maxTabs)
        XCTAssertFalse(list.contains("n0"))
        XCTAssertEqual(list.ids.last, "new")
    }

    func testTabMove() {
        var list = NoteTabList(ids: ["a", "b", "c", "d"])
        list.move("a", to: 2)
        XCTAssertEqual(list.ids, ["b", "c", "a", "d"])
        list.move("d", to: 0)
        XCTAssertEqual(list.ids, ["d", "b", "c", "a"])
        list.move("b", to: 99)
        XCTAssertEqual(list.ids, ["d", "c", "a", "b"])
        list.move("zz", to: 0)
        XCTAssertEqual(list.ids, ["d", "c", "a", "b"])
    }

    func testTabCloseActiveMovesToLastRemaining() {
        var list = NoteTabList(ids: ["a", "b", "c"])
        XCTAssertEqual(list.close("b", active: "b"), "c")
        XCTAssertEqual(list.ids, ["a", "c"])
        XCTAssertNil(list.close("a", active: "c"))
        XCTAssertEqual(list.ids, ["c"])
        XCTAssertNil(list.close("c", active: "c"))
        XCTAssertTrue(list.isEmpty)
    }

    func testTabCloseOthersAndRetain() {
        var list = NoteTabList(ids: ["a", "b", "c"])
        list.closeOthers(keeping: "b")
        XCTAssertEqual(list.ids, ["b"])
        var other = NoteTabList(ids: ["a", "gone", "b", "open"])
        other.retain(where: { $0 == "a" || $0 == "b" }, active: "open")
        XCTAssertEqual(other.ids, ["a", "b", "open"])
    }

    func testTabStoreKeepsWindowsApartAndForgetsOldWindows() throws {
        let suite = "tabs-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NoteTabStore(defaults: defaults)
        store.update(window: "w1") { $0.open("a") }
        store.update(window: "w1") { $0.open("b") }
        store.update(window: "w2") { $0.open("c") }
        XCTAssertEqual(store.tabs(forWindow: "w1").ids, ["a", "b"])
        XCTAssertEqual(store.tabs(forWindow: "w2").ids, ["c"])
        XCTAssertTrue(store.tabs(forWindow: "w3").isEmpty)
        // 空にしたら消える。
        store.update(window: "w2") { $0.close("c", active: nil) }
        XCTAssertTrue(store.tabs(forWindow: "w2").isEmpty)
        // 古いウインドウから忘れる。
        for i in 0..<NoteTabStore.maxWindows { store.update(window: "x\(i)") { $0.open("n") } }
        XCTAssertTrue(store.tabs(forWindow: "w1").isEmpty)
        XCTAssertEqual(store.tabs(forWindow: "x0").ids, ["n"])
    }

    // MARK: 定規の単位と目盛り

    func testCentimeterTicks() {
        let ticks = RulerUnit.cm.ticks(length: 40, pointsPerMillimeter: 4)
        XCTAssertEqual(ticks.count, 11)
        XCTAssertEqual(ticks.first, RulerTick(offset: 0, level: 2, label: "0"))
        XCTAssertEqual(ticks[5].level, 1)
        XCTAssertEqual(ticks[3].level, 0)
        XCTAssertNil(ticks[3].label)
        XCTAssertEqual(ticks[10], RulerTick(offset: 40, level: 2, label: "1"))
    }

    func testMillimeterLabelsAndCoarseTicks() {
        let mm = RulerUnit.mm.ticks(length: 80, pointsPerMillimeter: 4)
        XCTAssertEqual(mm.compactMap(\.label), ["0", "10", "20"])
        // 1mm が 2.5pt より短いと、5mm ごとに間引く。数字は 50mm ごと。
        let coarse = RulerUnit.cm.ticks(length: 200, pointsPerMillimeter: 2)
        XCTAssertEqual(coarse.count, 21)
        XCTAssertEqual(coarse[1].offset, 10, accuracy: 0.001)
        XCTAssertEqual(coarse.compactMap(\.label), ["0", "5", "10"])
    }

    func testInchTicks() {
        // 1インチ = 25.4pt。1/16 は 1.6pt で詰まるので 1/8（3.175pt）にする。
        let ticks = RulerUnit.inch.ticks(length: 25.4 * 2, pointsPerMillimeter: 1)
        XCTAssertEqual(ticks.count, 17)
        XCTAssertEqual(ticks.compactMap(\.label), ["0", "1", "2"])
        XCTAssertEqual(ticks[4].level, 1)
        XCTAssertEqual(ticks[1].level, 0)
        XCTAssertEqual(ticks[8].offset, 25.4, accuracy: 0.001)
    }

    func testUnitFormatting() {
        XCTAssertEqual(RulerUnit.cm.format(millimeters: 123), "12.3 cm")
        XCTAssertEqual(RulerUnit.mm.format(millimeters: 123.4), "123 mm")
        XCTAssertEqual(RulerUnit.inch.format(millimeters: 25.4), "1.00 in")
        XCTAssertTrue(RulerUnit.cm.ticks(length: 0, pointsPerMillimeter: 3).isEmpty)
        XCTAssertTrue(RulerUnit.cm.ticks(length: 10, pointsPerMillimeter: 0).isEmpty)
    }

    func testRulerSettingsRoundTrip() throws {
        let suite = "ruler-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(RulerSettings.kind(defaults), .straight)
        XCTAssertEqual(RulerSettings.unit(defaults), .cm)
        RulerSettings.setKind(.protractor, defaults)
        RulerSettings.setUnit(.inch, defaults)
        XCTAssertEqual(RulerSettings.kind(defaults), .protractor)
        XCTAssertEqual(RulerSettings.unit(defaults), .inch)
        XCTAssertEqual(LibrarySidebarSettings.edge(defaults), .left)
        LibrarySidebarSettings.setEdge(.right, defaults)
        XCTAssertEqual(LibrarySidebarSettings.edge(defaults), .right)
        XCTAssertEqual(LibrarySidebarEdge.right.primaryEdge, .trailing)
    }

    func testPointsPerMillimeterUsesShortSideAsA4() {
        XCTAssertEqual(RulerScale.pointsPerMillimeter(pageSizeOnScreen: CGSize(width: 420, height: 594)), 2, accuracy: 0.0001)
        XCTAssertEqual(RulerScale.pointsPerMillimeter(pageSizeOnScreen: CGSize(width: 594, height: 420)), 2, accuracy: 0.0001)
        XCTAssertEqual(RulerScale.pointsPerMillimeter(pageSizeOnScreen: .zero), 0)
    }

    func testAngleSnap() {
        let fifteen = CGFloat.pi / 12
        XCTAssertEqual(AngleSnap.snapped(fifteen + 0.01), fifteen, accuracy: 1e-9)
        XCTAssertEqual(AngleSnap.snapped(0.35), 0.35, accuracy: 1e-9)
        XCTAssertEqual(AngleSnap.degrees(-.pi / 2), 270)
        XCTAssertEqual(AngleSnap.degrees(.pi, halfTurn: true), 0)
        XCTAssertEqual(AngleSnap.degrees(.pi / 6), 30)
    }

    // MARK: 定規の形と、線を沿わせる

    func testPlacementCoordinatesRoundTrip() {
        let placement = RulerPlacement(kind: .straight, center: CGPoint(x: 300, y: 200), angle: 0.7, size: 600, thickness: 76)
        let p = CGPoint(x: 123, y: -45)
        assertPoint(placement.toLocal(placement.toWorld(p)), p)
        XCTAssertTrue(placement.contains(CGPoint(x: 300, y: 200)))
        XCTAssertFalse(placement.contains(CGPoint(x: 300, y: 400)))
    }

    func testStraightRulerSnapsAlongTopEdgeKeepingDirection() throws {
        let placement = RulerPlacement(kind: .straight, center: CGPoint(x: 500, y: 500), angle: 0, size: 600, thickness: 76)
        // 上の辺は y = 462。少し上を、ゆれながら左から右へ。
        let points = stride(from: 300, through: 500, by: 10).enumerated().map { i, x in
            CGPoint(x: CGFloat(x), y: i % 2 == 0 ? 457 : 459)
        }
        let snap = try XCTUnwrap(placement.snap(points, tolerance: 10, offset: 2))
        XCTAssertFalse(snap.isArc)
        XCTAssertEqual(snap.points.count, 2)
        assertPoint(snap.points[0], CGPoint(x: 300, y: 460))
        assertPoint(snap.points[1], CGPoint(x: 500, y: 460))
        XCTAssertEqual(snap.length, 200, accuracy: 0.01)
        // 右から左へ描けば、向きもそのまま。
        let reversed = try XCTUnwrap(placement.snap(points.reversed(), tolerance: 10, offset: 2))
        assertPoint(reversed.points[0], CGPoint(x: 500, y: 460))
        // 離れた線・短い線は沿わせない。
        XCTAssertNil(placement.snap(points.map { CGPoint(x: $0.x, y: $0.y - 60) }, tolerance: 10, offset: 2))
        XCTAssertNil(placement.snap([CGPoint(x: 300, y: 458), CGPoint(x: 305, y: 458)], tolerance: 10, offset: 2))
    }

    func testRotatedRulerSnapsToVerticalEdge() throws {
        let placement = RulerPlacement(kind: .straight, center: CGPoint(x: 500, y: 500), angle: .pi / 2, size: 600, thickness: 76)
        // 90° 回すと、上の辺は x = 538 の縦の線（外は右）。
        let points = stride(from: 400, through: 600, by: 20).map { CGPoint(x: 541, y: CGFloat($0)) }
        let snap = try XCTUnwrap(placement.snap(points, tolerance: 10, offset: 0))
        assertPoint(snap.points[0], CGPoint(x: 538, y: 400))
        assertPoint(snap.points[1], CGPoint(x: 538, y: 600))
    }

    func testSetSquareSnapsToHypotenuse() throws {
        let placement = RulerPlacement(kind: .setSquare45, center: .zero, angle: 0, size: 200, thickness: 76)
        // 斜めの辺は y = x（外は右上）。
        let points = stride(from: -50, through: 50, by: 10).map { t in CGPoint(x: CGFloat(t) + 3, y: CGFloat(t) - 3) }
        let snap = try XCTUnwrap(placement.snap(points, tolerance: 10, offset: 0))
        assertPoint(snap.points[0], CGPoint(x: -50, y: -50))
        assertPoint(snap.points[1], CGPoint(x: 50, y: 50))
    }

    func testProtractorSnapsToArc() throws {
        let placement = RulerPlacement(kind: .protractor, center: CGPoint(x: 500, y: 500), angle: 0, size: 100, thickness: 76)
        // 円の中心は (500, 550)。少し外側（半径 104）を、上を回って描く。
        let center = CGPoint(x: 500, y: 550)
        let points = stride(from: 200.0, through: 340.0, by: 5.0).map { degrees -> CGPoint in
            let a = CGFloat(degrees * .pi / 180)
            return CGPoint(x: center.x + 104 * cos(a), y: center.y + 104 * sin(a))
        }
        let snap = try XCTUnwrap(placement.snap(points, tolerance: 10, offset: 3))
        XCTAssertTrue(snap.isArc)
        XCTAssertGreaterThan(snap.points.count, 10)
        for p in snap.points {
            XCTAssertEqual(hypot(p.x - center.x, p.y - center.y), 103, accuracy: 0.01)
        }
        XCTAssertEqual(snap.length, 103 * CGFloat(140.0 * .pi / 180), accuracy: 0.1)
        // 直径の辺（y = 550）に沿う線は、まっすぐ沿わせる。
        let flat = stride(from: 460, through: 540, by: 10).map { CGPoint(x: CGFloat($0), y: 553) }
        let line = try XCTUnwrap(placement.snap(flat, tolerance: 10, offset: 3))
        XCTAssertFalse(line.isArc)
        assertPoint(line.points[0], CGPoint(x: 460, y: 553))
    }

    // MARK: 描いて止めて直した図形のつまみ

    private func shapeStroke(_ kind: StrokeShapeKind, _ points: [CGPoint]) -> Stroke {
        Stroke(id: "s", color: 0xFF00_0000, width: 4, isMarker: false, points: points, pressures: nil, shape: kind.rawValue)
    }

    func testShapeGeometryNeedsAShape() {
        let plain = Stroke(id: "s", color: 0, width: 4, isMarker: false, points: [.zero, CGPoint(x: 10, y: 10)], pressures: nil, shape: nil)
        XCTAssertNil(ShapeTransformGeometry(shape: plain, imageWidth: 1000))
        XCTAssertNotNil(ShapeTransformGeometry(shape: shapeStroke(.polygon, [.zero, CGPoint(x: 10, y: 0), CGPoint(x: 5, y: 8)]), imageWidth: 1000))
    }

    func testSegmentHandlesAndMove() throws {
        let geometry = try XCTUnwrap(ShapeTransformGeometry(shape: shapeStroke(.line, [.zero, CGPoint(x: 100, y: 0)]), imageWidth: 1000))
        XCTAssertTrue(geometry.isSegment)
        XCTAssertNil(geometry.rotateHandle(offset: 30))
        assertPoint(geometry.moveHandle(offset: 30), CGPoint(x: 50, y: -30))
        XCTAssertEqual(geometry.grab(at: CGPoint(x: 50, y: -30), radius: 10, offset: 30), .move)
        XCTAssertEqual(geometry.grab(at: CGPoint(x: 2, y: 1), radius: 10, offset: 30), .handle(0))
        XCTAssertNil(geometry.grab(at: CGPoint(x: 50, y: 40), radius: 10, offset: 30))
        let page = CGSize(width: 1000, height: 1000)
        let bent = geometry.dragged(.handle(1), by: CGPoint(x: 0, y: 50), offset: 30, pageSize: page)
        assertPoint(bent.points[1], CGPoint(x: 100, y: 50))
        assertPoint(bent.points[0], .zero)
    }

    func testBoxCornerScaleKeepsOppositeCorner() throws {
        let geometry = try XCTUnwrap(ShapeTransformGeometry(shape: shapeStroke(.rectangle, [.zero, CGPoint(x: 100, y: 50)]), imageWidth: 1000))
        let page = CGSize(width: 1000, height: 1000)
        let scaled = geometry.dragged(.handle(2), by: CGPoint(x: 50, y: 50), offset: 30, pageSize: page)
        XCTAssertEqual(scaled.kind, .rectangle)
        assertPoint(scaled.points[0], .zero)
        assertPoint(scaled.points[1], CGPoint(x: 150, y: 100))
        // 動かす量は、ページの外へ出ない分だけ。
        let moved = ShapeTransformGeometry(kind: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 60)])
            .dragged(.move, by: CGPoint(x: -50, y: 5), offset: 30, pageSize: page)
        assertPoint(moved.points[0], CGPoint(x: 0, y: 15))
        assertPoint(moved.points[1], CGPoint(x: 100, y: 65))
    }

    func testRotatingBoxBecomesPolygon() throws {
        let geometry = try XCTUnwrap(ShapeTransformGeometry(shape: shapeStroke(.rectangle, [.zero, CGPoint(x: 100, y: 50)]), imageWidth: 1000))
        let handle = try XCTUnwrap(geometry.rotateHandle(offset: 30))
        assertPoint(handle, CGPoint(x: 130, y: 25))
        XCTAssertEqual(geometry.grab(at: handle, radius: 10, offset: 30), .rotate)
        // 回すつまみを、中心 (50, 25) のまわりに 90° 運ぶ。
        let rotated = geometry.dragged(.rotate, by: CGPoint(x: -80, y: 80), offset: 30, pageSize: CGSize(width: 1000, height: 1000))
        XCTAssertEqual(rotated.kind, .polygon)
        XCTAssertEqual(rotated.angle, .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(rotated.points.count, 4)
        assertPoint(rotated.points[0], CGPoint(x: 75, y: -25))
        assertPoint(rotated.points[1], CGPoint(x: 75, y: 75))
        assertPoint(rotated.points[2], CGPoint(x: 25, y: 75))
        assertPoint(rotated.points[3], CGPoint(x: 25, y: -25))
        // 回した後も、枠は元の大きさ（向きをそろえた座標で 100×50）。
        XCTAssertEqual(rotated.localBox.width, 100, accuracy: 0.01)
        XCTAssertEqual(rotated.localBox.height, 50, accuracy: 0.01)
        assertPoint(rotated.center, CGPoint(x: 50, y: 25))
        let saved = rotated.stroke(like: shapeStroke(.rectangle, []))
        XCTAssertEqual(saved.shape, "polygon")
        XCTAssertEqual(saved.points.count, 4)
    }
}
