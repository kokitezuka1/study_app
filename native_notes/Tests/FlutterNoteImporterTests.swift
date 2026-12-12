import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// 今のアプリ（Flutter 版）のノート JSON を読み、書き戻すテスト。
/// 見本は Tests/Fixtures/flutter_note_sample.json（models.dart の toJson の形を手で書いたもの）。
/// モデルに無い項目（stickers・textNotes・imageNotes・questions・ink・chat など）が消えないことを確かめる。
final class FlutterNoteImporterTests: XCTestCase {
    private func fixtureData() throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flutter_note_sample.json")
        return try Data(contentsOf: url)
    }

    private func loadBundle() throws -> FlutterNoteBundle {
        try FlutterNoteImporter.read(try fixtureData())
    }

    private func field(_ value: FlutterJSON, _ key: String) -> FlutterJSON? {
        guard case .object(let fields) = value else { return nil }
        return fields[key]
    }

    func testReadsDocumentPagesAndStrokes() throws {
        let document = try loadBundle().document
        XCTAssertEqual(document.id, "flutter1")
        XCTAssertEqual(document.title, "英語 長文 (Flutter)")
        XCTAssertEqual(document.subject, "英語")
        XCTAssertTrue(document.syncEnabled)
        XCTAssertEqual(document.pages.count, 2)

        let first = document.pages[0]
        XCTAssertEqual(first.id, "pa")
        XCTAssertEqual(first.imageKey, "blob-pa.png")
        XCTAssertEqual(first.imageWidth, 1240)
        XCTAssertEqual(first.imageHeight, 1754)
        XCTAssertEqual(first.strokes.map(\.id), ["s1", "s2"])
        XCTAssertEqual(first.strokes[0].color, 0xFF000000)
        XCTAssertEqual(first.strokes[0].width, 2.5)
        XCTAssertEqual(first.strokes[0].points, [CGPoint(x: 100, y: 200), CGPoint(x: 300.5, y: 400.25), CGPoint(x: 500, y: 600)])
        XCTAssertEqual(first.strokes[0].pressures, [0.4, 0.6, 0.5])
        XCTAssertTrue(first.strokes[1].isMarker)
        XCTAssertEqual(first.strokes[1].shape, "line")
        XCTAssertEqual(first.strokes[1].kind, "pencil")

        XCTAssertEqual(document.pages[1].id, "pb")
        XCTAssertTrue(document.pages[1].strokes.isEmpty)
    }

    func testKeepsItemsThisAppDoesNotModelYet() throws {
        let bundle = try loadBundle()
        XCTAssertEqual(bundle.rawItems(pageID: "pa", key: "stickers").count, 1)
        XCTAssertEqual(bundle.rawItems(pageID: "pa", key: "textNotes").count, 1)
        XCTAssertEqual(bundle.rawItems(pageID: "pa", key: "imageNotes").count, 1)
        XCTAssertEqual(bundle.rawItems(pageID: "pa", key: "questions").count, 1)
        XCTAssertEqual(bundle.rawItems(pageID: "pb", key: "stickers").count, 0)
        XCTAssertEqual(bundle.rawItems(pageID: "missing", key: "stickers").count, 0)
    }

    func testWriteBackWithoutChangesKeepsEveryKey() throws {
        let original = try JSONDecoder().decode(FlutterJSON.self, from: fixtureData())
        let bundle = try loadBundle()
        let written = try JSONDecoder().decode(FlutterJSON.self, from: bundle.encodedData())
        XCTAssertEqual(written, original)
    }

    func testEditsAreWrittenAndUnknownItemsSurvive() throws {
        var bundle = try loadBundle()
        bundle.document.title = "書き直した"
        // s2（マーカー）を消して、新しい線を足す。
        bundle.document.pages[0].strokes.removeLast()
        bundle.document.pages[0].strokes.append(
            Stroke(id: "new1", color: 0xFF1E63D6, width: 3, isMarker: false,
                   points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
        )
        bundle.document.pages.append(.blank())
        let newPageID = bundle.document.pages[2].id

        let data = try bundle.encodedData()
        let again = try FlutterNoteImporter.read(data)

        XCTAssertEqual(again.document.title, "書き直した")
        XCTAssertEqual(again.document.pages.count, 3)
        XCTAssertEqual(again.document.pages[0].strokes.map(\.id), ["s1", "new1"])
        XCTAssertEqual(again.document.pages[0].strokes[1].points, [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])

        // モデルに無い項目は、書き戻しても残る。
        XCTAssertEqual(again.rawItems(pageID: "pa", key: "stickers").count, 1)
        XCTAssertEqual(again.rawItems(pageID: "pa", key: "textNotes").count, 1)
        XCTAssertEqual(again.rawItems(pageID: "pa", key: "imageNotes").count, 1)
        XCTAssertEqual(again.rawItems(pageID: "pa", key: "questions").count, 1)
        XCTAssertEqual(again.rawItems(pageID: newPageID, key: "stickers").count, 0)

        // ドキュメントの未知の項目（chat・reviews・outline・favorite・rtl・pageTurn）も残る。
        let originalObject = try JSONDecoder().decode(FlutterJSON.self, from: fixtureData())
        for key in ["chat", "reviews", "outline", "favorite", "rtl", "pageTurn"] {
            XCTAssertEqual(field(try JSONDecoder().decode(FlutterJSON.self, from: data), key),
                           field(originalObject, key), key)
        }

        // 残した線（s1）は、モデルに無い ink を保つ。
        guard case .array(let pages)? = field(try JSONDecoder().decode(FlutterJSON.self, from: data), "pages"),
              case .object(let page0) = pages[0],
              case .array(let strokes)? = page0["strokes"],
              case .object(let s1) = strokes[0] else {
            return XCTFail("pages / strokes の形が違う")
        }
        XCTAssertEqual(s1["id"], .string("s1"))
        XCTAssertNotNil(s1["ink"])
    }

    func testRejectsTopLevelThatIsNotAnObject() {
        XCTAssertThrowsError(try FlutterNoteImporter.read(Data("[1,2,3]".utf8))) { error in
            XCTAssertEqual(error as? FlutterNoteImporter.ImportError, .notAnObject)
        }
    }
}
