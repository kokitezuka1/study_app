import XCTest
@testable import PrintNoteNotes

/// フォルダと本棚（今のアプリの folder_store.dart・library_provider.dart と同じ決まり）。
@MainActor
final class LibraryTests: XCTestCase {
    private func note(_ title: String, group: String = "", subject: String = "", updated: TimeInterval = 0, created: TimeInterval = 0) -> StudyDocument {
        var doc = StudyDocument.blank(title: title, now: Date(timeIntervalSince1970: created))
        doc.group = group
        doc.subject = subject
        doc.updatedAt = Date(timeIntervalSince1970: updated)
        return doc
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: 道筋

    func testPathHelpers() {
        XCTAssertEqual(FolderTree.parentOf("英語/単語/ターゲット"), "英語/単語")
        XCTAssertEqual(FolderTree.parentOf("英語"), "")
        XCTAssertEqual(FolderTree.nameOf("英語/単語"), "単語")
        XCTAssertEqual(FolderTree.nameOf("英語"), "英語")
        XCTAssertEqual(FolderTree.join("", "英語"), "英語")
        XCTAssertEqual(FolderTree.join("英語", "単語"), "英語/単語")
        XCTAssertEqual(FolderTree.depth(""), 0)
        XCTAssertEqual(FolderTree.depth("英語"), 0)
        XCTAssertEqual(FolderTree.depth("英語/単語"), 1)
        XCTAssertEqual(FolderTree.ancestorsAndSelf("a/b/c"), ["a", "a/b", "a/b/c"])
        XCTAssertEqual(FolderTree.ancestorsAndSelf(""), [])
    }

    func testIsWithinDoesNotMatchSiblingsWithTheSamePrefix() {
        XCTAssertTrue(FolderTree.isWithin("英語", "英語"))
        XCTAssertTrue(FolderTree.isWithin("英語/単語", "英語"))
        XCTAssertFalse(FolderTree.isWithin("英語2", "英語"))
        XCTAssertFalse(FolderTree.isWithin("英語", "英語/単語"))
        XCTAssertTrue(FolderTree.isWithin("どこでも", ""))
    }

    func testCleanNameReplacesTheSeparatorAndTrims() {
        XCTAssertEqual(FolderTree.cleanName("  数学/微分 "), "数学・微分")
        XCTAssertEqual(FolderTree.cleanName("   "), "")
    }

    func testMovedAndUniquePath() {
        XCTAssertEqual(FolderTree.moved("a/b", from: "a", to: "x"), "x/b")
        XCTAssertEqual(FolderTree.moved("a", from: "a", to: "x/a"), "x/a")
        XCTAssertEqual(FolderTree.uniquePath("英語", in: []), "英語")
        XCTAssertEqual(FolderTree.uniquePath("英語", in: ["英語"]), "英語 2")
        XCTAssertEqual(FolderTree.uniquePath("英語", in: ["英語", "英語 2"]), "英語 3")
    }

    func testCanMoveRejectsSelfDescendantsAndTheCurrentParent() {
        XCTAssertFalse(FolderTree.canMove("a", into: "a"))
        XCTAssertFalse(FolderTree.canMove("a", into: "a/b"))
        XCTAssertFalse(FolderTree.canMove("a/b", into: "a"))
        XCTAssertFalse(FolderTree.canMove("a", into: ""))
        XCTAssertTrue(FolderTree.canMove("a/b", into: ""))
        XCTAssertTrue(FolderTree.canMove("a", into: "c"))
    }

    // MARK: フォルダの保存

    func testAllFoldersIncludesNoteGroupsAndTheirParents() {
        let tree = FolderTree(folders: ["空のフォルダ": 0])
        let all = tree.allFolders(groups: ["英語/単語/ターゲット", "", "数学"])
        XCTAssertEqual(all, ["空のフォルダ", "英語", "英語/単語", "英語/単語/ターゲット", "数学"])
    }

    func testChildrenAreSortedByNameLikeFiles() {
        let tree = FolderTree(folders: ["Unit 10": 0, "Unit 2": 0, "b": 0, "A": 0, "x/y": 0])
        XCTAssertEqual(tree.childrenOf("", groups: []), ["A", "b", "Unit 2", "Unit 10", "x"])
        XCTAssertEqual(tree.childrenOf("x", groups: []), ["x/y"])
    }

    func testCreateRenameAndRemove() {
        var tree = FolderTree()
        XCTAssertEqual(tree.create(parent: "", name: "英語"), "英語")
        XCTAssertEqual(tree.create(parent: "英語", name: "単語/熟語"), "英語/単語・熟語")
        XCTAssertNil(tree.create(parent: "", name: "  "))
        XCTAssertEqual(tree.create(parent: "", name: "英語"), "英語", "同じ名前ならそのまま")
        tree.setColor("英語/単語・熟語", 0xFF34C759)
        tree.setFavorite("英語/単語・熟語", true)

        tree.rename(from: "英語", to: "English")
        XCTAssertEqual(Set(tree.folders.keys), ["English", "English/単語・熟語"])
        XCTAssertEqual(tree.colorOf("English/単語・熟語"), 0xFF34C759)
        XCTAssertTrue(tree.isFavorite("English/単語・熟語"))

        tree.remove("English")
        XCTAssertTrue(tree.folders.isEmpty)
        XCTAssertTrue(tree.favorites.isEmpty)
    }

    // MARK: ノートとフォルダを一緒に動かす

    func testMoveFolderMovesNotesAndSubfolders() throws {
        let a = note("a", group: "英語")
        let b = note("b", group: "英語/単語")
        let c = note("c", group: "英語2")
        let tree = FolderTree(folders: ["英語/単語": 0xFF2F7CF6, "国語": 0])
        let change = try XCTUnwrap(LibraryOperations.moveFolder("英語", into: "国語", tree: tree, documents: [a, b, c]))
        XCTAssertEqual(change.path, "国語/英語")
        XCTAssertEqual(change.groups, [a.id: "国語/英語", b.id: "国語/英語/単語"])
        XCTAssertEqual(change.tree.colorOf("国語/英語/単語"), 0xFF2F7CF6)
        XCTAssertNil(change.tree.folders["英語/単語"])
    }

    func testMoveFolderAvoidsMixingWithAFolderOfTheSameName() throws {
        let a = note("a", group: "英語")
        let b = note("b", group: "国語/英語")
        let change = try XCTUnwrap(LibraryOperations.moveFolder("英語", into: "国語", tree: FolderTree(), documents: [a, b]))
        XCTAssertEqual(change.path, "国語/英語 2")
        XCTAssertEqual(change.groups, [a.id: "国語/英語 2"])
    }

    func testMoveFolderIntoItselfIsRefused() {
        let tree = FolderTree(folders: ["a": 0, "a/b": 0])
        XCTAssertNil(LibraryOperations.moveFolder("a", into: "a/b", tree: tree, documents: []))
        XCTAssertNil(LibraryOperations.moveFolder("a", to: "a", tree: tree, documents: []))
    }

    func testRenameFolderKeepsTheParent() throws {
        let a = note("a", group: "理科/化学")
        let change = try XCTUnwrap(LibraryOperations.renameFolder("理科/化学", to: "化学基礎", tree: FolderTree(), documents: [a]))
        XCTAssertEqual(change.path, "理科/化学基礎")
        XCTAssertEqual(change.groups[a.id], "理科/化学基礎")
        XCTAssertNil(LibraryOperations.renameFolder("理科/化学", to: " ", tree: FolderTree(), documents: [a]))
    }

    func testDeleteFolderMovesContentsUpWithoutMixing() {
        // 「英語」を消すと、中の「単語」は上へ。上に「単語」があるので「単語 2」になる。
        let inside = note("in", group: "英語")
        let deep = note("deep", group: "英語/単語")
        let other = note("other", group: "単語")
        let tree = FolderTree(folders: ["英語/単語": 0xFFFF9500], favorites: ["英語", "英語/単語"])
        let change = LibraryOperations.deleteFolder("英語", tree: tree, documents: [inside, deep, other])
        XCTAssertEqual(change.path, "")
        XCTAssertEqual(change.groups, [inside.id: "", deep.id: "単語 2"])
        XCTAssertEqual(change.tree.colorOf("単語 2"), 0xFFFF9500)
        XCTAssertEqual(change.tree.favorites, ["単語 2"])
        XCTAssertFalse(change.tree.allFolders(groups: ["", "単語 2", "単語"]).contains("英語"))
    }

    // MARK: 並び順

    func testSortOrders() {
        let a = note("Note 10", updated: 30, created: 10)
        let b = note("Note 2", updated: 10, created: 30)
        let c = note("abc", updated: 20, created: 20)
        let docs = [a, b, c]
        XCTAssertEqual(LibrarySort.updatedDesc.apply(docs).map(\.title), ["Note 10", "abc", "Note 2"])
        XCTAssertEqual(LibrarySort.updatedAsc.apply(docs).map(\.title), ["Note 2", "abc", "Note 10"])
        XCTAssertEqual(LibrarySort.createdDesc.apply(docs).map(\.title), ["Note 2", "abc", "Note 10"])
        XCTAssertEqual(LibrarySort.createdAsc.apply(docs).map(\.title), ["Note 10", "abc", "Note 2"])
        XCTAssertEqual(LibrarySort.nameAsc.apply(docs).map(\.title), ["abc", "Note 2", "Note 10"])
        XCTAssertEqual(LibrarySort.nameDesc.apply(docs).map(\.title), ["Note 10", "Note 2", "abc"])
        // 保存の名前は今のアプリと同じ。
        XCTAssertEqual(LibrarySort(rawValue: "updatedDesc"), .updatedDesc)
        XCTAssertEqual(LibrarySort(rawValue: "nameDesc"), .nameDesc)
    }

    // MARK: 本棚の中身

    func testFavoriteAndTrashMarksAreReadFromFlutterKeys() {
        var doc = note("a")
        XCTAssertFalse(doc.isFavorite)
        XCTAssertNil(doc.trashedAt)
        doc.extra["favorite"] = .bool(true)
        doc.extra["trashed"] = .string("2026-12-01T10:00:00.000")
        XCTAssertTrue(doc.isFavorite)
        XCTAssertTrue(doc.isTrashed)
        doc.extra["trashed"] = .string("読めない")
        XCTAssertFalse(doc.isTrashed, "読めない日付は Dart と同じく、ゴミ箱に入っていない")
    }

    func testScopesPickTheRightNotes() {
        var fav = note("fav", group: "英語")
        fav.extra["favorite"] = .bool(true)
        let loose = note("loose")
        let deep = note("deep", group: "英語/単語")
        let docs = [fav, loose, deep]
        XCTAssertEqual(LibraryQuery.notes(in: .all, documents: docs, trash: []).count, 3)
        XCTAssertEqual(LibraryQuery.notes(in: .favorites, documents: docs, trash: []).map(\.title), ["fav"])
        XCTAssertEqual(LibraryQuery.notes(in: .unfiled, documents: docs, trash: []).map(\.title), ["loose"])
        XCTAssertEqual(LibraryQuery.notes(in: .folder("英語"), documents: docs, trash: []).map(\.title), ["fav"])
        XCTAssertEqual(LibraryQuery.searchableNotes(in: .folder("英語"), documents: docs, trash: []).map(\.title), ["fav", "deep"])
        XCTAssertEqual(LibraryQuery.count(in: "英語", documents: docs), 2)
        XCTAssertEqual(LibraryQuery.count(in: "英語/単語", documents: docs), 1)
    }

    func testFolderScopesAndSearch() {
        let docs = [note("a", group: "英語/単語"), note("b", group: "数学")]
        let tree = FolderTree(folders: ["国語": 0], favorites: ["数学", "消えたフォルダ"])
        XCTAssertEqual(Set(LibraryQuery.folders(in: .all, tree: tree, documents: docs)), ["英語", "国語", "数学"])
        XCTAssertEqual(LibraryQuery.folders(in: .folder("英語"), tree: tree, documents: docs), ["英語/単語"])
        XCTAssertEqual(LibraryQuery.folders(in: .favorites, tree: tree, documents: docs), ["数学"])
        XCTAssertEqual(LibraryQuery.folders(in: .trash, tree: tree, documents: docs), [])
        XCTAssertEqual(LibraryQuery.searchFolders("単", in: .all, tree: tree, documents: docs), ["英語/単語"])
        XCTAssertEqual(LibraryQuery.searchFolders("英語", in: .folder("英語"), tree: tree, documents: docs), [], "自分自身は出さない")
    }

    func testGroupedBySubjectPutsNoSubjectLast() {
        let docs = [note("1", subject: "math"), note("2"), note("3", subject: "English"), note("4", subject: "math ")]
        let groups = LibraryQuery.groupedBySubject(docs)
        XCTAssertEqual(groups.map(\.subject), ["English", "math", ""])
        XCTAssertEqual(groups[1].notes.map(\.title), ["1", "4"])
    }

    func testTrashExpiryAndDaysLeft() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        var old = note("old")
        old.extra["trashed"] = .string(NoteJSON.formatUTC(now.addingTimeInterval(-31 * 86_400)))
        var recent = note("recent")
        recent.extra["trashed"] = .string(NoteJSON.formatUTC(now.addingTimeInterval(-3 * 86_400)))
        XCTAssertEqual(LibraryOperations.expiredTrash([old, recent, note("kept")], now: now).map(\.title), ["old"])
        XCTAssertEqual(LibraryOperations.trashDaysLeft(recent, now: now), 27)
        XCTAssertEqual(LibraryOperations.trashDaysLeft(old, now: now), 0)
    }

