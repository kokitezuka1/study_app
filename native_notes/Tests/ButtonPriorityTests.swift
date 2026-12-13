import UIKit
import XCTest
@testable import PrintNoteNotes

/// ボタンの並べ方の決まり（docs/DESIGN-RULES.md）。編集画面の真ん中のまとまり・つなぐ先の名前と記号。
@MainActor
final class ButtonPriorityTests: XCTestCase {
    // MARK: 働き

    func testStudyToolsAreMarkerRevealAndQuestion() {
        let study = EditorToolbarItemID.allCases.filter { $0.role == .study }
        XCTAssertEqual(study, [.marker, .reveal, .question])
        for item in [EditorToolbarItemID.pens, .eraser, .lasso, .text, .ruler, .image, .shape, .laser, .select] {
            XCTAssertEqual(item.role, .write, "\(item)")
        }
    }

    // MARK: 真ん中のまとまり

    func testStandardBarSplitsWritingAndStudyTools() {
        // 書く道具 ／ 覚える道具。並びは標準のまま（保存した並びを書き換えない）。
        XCTAssertEqual(EditorToolbarLayout.standard.items, [.pens, .eraser, .lasso, .text, .marker, .reveal])
        XCTAssertEqual(EditorToolbarLayout.groups(of: EditorToolbarLayout.standard.items),
                       [[.pens, .eraser, .lasso, .text], [.marker, .reveal]])
    }

    func testGroupsKeepTheCustomOrder() {
        // 覚える道具を前に置いた時は、その順のまま2つに分ける。
        XCTAssertEqual(EditorToolbarLayout.groups(of: [.marker, .reveal, .pens, .eraser]),
                       [[.marker, .reveal], [.pens, .eraser]])
        // 書く道具だけ・覚える道具だけなら1つ。
        XCTAssertEqual(EditorToolbarLayout.groups(of: [.pens, .ruler, .shape]), [[.pens, .ruler, .shape]])
        XCTAssertEqual(EditorToolbarLayout.groups(of: [.question]), [[.question]])
        XCTAssertEqual(EditorToolbarLayout.groups(of: []), [])
    }

    func testMixedOrderStaysOneGroup() {
        // 混ぜて並べた（3つ以上に分かれる）時は、まとまりを増やさず1つにする。
        let mixed: [EditorToolbarItemID] = [.pens, .marker, .eraser, .reveal]
        XCTAssertEqual(EditorToolbarLayout.groups(of: mixed), [mixed])
    }

    func testGroupsNeverDropOrDuplicateItems() {
        let layouts: [[EditorToolbarItemID]] = [
            EditorToolbarLayout.standard.items,
            [.select, .question, .laser],
            [.text, .text],
            EditorToolbarItemID.allCases,
        ]
        for items in layouts {
            XCTAssertEqual(EditorToolbarLayout.groups(of: items).flatMap { $0 }, items)
            XCTAssertLessThanOrEqual(EditorToolbarLayout.groups(of: items).count, 2)
        }
    }

    // MARK: つなぐ先

    func testConnectionsEntryNamesMatchTheSettingsRow() {
        // AI の長押しの「AIの設定」は、開く画面に合わせて「つなぐ先」。記号も設定の行と同じ。
        XCTAssertEqual(ConnectionsEntry.menuTitle, "つなぐ先")
        XCTAssertEqual(ConnectionsEntry.symbolName, "server.rack")
        XCTAssertNotNil(UIImage(systemName: ConnectionsEntry.symbolName))
    }
}
