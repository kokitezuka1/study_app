import CoreGraphics
import PencilKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// Apple Pencil を握った・ダブルタップしたときの決め方と、パレットの置き場所。
final class PencilPaletteTests: XCTestCase {
    // MARK: 握ったとき

    func testSqueezeActsOnlyWhenReleased() {
        for phase in [PencilGesturePhase.began, .changed, .cancelled] {
            XCTAssertEqual(
                PencilSqueezeRouter.routeSqueeze(phase: phase, system: .showContextualPalette, setting: .system, state: .init()),
                .ignore
            )
        }
        XCTAssertEqual(
            PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .showContextualPalette, setting: .system, state: .init()),
            .showPalette(.full)
        )
    }

    func testSqueezeFollowsSystemSetting() {
        let expected: [PencilSystemAction: PencilRoute] = [
            .ignore: .ignore,
            .switchEraser: .selectEraser,
            .switchPrevious: .previousTool,
            .showColorPalette: .showPalette(.colors),
            .showInkAttributes: .showPalette(.inkAttributes),
            .showContextualPalette: .showPalette(.full),
            .runSystemShortcut: .ignore,
        ]
        for action in PencilSystemAction.allCases {
            XCTAssertEqual(
                PencilSqueezeRouter.routeSqueeze(phase: .ended, system: action, setting: .system, state: .init()),
                expected[action], "\(action)"
            )
        }
    }

    func testSqueezeAppSettingOverridesSystemExceptShortcut() {
        let state = PencilGestureState()
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .ignore, setting: .alwaysPalette, state: state),
                       .showPalette(.full))
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .showColorPalette, setting: .eraser, state: state),
                       .selectEraser)
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .switchEraser, setting: .previous, state: state),
                       .previousTool)
        // ショートカットはシステムが動かすので、アプリは何もしない。
        for setting in PencilSqueezeSetting.allCases {
            XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .runSystemShortcut, setting: setting, state: state),
                           .ignore)
        }
    }

    func testSqueezeAgainClosesPalette() {
        let shown = PencilGestureState(isPaletteShown: true, isEraserActive: false)
        for setting in PencilSqueezeSetting.allCases {
            XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .showContextualPalette, setting: setting, state: shown),
                           .dismissPalette)
        }
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .began, system: .showContextualPalette, setting: .system, state: shown),
                       .ignore)
    }

    func testSwitchEraserTogglesBackFromEraser() {
        let onEraser = PencilGestureState(isPaletteShown: false, isEraserActive: true)
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .switchEraser, setting: .system, state: onEraser),
                       .previousTool)
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .ignore, setting: .eraser, state: onEraser),
                       .previousTool)
    }

    // MARK: ダブルタップ

    func testTapRouting() {
        let state = PencilGestureState()
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .switchEraser, setting: .system, state: state), .selectEraser)
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .switchPrevious, setting: .system, state: state), .previousTool)
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .showColorPalette, setting: .system, state: state), .showPalette(.colors))
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .ignore, setting: .system, state: state), .ignore)
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .switchEraser, setting: .off, state: state), .ignore)
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .ignore, setting: .palette, state: state), .showPalette(.full))
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .ignore, setting: .previous, state: state), .previousTool)
        XCTAssertEqual(PencilSqueezeRouter.routeTap(system: .switchEraser, setting: .system,
                                                    state: .init(isPaletteShown: true, isEraserActive: false)), .dismissPalette)
    }

    func testSystemActionMapping() {
        XCTAssertEqual(PencilSystemAction(.ignore), .ignore)
        XCTAssertEqual(PencilSystemAction(.switchEraser), .switchEraser)
        XCTAssertEqual(PencilSystemAction(.switchPrevious), .switchPrevious)
        XCTAssertEqual(PencilSystemAction(.showColorPalette), .showColorPalette)
        XCTAssertEqual(PencilSystemAction(.showInkAttributes), .showInkAttributes)
        XCTAssertEqual(PencilSystemAction(.showContextualPalette), .showContextualPalette)
        XCTAssertEqual(PencilSystemAction(.runSystemShortcut), .runSystemShortcut)
    }

    func testSettingsRoundTrip() throws {
        let suite = "PencilPaletteTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PencilPaletteSettings.load(from: defaults), PencilPaletteSettings(squeeze: .freeform, tap: .system))
        PencilPaletteSettings(squeeze: .eraser, tap: .palette).save(to: defaults)
        XCTAssertEqual(PencilPaletteSettings.load(from: defaults), PencilPaletteSettings(squeeze: .eraser, tap: .palette))
        defaults.set("知らない値", forKey: PencilPaletteSettings.squeezeKey)
        XCTAssertEqual(PencilPaletteSettings.load(from: defaults).squeeze, .freeform)
    }

    // MARK: 道具の履歴・最近のペン

    func testToolHistoryPrevious() {
        var history = PencilToolHistory()
        XCTAssertNil(history.previous(from: .pen("a")))
        history.record(.pen("a"))
        history.record(.pen("a"))
        history.record(.lasso)
        history.record(.eraser)
        XCTAssertEqual(history.tools, [.eraser, .lasso, .pen("a")])
        XCTAssertEqual(history.previous(from: .eraser), .lasso)
        history.record(.pen("a"))
        XCTAssertEqual(history.tools, [.pen("a"), .eraser, .lasso])
        XCTAssertEqual(history.previous(from: .pen("a")), .eraser)
        XCTAssertEqual(history.recentPenIDs, ["a"])
    }

    func testToolHistoryLimit() {
        var history = PencilToolHistory()
        for i in 0..<(PencilToolHistory.limit + 5) { history.record(.pen("p\(i)")) }
        XCTAssertEqual(history.tools.count, PencilToolHistory.limit)
        XCTAssertEqual(history.tools.first, .pen("p\(PencilToolHistory.limit + 4)"))
    }

    func testPalettePensKeepsCaseOrderAndPrefersRecent() {
        let all = ["a", "b", "c", "d", "e", "f", "g"]
        XCTAssertEqual(PencilToolHistory.palettePens(allIDs: ["a", "b"], recent: [], current: "a"), ["a", "b"])
        let chosen = PencilToolHistory.palettePens(allIDs: all, recent: ["g", "f", "x"], current: "e", limit: 5)
        XCTAssertEqual(chosen.count, 5)
        XCTAssertTrue(chosen.contains("e"))
        XCTAssertTrue(chosen.contains("g"))
        XCTAssertTrue(chosen.contains("f"))
        // ペンケースの順のまま。
        XCTAssertEqual(chosen, all.filter { chosen.contains($0) })
        XCTAssertEqual(chosen, ["a", "b", "e", "f", "g"])
    }

    // MARK: 置き場所

    private let screen = CGRect(x: 0, y: 70, width: 1032, height: 1300)
    private let paletteSize = CGSize(width: 560, height: 56)

    func testPlacementPrefersAboveTip() {
        let tip = CGPoint(x: 500, y: 700)
        let frame = PencilPalettePlacement.frame(size: paletteSize, anchor: tip, barrel: nil, bounds: screen)
        XCTAssertEqual(frame.maxY, tip.y - PencilPalettePlacement.gap, accuracy: 0.001)
        XCTAssertEqual(frame.midX, tip.x, accuracy: 0.001)
        XCTAssertFalse(frame.contains(tip))
    }

    func testPlacementFlipsBelowNearTop() {
        let tip = CGPoint(x: 500, y: 100)
        let frame = PencilPalettePlacement.frame(size: paletteSize, anchor: tip, barrel: nil, bounds: screen)
        XCTAssertEqual(frame.minY, tip.y + PencilPalettePlacement.gap, accuracy: 0.001)
        XCTAssertFalse(frame.contains(tip))
    }

    func testPlacementBelowWhenPencilPointsUp() {
        let tip = CGPoint(x: 500, y: 700)
        let frame = PencilPalettePlacement.frame(size: paletteSize, anchor: tip, barrel: CGVector(dx: 0, dy: -1), bounds: screen)
        XCTAssertGreaterThan(frame.minY, tip.y)
    }

    func testPlacementShiftsAwayFromHand() {
        let tip = CGPoint(x: 500, y: 700)
        // 右手: ペンのお尻は右下。パレットは左へずれる。
        let right = PencilPalettePlacement.frame(size: paletteSize, anchor: tip, barrel: CGVector(dx: 0.7, dy: 0.7), bounds: screen)
        XCTAssertLessThan(right.midX, tip.x)
        let left = PencilPalettePlacement.frame(size: paletteSize, anchor: tip, barrel: CGVector(dx: -0.7, dy: 0.7), bounds: screen)
        XCTAssertGreaterThan(left.midX, tip.x)
    }

    func testPlacementAlwaysOnScreen() {
        let area = screen.insetBy(dx: PencilPalettePlacement.margin, dy: PencilPalettePlacement.margin)
        let anchors = [
            CGPoint(x: 0, y: 0), CGPoint(x: screen.maxX, y: screen.minY), CGPoint(x: 0, y: screen.maxY),
            CGPoint(x: screen.maxX, y: screen.maxY), CGPoint(x: -200, y: 5000), CGPoint(x: 516, y: 735),
        ]
        let barrels: [CGVector?] = [nil, CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: -1), CGVector(dx: 0, dy: 0)]
        for anchor in anchors {
            for barrel in barrels {
                let frame = PencilPalettePlacement.frame(size: paletteSize, anchor: anchor, barrel: barrel, bounds: screen)
                XCTAssertTrue(area.insetBy(dx: -0.001, dy: -0.001).contains(frame), "\(anchor) \(String(describing: barrel)) → \(frame)")
            }
        }
    }

    func testPlacementShrinksToSmallBounds() {
        let small = CGRect(x: 0, y: 0, width: 320, height: 100)
        let frame = PencilPalettePlacement.frame(size: paletteSize, anchor: CGPoint(x: 160, y: 50), barrel: nil, bounds: small)
        XCTAssertTrue(small.contains(frame))
        XCTAssertEqual(frame.width, 320 - PencilPalettePlacement.margin * 2, accuracy: 0.001)
    }

    func testTwoRowsAndFallbackAnchor() {
        XCTAssertFalse(PencilPalettePlacement.needsTwoRows(singleRowWidth: 600, bounds: screen))
        XCTAssertTrue(PencilPalettePlacement.needsTwoRows(singleRowWidth: 600, bounds: CGRect(x: 0, y: 0, width: 400, height: 800)))
        XCTAssertEqual(PencilPalettePlacement.fallbackAnchor(lastPencilTouch: CGPoint(x: 10, y: 100), bounds: screen),
                       CGPoint(x: 10, y: 100))
        XCTAssertEqual(PencilPalettePlacement.fallbackAnchor(lastPencilTouch: CGPoint(x: -10, y: 100), bounds: screen),
                       CGPoint(x: screen.midX, y: screen.midY))
        XCTAssertEqual(PencilPalettePlacement.fallbackAnchor(lastPencilTouch: nil, bounds: screen),
                       CGPoint(x: screen.midX, y: screen.midY))
    }

    // MARK: 見た目の小さな計算

    func testSelectionAndLabels() {
        XCTAssertTrue(PencilPaletteView.isSelected(.pen("a"), current: .pen("a")))
        XCTAssertFalse(PencilPaletteView.isSelected(.pen("a"), current: .pen("b")))
        XCTAssertTrue(PencilPaletteView.isSelected(.marker, current: .marker))
        XCTAssertFalse(PencilPaletteView.isSelected(.undo, current: .eraser))
        XCTAssertEqual(PencilPaletteView.colorDescription(0xFF20_2124), "黒")
        XCTAssertEqual(PencilPaletteView.colorDescription(0xFF1A_73E8), "青")
        XCTAssertEqual(PencilPaletteView.colorDescription(0xFFE5_3935), "赤")
        XCTAssertEqual(PencilPaletteView.percent(0.55), "55%")
    }
}

