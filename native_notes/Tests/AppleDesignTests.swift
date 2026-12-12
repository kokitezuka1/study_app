import UIKit
import XCTest
@testable import PrintNoteNotes

/// Apple らしい見た目にした部分（一覧の検索・1ページ目の絵・ツールバーの色・題名の変更）。
@MainActor
final class AppleDesignTests: XCTestCase {
    private func note(_ title: String) -> StudyDocument {
        StudyDocument.blank(title: title)
    }

    // MARK: 一覧の検索

    func testSearchFiltersByTitleIgnoringCaseAndWidth() {
        let notes = [note("英語 長文"), note("Math 微分"), note("ｶﾀｶﾅ ノート")]
        XCTAssertEqual(NotesListViewController.filter(notes, by: "").count, 3)
        XCTAssertEqual(NotesListViewController.filter(notes, by: "  ").count, 3)
        XCTAssertEqual(NotesListViewController.filter(notes, by: "長文").map(\.title), ["英語 長文"])
        XCTAssertEqual(NotesListViewController.filter(notes, by: "math").map(\.title), ["Math 微分"])
        XCTAssertEqual(NotesListViewController.filter(notes, by: "カタカナ").map(\.title), ["ｶﾀｶﾅ ノート"])
        XCTAssertTrue(NotesListViewController.filter(notes, by: "化学").isEmpty)
    }

    // MARK: 1ページ目の絵

    func testThumbnailKeepsThePageAspectAndDrawsInk() throws {
        var page = StudyPage.blank()
        page.strokes = [Stroke(
            id: NoteID.make(), color: 0xFF000000, width: 30, isMarker: false,
            points: [CGPoint(x: 100, y: 100), CGPoint(x: 1100, y: 1600)], pressures: [1, 1]
        )]
        let directory = FileManager.default.temporaryDirectory
        let image = try XCTUnwrap(NoteThumbnailRenderer.draw(page: page, background: nil, imageDirectory: directory))
        XCTAssertEqual(image.size.width, NoteThumbnailRenderer.pixelWidth, accuracy: 0.5)
        XCTAssertEqual(image.size.height, (NoteThumbnailRenderer.pixelWidth * page.imageHeight / page.imageWidth).rounded(), accuracy: 0.5)
    }

    func testThumbnailIsNotMadeForAnEmptyPageSize() {
        var page = StudyPage.blank()
        page.imageWidth = 0
        XCTAssertNil(NoteThumbnailRenderer.draw(page: page, background: nil, imageDirectory: FileManager.default.temporaryDirectory))
    }

    // MARK: ツールバーの色

    func testDarkInkUsesTheLabelColorSoItShowsInDarkMode() {
        XCTAssertEqual(NoteEditorViewController.toolbarTint(forInk: 0xFF000000), .label)
        XCTAssertNotEqual(NoteEditorViewController.toolbarTint(forInk: 0xFFE53935), .label)
        XCTAssertNotEqual(NoteEditorViewController.toolbarTint(forInk: 0xFF1E63D6), .label)
    }

    // MARK: 題名の変更

    func testRenamingFromTheTitleMenuUpdatesTheNote() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try DocumentStore(directory: directory)
        let document = try store.create(title: "無題のノート")
        let editor = NoteEditorViewController(store: store, document: document)
        editor.loadViewIfNeeded()

        editor.navigationItem(editor.navigationItem, didEndRenamingWith: "  英単語  ")
        XCTAssertEqual(editor.document.title, "英単語")
        XCTAssertEqual(editor.title, "英単語")

        // 空にした時は前の名前のまま。
        editor.navigationItem(editor.navigationItem, didEndRenamingWith: "   ")
        XCTAssertEqual(editor.document.title, "英単語")

        store.flushAndWait()
        XCTAssertEqual(try store.load(id: document.id).title, "英単語")
    }

    func testEditorPutsToolsInTheNavigationBar() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        guard let store = try? DocumentStore(directory: directory), let document = try? store.create(title: "t") else {
            return XCTFail("ノートを作れない")
        }
        let editor = NoteEditorViewController(store: store, document: document)
        editor.loadViewIfNeeded()
        XCTAssertEqual(editor.navigationItem.style, .editor)
        let ids = editor.navigationItem.centerItemGroups.flatMap(\.barButtonItems).compactMap(\.accessibilityIdentifier)
        XCTAssertEqual(ids, ["pen1", "pen2", "eraser", "lasso", "text", "marker", "markerReveal", "insert"])
        // 右は4つだけ（録音していない時）: 検索・ページ・AI・その他。
        let trailing = editor.navigationItem.trailingItemGroups.flatMap(\.barButtonItems).compactMap(\.accessibilityIdentifier)
        XCTAssertEqual(trailing, ["noteSearch", "pageList", "ai", "editorMore"])
        let leading = editor.navigationItem.leadingItemGroups.flatMap(\.barButtonItems).compactMap(\.accessibilityIdentifier)
        XCTAssertEqual(leading, ["undo", "redo"])
        XCTAssertNotNil(editor.navigationItem.renameDelegate)
        // 選んでいる道具（最初はペン1）だけが選択の状態。
        let pen1 = editor.navigationItem.centerItemGroups.flatMap(\.barButtonItems).first { $0.accessibilityIdentifier == "pen1" }
        XCTAssertEqual(pen1?.isSelected, true)
    }
}
