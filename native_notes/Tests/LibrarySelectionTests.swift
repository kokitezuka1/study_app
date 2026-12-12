import XCTest
@testable import PrintNoteNotes

/// 本棚の「選択」（フォルダとノートをまとめて）・新しいノートの用紙・この端末だけに保存。
@MainActor
final class LibrarySelectionTests: XCTestCase {
    private func note(_ id: String, group: String = "") -> StudyDocument {
        var doc = StudyDocument.blank(title: id, now: Date(timeIntervalSince1970: 0), id: id)
        doc.group = group
        return doc
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("selection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeLibrary() throws -> LibraryController {
        let store = try DocumentStore(directory: try temporaryDirectory())
        let library = LibraryController(store: store)
        library.undoManager.groupsByEvent = false
        return library
    }

    private func step(_ library: LibraryController, _ body: () -> Void) {
        library.undoManager.beginUndoGrouping()
        body()
        library.undoManager.endUndoGrouping()
    }

    // MARK: 選んだもの

    func testTitleCountsNotesFoldersAndBoth() {
        XCTAssertEqual(LibrarySelection().title, "選択")
        XCTAssertEqual(LibrarySelection(notes: ["a", "b"]).title, "2冊を選択")
        XCTAssertEqual(LibrarySelection(folders: ["英語"]).title, "1個のフォルダを選択")
        XCTAssertEqual(LibrarySelection(folders: ["英語"], notes: ["a", "b"]).title, "3項目を選択")
        XCTAssertTrue(LibrarySelection().isEmpty)
        XCTAssertEqual(LibrarySelection(folders: ["x"], notes: ["a"]).count, 2)
    }

    func testNormalizedDropsThingsInsideSelectedFolders() {
        let groups = ["n1": "英語/単語", "n2": "数学", "n3": "", "n4": "英語"]
        let picked = LibrarySelection(folders: ["英語/単語", "英語", "英語2", "英語"], notes: ["n1", "n2", "n3", "n4", "n2"])
            .normalized { groups[$0] }
        XCTAssertEqual(picked.folders, ["英語", "英語2"], "中のフォルダと重なりは外し、名前が似ているだけのフォルダは残す")
        XCTAssertEqual(picked.notes, ["n2", "n3"])
    }

    // MARK: まとめて移す・消す

    func testMoveItemsMovesFoldersWithTheirNotesAndLooseNotes() throws {
        let tree = FolderTree(folders: ["英語": 0, "英語/単語": 0, "国語": 0, "まとめ": 0, "まとめ/英語": 0])
        let docs = [note("a", group: "英語/単語"), note("b", group: "国語"), note("c"), note("d", group: "まとめ")]
        let selection = LibrarySelection(folders: ["英語", "国語"], notes: ["c", "d"])
        let change = try XCTUnwrap(LibraryOperations.moveItems(selection, into: "まとめ", tree: tree, documents: docs))
        // 行き先に同じ名前があれば「名前 2」。
        XCTAssertEqual(change.groups["a"], "まとめ/英語 2/単語")
        XCTAssertEqual(change.groups["b"], "まとめ/国語")
        XCTAssertEqual(change.groups["c"], "まとめ")
        XCTAssertNil(change.groups["d"], "もうそこにあるノートは書かない")
        XCTAssertNotNil(change.tree.folders["まとめ/英語 2/単語"])
        XCTAssertNil(change.tree.folders["英語"])
        XCTAssertNotNil(change.tree.folders["まとめ/英語"], "もとからあったフォルダはそのまま")
    }

    func testMoveItemsSkipsAFolderIntoItselfAndReturnsNilWhenNothingMoves() throws {
        let tree = FolderTree(folders: ["a": 0, "b": 0])
        let docs = [note("x", group: "a")]
        // a を a の中へは移せない。ノート x はもう a にある。
        XCTAssertNil(LibraryOperations.moveItems(LibrarySelection(folders: ["a"], notes: ["x"]), into: "a", tree: tree, documents: docs))
        let change = try XCTUnwrap(LibraryOperations.moveItems(LibrarySelection(folders: ["a", "b"]), into: "a", tree: tree, documents: docs))
        XCTAssertNotNil(change.tree.folders["a/b"])
        XCTAssertNotNil(change.tree.folders["a"])
        XCTAssertTrue(change.groups.isEmpty)
    }

    func testDeleteFoldersSpillsEverythingToTheNearestUnselectedParent() {
        let tree = FolderTree(folders: ["理科": 0, "理科/化学": 0, "理科/化学/有機": 0, "理科/物理": 0], favorites: ["理科/化学"])
        let docs = [note("a", group: "理科/化学/有機"), note("b", group: "理科/化学"), note("c", group: "理科/物理"), note("d", group: "理科")]
        let change = LibraryOperations.deleteFolders(["理科", "理科/化学"], tree: tree, documents: docs)
        XCTAssertEqual(change.groups["a"], "有機")
        XCTAssertEqual(change.groups["b"], "")
        XCTAssertEqual(change.groups["c"], "物理")
        XCTAssertEqual(change.groups["d"], "")
        XCTAssertEqual(change.path, "")
        XCTAssertNil(change.tree.folders["理科"])
        XCTAssertNil(change.tree.folders["理科/化学"])
        XCTAssertFalse(change.tree.favorites.contains("理科/化学"))
    }

    func testLibraryMovesAndDeletesASelectionInOneUndoStep() throws {
        let library = try makeLibrary()
        step(library) { _ = library.createFolder(parent: "", name: "英語") }
        step(library) { _ = library.createFolder(parent: "", name: "数学") }
        step(library) { _ = library.createFolder(parent: "", name: "まとめ") }
        let inside = try library.createNote(in: "英語")
        let loose = try library.createNote(in: "")

        step(library) { library.move(LibrarySelection(folders: ["英語", "数学"], notes: [loose.id]), to: "まとめ") }
        XCTAssertEqual(library.document(id: inside.id)?.group, "まとめ/英語")
        XCTAssertEqual(library.document(id: loose.id)?.group, "まとめ")
        XCTAssertTrue(library.folderExists("まとめ/数学"))
        library.undoManager.undo()
        XCTAssertEqual(library.document(id: inside.id)?.group, "英語")
        XCTAssertEqual(library.document(id: loose.id)?.group, "")
        XCTAssertTrue(library.folderExists("数学"))

        step(library) { library.deleteFolders(["英語", "数学"]) }
        XCTAssertEqual(library.document(id: inside.id)?.group, "")
        XCTAssertFalse(library.folderExists("数学"))
        library.undoManager.undo()
        XCTAssertEqual(library.document(id: inside.id)?.group, "英語")
        XCTAssertTrue(library.folderExists("数学"))

        step(library) { library.setFoldersFavorite(["英語", "数学"], true) }
        XCTAssertTrue(library.tree.isFavorite("英語"))
        XCTAssertTrue(library.tree.isFavorite("数学"))
        library.undoManager.undo()
        XCTAssertFalse(library.tree.isFavorite("英語"))
    }

    // MARK: 新しいノートの用紙

    func testNewNoteUsesTheTemplateOnTheFirstPage() {
        let template = PageTemplate(style: .grid, paper: .yellow, spacingMm: 5)
        let doc = LibraryOperations.newNote(title: "ノート", folder: "数学", template: template, imageKey: "grid.png")
        XCTAssertEqual(doc.group, "数学")
        XCTAssertEqual(doc.pages.count, 1)
        XCTAssertEqual(doc.pages[0].imageKey, "grid.png")
        XCTAssertEqual(doc.pages[0].templateStyle, .grid)
        XCTAssertNil(doc.pages[0].originalImageKey, "白紙から作るので、戻す先は残さない")

        let plain = LibraryOperations.newNote(title: "ノート", folder: "", template: PageTemplate(), imageKey: nil)
        XCTAssertEqual(plain.pages[0].imageKey, "")
        XCTAssertNil(plain.pages[0].templateStyle)
    }

    func testCreateNoteWritesTheTemplateToDisk() throws {
        let library = try makeLibrary()
        let doc = try library.createNote(in: "", template: PageTemplate(style: .dotGrid), imageKey: "dots.png")
        let loaded = try library.store.load(id: doc.id)
        XCTAssertEqual(loaded.pages.first?.imageKey, "dots.png")
        XCTAssertEqual(loaded.pages.first?.templateStyle, .dotGrid)
    }

    func testNewNotePaperIsRememberedSeparatelyFromAddPage() throws {
        let name = "LibrarySelectionTests.paper"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(PageTemplate.loadNewNote(defaults), PageTemplate())

        PageTemplate(style: .horizontalLines, paper: .white, spacingMm: 12).saveAsNewNote(defaults)
        PageTemplate(style: .grid).save(defaults)
        XCTAssertEqual(PageTemplate.loadNewNote(defaults).style, .horizontalLines)
        XCTAssertEqual(PageTemplate.loadNewNote(defaults).spacingMm, 12)
        XCTAssertEqual(PageTemplate.load(defaults).style, .grid, "ページを追加の用紙は別に覚える")
    }

    func testTemplateSummary() {
        XCTAssertEqual(PageTemplate().summary, "白紙・白")
        XCTAssertEqual(PageTemplate(style: .grid, paper: .yellow, spacingMm: 8).summary, "方眼・黄・8mm")
        XCTAssertEqual(PageTemplate(style: .dotGrid, paper: .dark, spacingMm: 6.5).summary, "ドット方眼・黒・6.5mm")
    }

    // MARK: この端末だけに保存

    func testSetSyncWritesTheFlagAndTouchesTheUpdatedTime() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("n.json")
        let json = #"{"id":"n","title":"t","subject":"","group":"英語","sync":true,"created":"2026-01-01T00:00:00.000","updated":"2026-01-02T00:00:00.000","pages":[],"chat":[{"q":"x"}]}"#
        try Data(json.utf8).write(to: url)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try LibraryFileEditor.setSync(false, now: now, at: url)
        let doc = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: url))
        XCTAssertFalse(doc.syncEnabled)
        XCTAssertTrue(doc.isLocalOnly)
        XCTAssertEqual(doc.group, "英語")
        XCTAssertNotNil(doc.extra["chat"], "知らない項目は残す")
        XCTAssertEqual(NoteJSON.formatUTC(doc.updatedAt), NoteJSON.formatUTC(now))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(raw["sync"] as? Bool, false, "今のアプリと同じ `sync: false`")
    }

    func testLibraryTogglesLocalOnly() throws {
        let library = try makeLibrary()
        let doc = try library.createNote(in: "")
        XCTAssertFalse(library.document(id: doc.id)?.isLocalOnly ?? true)
        library.setSyncEnabled(noteIDs: [doc.id], false)
        XCTAssertTrue(library.document(id: doc.id)?.isLocalOnly ?? false)
        XCTAssertFalse(try library.store.load(id: doc.id).syncEnabled)
        library.setSyncEnabled(noteIDs: [doc.id], true)
        XCTAssertFalse(library.document(id: doc.id)?.isLocalOnly ?? true)
    }
}
