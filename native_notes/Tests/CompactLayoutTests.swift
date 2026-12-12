import UIKit
import XCTest
@testable import PrintNoteNotes

/// iPhone・Mac で動かすための決まり（Platform/CompactLayout.swift）。
final class CompactLayoutTests: XCTestCase {
    // MARK: 指で描く

    func testAutomaticDrawsWithFingerOnPhoneAndMacButNotOnPad() {
        XCTAssertTrue(FingerDrawingMode.automatic.allowsFinger(on: .phone))
        XCTAssertTrue(FingerDrawingMode.automatic.allowsFinger(on: .mac))
        // iPad は今までどおり Apple Pencil だけ。
        XCTAssertFalse(FingerDrawingMode.automatic.allowsFinger(on: .pad))
    }

    func testOnAndOffIgnoreDevice() {
        for kind in [DeviceKind.pad, .phone, .mac] {
            XCTAssertTrue(FingerDrawingMode.on.allowsFinger(on: kind))
            XCTAssertFalse(FingerDrawingMode.off.allowsFinger(on: kind))
        }
    }

    func testAutomaticLabelTellsCurrentState() {
        XCTAssertEqual(FingerDrawingMode.automatic.label(on: .phone), "自動（いまはオン）")
        XCTAssertEqual(FingerDrawingMode.automatic.label(on: .pad), "自動（いまは Apple Pencil だけ）")
        XCTAssertEqual(FingerDrawingSettings.title(on: .mac), "マウス・トラックパッドで描く")
        XCTAssertEqual(FingerDrawingSettings.title(on: .phone), "指で描く")
    }

    func testSettingRoundTripsAndDefaultsToAutomatic() throws {
        let suite = "CompactLayoutTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(FingerDrawingSettings.load(from: defaults), .automatic)
        FingerDrawingSettings.save(.off, to: defaults)
        XCTAssertEqual(FingerDrawingSettings.load(from: defaults), .off)
        defaults.set("知らない値", forKey: FingerDrawingSettings.key)
        XCTAssertEqual(FingerDrawingSettings.load(from: defaults), .automatic)
    }

    // MARK: スクロールの触れ方

    func testPencilOnlyScrollsWithOneFinger() {
        let plan = InkScrollPlan.make(fingerDraws: false, kind: .pad, testing: false)
        XCTAssertEqual(plan, InkScrollPlan(isScrollEnabled: true, panTouchTypes: [.direct], minimumTouches: 1))
    }

    func testFingerDrawingScrollsWithTwoFingersOnTouchDevices() {
        for kind in [DeviceKind.phone, .pad] {
            let plan = InkScrollPlan.make(fingerDraws: true, kind: kind, testing: false)
            XCTAssertEqual(plan.minimumTouches, 2, "\(kind)")
            XCTAssertEqual(plan.panTouchTypes, [.direct])
            XCTAssertTrue(plan.isScrollEnabled)
        }
    }

    func testMouseDrawingLeavesDragsToTheCanvasOnMac() {
        let plan = InkScrollPlan.make(fingerDraws: true, kind: .mac, testing: false)
        XCTAssertFalse(plan.panTouchTypes.contains(.direct))
        XCTAssertTrue(plan.isScrollEnabled)
    }

    func testUITestFingerInkStopsScrolling() {
        let plan = InkScrollPlan.make(fingerDraws: true, kind: .phone, testing: true)
        XCTAssertFalse(plan.isScrollEnabled)
    }

    // MARK: 狭い画面のツールバー

    func testPhoneWidthKeepsToolsAndFitsSomePens() {
        // 390pt（iPhone 16）: (390-32)/44 = 8 枠。道具5つの残り3本。
        XCTAssertEqual(EditorCompactToolbar.visiblePenCount(totalPens: 5, fixedTools: 5, width: 390), 3)
        // 375pt（iPhone SE）: (375-32)/44 = 7 枠 → 2本。
        XCTAssertEqual(EditorCompactToolbar.visiblePenCount(totalPens: 5, fixedTools: 5, width: 375), 2)
        // ペンが少なければ全部。
        XCTAssertEqual(EditorCompactToolbar.visiblePenCount(totalPens: 2, fixedTools: 5, width: 390), 2)
    }

    func testAtLeastOnePenEvenWhenVeryNarrow() {
        XCTAssertEqual(EditorCompactToolbar.visiblePenCount(totalPens: 4, fixedTools: 5, width: 200), 1)
        XCTAssertEqual(EditorCompactToolbar.visiblePenCount(totalPens: 0, fixedTools: 5, width: 390), 0)
        // 幅がまだ決まっていない（0）時は iPhone の幅として数える。
        XCTAssertEqual(EditorCompactToolbar.visiblePenCount(totalPens: 5, fixedTools: 5, width: 0), 2)
    }

    func testSpacedPutsSpacesBetweenAndAroundItems() {
        XCTAssertEqual(EditorCompactToolbar.spaced([1, 2, 3]) { 0 }, [0, 1, 0, 2, 0, 3, 0])
        XCTAssertEqual(EditorCompactToolbar.spaced([Int]()) { 0 }, [])
    }

    // MARK: 本棚の2列をたたむ・広げる

    private final class Screen {
        let name: String
        init(_ name: String) { self.name = name }
    }

    func testCollapseMovesStackOnlyWhenANoteIsOpen() {
        let list = Screen("list")
        let editor = Screen("editor")
        let moved = SplitStackTransfer.stackToCollapse(secondary: [list, editor]) { $0.name == "editor" }
        XCTAssertEqual(moved?.map(\.name), ["list", "editor"])
        XCTAssertNil(SplitStackTransfer.stackToCollapse(secondary: [list]) { $0.name == "editor" })
    }

    func testExpandMovesScreensAboveSidebar() {
        let sidebar = Screen("sidebar")
        let list = Screen("list")
        let editor = Screen("editor")
        let moved = SplitStackTransfer.stackToExpand(
            compact: [sidebar, list, editor], root: sidebar,
            isEditor: { $0.name == "editor" }, isList: { $0.name == "list" },
            makeList: { Screen("new list") }
        )
        XCTAssertEqual(moved?.map(\.name), ["list", "editor"])
    }

    func testExpandAddsListUnderEditorOpenedWithoutList() {
        let sidebar = Screen("sidebar")
        let editor = Screen("editor")
        let moved = SplitStackTransfer.stackToExpand(
            compact: [sidebar, editor], root: sidebar,
            isEditor: { $0.name == "editor" }, isList: { $0.name == "list" },
            makeList: { Screen("new list") }
        )
        XCTAssertEqual(moved?.map(\.name), ["new list", "editor"])
    }

    func testExpandKeepsRightColumnWhenNoNoteIsOpen() {
        let sidebar = Screen("sidebar")
        let moved = SplitStackTransfer.stackToExpand(
            compact: [sidebar, Screen("list")], root: sidebar,
            isEditor: { $0.name == "editor" }, isList: { $0.name == "list" },
            makeList: { Screen("new list") }
        )
        XCTAssertNil(moved)
    }
}
