import UIKit
import XCTest
@testable import PrintNoteNotes

final class EnglishCorrectionTests: XCTestCase {
    func testDiffKeepsWordsInOrder() {
        let text = EnglishCorrection.diffText(original: "He go to school", corrected: "He goes to school",
                                              font: .systemFont(ofSize: 15)).string
        XCTAssertEqual(text, "He goes go to school")
    }

    func testParse() {
        let raw = #"ok {"items":[{"no":"1","original":"I am agree.","corrected":"I agree.","reason":"agree は動詞"}]}"#
        let items = EnglishCorrection.parse(raw)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.corrected, "I agree.")
    }

    func testAppliesToEnglish() {
        XCTAssertTrue(EnglishCorrection.applies(subject: "英語"))
        XCTAssertTrue(EnglishCorrection.applies(subject: "英語表現"))
        XCTAssertFalse(EnglishCorrection.applies(subject: "化学基礎"))
    }
}

final class FoldingStickyTests: XCTestCase {
    func testFoldShrinksToHeader() {
        var note = TextNote.foldingSticky(rect: CGRect(x: 0, y: 0, width: 300, height: 10), title: "質問",
                                          text: "長い答え\n2行目\n3行目", fontSize: 20, folded: false)
        let open = note.rect.height
        note.setFolded(true)
        XCTAssertTrue(note.isFolded)
        XCTAssertLessThan(note.rect.height, open)
        XCTAssertEqual(Double(note.rect.height), FoldingStickyGeometry.headerHeight(note), accuracy: 0.01)
        XCTAssertEqual(note.foldHeaderText, "▸ 質問")
    }
}
