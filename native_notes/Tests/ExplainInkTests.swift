import CoreGraphics
import PencilKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 解説の書き込みを、本物の書体・キャンバスで確かめる（端末かシミュレータで動かす）。
/// 順番と場所合わせの計算だけのテストは ExplainTests。
@MainActor
final class ExplainInkTests: XCTestCase {
    // MARK: テキストボックスの中の言葉の場所

    /// 箱を描いて、字の塗られた所の枠を測る（画像座標）。
    private func inkBounds(_ note: TextNote, page size: CGSize) throws -> CGRect {
        var page = StudyPage.blank(id: "p")
        page.imageWidth = Double(size.width)
        page.imageHeight = Double(size.height)
        page.textNotes = [note]
        let w = Int(size.width), h = Int(size.height)
        var pixels = [UInt8](repeating: 255, count: w * h)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
            TextNoteDrawing.layer(page, context)
        }
        var box = CGRect.null
        for y in 0..<h { for x in 0..<w where pixels[y * w + x] < 128 { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
        return box
    }

    private func note(_ text: String, width: Double = 1249.6, align: Int = 0, size: Double = 53) -> TextNote {
        var note = TextNote(id: "t", rect: CGRect(x: 100, y: 160, width: width, height: 196), text: text, color: 0xFF00_0000, fontSize: size)
        note.align = align
        return note
    }

    private func find(_ word: String, _ note: TextNote) -> [ExplainPlace] {
        var page = StudyPage.blank(id: "p")
        page.textNotes = [note]
        return TextNoteWords.find(word, in: page)
    }

    /// 測った枠が、描いた字とぴったり重なる（字の大きさの1割まで）。
    func testTheMeasuredWordMatchesTheDrawnWord() throws {
        let page = CGSize(width: 1420, height: 1000)
        for (text, align) in [("Whengy", 0), ("celebrate", 1), ("関係代名詞", 0), ("主格のwho", 2), ("(gy)", 0)] {
            let n = note(text, align: align)
            let ink = try inkBounds(n, page: page)
            let place = try XCTUnwrap(find(text, n).first, text).bounds
            let slack = 53 * 0.1
            XCTAssertTrue(place.insetBy(dx: -slack, dy: -slack).contains(ink), "\(text): 測った枠 \(place) 描いた字 \(ink)")
            XCTAssertEqual(place.minX, ink.minX, accuracy: 53 * 0.2, text)
            XCTAssertEqual(place.maxX, ink.maxX, accuracy: 53 * 0.2, text)
            XCTAssertLessThan(place.maxY - ink.maxY, 53 * 0.3, "\(text): 下線が下に離れない")
        }
    }

    func testAWordInTheMiddleOfALongLine() throws {
        // 前の語の分だけ右にある（前の語だけを描いて、その右の端と比べる）。
        let whole = note("Every morning the birds in town celebrate")
        let before = try inkBounds(note("Every morning the birds in town"), page: CGSize(width: 1420, height: 1000))
        let all = try inkBounds(whole, page: CGSize(width: 1420, height: 1000))
        let place = try XCTUnwrap(find("celebrate", whole).first).bounds
        XCTAssertGreaterThan(place.minX, before.maxX)
        XCTAssertLessThan(place.minX - before.maxX, 53 * 0.6)
        XCTAssertEqual(place.maxX, all.maxX, accuracy: 53 * 0.2)
    }

    func testAWrappedPhraseHasOneFramePerLine() throws {
        let n = note("the small garden of my grandmother has many roses", width: 620)
        let place = try XCTUnwrap(find("garden of my grandmother", n).first)
        XCTAssertGreaterThan(place.lines.count, 1)
        for (a, b) in zip(place.lines, place.lines.dropFirst()) { XCTAssertEqual(b.minY - a.minY, 53 * 1.25, accuracy: 1) }
        let ink = try inkBounds(n, page: CGSize(width: 1420, height: 1000))
        XCTAssertTrue(ink.insetBy(dx: -6, dy: -6).intersects(place.bounds))
        XCTAssertEqual(find("garden", n).count, 1)
        XCTAssertTrue(find("whom", n).isEmpty)
    }

    /// ノート内検索の光らせ方は、今までどおり箱ごと。
    func testSearchStillHighlightsTheWholeBox() {
        var page = StudyPage.blank(id: "p")
        page.textNotes = [note("garden of my grandmother")]
        XCTAssertEqual(NoteSearch.highlightRects("garden", page: page, layout: nil), [page.textNotes[0].rect])
    }

    // MARK: 字を線にする

    func testLettersBecomeLinesWithTheDeviceFonts() throws {
        for character in "主格関係代名詞の目的語whoSVOC0！→（）・" {
            let glyph = try XCTUnwrap(ExplainGlyphs.glyph(character, handwritten: true), "\(character)")
            XCTAssertFalse(glyph.strokes.isEmpty, "\(character)")
            XCTAssertLessThan(glyph.strokes.count, 25, "\(character)")
            for p in glyph.strokes.joined() {
                XCTAssertTrue(CGRect(x: -0.25, y: -1.1, width: 1.6, height: 1.5).contains(p), "\(character) \(p)")
            }
            XCTAssertGreaterThan(glyph.advance, 0.1)
        }
        XCTAssertNil(ExplainGlyphs.glyph("😀", handwritten: true), "絵文字は線にできない")
    }

    // MARK: 本人の線と同じ扱い

    private func stroke(_ x: Double) -> Stroke {
        Stroke(id: "", color: 0xFFE0_3131, width: 3, isMarker: false, points: [CGPoint(x: x, y: 100), CGPoint(x: x + 50, y: 120), CGPoint(x: x + 90, y: 100)])
    }

    private func makePage(_ own: [Stroke], _ undo: UndoManager) -> PageCanvasView {
        let page = PageCanvasView(pageID: "p", imageSize: CGSize(width: 1240, height: 1754), strokes: own, tool: .eraser)
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        page.attachCanvas(undoManager: undo)
        return page
    }

    func testStrokesGoToTheLayerThePersonWritesOnAndUndoTogether() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        func grouped(_ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }
        var own = stroke(10)
        own.id = "own"
        let page = makePage([own], undo)
        let ink = ExplainInk()
        grouped { XCTAssertTrue(ink.add([stroke(200)], to: page, undo: undo, run: 1)) }
        // 続きは、履歴を足さずに同じ回へ。
        XCTAssertTrue(ink.add([stroke(400), stroke(600)], to: page, undo: undo, run: 1))
        XCTAssertEqual(page.strokes.count, 4)
        XCTAssertEqual(page.strokes.first?.id, "own", "本人の線はそのまま")
        XCTAssertEqual(page.strokes.first?.points.count, 3)
        // 消しゴムが効くキャンバス（書くレイヤー）に入り、印は付かない。
        XCTAssertEqual(try XCTUnwrap(page.canvas).drawing.strokes.count, 4)
        XCTAssertTrue(try XCTUnwrap(page.canvas).isUserInteractionEnabled)
        XCTAssertTrue(page.strokes.allSatisfy { page.layerSettings.layerID(of: $0) == page.layerSettings.activeInkLayerID })
        XCTAssertEqual(page.layerSettings.inkLayers.count, 1, "レイヤーを増やさない")
        // 1回で解説の分だけ戻り、やり直せる。
        undo.undo()
        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes.map(\.id), ["own"])
        undo.redo()
        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes.count, 4)
    }

    func testUndoAllNeverTakesThePersonsLaterStrokes() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        func grouped(_ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }
        let page = makePage([], undo)
        let ink = ExplainInk()
        grouped { _ = ink.add([stroke(200)], to: page, undo: undo, run: 1) }
        // 本人が後から書いた。
        grouped {
            var drawing = page.canvas!.drawing
            drawing.strokes.append(contentsOf: page.canvasDrawing(from: [stroke(700)]).strokes)
            page.replaceDrawing(drawing, actionName: "本人の線")
        }
        XCTAssertFalse(ink.undoAll(run: 1, undo: undo) { _ in XCTFail("戻さない"); return true })
        XCTAssertEqual(page.strokes.count, 2)
        // その後の解説の線は、別の1回になる。
        grouped { _ = ink.add([stroke(900)], to: page, undo: undo, run: 1) }
        undo.undo()
        page.syncStrokesFromCanvas()
        XCTAssertEqual(page.strokes.count, 2)
    }

    func testALockedLayerIsLeftAlone() {
        let undo = UndoManager()
        let page = makePage([], undo)
        page.layerSettings.updateInkLayer(id: PageLayerSettings.baseLayerID) { $0.locked = true }
        XCTAssertFalse(ExplainInk().add([stroke(200)], to: page, undo: undo, run: 1))
        XCTAssertTrue(page.strokes.isEmpty)
    }
}
