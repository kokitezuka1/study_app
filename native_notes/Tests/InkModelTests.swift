import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// JSON の形が Dart 版（study_app/lib/models/models.dart の toJson）と合うかを確かめる。
/// 見本の JSON は、Dart の toJson が出す形（キー名・pts の平らな配列・小数2桁）を手で書いたもの。
final class InkModelTests: XCTestCase {
    private let dartStrokeJSON = """
    {"id":"m1abc2","color":4278190080,"width":2.5,"marker":false,
     "pts":[10.0,20.0,30.5,40.25,55.0,60.75],"prs":[0.5,0.75,0.25]}
    """

    private let dartStrokeWithShapeJSON = """
    {"id":"s9","color":4283215696,"width":4.0,"marker":false,
     "pts":[1.0,2.0,3.0,4.0],"shape":"line","k":"pencil"}
    """

    private let dartDocumentJSON = """
    {"id":"doc1","title":"英語 長文","subject":"英語","group":"","sync":true,
     "created":"2026-12-10T09:00:00.000Z","updated":"2026-12-11T10:20:30.123Z",
     "pages":[{"id":"p1","img":"","w":1240.0,"h":1754.0,"boardExpansion":0,
               "layers":{},"backgroundSpacingMm":8.0,
               "strokes":[{"id":"s1","color":4278190080,"width":2.0,"marker":false,
                           "pts":[100.0,200.0,300.5,400.25],"prs":[0.4,0.6]}],
               "stickers":[],"textNotes":[],"imageNotes":[],"questions":[]}],
     "reviews":[],"aiQuizzes":[],"aiWritten":[],"studyGuides":[],"chat":[],"vocabulary":[]}
    """

    private func jsonObject(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func jsonObject(_ text: String) throws -> NSDictionary {
        try jsonObject(Data(text.utf8))
    }

    func testDecodesDartStrokeAndFlatPoints() throws {
        let stroke = try NoteJSON.decoder().decode(Stroke.self, from: Data(dartStrokeJSON.utf8))
        XCTAssertEqual(stroke.id, "m1abc2")
        XCTAssertEqual(stroke.color, 0xFF000000)
        XCTAssertEqual(stroke.width, 2.5)
        XCTAssertFalse(stroke.isMarker)
        XCTAssertEqual(stroke.points, [CGPoint(x: 10, y: 20), CGPoint(x: 30.5, y: 40.25), CGPoint(x: 55, y: 60.75)])
        XCTAssertEqual(stroke.pressures, [0.5, 0.75, 0.25])
        XCTAssertNil(stroke.shape)
        XCTAssertNil(stroke.kind)
    }

    func testEncodedStrokeHasSameKeysAndValuesAsDart() throws {
        let stroke = try NoteJSON.decoder().decode(Stroke.self, from: Data(dartStrokeJSON.utf8))
        let encoded = try jsonObject(try NoteJSON.encoder().encode(stroke))
        let expected = try jsonObject(dartStrokeJSON)
        XCTAssertEqual(Set(encoded.allKeys.map { $0 as! String }), Set(expected.allKeys.map { $0 as! String }))
        XCTAssertTrue(encoded.isEqual(expected), "\(encoded) != \(expected)")
    }

    func testShapeAndKindRoundTrip() throws {
        let stroke = try NoteJSON.decoder().decode(Stroke.self, from: Data(dartStrokeWithShapeJSON.utf8))
        XCTAssertEqual(stroke.shape, "line")
        XCTAssertEqual(stroke.kind, "pencil")
        let encoded = try jsonObject(try NoteJSON.encoder().encode(stroke))
        XCTAssertTrue(encoded.isEqual(try jsonObject(dartStrokeWithShapeJSON)))
    }

    func testNumbersAreRoundedToTwoDecimalsLikeDart() throws {
        let stroke = Stroke(id: "r", color: 0xFF000000, width: 1.234, isMarker: false,
                            points: [CGPoint(x: 1.005, y: 2.499)], pressures: [0.12345])
        let encoded = try jsonObject(try NoteJSON.encoder().encode(stroke))
        XCTAssertEqual((encoded["width"] as? NSNumber)?.doubleValue, 1.23)
        XCTAssertEqual((encoded["pts"] as? [NSNumber])?.map(\.doubleValue), [1.0, 2.5])
        XCTAssertEqual((encoded["prs"] as? [NSNumber])?.map(\.doubleValue), [0.12])
    }

    func testDocumentDecodesDartShapeAndKeepsPageAndStrokes() throws {
        let document = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(dartDocumentJSON.utf8))
        XCTAssertEqual(document.id, "doc1")
        XCTAssertEqual(document.title, "英語 長文")
        XCTAssertEqual(document.subject, "英語")
        XCTAssertTrue(document.syncEnabled)
        XCTAssertEqual(document.pages.count, 1)
        XCTAssertEqual(document.pages[0].imageWidth, 1240)
        XCTAssertEqual(document.pages[0].imageHeight, 1754)
        XCTAssertEqual(document.pages[0].strokes.first?.points.last, CGPoint(x: 300.5, y: 400.25))
    }