    func testUniqueTitleAndNewNoteTitle() {
        XCTAssertEqual(LibraryOperations.uniqueTitle("ノート 12/12", existing: []), "ノート 12/12")
        XCTAssertEqual(LibraryOperations.uniqueTitle("ノート 12/12", existing: ["ノート 12/12"]), "ノート 12/12 (2)")
        XCTAssertEqual(LibraryOperations.uniqueTitle("ノート 12/12", existing: ["ノート 12/12", "ノート 12/12 (2)"]), "ノート 12/12 (3)")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12))!
        XCTAssertEqual(LibraryOperations.newNoteTitle(now: date, calendar: calendar), "ノート 3/7")
    }

    // MARK: ドラッグ＆ドロップの決まり

    func testDropRules() {
        let groups = ["n1": "英語", "n2": ""]
        let groupOf: (String) -> String? = { groups[$0] }
        let notFavorite: (String) -> Bool = { _ in false }
        XCTAssertTrue(LibraryDrop.canDrop([.note("n1")], on: .folder("数学"), groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertFalse(LibraryDrop.canDrop([.note("n1")], on: .folder("英語"), groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertFalse(LibraryDrop.canDrop([.note("n2")], on: .unfiled, groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertTrue(LibraryDrop.canDrop([.note("n2")], on: .trash, groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertFalse(LibraryDrop.canDrop([.note("n1")], on: .top, groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertTrue(LibraryDrop.canDrop([.folder("a/b")], on: .top, groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertFalse(LibraryDrop.canDrop([.folder("a")], on: .folder("a/b"), groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertFalse(LibraryDrop.canDrop([.folder("a")], on: .trash, groupOf: groupOf, isFavorite: notFavorite))
        XCTAssertFalse(LibraryDrop.canDrop([.note("n1")], on: .favorites, groupOf: groupOf, isFavorite: { _ in true }))
    }

    // MARK: 保存の形（今のアプリの kv library:folders と同じ中身）

    func testFolderFileReadsFlutterShapedJSONAndSkipsBrokenValues() throws {
        let json = #"{"folders":{"英語":4281302262,"数学":"青","":5},"favorites":["英語",3],"edited":1765500000000}"#
        let file = try JSONDecoder().decode(FolderStoreFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.folders, ["英語": 0xFF2F7CF6, "数学": 0])
        XCTAssertEqual(file.favorites, ["英語"])
        XCTAssertEqual(file.edited, 1_765_500_000_000)
        guard case .object(let value) = file.kvValue, case .object(let folders)? = value["folders"] else {
            return XCTFail("kv の形が違う")
        }
        XCTAssertEqual(folders["英語"], .number(Double(0xFF2F7CF6)))
        XCTAssertEqual(value["favorites"], .array([.string("英語")]))
    }

    func testFolderStoreSavesAndIgnoresOlderRemoteChanges() throws {
        let directory = try temporaryDirectory()
        let store = FolderStore(directory: directory)
        var tree = FolderTree()
        tree.create(parent: "", name: "英語")
        tree.setFavorite("英語", true)
        store.update(tree, now: Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(store.edited, 2_000_000)

        let reopened = FolderStore(directory: directory)
        XCTAssertEqual(reopened.tree, tree)

        let older: FlutterJSON = .object(["folders": .object(["古い": .number(0)]), "favorites": .array([])])
        XCTAssertFalse(reopened.applyRemote(older, edited: 1_000_000))
        XCTAssertEqual(reopened.tree, tree)
        XCTAssertTrue(reopened.applyRemote(older, edited: 3_000_000))
        XCTAssertEqual(Set(reopened.tree.folders.keys), ["古い"])
        XCTAssertTrue(reopened.tree.favorites.isEmpty)
    }

    // MARK: ノートのファイルの書き換え

    func testTopLevelEditsKeepUnknownKeysAndTheUpdatedTime() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("n.json")
        let json = #"{"id":"n","title":"t","subject":"","group":"","sync":true,"created":"2026-01-01T00:00:00.000","updated":"2026-01-02T00:00:00.000","pages":[],"chat":[{"q":"x"}]}"#
        try Data(json.utf8).write(to: url)

        try LibraryFileEditor.setGroup("英語/単語", at: url)
        try LibraryFileEditor.setFavorite(true, at: url)
        try LibraryFileEditor.setTrashed(Date(timeIntervalSince1970: 0), at: url)
        var doc = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: url))
        XCTAssertEqual(doc.group, "英語/単語")
        XCTAssertTrue(doc.isFavorite)
        XCTAssertTrue(doc.isTrashed)
        XCTAssertNotNil(doc.extra["chat"], "知らない項目は残す")
        XCTAssertEqual(NoteJSON.formatUTC(doc.updatedAt), NoteJSON.formatUTC(NoteJSON.parseDate("2026-01-02T00:00:00.000")!))

        try LibraryFileEditor.setFavorite(false, at: url)
        try LibraryFileEditor.setTrashed(nil, at: url)
        try LibraryFileEditor.setInfo(title: "新しい題", subject: "英語", at: url)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertNil(raw["favorite"], "外すときは項目ごと消す（Dart と同じ）")
        XCTAssertNil(raw["trashed"])
        doc = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: url))
        XCTAssertEqual(doc.title, "新しい題")
        XCTAssertEqual(doc.subject, "英語")
    }

    func testDuplicateCopiesImagesAndPDFUnderNewKeys() throws {
        let root = try temporaryDirectory()
        let images = root.appendingPathComponent("images", isDirectory: true)
        let pdf = root.appendingPathComponent("pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pdf, withIntermediateDirectories: true)
        try Data("bg".utf8).write(to: images.appendingPathComponent("bg1.jpg"))
        try Data("pdf".utf8).write(to: pdf.appendingPathComponent("orig.pdf"))
        try Data("{}".utf8).write(to: pdf.appendingPathComponent("orig.pages.json"))

        var doc = StudyDocument.blank(title: "英語", id: "orig")
        doc.group = "英語"
        doc.pages[0].imageKey = "bg1.jpg"
        doc.extra["trashed"] = .string("2026-12-01T00:00:00.000")
        doc.extra["favorite"] = .bool(true)
        let source = root.appendingPathComponent("orig.json")
        try NoteJSON.encoder().encode(doc).write(to: source)

        let target = try LibraryFileEditor.duplicate(
            noteURL: source, newID: "copy", now: Date(timeIntervalSince1970: 1000),
            notesDirectory: root, imageDirectory: images, pdfDirectory: pdf
        )
        let copy = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: target))
        XCTAssertEqual(copy.id, "copy")
        XCTAssertEqual(copy.title, "英語のコピー")
        XCTAssertEqual(copy.group, "英語")
        XCTAssertFalse(copy.isTrashed)
        XCTAssertTrue(copy.isFavorite)
        XCTAssertEqual(copy.createdAt, Date(timeIntervalSince1970: 1000))
        XCTAssertNotEqual(copy.pages[0].imageKey, "bg1.jpg")
        XCTAssertTrue(copy.pages[0].imageKey.hasSuffix(".jpg"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: images.appendingPathComponent(copy.pages[0].imageKey).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.appendingPathComponent("copy.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.appendingPathComponent("copy.pages.json").path))
        // 元はそのまま。
        let original = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: source))
        XCTAssertEqual(original.pages[0].imageKey, "bg1.jpg")
    }

    // MARK: 本棚の操作と元に戻す（ディスクに書いて読み直す）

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

    func testCreateFolderMoveNoteAndUndo() throws {
        let library = try makeLibrary()
        let doc = try library.createNote(in: "")
        var folder: String?
        step(library) { folder = library.createFolder(parent: "", name: "英語") }
        XCTAssertEqual(folder, "英語")
        XCTAssertEqual(library.folders(in: .all), ["英語"])

        step(library) { library.move(noteIDs: [doc.id], to: "英語") }
        XCTAssertEqual(library.document(id: doc.id)?.group, "英語")
        XCTAssertEqual(library.notes(in: .folder("英語")).map(\.id), [doc.id])
        XCTAssertEqual(library.count(for: .unfiled), 0)

        library.undoManager.undo()
        XCTAssertEqual(library.document(id: doc.id)?.group, "")
        library.undoManager.redo()
        XCTAssertEqual(library.document(id: doc.id)?.group, "英語")
    }

    func testRenameAndDeleteFolderCanBeUndone() throws {
        let library = try makeLibrary()
        let doc = try library.createNote(in: "英語/単語")
        step(library) { library.renameFolder("英語", to: "English") }
        XCTAssertEqual(library.document(id: doc.id)?.group, "English/単語")
        XCTAssertFalse(library.folderExists("英語"))

        step(library) { library.deleteFolder("English") }
        XCTAssertEqual(library.document(id: doc.id)?.group, "単語")
        library.undoManager.undo()
        XCTAssertEqual(library.document(id: doc.id)?.group, "English/単語")
        library.undoManager.undo()
        XCTAssertEqual(library.document(id: doc.id)?.group, "英語/単語")
    }

    func testTrashRestoreFavoriteAndPermanentDelete() throws {
        let library = try makeLibrary()
        let doc = try library.createNote(in: "")
        step(library) { library.setFavorite(noteIDs: [doc.id], true) }
        XCTAssertEqual(library.notes(in: .favorites).map(\.id), [doc.id])

        step(library) { library.moveToTrash(noteIDs: [doc.id]) }
        XCTAssertTrue(library.documents.isEmpty)
        XCTAssertEqual(library.trash.map(\.id), [doc.id])
        XCTAssertEqual(library.count(for: .trash), 1)

        library.undoManager.undo()
        XCTAssertEqual(library.documents.map(\.id), [doc.id])
        XCTAssertTrue(library.trash.isEmpty)

        step(library) { library.moveToTrash(noteIDs: [doc.id]) }
        step(library) { library.restore(noteIDs: [doc.id]) }
        XCTAssertEqual(library.documents.map(\.id), [doc.id])

        step(library) { library.moveToTrash(noteIDs: [doc.id]) }
        library.emptyTrash()
        XCTAssertTrue(library.trash.isEmpty)
        XCTAssertFalse(library.store.exists(id: doc.id))
        XCTAssertFalse(library.undoManager.canUndo)
    }

    func testNewNotesGetUniqueTitlesAndDuplicateKeepsTheFolder() throws {
        let library = try makeLibrary()
        let first = try library.createNote(in: "数学")
        let second = try library.createNote(in: "数学")
        XCTAssertNotEqual(first.title, second.title)
        XCTAssertTrue(second.title.hasSuffix("(2)"))
        let copy = try XCTUnwrap(library.duplicate(id: first.id))
        XCTAssertEqual(copy.title, first.title + "のコピー")
        XCTAssertEqual(copy.group, "数学")
        XCTAssertEqual(library.notes(in: .folder("数学")).count, 3)
    }
}
