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

    /// 1ページ目に線を描き、2ページ目を足して描き、元に戻すを2回。ページをまたいで描いた順に戻る。
    func testUndoCrossesPagesInOrder() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let first = pageElement(in: app)
        drawLine(in: app, on: first, from: (0.20, 0.20), to: (0.80, 0.22))
        XCTAssertEqual(first.value as? String, "1")

        // テストでは指のスクロールを止めているので、ピンチで縮小して下のボタンを画面に出す。
        first.pinch(withScale: 0.4, velocity: -1)
        Thread.sleep(forTimeInterval: 1.5)
        let addPage = app.buttons["addPageButton"]
        XCTAssertTrue(addPage.waitForExistence(timeout: 5))
        addPage.tap()
        Thread.sleep(forTimeInterval: 1.5)
        let pages = pageElements(in: app)
        XCTAssertEqual(pages.count, 2, "ページが2つになっていない")
        // 上のページ（先に描いたほう）と、下のページ（今足したほう）。
        let top = pages[0]
        let bottom = pages[1]
        drawLine(in: app, on: bottom, from: (0.20, 0.30), to: (0.80, 0.34))
        XCTAssertEqual(bottom.value as? String, "1")
        XCTAssertEqual(top.value as? String, "1", "2ページ目に描いても1ページ目は変わらない")

        let undo = app.buttons["undo"]
        undo.tap()
        XCTAssertEqual(bottom.value as? String, "0", "最後に描いた2ページ目の線が戻っていない")
        XCTAssertEqual(top.value as? String, "1")

        undo.tap()
        XCTAssertEqual(top.value as? String, "0", "1ページ目の線が戻っていない")
        XCTAssertFalse(undo.isEnabled, "戻せるものが無いのに元に戻すが押せる")

        app.buttons["redo"].tap()
        XCTAssertEqual(top.value as? String, "1", "やり直しで1ページ目の線が戻っていない")
    }

    /// 曲線を描いて撮る（線がなめらかに見えることを確かめる用）。
    /// XCUITest は一続きの曲線を出せないので、短い線を連ねて弧にする。
    func testCurvedStrokeScreenshot() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        let segments = 18
        for index in 0..<segments {
            let t0 = Double(index) / Double(segments)
            let t1 = Double(index + 1) / Double(segments)
            // 左上から右下へ膨らむ弧（ページの中の正規化した座標）。
            func arc(_ t: Double) -> (Double, Double) {
                (0.15 + 0.70 * t, 0.25 + 0.30 * sin(t * .pi / 2) + 0.20 * t)
            }
            drawLine(in: app, on: page, from: arc(t0), to: arc(t1))
        }
        XCTAssertEqual(page.value as? String, "\(segments)", "曲線の線が全部描けていない")
        attachScreenshot(app, name: "curve-smooth")
    }

    /// 線を2本描き、ピンチで約3倍に拡大して止める。拡大前と拡大後を撮る（線の縁がぼやけないことを見る用）。
    /// 拡大しても線は消えず、本数も変わらない。
    func testPinchZoomKeepsStrokesAndSavesScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        drawLine(in: app, on: page, from: (0.15, 0.25), to: (0.85, 0.30))
        drawLine(in: app, on: page, from: (0.20, 0.45), to: (0.80, 0.60))
        XCTAssertEqual(page.value as? String, "2")
        attachScreenshot(app, name: "zoom-1x")

        page.pinch(withScale: 3, velocity: 3)
        Thread.sleep(forTimeInterval: 2.0)
        XCTAssertEqual(page.value as? String, "2", "拡大で線の本数が変わった")
        attachScreenshot(app, name: "zoom-3x")
    }

    /// 投げ縄と定規のボタンで道具を切り替えても、線は増えず・消えない（投げ縄は囲んだ線だけを選ぶ）。
    /// 定規を入れた状態でも、ペンで線が描ける。
    /// 注意: XCUITest は囲む（閉じた輪の）ドラッグを作れないので、囲んで動かす操作は実機・手作業で確かめる。
    func testLassoAndRulerButtonsSwitchToolsWithoutDrawingOrDeleting() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        drawLine(in: app, on: page, from: (0.20, 0.20), to: (0.80, 0.22))
        XCTAssertEqual(page.value as? String, "1")

        let lasso = app.buttons["lasso"]
        XCTAssertTrue(lasso.waitForExistence(timeout: 5), "投げ縄ボタンが無い")
        lasso.tap()
        // 投げ縄の道具で指を引いても、線は描かれず消えもしない。
        drawLine(in: app, on: page, from: (0.20, 0.60), to: (0.80, 0.65))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(page.value as? String, "1", "投げ縄のときに線が増えた、または消えた")

        // 定規は「＋」の中。
        let insert = app.buttons["insert"]
        XCTAssertTrue(insert.exists, "「＋」ボタンが無い")
        insert.tap()
        let rulerOn = app.buttons["定規"]
        XCTAssertTrue(rulerOn.waitForExistence(timeout: 5), "「＋」の中に定規が無い")
        rulerOn.tap()

        app.buttons["pen1"].tap()
        drawLine(in: app, on: page, from: (0.20, 0.40), to: (0.80, 0.42))
        XCTAssertEqual(page.value as? String, "2", "定規を入れた状態でペンの線が描けない")

        insert.tap()
        let rulerOff = app.buttons["定規"]
        XCTAssertTrue(rulerOff.waitForExistence(timeout: 5), "「＋」の中に定規が無い")
        rulerOff.tap()
        attachScreenshot(app, name: "lasso-ruler")
    }

    // MARK: 補助

    private func openNewNote(in app: XCUIApplication) {
        let newNote = app.buttons["newNoteButton"]
        XCTAssertTrue(newNote.waitForExistence(timeout: 15), "一覧の「+」ボタンが出ない")
        newNote.tap()
        // 画面の切り替えアニメーションが終わってから操作する。
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// 描く面の中の正規化した座標で、指（テストではペン）の線を1本引く。
    private func drawLine(in app: XCUIApplication, on page: XCUIElement, from: (Double, Double), to: (Double, Double)) {
        let frame = page.frame
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        func point(_ p: (Double, Double)) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: frame.minX + frame.width * CGFloat(p.0), dy: frame.minY + frame.height * CGFloat(p.1)))
        }
        point(from).press(forDuration: 0.05, thenDragTo: point(to))
    }

    private func pageElements(in app: XCUIApplication) -> [XCUIElement] {
        let all = app.descendants(matching: .any).matching(identifier: "page").allElementsBoundByIndex
        // 上から下の順。
        return all.sorted { $0.frame.minY < $1.frame.minY }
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
