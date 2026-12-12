import XCTest

/// ページ一覧（段3-1）のシミュレーターでの確かめ。
final class PageListUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 一覧の長押しメニューで後ろにページを足し、複製し、元に戻すで戻る。
    func testAddDuplicateAndUndoFromThePageList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore"]
        app.launch()

        let newNote = app.buttons["newNoteButton"]
        XCTAssertTrue(newNote.waitForExistence(timeout: 15), "一覧の「+」ボタンが出ない")
        newNote.tap()
        Thread.sleep(forTimeInterval: 1.5)

        let listButton = app.buttons["pageList"]
        XCTAssertTrue(listButton.waitForExistence(timeout: 5), "ページ一覧のボタンが無い")
        listButton.tap()
        let first = app.descendants(matching: .any)["pageThumb1"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), "1ページ目の絵が無い")

        first.press(forDuration: 1.0)
        let after = app.buttons["後ろにページを追加"]
        XCTAssertTrue(after.waitForExistence(timeout: 3), "長押しのメニューが出ない")
        after.tap()
        XCTAssertTrue(app.descendants(matching: .any)["pageThumb2"].waitForExistence(timeout: 3), "ページが増えていない")

        app.descendants(matching: .any)["pageThumb2"].press(forDuration: 1.0)
        let duplicate = app.buttons["複製"]
        XCTAssertTrue(duplicate.waitForExistence(timeout: 3), "複製が無い")
        duplicate.tap()
        XCTAssertTrue(app.descendants(matching: .any)["pageThumb3"].waitForExistence(timeout: 3), "複製されていない")
        attachScreenshot(app, name: "page-list-three-pages")

        // 1ページ目を開くと一覧が閉じ、編集画面の元に戻すで最後の操作（複製）が戻る。
        app.descendants(matching: .any)["pageThumb1"].tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(pages(in: app), 3)
        app.buttons["undo"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(pages(in: app), 2, "元に戻すでページの複製が戻らない")
        app.buttons["redo"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(pages(in: app), 3, "やり直すで複製が戻らない")
    }

    private func pages(in app: XCUIApplication) -> Int {
        app.descendants(matching: .any).matching(identifier: "page").count
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
