import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// ノート内検索（今のアプリの note_search_panel.dart・page_text_layout.dart と同じ働き）。
final class NoteSearchTests: XCTestCase {
    private func line(_ text: String, x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 10) -> TextLine {
        let chars = text.enumerated().map { i, _ in CGRect(x: x + CGFloat(i) * width, y: y, width: width, height: 12) }
        return TextLine(text: text, bounds: chars.reduce(CGRect.null) { $0.union($1) }, chars: chars)
    }

    func testNormalizesWidthCaseAndSpaces() {
        XCTAssertEqual(SearchText.normalize("ＡＢＣ　１２ x\tY"), "abc12xy")
        XCTAssertEqual(SearchText.normalize("ひらがな"), "ひらがな")
    }

    func testFindAllReturnsTheUnionOfMatchedCharacters() {
        let layout = PageTextLayout([line("The Apple pie", x: 100, y: 50)])
        let rects = layout.findAll("ａｐｐｌｅ")
        XCTAssertEqual(rects.count, 1)
        XCTAssertEqual(rects[0], CGRect(x: 140, y: 50, width: 50, height: 12))
        // 2か所。
        XCTAssertEqual(PageTextLayout([line("abab ab")]).findAll("ab").count, 3)
        XCTAssertTrue(layout.findAll(" ").isEmpty)
    }

    func testLinesAreInReadingOrder() {
        let layout = PageTextLayout([line("右", x: 200, y: 10), line("下", x: 0, y: 100), line("左", x: 0, y: 12)])
        XCTAssertEqual(layout.lines.map(\.text), ["左", "右", "下"])
        XCTAssertEqual(layout.fullText, "左\n右\n下")
    }

    func testMismatchedCharacterBoxesAreSpreadEvenly() {
        let l = TextLine(text: "abcd", bounds: CGRect(x: 0, y: 0, width: 40, height: 10), chars: [])
        XCTAssertEqual(l.chars.count, 4)
        XCTAssertEqual(l.chars[2], CGRect(x: 20, y: 0, width: 10, height: 10))
    }

