import XCTest

/// 暗記マーカー（段2c）のシミュレーターでの確かめ。
///
/// 注意: シミュレーターは Apple Pencil を出せないので、起動引数 -UITestFingerInk で指のなぞりを
/// 暗記マーカーの帯として扱う（DEBUG ビルドだけ。このときスクロールは止める）。
/// 実機のペンシルの書き味は実機で別に確かめる。
final class MarkerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// なぞると、線は増えず、隠れた帯ができる。帯をタップすると、その帯だけ見える。もう一度で隠れる。
    func testStrokeMakesHiddenBandAndTapRevealsOnlyThatBand() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        app.buttons["marker"].tap()
        drawLine(in: app, on: page, from: (0.20, 0.30), to: (0.80, 0.31))
        drawLine(in: app, on: page, from: (0.20, 0.60), to: (0.80, 0.61))

        XCTAssertEqual(page.value as? String, "0", "暗記マーカーのなぞりで線が増えた")
        let bands = markerBands(in: app)
        XCTAssertEqual(bands.count, 2, "帯が2つできていない")
        XCTAssertTrue(bands.allSatisfy { ($0.value as? String) == "隠れている" }, "作ったばかりの帯は隠れていない")
        attachScreenshot(app, name: "marker-hidden-two-bands")

        let first = markerBands(in: app)[0]
        first.tap()
        Thread.sleep(forTimeInterval: 0.5)
        let after = markerBands(in: app)
        XCTAssertEqual(after[0].value as? String, "見えている", "タップした帯が見えていない")
        XCTAssertEqual(after[1].value as? String, "隠れている", "タップしていない帯まで見えた")
        attachScreenshot(app, name: "marker-tap-reveals-one")

        markerBands(in: app)[0].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(markerBands(in: app)[0].value as? String, "隠れている", "もう一度タップで隠れていない")
    }

    /// 見せる・隠すのボタンは、今見えているページの付箋を全部切り替える。
    func testRevealButtonTogglesAllStickersOnThePage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        app.buttons["marker"].tap()
        drawLine(in: app, on: page, from: (0.20, 0.30), to: (0.80, 0.31))
        drawLine(in: app, on: page, from: (0.20, 0.60), to: (0.80, 0.61))

        let reveal = app.buttons["markerReveal"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 5), "見せる・隠すのボタンが無い")
        reveal.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(markerBands(in: app).allSatisfy { ($0.value as? String) == "見えている" }, "ボタンで全部見えていない")

        app.buttons["markerReveal"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(markerBands(in: app).allSatisfy { ($0.value as? String) == "隠れている" }, "ボタンで全部隠れていない")
    }

    /// 帯を作って元に戻すと、帯が消える。やり直すと戻る。
    func testUndoRemovesBandAndRedoBringsItBack() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        app.buttons["marker"].tap()
        drawLine(in: app, on: page, from: (0.20, 0.40), to: (0.80, 0.42))
        XCTAssertEqual(markerBands(in: app).count, 1)

        app.buttons["undo"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(markerBands(in: app).count, 0, "元に戻すで帯が消えていない")

        app.buttons["redo"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(markerBands(in: app).count, 1, "やり直すで帯が戻っていない")
    }

    /// 帯と線を描き、ピンチで約3倍に拡大する。拡大の前後で、帯はページの中の同じ場所・同じ割合のまま。線の本数は変わらない。
    func testPinchZoomKeepsBandAndInkInTheSameSpotOnThePage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestFingerInk"]
        app.launch()

        openNewNote(in: app)
        let page = pageElement(in: app)
        app.buttons["pen1"].tap()
        drawLine(in: app, on: page, from: (0.15, 0.25), to: (0.85, 0.27))
        app.buttons["marker"].tap()
        drawLine(in: app, on: page, from: (0.15, 0.60), to: (0.85, 0.62))
        XCTAssertEqual(page.value as? String, "1")
        XCTAssertEqual(markerBands(in: app).count, 1)

        let bandBefore = relative(markerBands(in: app)[0].frame, in: page.frame)
        attachScreenshot(app, name: "marker-zoom-1x")

        page.pinch(withScale: 3, velocity: 3)
        Thread.sleep(forTimeInterval: 2.0)
        XCTAssertEqual(page.value as? String, "1", "拡大で線の本数が変わった")
        XCTAssertEqual(markerBands(in: app).count, 1, "拡大で帯の数が変わった")
        let bandAfter = relative(markerBands(in: app)[0].frame, in: page.frame)
        XCTAssertEqual(bandAfter.minX, bandBefore.minX, accuracy: 0.01, "拡大で帯の位置がずれた")
        XCTAssertEqual(bandAfter.minY, bandBefore.minY, accuracy: 0.01)
        XCTAssertEqual(bandAfter.width, bandBefore.width, accuracy: 0.01)
        XCTAssertEqual(bandAfter.height, bandBefore.height, accuracy: 0.01)
        attachScreenshot(app, name: "marker-zoom-3x")
    }

    // MARK: 補助

    private func markerBands(in app: XCUIApplication) -> [XCUIElement] {
        let all = app.descendants(matching: .any).matching(identifier: "markerBand").allElementsBoundByIndex
        return all.sorted { $0.frame.minY < $1.frame.minY }
    }

    private func relative(_ frame: CGRect, in outer: CGRect) -> CGRect {
        CGRect(
            x: (frame.minX - outer.minX) / outer.width,
            y: (frame.minY - outer.minY) / outer.height,
            width: frame.width / outer.width,
            height: frame.height / outer.height
        )
    }

    private func openNewNote(in app: XCUIApplication) {
        let newNote = app.buttons["newNoteButton"]
        XCTAssertTrue(newNote.waitForExistence(timeout: 15), "一覧の「+」ボタンが出ない")
        newNote.tap()
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// 描く面の中の正規化した座標で、指（テストではペンの代わり）の線を1本引く。
    private func drawLine(in app: XCUIApplication, on page: XCUIElement, from: (Double, Double), to: (Double, Double)) {
        let frame = page.frame
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        func point(_ p: (Double, Double)) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: frame.minX + frame.width * CGFloat(p.0), dy: frame.minY + frame.height * CGFloat(p.1)))
        }
        point(from).press(forDuration: 0.05, thenDragTo: point(to))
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
