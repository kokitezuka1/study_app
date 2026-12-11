import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 保存先の読み書き・名前の変更・削除、0.5秒後にまとめて書くこと。
@MainActor
final class DocumentStoreTests: XCTestCase {
    private var directory: URL!
    private var store: DocumentStore!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-tests-\(UUID().uuidString)", isDirectory: true)
        store = try DocumentStore(directory: directory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCreateThenLoadRoundTrips() throws {
        let created = try store.create(title: "数学")
        let loaded = try store.load(id: created.id)
        XCTAssertEqual(loaded.title, "数学")
        XCTAssertEqual(loaded.pages.count, 1)
        XCTAssertEqual(loaded.pages.first?.id, created.pages.first?.id)
    }

    func testListReturnsNewestFirst() throws {
        let older = StudyDocument.blank(title: "古い", now: Date(timeIntervalSince1970: 1_000))
        let newer = StudyDocument.blank(title: "新しい", now: Date(timeIntervalSince1970: 2_000))
        try DocumentStore.encodeAndWrite(older, to: directory.appendingPathComponent("\(older.id).json"))
        try DocumentStore.encodeAndWrite(newer, to: directory.appendingPathComponent("\(newer.id).json"))
        XCTAssertEqual(store.listNotes().map(\.title), ["新しい", "古い"])
    }

    func testRenameKeepsStrokes() throws {
        var document = try store.create(title: "仮")
        document.pages[0].strokes = [
            Stroke(id: "s", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])
        ]
        try DocumentStore.encodeAndWrite(document, to: directory.appendingPathComponent("\(document.id).json"))

        try store.rename(id: document.id, to: "本番")
        let loaded = try store.load(id: document.id)
        XCTAssertEqual(loaded.title, "本番")
        XCTAssertEqual(loaded.pages[0].strokes.map(\.id), ["s"])
    }

    func testDeleteRemovesFile() throws {
        let document = try store.create(title: "消す")
        try store.delete(id: document.id)
        XCTAssertThrowsError(try store.load(id: document.id)) { error in
            XCTAssertEqual(error as? DocumentStoreError, .notFound(document.id))
        }
        XCTAssertTrue(store.listNotes().isEmpty)
    }

    func testScheduledSaveWritesOnlyAfterDebounce() async throws {
        let document = StudyDocument.blank(title: "待つ")
        let url = directory.appendingPathComponent("\(document.id).json")
        store.scheduleSave(document)

        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "0.5秒の前には書かない")

        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try store.load(id: document.id).title, "待つ")
    }

    func testRapidChangesWriteOnlyTheLastVersion() async throws {
        var document = StudyDocument.blank(title: "一")
        store.scheduleSave(document)
        try await Task.sleep(nanoseconds: 200_000_000)
        document.title = "二"
        store.scheduleSave(document)
        try await Task.sleep(nanoseconds: 200_000_000)
        document.title = "三"
        store.scheduleSave(document)

        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(try store.load(id: document.id).title, "三")
    }
}
