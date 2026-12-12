import XCTest

/// シミュレーターで起動して、ノートを作り、線を数本書いて、元に戻す／消しゴムを試す。
/// UI テストでは Pencil が使えないので、`-uiTesting` で起動して指でも書けるようにしている
/// (そのときスクロールは2本指)。
final class NativeNotesUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testCreateNoteAndDraw() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-uiTesting"]
    app.launch()

    // 新しいノートを作ると、そのままノートの画面が開く。
    app.navigationBars.buttons["newNoteButton"].tap()
    let page = app.otherElements["page-0"]
    XCTAssertTrue(page.waitForExistence(timeout: 5))

    // 線を3本書く。
    draw(on: page, from: (0.15, 0.10), to: (0.85, 0.12))
    draw(on: page, from: (0.15, 0.20), to: (0.70, 0.30))
    draw(on: page, from: (0.20, 0.35), to: (0.80, 0.35))

    let undo = app.navigationBars.buttons["undoButton"]
    XCTAssertTrue(undo.isEnabled)
    undo.tap()
    XCTAssertTrue(app.navigationBars.buttons["redoButton"].isEnabled)
    app.navigationBars.buttons["redoButton"].tap()

    // 消しゴムで2本目をなぞる。
    app.navigationBars.buttons["eraserButton"].tap()
    draw(on: page, from: (0.40, 0.18), to: (0.45, 0.32))
    // ペン2(万年筆)と蛍光ペンでも書く。
    app.navigationBars.buttons["pen2Button"].tap()
    draw(on: page, from: (0.15, 0.45), to: (0.85, 0.50))
    app.navigationBars.buttons["markerButton"].tap()
    draw(on: page, from: (0.15, 0.36), to: (0.80, 0.36))
    app.navigationBars.buttons["pen1Button"].tap()

    // ページを足す。
    app.buttons["addPageButton"].tap()
    XCTAssertTrue(app.otherElements["page-1"].waitForExistence(timeout: 5))

    saveScreenshot(app, name: "note-drawn")

    // 一覧へ戻ると、ノートが1冊ある。
    app.navigationBars.buttons["ノート試作"].tap()
    XCTAssertTrue(app.cells["note-0"].waitForExistence(timeout: 5))
    saveScreenshot(app, name: "note-list")
  }

  @MainActor
  private func draw(on element: XCUIElement, from a: (Double, Double), to b: (Double, Double)) {
    let start = element.coordinate(withNormalizedOffset: CGVector(dx: a.0, dy: a.1))
    let end = element.coordinate(withNormalizedOffset: CGVector(dx: b.0, dy: b.1))
    start.press(forDuration: 0.05, thenDragTo: end)
  }

  /// テスト結果に添付し、native_notes/screenshots/ にも書き出す。
  @MainActor
  private func saveScreenshot(_ app: XCUIApplication, name: String) {
    let shot = app.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let dir = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? shot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
  }
}