// MARK: - controller（偽のエディタで）

@MainActor
private final class FakePaletteHost: PencilPaletteHost {
    var pencilCurrentTool: PencilToolID = .pen("black")
    var pencilPens: [PencilPenItem] = [
        PencilPenItem(id: "black", name: "ペン", color: 0xFF20_2124, symbolName: "pencil.tip"),
        PencilPenItem(id: "blue", name: "ペン", color: 0xFF1A_73E8, symbolName: "pencil.tip"),
        PencilPenItem(id: "yellow", name: "蛍光ペン", color: 0xFFFF_EB3B, symbolName: "highlighter"),
    ]
    var pencilMarkerColor = MarkerPalette.defaultColor
    var pencilCanUndo = true
    var pencilCanRedo = false
    var undoCount = 0
    var askCount = 0
    var size = 1.4
    var opacity = 1.0
    var willShowCount = 0

    func pencilSelectTool(_ tool: PencilToolID) { pencilCurrentTool = tool }
    func pencilUndo() { undoCount += 1 }
    func pencilRedo() {}
    func pencilStartCircleAsk() { askCount += 1 }
    var pencilInkAttributes: PencilInkAttributes? {
        PencilInkAttributes(size: size, opacity: opacity, hasOpacity: true, presetSizes: [0.8, 1.4, 2.6], color: 0xFF20_2124)
    }
    func pencilSetPenSize(_ size: Double) { self.size = size }
    func pencilSetPenOpacity(_ opacity: Double) { self.opacity = opacity }
    func pencilPaletteWillShow() { willShowCount += 1 }
}

