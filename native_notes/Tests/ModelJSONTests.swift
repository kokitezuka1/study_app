import XCTest
@testable import NativeNotes

/// JSON の読み書きが、今のアプリ(Dart の toJson)と同じ形になることを確かめる。
final class ModelJSONTests: XCTestCase {
  /// models.dart の toJson を見て作った見本(段1で使わない項目も入れてある)。
  static let dartSample = """
  {
    "id": "m1abc2def",
    "title": "化学ノート",
    "subject": "化学",
    "group": "",
    "sync": true,
    "favorite": true,
    "created": "2026-12-01T10:00:00.000",
    "updated": "2026-12-11T21:30:15.123456",
    "pages": [
      {
        "id": "p1",
        "img": "img-123",
        "w": 1600.0,
        "h": 2100.0,
        "boardExpansion": 0.2,
        "inf": true,
        "board": [0.0, 10.5, 0.0, 120.25],
        "txt": "抽出した文字",
        "layers": {
          "visible": {"background": true, "handwriting": true, "images": true, "text": true, "studyMarks": true},
          "locked": {"background": true, "handwriting": false, "images": false, "text": false, "studyMarks": false}
        },
        "backgroundSpacingMm": 8.0,
        "strokes": [
          {"id": "s1", "color": 4280361249, "width": 5.6, "marker": false,
           "pts": [10.5, 20.25, 30.0, 40.0, 50.12, 60.99]},
          {"id": "s2", "color": 4294951175, "width": 25.6, "marker": true,
           "pts": [100.0, 100.0, 300.0, 100.0], "prs": [0.5, 0.75]},
          {"id": "s3", "color": 4278190335, "width": 4.0, "marker": false,
           "pts": [0.0, 0.0, 10.0, 10.0], "prs": [0.3, 0.9], "shape": "line", "k": "fountain",
           "ink": {"sen": 0.5, "gain": 1.0, "shp": 0.2, "op": 1.0, "sp": 1.0}}
        ],
        "stickers": [{"id": "st1", "rect": [1, 2, 3, 4], "color": 4292127819}],
        "textNotes": [],
        "imageNotes": [],
        "questions": []
      }
    ],
    "reviews": [],
    "aiQuizzes": [],
    "aiWritten": [],
    "studyGuides": [],
    "chat": [{"role": "user", "text": "こんにちは"}],
    "vocabulary": [],
    "outline": [{"pageId": "p1", "title": "第1章"}]
  }
  """

  private func object(_ data: Data) throws -> NSDictionary {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
  }

  func testReadsDartSample() throws {
    let doc = try JSONDecoder().decode(StudyDocument.self, from: Data(Self.dartSample.utf8))
    XCTAssertEqual(doc.title, "化学ノート")
    XCTAssertEqual(doc.pages.count, 1)
    let page = doc.pages[0]
    XCTAssertEqual(page.width, 1600)
    XCTAssertEqual(page.height, 2100)
    XCTAssertEqual(page.strokes.count, 3)
    XCTAssertEqual(page.strokes[0].points, [CGPoint(x: 10.5, y: 20.25), CGPoint(x: 30, y: 40), CGPoint(x: 50.12, y: 60.99)])
    XCTAssertEqual(page.strokes[0].color, 4280361249)
    XCTAssertTrue(page.strokes[1].isMarker)
    XCTAssertEqual(page.strokes[1].pressures, [0.5, 0.75])
    XCTAssertEqual(page.strokes[2].shape, "line")
    XCTAssertEqual(page.strokes[2].kind, "fountain")
    XCTAssertNotNil(page.strokes[2].ink)
  }

  /// 読んでそのまま書くと、見本と同じ中身になる(知らない項目も消えない)。
  func testRoundTripKeepsEveryKey() throws {
    let original = Data(Self.dartSample.utf8)
    let doc = try JSONDecoder().decode(StudyDocument.self, from: original)
    let written = try JSONEncoder().encode(doc)
    XCTAssertEqual(try object(written), try object(original))
  }

  /// Dart の `_r2` と同じく、太さ・座標・筆圧を小数第2位で丸めて書く。
  func testRoundsLikeDart() throws {
    let s = Stroke(id: "x", color: 0xFF00_0000, width: 1.23456,
                   points: [CGPoint(x: 1.005, y: 2.996), CGPoint(x: -3.333, y: 4.0)],
                   pressures: [0.12345, 0.98765])
    let json = try object(try JSONEncoder().encode(s))
    XCTAssertEqual(json["width"] as? Double, 1.23)
    XCTAssertEqual(json["pts"] as? [Double], [r2(1.005), 3.0, -3.33, 4.0])
    XCTAssertEqual(json["prs"] as? [Double], [0.12, 0.99])
    XCTAssertEqual(json["marker"] as? Bool, false)
    XCTAssertNil(json["shape"])
    XCTAssertNil(json["k"])
    XCTAssertNil(json["ink"])
  }

  /// 新しく作ったノートは、Dart が読むときに要る項目を全部持っている。
  func testNewDocumentHasDartKeys() throws {
    let doc = StudyDocument.new(title: "新しいノート")
    let json = try object(try JSONEncoder().encode(doc))
    for key in ["id", "title", "subject", "group", "sync", "created", "updated", "pages",
                "reviews", "aiQuizzes", "aiWritten", "studyGuides", "chat", "vocabulary"] {
      XCTAssertNotNil(json[key], "\(key) がない")
    }
    let page = try XCTUnwrap((json["pages"] as? [NSDictionary])?.first)
    for key in ["id", "img", "w", "h", "boardExpansion", "layers", "backgroundSpacingMm",
                "strokes", "stickers", "textNotes", "imageNotes", "questions"] {
      XCTAssertNotNil(page[key], "page.\(key) がない")
    }
    XCTAssertEqual(page["w"] as? Double, 1600)
    XCTAssertEqual(page["h"] as? Double, StudyPage.a4Height)
    XCTAssertEqual(page["boardExpansion"] as? Double, 0)
    // 書いたものを読み直すと同じ。
    let back = try JSONDecoder().decode(StudyDocument.self, from: try JSONEncoder().encode(doc))
    XCTAssertEqual(back, doc)
  }

  func testDatesFromDartParse() {
    XCTAssertNotNil(StudyDocument.parseDate("2026-12-11T21:30:15.123456"))
    XCTAssertNotNil(StudyDocument.parseDate("2026-12-11T21:30:15.123Z"))
    XCTAssertNotNil(StudyDocument.parseDate(StudyDocument.isoString(Date())))
  }

  func testIdShape() {
    let a = newId(), b = newId()
    XCTAssertNotEqual(a, b)
    XCTAssertTrue(a.allSatisfy { $0.isNumber || ($0.isLetter && $0.isLowercase) })
  }

  @MainActor
  func testStoreSavesAndLists() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = NoteStore(directory: dir)
    var doc = StudyDocument.new(title: "保存テスト")
    store.saveNow(doc)
    store.waitForPendingWrites()
    XCTAssertEqual(store.loadSummaries().map(\.title), ["保存テスト"])
    doc.title = "名前を変えた"
    store.saveNow(doc)
    store.waitForPendingWrites()
    XCTAssertEqual(store.load(id: doc.id)?.title, "名前を変えた")
    store.delete(id: doc.id)
    store.waitForPendingWrites()
    XCTAssertTrue(store.loadSummaries().isEmpty)
  }
}