    func testReadsTheStoredLayoutBlob() throws {
        let json: [String: Any] = [
            "v": 1,
            "lines": [
                ["t": "ab", "b": [0.1, 0.2, 0.2, 0.05], "c": [0.1, 0.2, 0.1, 0.05, 0.2, 0.2, 0.1, 0.05]],
                ["t": "bad", "b": [0, 0, 0.1, 0.1], "c": [0, 0, 0.1, 0.1]],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let layout = try XCTUnwrap(PageTextLayout(blob: data, width: 1000, height: 2000))
        XCTAssertEqual(layout.lines.count, 1, "文字の数と枠の数が合わない行は捨てる")
        XCTAssertEqual(layout.lines[0].chars[1].minX, 200, accuracy: 0.001)
        XCTAssertEqual(layout.lines[0].bounds.minY, 400, accuracy: 0.001)
        XCTAssertNil(PageTextLayout(blob: Data("{\"v\":2}".utf8), width: 1, height: 1))
    }

    func testSearchCountsEverySourceAndMakesSnippets() {
        var a = StudyPage.blank(id: "a")
        a.extra["txt"] = .string("一次関数のグラフ。一次関数の式。")
        a.textNotes = [TextNote(id: "t", rect: CGRect(x: 5, y: 5, width: 50, height: 20), text: "一次関数", color: TextNote.defaultColor, fontSize: 20)]
        var b = StudyPage.blank(id: "b")
        b.extra["handwrittenText"] = .string("二次関数")
        let c = StudyPage.blank(id: "c")
        let layouts = ["c": PageTextLayout([line("一次関数 と 二次関数")])]

        let hits = NoteSearch.search("一次関数", pages: [a, b, c], layouts: layouts)
        XCTAssertEqual(hits.map(\.pageIndex), [0, 2])
        XCTAssertEqual(hits.map(\.count), [3, 1])
        XCTAssertTrue(hits[0].snippet.contains("一次関数"))

        XCTAssertEqual(NoteSearch.search("関数", pages: [a, b, c], layouts: layouts, onlyPage: 1).map(\.pageIndex), [1])
        XCTAssertTrue(NoteSearch.search("  ", pages: [a], layouts: [:]).isEmpty)
    }

    func testSnippetCutsAroundTheMatch() {
        let text = String(repeating: "あ", count: 60) + "目印" + String(repeating: "い", count: 60)
        let snippet = NoteSearch.snippet(text, ratio: 60.0 / 122.0)
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("…"))
        XCTAssertTrue(snippet.contains("目印"))
    }

    func testSteppingWrapsAround() {
        XCTAssertEqual(NoteSearch.step(from: nil, by: 1, total: 3), 0)
        XCTAssertEqual(NoteSearch.step(from: nil, by: -1, total: 3), 2)
        XCTAssertEqual(NoteSearch.step(from: 2, by: 1, total: 3), 0)
        XCTAssertEqual(NoteSearch.step(from: 0, by: -1, total: 3), 2)
        XCTAssertNil(NoteSearch.step(from: nil, by: 1, total: 0))

        let hits = [
            NoteSearchHit(pageIndex: 0, pageID: "a", snippet: "", count: 2),
            NoteSearchHit(pageIndex: 3, pageID: "b", snippet: "", count: 1),
        ]
        XCTAssertEqual(NoteSearch.locate(1, in: hits)?.hit, 0)
        XCTAssertEqual(NoteSearch.locate(1, in: hits)?.within, 1)
        XCTAssertEqual(NoteSearch.locate(2, in: hits)?.hit, 1)
        XCTAssertNil(NoteSearch.locate(3, in: hits))
    }

    func testHighlightsIncludeTextBoxes() {
        var page = StudyPage.blank(id: "p")
        page.textNotes = [TextNote(id: "t", rect: CGRect(x: 5, y: 6, width: 70, height: 20), text: "Mitochondria", color: TextNote.defaultColor, fontSize: 20)]
        let layout = PageTextLayout([line("mitochondria is", x: 0, y: 300)])
        let rects = NoteSearch.highlightRects("MITO", page: page, layout: layout)
        XCTAssertEqual(rects.count, 2)
        XCTAssertTrue(rects.contains(CGRect(x: 5, y: 6, width: 70, height: 20)))
    }

    func testTheSignatureChangesWithHandwriting() {
        var page = StudyPage.blank(id: "p")
        let before = PageTextIndex.signature(page)
        page.strokes = [Stroke(id: "s", color: 0xFF000000, width: 3, isMarker: false, points: [CGPoint(x: 1, y: 2)])]
        XCTAssertNotEqual(PageTextIndex.signature(page), before)
        let withInk = PageTextIndex.signature(page)
        page.strokes.append(Stroke(id: "m", color: 0x80FFFF00, width: 20, isMarker: true, points: [CGPoint(x: 5, y: 5)]))
        XCTAssertEqual(PageTextIndex.signature(page), withInk, "蛍光ペンは読み取りに使わない")
    }

    /// PDF の文字は、ページの画像座標（左上が原点）の行になる。
    func testReadsTextFromAPDFPage() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Photosynthesis" as NSString).draw(at: CGPoint(x: 40, y: 50), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            ("Second line" as NSString).draw(at: CGPoint(x: 40, y: 400), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
        }
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        // ノートの座標は PDF の点の 2 倍の大きさとする。
        let lines = PageTextIndex.pdfLines(page, imageSize: CGSize(width: 800, height: 1200))
        let first = try XCTUnwrap(lines.first { $0.text.contains("Photosynthesis") })
        XCTAssertEqual(first.bounds.minX, 80, accuracy: 12)
        XCTAssertEqual(first.bounds.midY, 2 * (50 + 14), accuracy: 30)
        let layout = PageTextLayout(lines)
        XCTAssertEqual(layout.lines.first?.text.contains("Photosynthesis"), true)
        XCTAssertEqual(layout.findAll("second").count, 1)
        XCTAssertGreaterThan(layout.findAll("second")[0].minY, 700)
    }

    /// 写真のページは Vision で読む（端末の中だけ）。
    func testRecognizesPrintedTextInAnImage() throws {
        let size = CGSize(width: 1200, height: 400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            ("HELLO 2026" as NSString).draw(at: CGPoint(x: 100, y: 120), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 120)])
        }.cgImage!
        let lines = PageTextIndex.recognize((image, 1))
        try XCTSkipIf(lines.isEmpty, "この環境では Vision の文字読み取りが動かない")
        let layout = PageTextLayout(lines)
        let rects = layout.findAll("hello")
        XCTAssertEqual(rects.count, 1)
        XCTAssertEqual(rects[0].minX, 100, accuracy: 40)
        XCTAssertLessThan(rects[0].minY, 250)
    }
}