@MainActor
final class PencilPaletteControllerTests: XCTestCase {
    private func makeView() -> UIView {
        UIView(frame: CGRect(x: 0, y: 0, width: 1032, height: 1376))
    }

    func testEraserAndPreviousTool() {
        let host = FakePaletteHost()
        let controller = PencilPaletteController(host: host)
        let view = makeView()
        controller.attach(to: view)
        controller.toolDidChange()
        controller.perform(.selectEraser, hoverLocation: nil, barrel: nil, in: view)
        XCTAssertEqual(host.pencilCurrentTool, .eraser)
        controller.perform(.previousTool, hoverLocation: nil, barrel: nil, in: view)
        XCTAssertEqual(host.pencilCurrentTool, .pen("black"))

        host.pencilSelectTool(.lasso)
        controller.toolDidChange()
        controller.perform(.previousTool, hoverLocation: nil, barrel: nil, in: view)
        XCTAssertEqual(host.pencilCurrentTool, .pen("black"))
        controller.perform(.previousTool, hoverLocation: nil, barrel: nil, in: view)
        XCTAssertEqual(host.pencilCurrentTool, .lasso)
    }

    func testPreviousToolWithoutHistory() {
        let host = FakePaletteHost()
        host.pencilCurrentTool = .eraser
        let controller = PencilPaletteController(host: host)
        let view = makeView()
        controller.perform(.previousTool, hoverLocation: nil, barrel: nil, in: view)
        XCTAssertEqual(host.pencilCurrentTool, .pen("black"))
    }

