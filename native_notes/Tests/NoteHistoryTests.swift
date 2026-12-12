import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 時計を進められるテスト用の時刻。
private final class TestClock: @unchecked Sendable {
    var date: Date

    init(_ date: Date) {
        self.date = date
    }

    func advance(_ seconds: TimeInterval) {
        date = date.addingTimeInterval(seconds)
    }
}

/// 履歴バージョン: 保存・一覧・最大20件・1日1回の自動保存・復元（復元前を残す）・削除。
final class NoteHistoryTests: XCTestCase {
    private var directory: URL!
    private var notesDirectory: URL!
    private var clock: TestClock!
    private var history: NoteHistoryStore!

    override func setUp() {
        super.setUp()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("history-tests-\(UUID().uuidString)", isDirectory: true)
        directory = root.appendingPathComponent("history", isDirectory: true)
        notesDirectory = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let clock = self.clock!
        history = NoteHistoryStore(directory: directory, notesDirectory: notesDirectory, now: { clock.date })
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: notesDirectory)
        super.tearDown()
    }

    private func note(title: String = "数学", pages: Int = 1) -> StudyDocument {
        var document = StudyDocument.blank(title: title, now: clock.date, id: "note1")
        while document.pages.count < pages {
            document.pages.append(.blank())
        }
        return document
    }

    func testSaveThenListNewestFirst() throws {
        let first = try history.save(note(pages: 1), label: NoteVersionLabel.manual)
        clock.advance(60)
        let second = try history.save(note(pages: 3), label: NoteVersionLabel.automatic)
        let versions = history.list(noteID: "note1")
        XCTAssertEqual(versions.map(\.id), [second.id, first.id])
        XCTAssertEqual(versions.first?.label, "自動保存")
        XCTAssertEqual(versions.first?.pageCount, 3)
        XCTAssertEqual(versions.last?.label, "手動で保存")
        XCTAssertEqual(versions.first, second)
        XCTAssertEqual(history.lastSavedAt(noteID: "note1"), second.savedAt)
    }

    func testOtherNotesAreSeparate() throws {
        try history.save(note(), label: NoteVersionLabel.manual)
        XCTAssertTrue(history.list(noteID: "other").isEmpty)
        XCTAssertNil(history.lastSavedAt(noteID: "other"))
    }

    func testKeepsAtMostTwentyAndDropsOldest() throws {
        var saved: [NoteVersion] = []
        for index in 0..<23 {
            saved.append(try history.save(note(title: "v\(index)"), label: NoteVersionLabel.manual))
            clock.advance(10)
        }
        let versions = history.list(noteID: "note1")
        XCTAssertEqual(versions.count, NoteHistoryStore.maxVersions)
        XCTAssertEqual(versions.first?.id, saved.last?.id)
        XCTAssertEqual(Set(versions.map(\.id)), Set(saved.suffix(20).map(\.id)))
        // 消えた古いものは、本体のファイルも残らない。
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("note1").path)
        XCTAssertEqual(files.count, NoteHistoryStore.maxVersions * 2)
        XCTAssertThrowsError(try history.load(saved[0]))
    }

    func testSameInstantGetsDistinctIDs() throws {
        let a = try history.save(note(), label: NoteVersionLabel.manual)
        let b = try history.save(note(), label: NoteVersionLabel.manual)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(history.list(noteID: "note1").count, 2)
        XCTAssertEqual(history.list(noteID: "note1").first?.id, b.id)
    }

    func testOverflowRuleIsOldestFirst() {
        let base = Date(timeIntervalSince1970: 1_000)
        let versions = (0..<25).map { index in
            NoteVersion(id: "\(index)", noteID: "n", savedAt: base.addingTimeInterval(Double(index)), label: "", pageCount: 1, imageKeys: [])
        }
        let dropped = NoteHistoryStore.overflow(versions.shuffled())
        XCTAssertEqual(Set(dropped.map(\.id)), Set(["0", "1", "2", "3", "4"]))
    }

    func testAutoSaveOnlyOncePerDay() throws {
        let first = try history.autoSaveIfStale(note())
        XCTAssertEqual(first?.label, "自動保存")
        clock.advance(23 * 60 * 60)
        XCTAssertNil(try history.autoSaveIfStale(note()))
        clock.advance(60 * 60)
        let next = try history.autoSaveIfStale(note())
        XCTAssertNotNil(next)
        XCTAssertEqual(history.list(noteID: "note1").count, 2)
    }

    func testManualSaveCountsForAutoSave() throws {
        try history.save(note(), label: NoteVersionLabel.manual)
        clock.advance(60)
        XCTAssertNil(try history.autoSaveIfStale(note()))
    }

    func testRestoreSavesCurrentFirstAndReturnsOldContent() throws {
        var old = note(title: "前の題", pages: 2)
        old.pages[0].strokes = [
            Stroke(id: "s1", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]),
        ]
        let version = try history.save(old, label: NoteVersionLabel.manual)
        clock.advance(3600)

        var current = note(title: "今の題", pages: 5)
        current.group = "グループ"
        current.syncEnabled = false
        let restored = try history.restore(version, current: current)

        XCTAssertEqual(restored.id, current.id)
        XCTAssertEqual(restored.title, "前の題")
        XCTAssertEqual(restored.pages.count, 2)
        XCTAssertEqual(restored.pages.map(\.id), old.pages.map(\.id))
        XCTAssertEqual(restored.pages[0].strokes.map(\.id), ["s1"])
        XCTAssertEqual(restored.group, "グループ")
        XCTAssertFalse(restored.syncEnabled)
        XCTAssertEqual(restored.createdAt, current.createdAt)
        XCTAssertEqual(restored.updatedAt, clock.date)

        let versions = history.list(noteID: "note1")
        XCTAssertEqual(versions.count, 2)
        XCTAssertEqual(versions.first?.label, "復元前")
        XCTAssertEqual(versions.first?.pageCount, 5)
        // 「復元前」から今の状態に戻せる。
        let back = try history.load(try XCTUnwrap(versions.first))
        XCTAssertEqual(back.title, "今の題")
        XCTAssertEqual(back.pages.count, 5)
    }

    func testRestoreOfMissingVersionFailsWithoutSaving() throws {
        let missing = NoteVersion(id: "123", noteID: "note1", savedAt: clock.date, label: "", pageCount: 1, imageKeys: [])
        XCTAssertThrowsError(try history.restore(missing, current: note()))
        XCTAssertTrue(history.list(noteID: "note1").isEmpty)
    }

    func testDeleteAndDeleteAll() throws {
        let a = try history.save(note(), label: NoteVersionLabel.manual)
        clock.advance(1)
        let b = try history.save(note(), label: NoteVersionLabel.manual)
        history.delete(a)
        XCTAssertEqual(history.list(noteID: "note1").map(\.id), [b.id])
        history.deleteAll(noteID: "note1")
        XCTAssertTrue(history.list(noteID: "note1").isEmpty)
    }

    func testMetaUsesFlutterKeys() throws {
        let version = NoteVersion(id: "42", noteID: "n", savedAt: Date(timeIntervalSince1970: 1.5), label: "手動で保存", pageCount: 3, imageKeys: ["a.jpg"])
        let data = try NoteHistoryStore.encodeMeta(version)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["id", "at", "label", "pages", "imgs"])
        XCTAssertEqual((object["at"] as? NSNumber)?.int64Value, 1500)
        XCTAssertEqual(NoteHistoryStore.decodeMeta(data, noteID: "n"), version)
        // at が無いものは読まない。id が無ければ at を id にする（今のアプリと同じ）。
        XCTAssertNil(NoteHistoryStore.decodeMeta(Data(#"{"id":"x"}"#.utf8), noteID: "n"))
        XCTAssertEqual(NoteHistoryStore.decodeMeta(Data(#"{"at":7}"#.utf8), noteID: "n")?.id, "7")
    }

    func testImageKeysIncludeBackgroundOriginalAndPasted() throws {
        var document = note(pages: 2)
        document.pages[0].imageKey = "print.jpg"
        document.pages[0].extra["originalImageKey"] = .string("orig.jpg")
        document.pages[1].imageNotes = [
            ImageNote(id: "i", rect: CGRect(x: 0, y: 0, width: 10, height: 10), imageKey: "pasted.png"),
        ]
        XCTAssertEqual(NoteHistoryStore.imageKeys(of: document), ["orig.jpg", "pasted.png", "print.jpg"])
        try history.save(document, label: NoteVersionLabel.manual)
        XCTAssertTrue(history.usesImage(noteID: "note1", key: "pasted.png"))
        XCTAssertFalse(history.usesImage(noteID: "note1", key: "other.png"))
    }

    func testSnapshotKeepsUnknownKeysFromDisk() throws {
        var onDisk = note()
        onDisk.extra["reviews"] = .array([.string("r1")])
        try DocumentStore.encodeAndWrite(onDisk, to: notesDirectory.appendingPathComponent("note1.json"))
        var inMemory = note()
        inMemory.extra = [:]
        let version = try history.save(inMemory, label: NoteVersionLabel.manual)
        XCTAssertEqual(try history.load(version).extra["reviews"], .array([.string("r1")]))
    }

    func testRejectsUnsafeNoteIDs() {
        var bad = note()
        bad.id = "../x"
        XCTAssertThrowsError(try history.save(bad, label: NoteVersionLabel.manual))
        XCTAssertTrue(history.list(noteID: "..").isEmpty)
    }
}
