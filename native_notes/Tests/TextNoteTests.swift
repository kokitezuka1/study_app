import CoreGraphics
import UIKit
import XCTest
@testable import PrintNoteNotes

/// テキストボックス（段2d）。今のアプリと同じ JSON を読み書きできること、箱の位置と大きさ、
/// 打つ・消す・見た目を変える操作が1回の変更として知らされること。
@MainActor
final class TextNoteTests: XCTestCase {
    // MARK: JSON

    private func decode(_ json: String) throws -> TextNote {
        try JSONDecoder().decode(TextNote.self, from: Data(json.utf8))
    }

    private func object(_ note: TextNote) throws -> [String: JSONValue] {
        let data = try JSONEncoder().encode(note)
        guard case .object(let fields) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            XCTFail("オブジェクトでない")
            return [:]
        }
        return fields
    }

    func testDecodesDartKeysAndDefaults() throws {
        let note = try decode(#"{"id":"t1","rect":[1.0,2.0,3.0,4.0],"text":"メモ","color":4278190080,"fs":24.0}"#)
        XCTAssertEqual(note.id, "t1")
        XCTAssertEqual(note.rect, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(note.text, "メモ")
        XCTAssertEqual(note.color, 0xFF00_0000)
        XCTAssertEqual(note.fontSize, 24)
        XCTAssertEqual(note.rotation, 0)
        XCTAssertFalse(note.bold)
        XCTAssertEqual(note.align, 0)
        XCTAssertEqual(note.boxStyle, 0)
        XCTAssertEqual(note.boxColor, TextNote.defaultBoxColor)
        XCTAssertTrue(note.extra.isEmpty)
    }

    func testFlagsReadFromBoolOrNumberAndWriteAsOne() throws {
        let note = try decode(#"{"id":"t","rect":[0,0,10,10],"text":"a","color":1,"fs":30,"b":true,"i":1,"u":0,"st":false,"al":2,"bs":1,"bc":4294967295,"ed":1700000000000,"rot":12.5,"ff":"Hiragino"}"#)
        XCTAssertTrue(note.bold)
        XCTAssertTrue(note.italic)
        XCTAssertFalse(note.underline)
        XCTAssertFalse(note.strike)
        XCTAssertEqual(note.align, 2)
        XCTAssertEqual(note.boxStyle, 1)
        XCTAssertEqual(note.boxColor, 0xFFFF_FFFF)
        XCTAssertEqual(note.editedAt, 1_700_000_000_000)
        XCTAssertEqual(note.rotation, 12.5)
        XCTAssertEqual(note.fontFamily, "Hiragino")

        let fields = try object(note)
        XCTAssertEqual(fields["b"], .number(1))
        XCTAssertEqual(fields["i"], .number(1))
        XCTAssertNil(fields["u"])
        XCTAssertNil(fields["st"])
        XCTAssertEqual(fields["al"], .number(2))
        XCTAssertEqual(fields["bs"], .number(1))
        XCTAssertEqual(fields["bc"], .number(Double(0xFFFF_FFFF)))
    }

    func testDefaultsAreNotWritten() throws {
        let note = TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "x", color: TextNote.defaultColor, fontSize: 36)
        let fields = try object(note)
        XCTAssertEqual(Set(fields.keys), ["id", "rect", "text", "color", "fs"])
    }

    func testUnknownKeysSurviveRoundTrip() throws {
        let note = try decode(#"{"id":"t","rect":[0,0,10,10],"text":"a","color":1,"fs":30,"future":{"x":1}}"#)
        XCTAssertEqual(note.extra["future"], .object(["x": .number(1)]))
        let again = try JSONDecoder().decode(TextNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(again, note)
    }

    func testRejectsRectWithoutFourNumbers() {
        XCTAssertThrowsError(try decode(#"{"id":"t","rect":[0,0,10],"text":"a","color":1,"fs":30}"#))
    }

    func testPageKeepsTextNotesInModel() throws {
        let json = #"{"id":"p","img":"","w":1240,"h":1754,"strokes":[],"textNotes":[{"id":"t1","rect":[1,2,3,4],"text":"メモ","color":1,"fs":24}]}"#
        let page = try JSONDecoder().decode(StudyPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.textNotes.map(\.id), ["t1"])
        XCTAssertNil(page.extra["textNotes"])
    }

    // MARK: 位置と大きさ

    func testNewBoxStaysOnThePage() {
        let page = CGSize(width: 1240, height: 1754)
        let box = TextNoteGeometry.newBox(at: CGPoint(x: 1200, y: 1750), pageSize: page, fontSize: 36)
        XCTAssertLessThanOrEqual(box.maxX, page.width + 0.001)
        XCTAssertLessThanOrEqual(box.maxY, page.height + 0.001)
        XCTAssertEqual(box.width, page.width * 0.4, accuracy: 0.001)
        XCTAssertEqual(box.height, TextNoteGeometry.singleLineHeight(fontSize: 36), accuracy: 0.001)
    }

    func testResizedWidthHasMinimum() {
        let rect = CGRect(x: 10, y: 10, width: 200, height: 50)
        XCTAssertEqual(TextNoteGeometry.resizedWidth(rect, by: 40, fontSize: 36).width, 240)
        XCTAssertEqual(TextNoteGeometry.resizedWidth(rect, by: -500, fontSize: 36).width, 72)
        XCTAssertEqual(TextNoteGeometry.resizedWidth(rect, by: 40, fontSize: 36).minX, 10)
    }

    func testContainsFollowsRotation() {
        var note = TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 200, height: 20), text: "x", color: 1, fontSize: 16)
        XCTAssertTrue(TextNoteGeometry.contains(note, CGPoint(x: 190, y: 10)))
        note.rotation = 90
        // 縦に立てたので、右端の点はもう箱の上ではなく、中心の下の点が箱の上になる。
        XCTAssertFalse(TextNoteGeometry.contains(note, CGPoint(x: 190, y: 10)))
        XCTAssertTrue(TextNoteGeometry.contains(note, CGPoint(x: 100, y: 90)))
    }

    func testFittedGrowsForLongText() {
        let short = TextNoteDrawing.fitted(TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 200, height: 1), text: "あ", color: 1, fontSize: 24))
        let long = TextNoteDrawing.fitted(TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 200, height: 1),
                                                   text: String(repeating: "ながい文章です。", count: 10), color: 1, fontSize: 24))
        XCTAssertEqual(short.rect.height, TextNoteGeometry.singleLineHeight(fontSize: 24), accuracy: 0.5)
        XCTAssertGreaterThan(long.rect.height, short.rect.height * 2)
    }

    // MARK: 打つ・消す・見た目（層）

    private func makeLayer() -> (TextNotesView, ChangeLog) {
        let layer = TextNotesView(frame: CGRect(x: 0, y: 0, width: 620, height: 877))
        layer.layout(scale: 0.5)
        let log = ChangeLog()
        layer.onChange = { before in log.befores.append(before) }
        return (layer, log)
    }

    func testEmptyNewBoxIsDropped() {
        let (layer, log) = makeLayer()
        layer.addAndEdit(at: CGPoint(x: 100, y: 100), pageSize: CGSize(width: 1240, height: 1754), style: TextStyleSettings())
        XCTAssertTrue(layer.isEditing)
        layer.endEditing()
        XCTAssertFalse(layer.isEditing)
        XCTAssertTrue(layer.notes.isEmpty)
        XCTAssertTrue(log.befores.isEmpty, "何も打たなければ変更として知らせない")
    }

    func testTypedBoxIsOneChange() throws {
        let (layer, log) = makeLayer()
        var style = TextStyleSettings()
        style.bold = true
        style.color = 0xFFE5_3935
        layer.addAndEdit(at: CGPoint(x: 100, y: 100), pageSize: CGSize(width: 1240, height: 1754), style: style)
        let editor = try XCTUnwrap(layer.editor)
        editor.text = "こんにちは"
        layer.textViewDidChange(editor)
        layer.endEditing()
        XCTAssertEqual(layer.notes.count, 1)
        let note = try XCTUnwrap(layer.notes.first)
        XCTAssertEqual(note.text, "こんにちは")
        XCTAssertTrue(note.bold)
        XCTAssertEqual(note.color, 0xFFE5_3935)
        XCTAssertGreaterThan(note.editedAt, 0)
        XCTAssertEqual(log.befores.count, 1)
        XCTAssertEqual(log.befores.first, [])
    }

    func testClearingTextDeletesBox() throws {
        let (layer, log) = makeLayer()
        let note = TextNote(id: "t1", rect: CGRect(x: 10, y: 10, width: 300, height: 60), text: "消す", color: 1, fontSize: 36)
        layer.setNotes([note])
        layer.beginEditing("t1")
        let editor = try XCTUnwrap(layer.editor)
        editor.text = "  "
        layer.textViewDidChange(editor)
        layer.endEditing()
        XCTAssertTrue(layer.notes.isEmpty)
        XCTAssertEqual(log.befores, [[note]])
    }

    func testStyleAndDeleteOnSelection() throws {
        let (layer, log) = makeLayer()
        let note = TextNote(id: "t1", rect: CGRect(x: 10, y: 10, width: 300, height: 60), text: "見出し", color: 1, fontSize: 24)
        layer.setNotes([note])
        layer.select("t1")
        var style = TextStyleSettings(from: note)
        style.fontSize = 54
        style.boxStyle = 2
        layer.applyStyle(style)
        XCTAssertEqual(layer.notes.first?.fontSize, 54)
        XCTAssertEqual(layer.notes.first?.boxStyle, 2)
        XCTAssertEqual(log.befores.count, 1)
        layer.deleteSelected()
        XCTAssertTrue(layer.notes.isEmpty)
        XCTAssertEqual(log.befores.count, 2)
        XCTAssertNil(layer.selectedID)
    }

    func testNoteIDAtUsesScale() {
        let (layer, _) = makeLayer()
        layer.setNotes([TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 200, height: 50), text: "a", color: 1, fontSize: 24)])
        // 画像座標 (150, 120) は、0.5 倍の層では (75, 60)。
        XCTAssertEqual(layer.noteID(at: CGPoint(x: 75, y: 60)), "t1")
        XCTAssertNil(layer.noteID(at: CGPoint(x: 150, y: 120)))
    }

    // MARK: ページ

    func testTextToolDisablesCanvasTouches() throws {
        let page = PageCanvasView(pageID: "p", imageSize: CGSize(width: 1240, height: 1754), strokes: [], tool: .text,
                                  textNotes: [TextNote(id: "t1", rect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "a", color: 1, fontSize: 24)])
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        page.attachCanvas(undoManager: UndoManager())
        XCTAssertEqual(try XCTUnwrap(page.canvas).isUserInteractionEnabled, false)
        XCTAssertEqual(page.textNotes.map(\.id), ["t1"])
        page.tool = .pen(PenSettings(color: 0xFF00_0000, width: 3))
        XCTAssertEqual(try XCTUnwrap(page.canvas).isUserInteractionEnabled, true)
    }
}

@MainActor
private final class ChangeLog {
    var befores: [[TextNote]] = []
}