    func testShowAndChoose() throws {
        let host = FakePaletteHost()
        let controller = PencilPaletteController(host: host)
        let view = makeView()
        let tip = CGPoint(x: 600, y: 800)
        controller.perform(.showPalette(.full), hoverLocation: tip, barrel: nil, in: view)
        let palette = try XCTUnwrap(controller.palette)
        XCTAssertTrue(controller.isPaletteShown)
        XCTAssertEqual(host.willShowCount, 1)
        XCTAssertTrue(view.bounds.contains(palette.frame))
        XCTAssertNotNil(palette.button(for: .pen("blue")))
        XCTAssertNotNil(palette.button(for: .circleAsk))
        XCTAssertEqual(palette.button(for: .redo)?.isEnabled, false)

        // 元に戻すでは閉じない。
        palette.button(for: .undo)?.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(host.undoCount, 1)
        XCTAssertTrue(controller.isPaletteShown)

        // 道具を選ぶと閉じる。
        palette.button(for: .lasso)?.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(host.pencilCurrentTool, .lasso)
        XCTAssertFalse(controller.isPaletteShown)

        // もう一度握ると閉じる（決め方は routeSqueeze が dismissPalette を返す）。
        controller.perform(.showPalette(.colors), hoverLocation: nil, barrel: nil, in: view)
        XCTAssertTrue(controller.isPaletteShown)
        XCTAssertNil(controller.palette?.button(for: .eraser))
        controller.perform(.dismissPalette, hoverLocation: nil, barrel: nil, in: view)
        XCTAssertFalse(controller.isPaletteShown)
    }

