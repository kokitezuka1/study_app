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

    func testSearchAlsoMatchesSubjectAndFolderLikeTheOriginalApp() {
        var english = note("長文 1")
        english.subject = "英語"
        var chemistry = note("プリント")
        chemistry.group = "理科/化学"
        let notes = [english, chemistry, note("ほか")]
        XCTAssertEqual(NotesListViewController.filter(notes, by: "英語").map(\.title), ["長文 1"])
        XCTAssertEqual(NotesListViewController.filter(notes, by: "化学").map(\.title), ["プリント"])
        XCTAssertEqual(NotesListViewController.filter(notes, by: "理科").map(\.title), ["プリント"])
        XCTAssertTrue(NotesListViewController.filter(notes, by: "数学").isEmpty)
    }

    // MARK: ホームのボタンの並び（今のアプリと同じ）

    func testTopBarMatchesTheOriginalLibraryBar() {
        // 並べ替え・選択・新しいフォルダ・その他 ｜ 新規ノート（いちばん右）。
        XCTAssertEqual(NotesListViewController.topBarButtons(for: .all, compactWidth: false),
                       [.sort, .select, .newFolder, .more, .newNote])
        XCTAssertEqual(NotesListViewController.topBarButtons(for: .folder("数学"), compactWidth: false),
                       [.sort, .select, .newFolder, .more, .newNote])
        // 幅の狭い時は、新しいフォルダは新規の長押しの中だけ。
        XCTAssertEqual(NotesListViewController.topBarButtons(for: .all, compactWidth: true),
                       [.sort, .select, .more, .newNote])
        // フォルダを持てない場所には、新しいフォルダを出さない。
        XCTAssertEqual(NotesListViewController.topBarButtons(for: .favorites, compactWidth: false),
                       [.sort, .select, .more, .newNote])
        XCTAssertEqual(NotesListViewController.topBarButtons(for: .unfiled, compactWidth: false),
                       [.sort, .select, .more, .newNote])
        // ゴミ箱: 新規の代わりに「空にする」。
        XCTAssertEqual(NotesListViewController.topBarButtons(for: .trash, compactWidth: false),
                       [.select, .more, .emptyTrash])
        // 新規ノートはいつもいちばん右。
        for scope: LibraryScope in [.all, .favorites, .unfiled, .folder("a")] {
            for compact in [false, true] {
                XCTAssertEqual(NotesListViewController.topBarButtons(for: scope, compactWidth: compact).last, .newNote)
            }
        }
    }

    func testSidebarOrderMatchesTheOriginalSideMenu() {
        // 学習（今のアプリと同じ 今日の予定→秘書→問題→カード→受講予定表→今朝の音声、
        // その後に Swift だけの 今日の復習→苦手→エージェント）、次にライブラリ。
        XCTAssertEqual(
            LibrarySidebarViewController.studyItems(hasCards: true, hasAgenda: true, hasSecretary: true),
            [.agenda, .secretary, .assignments, .decks, .sapuri, .morningAudio, .todayReview, .weakPoints, .agent]
        )
        XCTAssertEqual(
            LibrarySidebarViewController.studyItems(hasCards: false, hasAgenda: false, hasSecretary: false),
            [.morningAudio, .todayReview, .agent]
        )
        XCTAssertEqual(
            LibrarySidebarViewController.libraryItems,
            [.scope(.all), .scope(.favorites), .scope(.unfiled), .scope(.trash)]
        )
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
