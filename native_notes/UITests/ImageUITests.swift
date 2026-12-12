import XCTest

/// 画像（段2b）のシミュレーターでの確かめ。
///
/// 写真の選択画面は通さず、起動引数 -UITestStubImage（DEBUG のみ）でテスト用の画像（青地に赤）を貼る。
/// 動かす・大きさを変えるテストは、実機と同じ設定（指はスクロールと画像の操作、線はペンだけ）で流す。
/// 指で線を引くのは、拡大の確かめ（-UITestFingerInk）のテストだけ。
final class ImageUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 写真を貼ると、今見えているページに画像が出て、選ばれた状態になる。
    func testInsertedImageAppearsOnPageAndIsSelected() throws {
        let app = launchApp()
        openNewNote(in: app)
        insertStubImage(in: app)

        let image = imageElement(in: app)
        XCTAssertEqual(image.value as? String, "選択中", "貼った画像が選ばれていない")
        attachScreenshot(app, name: "image-inserted")
    }

    /// 選んだ画像を指でドラッグすると動く。元に戻すで元の場所に戻る。
    func testDragMovesSelectedImageAndUndoPutsItBack() throws {
        let app = launchApp()
        openNewNote(in: app)
        insertStubImage(in: app)
        let image = imageElement(in: app)
        let before = image.frame

        let center = CGPoint(x: before.midX, y: before.midY)
        drag(in: app, from: center, dx: 120, dy: 60)
        Thread.sleep(forTimeInterval: 0.8)
        let moved = imageElement(in: app).frame
        XCTAssertGreaterThan(moved.minX - before.minX, 60, "ドラッグで画像が動いていない")
        XCTAssertGreaterThan(moved.minY - before.minY, 30, "ドラッグで画像が動いていない")

        app.buttons["undo"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        let restored = imageElement(in: app).frame
        XCTAssertEqual(restored.minX, before.minX, accuracy: 2, "元に戻すで画像の位置が戻らない")
        XCTAssertEqual(restored.minY, before.minY, accuracy: 2)
        attachScreenshot(app, name: "image-moved-then-undo")
    }

    /// 選んだ画像の右下の角を引くと、縦横比を保ったまま大きくなる。
    func testDraggingCornerResizesKeepingAspect() throws {
        let app = launchApp()
        openNewNote(in: app)
        insertStubImage(in: app)
        let before = imageElement(in: app).frame

        drag(in: app, from: CGPoint(x: before.maxX - 3, y: before.maxY - 3), dx: 100, dy: 0)
        Thread.sleep(forTimeInterval: 0.8)
        let after = imageElement(in: app).frame
        XCTAssertGreaterThan(after.width, before.width + 50, "角をつかんで大きくできていない")
        XCTAssertEqual(after.height / after.width, before.height / before.width, accuracy: 0.05, "縦横比が変わった")
        attachScreenshot(app, name: "image-resized")
    }

    /// 画像と線を描き、ピンチで拡大する。拡大の前後で、画像のページの中の位置と大きさは同じ割合のまま
    /// （線も一緒に拡大されて、本数は変わらない）。
    func testPinchZoomKeepsImageAndInkInTheSameSpotOnThePage() throws {
        let app = launchApp(fingerInk: true)
        openNewNote(in: app)
        insertStubImage(in: app)
        let page = pageElement(in: app)
        drawLine(in: app, on: page, from: (0.15, 0.70), to: (0.85, 0.72))
        XCTAssertEqual(page.value as? String, "1")

        let imageBefore = imageElement(in: app).frame
        let pageBefore = page.frame
        let relativeBefore = relative(imageBefore, in: pageBefore)
        attachScreenshot(app, name: "image-zoom-1x")

        page.pinch(withScale: 2.5, velocity: 3)
        Thread.sleep(forTimeInterval: 2.0)
        XCTAssertEqual(page.value as? String, "1", "拡大で線の本数が変わった")

        let relativeAfter = relative(imageElement(in: app).frame, in: pageElement(in: app).frame)
        XCTAssertEqual(relativeAfter.minX, relativeBefore.minX, accuracy: 0.01, "拡大で画像の位置がずれた")
        XCTAssertEqual(relativeAfter.minY, relativeBefore.minY, accuracy: 0.01)
        XCTAssertEqual(relativeAfter.width, relativeBefore.width, accuracy: 0.01)
        XCTAssertEqual(relativeAfter.height, relativeBefore.height, accuracy: 0.01)
        attachScreenshot(app, name: "image-zoom-2.5x")
    }

    // MARK: 補助

    /// fingerInk: 指の線も描く（線を指で引くテストだけ）。false のときは実機と同じ（指ではスクロール・画像の操作、ペンで描く）。
    private func launchApp(fingerInk: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestStubImage"] + (fingerInk ? ["-UITestFingerInk"] : [])
        app.launch()
        return app
    }

    private func openNewNote(in app: XCUIApplication) {
        let newNote = app.buttons["newNoteButton"]
        XCTAssertTrue(newNote.waitForExistence(timeout: 15), "一覧の「+」ボタンが出ない")
        newNote.tap()
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// 画像ボタン →「写真」で、テスト用の画像を貼る。
    private func insertStubImage(in app: XCUIApplication) {
        let imageButton = app.buttons["image"]
        XCTAssertTrue(imageButton.waitForExistence(timeout: 5), "画像ボタンが無い")
        imageButton.tap()
        let photo = app.buttons["写真"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5), "「写真」の項目が出ない")
        photo.tap()
        XCTAssertTrue(imageElement(in: app).waitForExistence(timeout: 10), "画像が貼られていない")
        Thread.sleep(forTimeInterval: 1.0)
    }

    private func imageElement(in app: XCUIApplication) -> XCUIElement {
        let image = app.descendants(matching: .any).matching(identifier: "pageImage").firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10), "ページに画像が出ない")
        return image
    }

    private func pageElement(in app: XCUIApplication) -> XCUIElement {
        let page = app.descendants(matching: .any).matching(identifier: "page").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 15), "ページの描く面が出ない")
        return page
    }

    /// 画面の pt の位置から、指の動き（テストではペン扱い）で引く。
    private func drag(in app: XCUIApplication, from start: CGPoint, dx: CGFloat, dy: CGFloat) {
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let from = origin.withOffset(CGVector(dx: start.x, dy: start.y))
        let to = origin.withOffset(CGVector(dx: start.x + dx, dy: start.y + dy))
        from.press(forDuration: 0.05, thenDragTo: to)
    }

    private func drawLine(in app: XCUIApplication, on page: XCUIElement, from: (Double, Double), to: (Double, Double)) {
        let frame = page.frame
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        func point(_ p: (Double, Double)) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: frame.minX + frame.width * CGFloat(p.0), dy: frame.minY + frame.height * CGFloat(p.1)))
        }
        point(from).press(forDuration: 0.05, thenDragTo: point(to))
    }

    /// 枠（ページ）の中での、画像の位置と大きさ（0〜1）。
    private func relative(_ inner: CGRect, in outer: CGRect) -> CGRect {
        CGRect(
            x: (inner.minX - outer.minX) / outer.width,
            y: (inner.minY - outer.minY) / outer.height,
            width: inner.width / outer.width,
            height: inner.height / outer.height
        )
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
