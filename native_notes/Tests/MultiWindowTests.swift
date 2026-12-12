import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// iPad の複数ウインドウ: ノートごとの保存待ち・同じノートを2つのウインドウで開いた時の版の合わせ方・
/// いちばん前のウインドウの選び方・ウインドウごとの本棚。
@MainActor
final class MultiWindowTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("multiwindow-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 部品

    private func stroke(_ id: String) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])
    }

    private func page(_ id: String, strokes: [String] = []) -> StudyPage {
        var page = StudyPage.blank(id: id)
        page.strokes = strokes.map(stroke)
        return page
    }

    private func note(_ pages: [StudyPage], title: String = "ノート") -> StudyDocument {
        var document = StudyDocument.blank(title: title, now: Date(timeIntervalSince1970: 1_000), id: "n1")
        document.pages = pages
        return document
    }

    /// 本線のキューに積まれた知らせを流す。
    private func drainMainQueue() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    // MARK: 保存はノートごと

    func testTwoNotesScheduledTogetherAreBothWritten() throws {
        let store = try DocumentStore(directory: directory)
        let a = StudyDocument.blank(title: "数学")
        let b = StudyDocument.blank(title: "英語")
        store.scheduleSave(a)
        store.scheduleSave(b)
        store.flushAndWait()
        XCTAssertEqual(try store.load(id: a.id).title, "数学", "別のウインドウのノートの保存が落ちない")
        XCTAssertEqual(try store.load(id: b.id).title, "英語")
    }

    func testLoadReturnsPendingVersionBeforeItIsWritten() throws {
        let store = try DocumentStore(directory: directory)
        var document = try store.create(title: "古い")
        document.title = "新しい"
        store.scheduleSave(document)
        XCTAssertTrue(store.hasPendingSave(id: document.id))
        XCTAssertEqual(try store.load(id: document.id).title, "新しい", "2つ目のウインドウは最新の版から始める")
        store.flushAndWait()
        XCTAssertFalse(store.hasPendingSave(id: document.id))
        XCTAssertEqual(try store.load(id: document.id).title, "新しい")
    }

    func testFlushingOneNoteKeepsTheOtherPending() throws {
        let store = try DocumentStore(directory: directory)
        let a = StudyDocument.blank(title: "A")
        let b = StudyDocument.blank(title: "B")
        store.scheduleSave(a)
        store.scheduleSave(b)
        store.flush(id: a.id)
        XCTAssertFalse(store.hasPendingSave(id: a.id))
        XCTAssertTrue(store.hasPendingSave(id: b.id))
        XCTAssertEqual(try store.load(id: a.id).title, "A")
        store.flushAndWait()
    }

    func testDeleteDropsPendingSaveAndAnnounces() throws {
        let store = try DocumentStore(directory: directory)
        let document = try store.create(title: "消す")
        let id = document.id
        store.scheduleSave(document)
        let announced = expectation(forNotification: .documentStoreDidDeleteNote, object: store) { notification in
            (notification.userInfo?["noteID"] as? String) == id
        }
        try store.delete(id: id)
        wait(for: [announced], timeout: 1)
        store.flushAndWait()
        XCTAssertFalse(store.exists(id: id), "消した後に保存待ちの版で作り直さない")
    }

    // MARK: 同じノートを2つのウインドウで

    func testSecondWindowStartsFromLatestVersion() {
        let registry = OpenNoteRegistry()
        let original = note([page("p1")])
        let first = OpenNoteSession(document: original, registry: registry)
        var edited = original
        edited.pages.append(page("p2"))
        XCTAssertEqual(first.commit(edited), edited)
        // 2つ目のウインドウは古い版を読んでいても、最新の版から始める。
        let second = OpenNoteSession(document: original, registry: registry)
        XCTAssertEqual(second.document.pages.map(\.id), ["p1", "p2"])
        XCTAssertEqual(registry.openCount(of: original.id), 2)
        withExtendedLifetime((first, second)) {}
    }

    func testStaleCommitMergesInsteadOfOverwriting() {
        let registry = OpenNoteRegistry()
        let base = note([page("p1"), page("p2")])
        let a = OpenNoteSession(document: base, registry: registry)
        let b = OpenNoteSession(document: base, registry: registry)

        var fromA = base
        fromA.pages[0].strokes = [stroke("a")]
        XCTAssertEqual(a.commit(fromA), fromA)

        // b は a の線をまだ読み直していない。そのまま書いても a の線は消えない。
        var fromB = base
        fromB.pages[1].strokes = [stroke("b")]
        let saved = b.commit(fromB)
        XCTAssertEqual(saved.pages[0].strokes.map(\.id), ["a"])
        XCTAssertEqual(saved.pages[1].strokes.map(\.id), ["b"])
        XCTAssertEqual(registry.latest(of: base.id), saved)

        // 読み直す前に b が続けて書いても、a の線は残る。
        var fromB2 = fromB
        fromB2.pages[1].strokes.append(stroke("b2"))
        let saved2 = b.commit(fromB2)
        XCTAssertEqual(saved2.pages[0].strokes.map(\.id), ["a"])
        XCTAssertEqual(saved2.pages[1].strokes.map(\.id), ["b", "b2"])

        // 読み直した後は、そのまま書く。
        XCTAssertEqual(b.adoptLatest(), saved2)
        var fromB3 = saved2
        fromB3.title = "題名"
        XCTAssertEqual(b.commit(fromB3), fromB3)
        withExtendedLifetime((a, b)) {}
    }

    func testOtherWindowIsToldToReload() {
        let registry = OpenNoteRegistry()
        let base = note([page("p1")])
        let a = OpenNoteSession(document: base, registry: registry)
        let b = OpenNoteSession(document: base, registry: registry)
        let told = expectation(description: "b に知らせる")
        b.onOtherWindowChange = { told.fulfill() }
        a.onOtherWindowChange = { XCTFail("書いた本人には知らせない") }

        var changed = base
        changed.pages[0].strokes = [stroke("a")]
        _ = a.commit(changed)
        wait(for: [told], timeout: 1)
        XCTAssertEqual(b.adoptLatest(), changed)
        withExtendedLifetime((a, b)) {}
    }

    func testClosedWindowsAreForgotten() {
        let registry = OpenNoteRegistry()
        let base = note([page("p1")])
        var first: OpenNoteSession? = OpenNoteSession(document: base, registry: registry)
        XCTAssertNotNil(first)
        XCTAssertEqual(registry.openCount(of: base.id), 1)
        first = nil
        XCTAssertEqual(registry.openCount(of: base.id), 0)
        XCTAssertNil(registry.latest(of: base.id))

        let second = OpenNoteSession(document: base, registry: registry)
        XCTAssertEqual(registry.openNoteIDs, [base.id])
        second.close()
        XCTAssertEqual(registry.openCount(of: base.id), 0)
        var after = base
        after.title = "閉じた後"
        XCTAssertEqual(second.commit(after), after, "閉じた後は合わせない")
        XCTAssertNil(second.adoptLatest())
    }

    // MARK: ページごとに合わせる

    func testMergeKeepsPagesAddedOnBothSidesInPlace() {
        let base = note([page("p1"), page("p2")])
        var local = base
        local.pages.insert(page("L"), at: 1)
        var remote = base
        remote.pages.append(page("R"))
        let merged = OpenNoteMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.pages.map(\.id), ["p1", "L", "p2", "R"])
    }

    func testMergeDeletionOnOneSideAndEditOnTheOther() {
        let base = note([page("p1"), page("p2"), page("p3")])
        var local = base
        local.pages.remove(at: 1)
        var remote = base
        remote.pages[2].strokes = [stroke("r")]
        let merged = OpenNoteMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.pages.map(\.id), ["p1", "p3"])
        XCTAssertEqual(merged.pages[1].strokes.map(\.id), ["r"])

        // こちらが消して、あちらが書き足したページは残す（書いたものを失わない）。
        var localDrop = base
        localDrop.pages.remove(at: 0)
        var remoteEdit = base
        remoteEdit.pages[0].strokes = [stroke("keep")]
        let kept = OpenNoteMerge.merge(base: base, local: localDrop, remote: remoteEdit)
        XCTAssertEqual(kept.pages.map(\.id), ["p1", "p2", "p3"])
        XCTAssertEqual(kept.pages[0].strokes.map(\.id), ["keep"])
    }

    func testMergeSamePageEditedOnBothSidesPrefersLocal() {
        let base = note([page("p1")])
        var local = base
        local.pages[0].strokes = [stroke("l")]
        var remote = base
        remote.pages[0].strokes = [stroke("r")]
        let merged = OpenNoteMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.pages[0].strokes.map(\.id), ["l"])
    }

    func testMergeReorderOnRemoteIsKept() {
        let base = note([page("p1"), page("p2"), page("p3")])
        var local = base
        local.pages[0].strokes = [stroke("l")]
        var remote = base
        remote.pages = [base.pages[2], base.pages[0], base.pages[1]]
        let merged = OpenNoteMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.pages.map(\.id), ["p3", "p1", "p2"])
        XCTAssertEqual(merged.pages[1].strokes.map(\.id), ["l"])
    }

    func testMergeTitleSubjectAndExtraItems() {
        var base = note([page("p1")], title: "元")
        base.extra = ["a": .string("1"), "b": .string("1"), "gone": .bool(true)]
        var local = base
        local.title = "こちら"
        local.extra["a"] = .string("2")
        local.extra["gone"] = nil
        var remote = base
        remote.subject = "数学"
        remote.extra["b"] = .string("3")
        remote.extra["c"] = .string("x")
        remote.updatedAt = Date(timeIntervalSince1970: 5_000)

        let merged = OpenNoteMerge.merge(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.title, "こちら")
        XCTAssertEqual(merged.subject, "数学")
        XCTAssertEqual(merged.extra, ["a": .string("2"), "b": .string("3"), "c": .string("x")])
        XCTAssertEqual(merged.updatedAt, Date(timeIntervalSince1970: 5_000))
    }

    // MARK: いちばん前のウインドウ

    private func candidate(active: Bool, foreground: Bool, key: Bool, last: Int) -> NotesWindowCandidate {
        NotesWindowCandidate(isForegroundActive: active, isForeground: foreground, isKeyWindow: key, lastActivated: last)
    }

    func testActiveWindowPrefersForegroundActiveThenKeyThenRecent() {
        let windows = [
            candidate(active: false, foreground: false, key: false, last: 9),
            candidate(active: true, foreground: true, key: false, last: 1),
            candidate(active: true, foreground: true, key: true, last: 2),
        ]
        XCTAssertEqual(NotesWindowRouter.preferredIndex(windows), 2)
        XCTAssertEqual(NotesWindowRouter.preferredIndex(Array(windows.prefix(2))), 1)
        let background = [
            candidate(active: false, foreground: false, key: false, last: 3),
            candidate(active: false, foreground: true, key: false, last: 1),
            candidate(active: false, foreground: false, key: false, last: 7),
        ]
        XCTAssertEqual(NotesWindowRouter.preferredIndex(background), 1, "前に出ているものを先に")
        XCTAssertEqual(NotesWindowRouter.preferredIndex([background[0], background[2]]), 1, "どれも裏なら最後に前に来たもの")
        XCTAssertNil(NotesWindowRouter.preferredIndex([]))
    }

    func testNoteWindowActivityCarriesNoteID() {
        let activity = NoteWindowScene.activity(noteID: "n1", title: "数学")
        XCTAssertEqual(activity.activityType, NoteWindowScene.activityType)
        XCTAssertEqual(NoteWindowScene.noteID(from: activity), "n1")
        XCTAssertNil(NoteWindowScene.noteID(from: NSUserActivity(activityType: "com.example.other")))
    }

    // MARK: ウインドウごとの本棚

    func testLibrariesInTwoWindowsShareFoldersAndSeeEachOthersNotes() throws {
        let store = try DocumentStore(directory: directory)
        let first = LibraryController(store: store)
        let second = LibraryController(store: store)
        XCTAssertTrue(first.folders === second.folders, "フォルダの保存は1つ")

        let created = try first.createNote(in: "")
        drainMainQueue()
        XCTAssertNotNil(second.document(id: created.id), "もう一方のウインドウの本棚も読み直す")

        _ = first.createFolder(parent: "", name: "英語")
        drainMainQueue()
        XCTAssertEqual(second.folders(in: .all), ["英語"])
    }
}
