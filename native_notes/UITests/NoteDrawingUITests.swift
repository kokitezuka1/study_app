import Foundation
import XCTest

/// シミュレーターで流す UI テスト。
///
/// 注意: シミュレーターの XCUITest は Apple Pencil を出せないため、起動引数 -UITestFingerInk で
/// 指のドラッグをペンの線として扱う（DEBUG ビルドだけ。このときスクロールは止める）。
/// 実際のペンシルの書き味は実機で別に確かめる。
///
/// 右向きの長い横ドラッグが一覧へ戻るスワイプに取られる問題は、編集画面で戻るジェスチャーを
/// 止めて直した（testRightwardLongDragKeepsStrokeAndStaysInNote が確認する）。
final class NoteDrawingUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 新規作成 → 線を3本描く → 元に戻すで1本減る。
    func testCreateNoteDrawThreeStrokesAndUndoOne() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        XCTAssertEqual(page.value as? String, "0", "最初は線が0本")

        // 描く位置は、ページの枠（画面の pt）を基準にして、アプリの座標で指定する。
        let frame = page.frame
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        func point(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: frame.minX + frame.width * dx, dy: frame.minY + frame.height * dy))
        }
        let strokes: [(from: CGPoint, to: CGPoint)] = [
            (CGPoint(x: 0.80, y: 0.20), CGPoint(x: 0.20, y: 0.22)),
            (CGPoint(x: 0.80, y: 0.35), CGPoint(x: 0.20, y: 0.45)),
            (CGPoint(x: 0.70, y: 0.55), CGPoint(x: 0.30, y: 0.70)),
        ]
        for stroke in strokes {
            point(stroke.from.x, stroke.from.y).press(forDuration: 0.05, thenDragTo: point(stroke.to.x, stroke.to.y))
        }
        XCTAssertEqual(page.value as? String, "3", "線が3本になっていない")

        let undo = app.buttons["undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertEqual(page.value as? String, "2", "元に戻すで1本減っていない")

        attachScreenshot(app, name: "strokes-3-then-undo-1")
    }

    /// 左から右へ長く横に引いても、線が残り、一覧へ戻らない（戻るのは左上の戻るボタンだけ）。
    func testRightwardLongDragKeepsStrokeAndStaysInNote() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        let frame = page.frame
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        func point(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: frame.minX + frame.width * dx, dy: frame.minY + frame.height * dy))
        }
        // 左端に近いところから右へ長く引く（戻るスワイプと同じ向き）。
        point(0.02, 0.30).press(forDuration: 0.05, thenDragTo: point(0.90, 0.32))
        point(0.20, 0.50).press(forDuration: 0.05, thenDragTo: point(0.85, 0.55))
        Thread.sleep(forTimeInterval: 1.0)

        XCTAssertFalse(app.buttons["newNoteButton"].exists, "右向きのドラッグで一覧へ戻ってしまった")
        XCTAssertTrue(app.buttons["undo"].exists, "編集画面にいない")
        XCTAssertEqual(page.value as? String, "2", "右向きに引いた線が残っていない")
        attachScreenshot(app, name: "rightward-strokes")
    }

    // MARK: 補助

    private func openNewNote(in app: XCUIApplication) {
        let newNote = app.buttons["newNoteButton"]
        XCTAssertTrue(newNote.waitForExistence(timeout: 15), "一覧の「+」ボタンが出ない")
        newNote.tap()
        // 画面の切り替えアニメーションが終わってから操作する。
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func pageElement(in app: XCUIApplication) -> XCUIElement {
        let page = app.descendants(matching: .any).matching(identifier: "page").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 15), "ページの描く面が出ない")
        return page
    }

    /// 結果のスクリーンショットを、添付と、環境変数 SCREENSHOT_OUT_DIR のフォルダの両方に残す。
    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_OUT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("\(name).png")
            try? screenshot.pngRepresentation.write(to: url)
        }
    }
}