    func testInkAttributesAndCircleAsk() throws {
        let host = FakePaletteHost()
        let controller = PencilPaletteController(host: host)
        let view = makeView()
        controller.perform(.showPalette(.inkAttributes), hoverLocation: CGPoint(x: 20, y: 20), barrel: nil, in: view)
        let palette = try XCTUnwrap(controller.palette)
        XCTAssertTrue(view.bounds.contains(palette.frame))
        controller.dismiss(animated: false)
        XCTAssertNil(palette.superview)

        controller.perform(.showPalette(.full), hoverLocation: nil, barrel: nil, in: view)
        controller.palette?.button(for: .circleAsk)?.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(host.askCount, 1)
        XCTAssertFalse(controller.isPaletteShown)
    }

    func testManyPensAreLimited() throws {
        let host = FakePaletteHost()
        host.pencilPens = (0..<8).map { PencilPenItem(id: "p\($0)", name: "ペン", color: 0xFF00_0000, symbolName: "pencil.tip") }
        host.pencilCurrentTool = .pen("p7")
        let controller = PencilPaletteController(host: host)
        let view = makeView()
        controller.perform(.showPalette(.colors), hoverLocation: CGPoint(x: 500, y: 500), barrel: nil, in: view)
        let palette = try XCTUnwrap(controller.palette)
        let shown = (0..<8).filter { palette.button(for: .pen("p\($0)")) != nil }
        XCTAssertEqual(shown.count, 5)
        XCTAssertTrue(shown.contains(7))
    }

    // MARK: Apple標準の道具パレット（フリーボードと同じ弧）

    func testSystemPickerEraserTypeMapping() {
        XCTAssertEqual(SystemToolPickerBridge.eraserType(.vector), .stroke)
        XCTAssertEqual(SystemToolPickerBridge.eraserType(.fixedWidthBitmap), .precise)
        XCTAssertEqual(SystemToolPickerBridge.eraserType(.bitmap), .standard)
    }

    func testWatercolorAndCrayonKeepTheirInk() {
        XCTAssertEqual(PenType.watercolor.inkType, .watercolor)
        XCTAssertEqual(PenType.crayon.inkType, .crayon)
        for type in [PKInk.InkType.watercolor, .crayon] {
            XCTAssertEqual(InkKind.inkType(kind: InkKind.strokeKind(for: type), isMarker: false), type)
        }
    }

    func testFreeformIsTheDefaultSqueeze() {
        XCTAssertEqual(PencilPaletteSettings().squeeze, .freeform)
        // 使えない iPad では、システムの設定と同じ動き。
        XCTAssertEqual(PencilSqueezeRouter.routeSqueeze(phase: .ended, system: .switchEraser, setting: .freeform, state: .init()),
                       .selectEraser)
    }
}
