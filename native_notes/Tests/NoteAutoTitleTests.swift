import XCTest
@testable import PrintNoteNotes

final class NoteAutoTitleTests: XCTestCase {
    func testAutomaticTitles() {
        XCTAssertTrue(NoteAutoTitle.isAutomatic("ノート 12/20"))
        XCTAssertTrue(NoteAutoTitle.isAutomatic("ノート 1/5 (2)"))
        XCTAssertTrue(NoteAutoTitle.isAutomatic("フリーボード 12/3"))
        XCTAssertTrue(NoteAutoTitle.isAutomatic(""))
        XCTAssertFalse(NoteAutoTitle.isAutomatic("化学基礎 酸化還元"))
        XCTAssertFalse(NoteAutoTitle.isAutomatic("ノート 化学"))
    }

    func testClean() {
        XCTAssertEqual(NoteAutoTitle.clean("「化学基礎 酸化還元」\n説明"), "化学基礎 酸化還元")
        XCTAssertEqual(NoteAutoTitle.clean("題名：世界史 フランス革命"), "世界史 フランス革命")
        XCTAssertNil(NoteAutoTitle.clean("ノート 12/20"))
        XCTAssertNil(NoteAutoTitle.clean("  \n "))
    }
}
