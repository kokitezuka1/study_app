import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// 今のアプリのノートを開いて編集・保存しても、このアプリのモデルに無い項目（ink・chat など）と、付箋（stickers）・テキストボックス（textNotes）が残ること。
/// 見本は Tests/Fixtures/flutter_note_sample.json（id は flutter1）。
@MainActor
final class ExtraItemsSaveTests: XCTestCase {
    private var directory: URL!
    private var store: DocumentStore!

    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flutter_note_sample.json")
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("extra-tests-\(UUID().uuidString)", isDirectory: true)
        store = try DocumentStore(directory: directory)
        try FileManager.default.copyItem(at: fixtureURL, to: directory.appendingPathComponent("flutter1.json"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 小さな補助

    private func tree(_ data: Data) throws -> FlutterJSON {
        try JSONDecoder().decode(FlutterJSON.self, from: data)
    }

    private func savedTree(id: String = "flutter1") throws -> FlutterJSON {
        try tree(Data(contentsOf: directory.appendingPathComponent("\(id).json")))
    }

    private func object(_ value: FlutterJSON) -> [String: FlutterJSON] {
        guard case .object(let fields) = value else { return [:] }
        return fields
    }

    /// ノートの pages（各ページのオブジェクト）。
    private func pages(_ value: FlutterJSON) -> [[String: FlutterJSON]] {
        guard case .array(let items)? = object(value)["pages"] else { return [] }
        return items.map(object)
    }

    /// ページの strokes（各線のオブジェクト）。
    private func strokes(_ page: [String: FlutterJSON]) -> [[String: FlutterJSON]] {
        guard case .array(let items)? = page["strokes"] else { return [] }
        return items.map(object)
    }

    /// 保存して、書き終わるまで待つ（0.5秒の待ちは飛ばす）。
    private func save(_ document: StudyDocument) {
        store.scheduleSave(document)
        store.flushAndWait()
    }

    // MARK: テスト

    func testEditedImportedNoteKeepsItemsThisAppDoesNotModel() throws {
        let original = try tree(Data(contentsOf: fixtureURL))
        var document = try store.load(id: "flutter1")

        // 線を1本足して、2本目（s2・マーカー）を消す。1本目（s1・ink あり）は残す。
        document.pages[0].strokes.removeAll { $0.id == "s2" }
        document.pages[0].strokes.append(
            Stroke(id: "new1", color: 0xFF1E63D6, width: 3, isMarker: false,
                   points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
        )
        save(document)

        // 読み直した（アプリの中）
        let reloaded = try store.load(id: "flutter1")
        XCTAssertEqual(reloaded.pages[0].strokes.map(\.id), ["s1", "new1"])
        XCTAssertNotNil(reloaded.pages[0].strokes[0].extra["ink"])
        XCTAssertNil(reloaded.pages[0].strokes[1].extra["ink"])
        // stickers は暗記マーカーとしてモデルに持つので、extra には入らない(中身は下でファイルを見て確かめる)。
        // テキストボックス（textNotes）もモデルに持つので、extra には入らない。
        XCTAssertEqual(Set(reloaded.pages[0].extra.keys), ["questions", "boardExpansion", "inf", "board", "layers", "backgroundSpacingMm"])
        XCTAssertEqual(reloaded.pages[0].textNotes.map(\.id), ["t1"])
        XCTAssertEqual(reloaded.pages[0].textNotes.first?.text, "メモ")
        XCTAssertEqual(reloaded.pages[0].stickers.map(\.id), ["st1"])
        XCTAssertEqual(Set(reloaded.extra.keys), ["chat", "reviews", "outline", "favorite", "rtl", "pageTurn"])

        // ファイルの中身で確かめる
        let saved = try savedTree()
        let before = pages(original)
        let after = pages(saved)
        XCTAssertEqual(after.count, 2)

        // 残した線 s1 は、元の JSON と一字一句同じ（ink・prs を含む）。
        let savedStrokes = strokes(after[0])
        XCTAssertEqual(savedStrokes.map { $0["id"] }, [.string("s1"), .string("new1")])
        XCTAssertEqual(savedStrokes[0], strokes(before[0])[0])

        // 消した線 s2 は残らない。
        XCTAssertFalse(savedStrokes.contains { $0["id"] == .string("s2") })

        // ページの項目は残る。
        for key in ["stickers", "textNotes", "imageNotes", "questions", "layers", "boardExpansion", "board", "inf", "backgroundSpacingMm"] {
            XCTAssertEqual(after[0][key], before[0][key], "ページの \(key)")
        }
        XCTAssertEqual(after[1]["id"], .string("pb"))

        // ノートの項目は残る。
        for key in ["chat", "reviews", "outline", "favorite", "rtl", "pageTurn"] {
            XCTAssertEqual(object(saved)[key], object(original)[key], "ノートの \(key)")
        }
    }

    func testRedrawnStrokeKeepsKindShapeAndMarker() throws {
        var document = try store.load(id: "flutter1")
        // PencilKit の往復を真似る：同じ id だが、shape・k・マーカーの印は持たない線になっている。
        document.pages[0].strokes[1] = Stroke(
            id: "s2", color: 0xFFFF0000, width: 6, isMarker: false,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 20)]
        )
        save(document)

        let reloaded = try store.load(id: "flutter1")
        XCTAssertEqual(reloaded.pages[0].strokes[1].shape, "line")
        XCTAssertEqual(reloaded.pages[0].strokes[1].kind, "pencil")
        XCTAssertTrue(reloaded.pages[0].strokes[1].isMarker)

        let saved = strokes(pages(try savedTree())[0])
        XCTAssertEqual(saved[1]["k"], .string("pencil"))
        XCTAssertEqual(saved[1]["shape"], .string("line"))
        XCTAssertEqual(saved[1]["marker"], .bool(true))
    }

    func testNewNoteWritesOnlyTheModelKeys() throws {
        var document = try store.create(title: "新しい")
        document.pages[0].strokes = [
            Stroke(id: "a", color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)])
        ]
        save(document)

        let fileTree = try savedTree(id: document.id)
        XCTAssertEqual(Set(object(fileTree).keys), ["id", "title", "subject", "group", "sync", "created", "updated", "pages"])
        let page = pages(fileTree)[0]
        XCTAssertEqual(Set(page.keys), ["id", "img", "w", "h", "strokes", "imageNotes", "stickers"])
        XCTAssertEqual(Set(strokes(page)[0].keys), ["id", "color", "width", "marker", "pts"])

        // モデルをそのまま書いた形と同じ。
        let direct = try tree(NoteJSON.encoder().encode(document))
        XCTAssertEqual(fileTree, direct)
    }
}
