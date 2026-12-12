import Foundation
import XCTest

/// 一覧の「読み込む」（UI テストでは起動引数 -UITestImportPaths で、ファイル選択を飛ばして読む）。
/// 読んだノートが一覧に1行出て、開けることを確かめる。
final class ImportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testImportedFlutterNoteAppearsInTheList() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/flutter_note_sample.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.path), "見本の JSON が無い: \(fixture.path)")

        let app = XCUIApplication()
        app.launchArguments = ["-UITestTempStore", "-UITestImportPaths", fixture.path]
        app.launch()

        let row = app.cells.containing(.staticText, identifier: "英語 長文 (Flutter)").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "読み込んだノートが一覧に出ていない")
        XCTAssertEqual(app.cells.matching(identifier: "noteRow").count, 1, "行は1つだけのはず")
        XCTAssertTrue(app.buttons["newNoteButton"].exists, "新規（長押しで読み込む）ボタンが無い")
    }
}