    func testDocumentEncodesDartKeysAtTopLevelAndPage() throws {
        let document = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(dartDocumentJSON.utf8))
        let encoded = try jsonObject(try NoteJSON.encoder().encode(document))
        let original = try jsonObject(dartDocumentJSON)
        // モデルの項目は必ず書く。モデルに無い今のアプリの項目（chat・reviews など）も、読んだ値のまま残す。
        let topKeys = Set(encoded.allKeys.map { $0 as! String })
        XCTAssertTrue(topKeys.isSuperset(of: ["id", "title", "subject", "group", "sync", "created", "updated", "pages"]))
        XCTAssertTrue(topKeys.isSuperset(of: Set(original.allKeys.map { $0 as! String })))
        let page = try XCTUnwrap((encoded["pages"] as? [NSDictionary])?.first)
        let pageKeys = Set(page.allKeys.map { $0 as! String })
        XCTAssertTrue(pageKeys.isSuperset(of: ["id", "img", "w", "h", "strokes", "imageNotes", "stickers"]))  // Dart の toJson と同じく、画像・付箋の一覧は常に書く
        let originalPage = try XCTUnwrap((original["pages"] as? [NSDictionary])?.first)
        XCTAssertTrue(pageKeys.isSuperset(of: Set(originalPage.allKeys.map { $0 as! String })))
        XCTAssertEqual(page["strokes"] as? NSArray, originalPage["strokes"] as? NSArray)
    }

    func testDateReadsDartLocalFormatAndUTCFormat() {
        let utc = NoteJSON.parseDate("2026-12-11T10:20:30.123Z")
        XCTAssertNotNil(utc)
        let local = NoteJSON.parseDate("2026-12-11T10:20:30.123")
        XCTAssertNotNil(local)
        XCTAssertNil(NoteJSON.parseDate("not a date"))
    }

    func testBlankDocumentIsOneA4PageWithoutStrokes() {
        let document = StudyDocument.blank(title: "新しい")
        XCTAssertEqual(document.title, "新しい")
        XCTAssertEqual(document.pages.count, 1)
        XCTAssertEqual(document.pages[0].imageWidth, StudyPage.blankWidth)
        XCTAssertEqual(document.pages[0].imageHeight, StudyPage.blankHeight)
        XCTAssertTrue(document.pages[0].strokes.isEmpty)
        XCTAssertEqual(document.pages[0].imageKey, "")
    }

    func testIDLooksLikeDartID() {
        let a = NoteID.make()
        let b = NoteID.make()
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.allSatisfy { $0.isLetter || $0.isNumber })
    }

    func testARGBComponents() {
        let blue = ARGB.components(0xFF1E63D6)
        XCTAssertEqual(blue.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(blue.red, 0x1E / 255, accuracy: 0.001)
        XCTAssertEqual(blue.blue, 0xD6 / 255, accuracy: 0.001)
    }
}
