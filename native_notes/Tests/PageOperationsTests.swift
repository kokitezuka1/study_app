import XCTest
@testable import PrintNoteNotes

/// ページ一覧の操作（前後に追加・複製・並べ替え・削除・しおり）。今のアプリの page_sidebar.dart と同じ働き。
final class PageOperationsTests: XCTestCase {
    private func document(pages count: Int) -> StudyDocument {
        var doc = StudyDocument.blank(title: "t", now: Date(timeIntervalSince1970: 0), id: "doc")
        doc.pages = (0..<count).map { StudyPage.blank(id: "p\($0)") }
        return doc
    }

    private func ids(_ doc: StudyDocument) -> [String] {
        doc.pages.map(\.id)
    }

    func testInsertsBlankPagesBeforeAndAfter() {
        var doc = document(pages: 2)
        doc.pages[1].imageWidth = 800
        doc.pages[1].imageHeight = 600
        let after = doc.insertBlankPage(at: 2)
        XCTAssertEqual(ids(doc), ["p0", "p1", after.id])
        // 大きさは、前のページに合わせる。
        XCTAssertEqual(after.imageWidth, 800)
        XCTAssertEqual(after.imageHeight, 600)
        XCTAssertEqual(after.imageKey, "")

        let first = doc.insertBlankPage(at: 0)
        XCTAssertEqual(doc.pages.first?.id, first.id)
        XCTAssertEqual(first.imageWidth, StudyPage.blankWidth)

        // 範囲の外は端に寄せる。
        let last = doc.insertBlankPage(at: 99)
        XCTAssertEqual(doc.pages.last?.id, last.id)
    }

    func testDuplicateCopiesEverythingWithNewIDs() throws {
        var doc = document(pages: 2)
        doc.pages[0].strokes = [Stroke(id: "s1", color: 0xFF000000, width: 3, isMarker: false, points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])]
        doc.pages[0].textNotes = [TextNote(id: "t1", rect: CGRect(x: 10, y: 10, width: 100, height: 40), text: "abc", color: TextNote.defaultColor, fontSize: 24)]
        doc.pages[0].extra["questions"] = .array([.object(["id": .string("q1"), "text": .string("問1")])])
        let copy = try XCTUnwrap(doc.duplicatePage(at: 0))
        XCTAssertEqual(ids(doc), ["p0", copy.id, "p1"])
        XCTAssertNotEqual(copy.id, "p0")
        XCTAssertEqual(copy.strokes.count, 1)
        XCTAssertNotEqual(copy.strokes[0].id, "s1")
        XCTAssertEqual(copy.strokes[0].points, [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
        XCTAssertEqual(copy.strokes[0].color, 0xFF000000)
        XCTAssertEqual(copy.textNotes.first?.text, "abc")
        XCTAssertNotEqual(copy.textNotes.first?.id, "t1")
        // まだ知らない項目の中の id も新しくする（今のアプリの _withNewIds と同じ）。
        guard case .array(let qs)? = copy.extra["questions"], case .object(let q)? = qs.first else {
            return XCTFail("questions が写っていない")
        }
        XCTAssertEqual(q["text"], .string("問1"))
        XCTAssertNotEqual(q["id"], .string("q1"))
        // 元のページは変わらない。
        XCTAssertEqual(doc.pages[0].strokes[0].id, "s1")
        XCTAssertNil(doc.duplicatePage(at: 9))
    }

    func testMovesPages() {
        var doc = document(pages: 4)
        doc.movePage(from: 0, to: 2)
        XCTAssertEqual(ids(doc), ["p1", "p2", "p0", "p3"])
        doc.movePage(from: 3, to: 0)
        XCTAssertEqual(ids(doc), ["p3", "p1", "p2", "p0"])
        doc.movePage(from: 1, to: 99)
        XCTAssertEqual(ids(doc), ["p3", "p2", "p0", "p1"])
        doc.movePage(from: 9, to: 0)
        XCTAssertEqual(ids(doc), ["p3", "p2", "p0", "p1"])
    }

    func testRemovesPagesButKeepsAtLeastOne() {
        var doc = document(pages: 3)
        XCTAssertEqual(doc.removePages(ids: ["p0", "p2"]), 2)
        XCTAssertEqual(ids(doc), ["p1"])
        XCTAssertEqual(doc.removePages(ids: ["p1"]), 0)
        XCTAssertEqual(ids(doc), ["p1"])
        XCTAssertEqual(doc.removePages(ids: ["nope"]), 0)
    }

    func testBookmarksUseTheOutlineInPageOrder() throws {
        var doc = document(pages: 3)
        XCTAssertTrue(doc.toggleBookmark(pageID: "p2"))
        XCTAssertTrue(doc.toggleBookmark(pageID: "p0"))
        XCTAssertEqual(doc.outline.map(\.pageID), ["p0", "p2"])
        XCTAssertEqual(doc.outline.map(\.title), ["ページ 1", "ページ 3"])
        XCTAssertTrue(doc.isBookmarked(pageID: "p2"))
        XCTAssertFalse(doc.isBookmarked(pageID: "p1"))

        XCTAssertFalse(doc.toggleBookmark(pageID: "p2"))
        XCTAssertEqual(doc.outline.map(\.pageID), ["p0"])
        XCTAssertFalse(doc.toggleBookmark(pageID: "missing"))

        let id = try XCTUnwrap(doc.outline.first?.id)
        doc.renameBookmark(id: id, to: "  第1章  ")
        XCTAssertEqual(doc.outline.first?.title, "第1章")
        doc.renameBookmark(id: id, to: "   ")
        XCTAssertEqual(doc.outline.first?.title, "第1章")

        // 消したページのしおりは出さない（データには残す＝ページを戻せば出る）。
        doc.removePages(ids: ["p0"])
        XCTAssertEqual(doc.outline.count, 1)
        XCTAssertTrue(doc.visibleOutline.isEmpty)
    }

    func testOutlineJSONMatchesTheFlutterShape() throws {
        let json = """
        {"id":"d","title":"t","subject":"","group":"","sync":true,"created":"2026-12-01T00:00:00.000Z","updated":"2026-12-01T00:00:00.000Z",
         "pages":[{"id":"a","img":"","w":10,"h":10,"strokes":[],"imageNotes":[],"stickers":[],"textNotes":[]}],
         "outline":[{"id":"o1","page":"a","title":"はじめ"}],"chat":[]}
        """
        var doc = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(json.utf8))
        XCTAssertEqual(doc.outline, [OutlineEntry(id: "o1", pageID: "a", title: "はじめ")])
        doc.toggleBookmark(pageID: "a")
        XCTAssertTrue(doc.outline.isEmpty)
        let data = try NoteJSON.encoder().encode(doc)
        let back = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual((back?["outline"] as? [Any])?.count, 0)
        // ほかの項目はそのまま残る。
        XCTAssertNotNil(back?["chat"])
    }

    func testPDFPageMapAliases() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("n.pages.json")
        try JSONEncoder().encode(["a": 0, "b": 1]).write(to: url)
        XCTAssertEqual(PDFPageMapFile.addAliases(["c": "b", "x": "missing"], at: url), 1)
        XCTAssertEqual(PDFPageMapFile.read(url), ["a": 0, "b": 1, "c": 1])
        // 対応表の無いノート（PDF から作っていない）は何もしない。
        XCTAssertEqual(PDFPageMapFile.addAliases(["c": "b"], at: dir.appendingPathComponent("none.json")), 0)
    }

    func testPageNumberText() {
        XCTAssertEqual(PageNumberText.of(2, total: 12), "3 / 12")
    }
}
