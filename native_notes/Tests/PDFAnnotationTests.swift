import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 書き込みを PDF の注釈として書き出す・読み込む（GoodNotes・マークアップ・ほかの iPad との行き来）。
@MainActor
final class PDFAnnotationTests: XCTestCase {
    private let k = CGFloat(NotePageGeometry.pixelsPerPoint)
    private var cleanup: [URL] = []

    override func tearDown() {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
        cleanup = []
        super.tearDown()
    }

    private func temporaryURL(_ name: String = "pdf") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("annot-\(UUID().uuidString).\(name)")
        cleanup.append(url)
        return url
    }

    private func assertPoint(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 0.01,
                             _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, "x \(message)", file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, "y \(message)", file: file, line: line)
    }

    // MARK: 座標

    func testCoordinatesFollowCropBoxAndEachRotation() {
        let crop = CGRect(x: 10, y: 20, width: 300, height: 400)
        // 回転なし: cropBox の左上（10, 420）がノートの原点、右下（310, 20）が (300, 400)×k。
        let r0 = NotePDFCoordinates(cropBox: crop, rotation: 0)
        assertPoint(CGPoint(x: 10, y: 420).applying(r0.pageToNote), .zero)
        assertPoint(CGPoint(x: 310, y: 20).applying(r0.pageToNote), CGPoint(x: 300 * k, y: 400 * k))
        XCTAssertEqual(r0.displaySize, CGSize(width: 300, height: 400))

        // 時計回りに 90 度: 見た目は 400×300。元の左上は右上へ、元の左下は左上へ。
        let r90 = NotePDFCoordinates(cropBox: crop, rotation: 90)
        XCTAssertEqual(r90.displaySize, CGSize(width: 400, height: 300))
        assertPoint(CGPoint(x: 10, y: 420).applying(r90.pageToNote), CGPoint(x: 400 * k, y: 0))
        assertPoint(CGPoint(x: 10, y: 20).applying(r90.pageToNote), .zero)
        assertPoint(CGPoint(x: 310, y: 420).applying(r90.pageToNote), CGPoint(x: 400 * k, y: 300 * k))

        // 180 度: 元の左上は右下へ。
        let r180 = NotePDFCoordinates(cropBox: crop, rotation: 180)
        assertPoint(CGPoint(x: 10, y: 420).applying(r180.pageToNote), CGPoint(x: 300 * k, y: 400 * k))
        assertPoint(CGPoint(x: 310, y: 20).applying(r180.pageToNote), .zero)

        // 270 度（-90 と同じ）: 元の左上は左下へ。
        let r270 = NotePDFCoordinates(cropBox: crop, rotation: -90)
        XCTAssertEqual(r270.quarterTurn, 270)
        assertPoint(CGPoint(x: 10, y: 420).applying(r270.pageToNote), CGPoint(x: 0, y: 300 * k))
        assertPoint(CGPoint(x: 310, y: 420).applying(r270.pageToNote), .zero)
        XCTAssertEqual(NotePDFCoordinates(cropBox: crop, rotation: 450).quarterTurn, 90)
    }

    func testCoordinatesRoundTripAndBoardOrigin() {
        let points = [CGPoint(x: 12, y: 34), CGPoint(x: 250, y: 399), CGPoint(x: 300, y: 21)]
        for rotation in [0, 90, 180, 270] {
            let c = NotePDFCoordinates(cropBox: CGRect(x: 10, y: 20, width: 300, height: 400), rotation: rotation,
                                       origin: CGPoint(x: -50, y: -60))
            for p in points {
                assertPoint(p.applying(c.pageToNote).applying(c.noteToPage), p, accuracy: 0.001, "回転 \(rotation)")
            }
            // 長さは 150/72 倍（回転しても同じ）。
            XCTAssertEqual(NotePDFCoordinates.lengthScale(of: c.pageToNote), k, accuracy: 0.0001)
        }
        // ページの外に広げた書き出し: ページの左上はノートの (-50, -60)。
        let board = NotePDFCoordinates(cropBox: CGRect(x: 0, y: 0, width: 100, height: 100), rotation: 0,
                                       origin: CGPoint(x: -50, y: -60))
        assertPoint(CGPoint(x: 0, y: 100).applying(board.pageToNote), CGPoint(x: -50, y: -60))
        assertPoint(CGPoint(x: -50, y: -60).applying(board.noteToPage), CGPoint(x: 0, y: 100))
    }

    // MARK: 注釈を作る

    func testInkAnnotationUsesPageCoordinatesWidthAndMarkerOpacity() throws {
        let toPage = NotePDFCoordinates(cropBox: CGRect(x: 0, y: 0, width: 595, height: 842), rotation: 0).noteToPage
        let pen = Stroke(id: "p", color: 0xFF1E_63D6, width: 6, isMarker: false,
                         points: [CGPoint(x: 150, y: 150), CGPoint(x: 300, y: 450)])
        let ink = try XCTUnwrap(NotePDFAnnotations.inkAnnotation(for: pen, noteToPage: toPage))
        XCTAssertEqual(NotePDFAnnotations.subtype(of: ink), "ink")
        let width = 6 / k
        XCTAssertEqual(try XCTUnwrap(ink.border).lineWidth, width, accuracy: 0.001)
        // 点はページの座標（y が上向き）: (150,150)px → (72, 842-72)、(300,450)px → (144, 842-216)。
        let expected = CGRect(x: 72, y: 842 - 216, width: 72, height: 144).insetBy(dx: -width, dy: -width)
        XCTAssertEqual(ink.bounds.minX, expected.minX, accuracy: 0.01)
        XCTAssertEqual(ink.bounds.minY, expected.minY, accuracy: 0.01)
        XCTAssertEqual(ink.bounds.width, expected.width, accuracy: 0.01)
        XCTAssertEqual(ink.bounds.height, expected.height, accuracy: 0.01)
        XCTAssertEqual(ink.color.cgColor.alpha, 1, accuracy: 0.01)

        let marker = Stroke(id: "m", color: 0xFFFF_EB3B, width: 30, isMarker: true,
                            points: [CGPoint(x: 100, y: 100), CGPoint(x: 500, y: 100)])
        let highlight = try XCTUnwrap(NotePDFAnnotations.inkAnnotation(for: marker, noteToPage: toPage))
        XCTAssertEqual(highlight.color.cgColor.alpha, NotePDFAnnotations.markerOpacity, accuracy: 0.01)

        let empty = Stroke(id: "e", color: 0xFF00_0000, width: 2, isMarker: false, points: [])
        XCTAssertNil(NotePDFAnnotations.inkAnnotation(for: empty, noteToPage: toPage))
    }

    func testFreeTextSkipsRotatedAndEmptyBoxes() {
        let toPage = NotePDFCoordinates(cropBox: CGRect(x: 0, y: 0, width: 595, height: 842), rotation: 0).noteToPage
        var note = TextNote(id: "t", rect: CGRect(x: 100, y: 100, width: 400, height: 80), text: "メモ", color: 0xFF20_2124, fontSize: 36)
        XCTAssertNotNil(NotePDFAnnotations.freeTextAnnotation(for: note, noteToPage: toPage))
        note.rotation = 15
        XCTAssertNil(NotePDFAnnotations.freeTextAnnotation(for: note, noteToPage: toPage))
        note.rotation = 0
        note.text = ""
        XCTAssertNil(NotePDFAnnotations.freeTextAnnotation(for: note, noteToPage: toPage))
    }

    func testOnlyUnfilledShapesInkLinesAndTextAreConvertible() {
        let bounds = CGRect(x: 50, y: 50, width: 100, height: 60)
        let square = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        XCTAssertTrue(NotePDFAnnotations.isConvertible(square))
        let filled = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        filled.interiorColor = .red
        XCTAssertFalse(NotePDFAnnotations.isConvertible(filled), "塗った図形は背景のまま")
        let note = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
        XCTAssertFalse(NotePDFAnnotations.isConvertible(note), "付箋のメモは背景のまま")
        let emptyText = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        XCTAssertFalse(NotePDFAnnotations.isConvertible(emptyText))
        let line = PDFAnnotation(bounds: bounds, forType: .line, withProperties: nil)
        XCTAssertTrue(NotePDFAnnotations.isConvertible(line))
    }

    func testPathOffsetTellsRelativeFromAbsolutePoints() {
        let bounds = CGRect(x: 300, y: 400, width: 50, height: 40)
        // 枠の左下からの点（PDFKit の形）。
        XCTAssertEqual(NotePDFAnnotations.pathOffset(for: [CGPoint(x: 5, y: 5), CGPoint(x: 45, y: 35)], bounds: bounds, tolerance: 2),
                       CGPoint(x: 300, y: 400))
        // ページの座標の点。
        XCTAssertEqual(NotePDFAnnotations.pathOffset(for: [CGPoint(x: 305, y: 405), CGPoint(x: 345, y: 435)], bounds: bounds, tolerance: 2),
                       .zero)
    }

    // MARK: 書き出し → 読み込み

    /// 文字（ベクター）と赤い四角のある1ページの PDF。
    private func makeSourcePDF(size: CGSize = CGSize(width: 595, height: 842)) throws -> URL {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
        let data = renderer.pdfData { context in
            context.beginPage()
            ("VECTOR PAGE" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            UIColor.red.setFill()
            context.fill(CGRect(x: 20, y: 120, width: 100, height: 60))
        }
        let url = temporaryURL()
        try data.write(to: url)
        return url
    }

    private struct Exported {
        var url: URL
        var document: StudyDocument
    }

    /// PDF から作った1ページのノートに書き込み、注釈として書き出す。
    private func exportAnnotated(writesAnnotations: Bool = true) throws -> Exported {
        let source = try makeSourcePDF()
        let importer = try PDFPageImporter(url: source)
        let mapped = try PDFNotePageMapping.makeNotePages(from: [.pdf(pageIndex: 0), .blank], pdfPageSizes: importer.pageSizes())
        var document = StudyDocument.blank(title: "注釈")
        document.pages = mapped.map(\.page)
        document.pages[0].strokes = [
            Stroke(id: "pen", color: 0xFFFF_0000, width: 12, isMarker: false,
                   points: [CGPoint(x: 200, y: 600), CGPoint(x: 500, y: 620), CGPoint(x: 900, y: 600)]),
            Stroke(id: "marker", color: 0xFFFF_EB3B, width: 30, isMarker: true,
                   points: [CGPoint(x: 200, y: 900), CGPoint(x: 900, y: 900)]),
        ]
        document.pages[0].textNotes = [
            TextNote(id: "t", rect: CGRect(x: 200, y: 1100, width: 500, height: 80), text: "メモ abc", color: 0xFF20_2124, fontSize: 36),
        ]
        document.pages[1].strokes = [
            Stroke(id: "blank", color: 0xFF00_0000, width: 4, isMarker: false,
                   points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)]),
        ]
        let vector = try XCTUnwrap(NotePDFVectorPages(url: source, pageMap: [document.pages[0].id: 0]))
        let url = temporaryURL()
        try NotePDFAnnotationExporter.write(
            document, to: url, layers: NotePDFLayers(), background: nil, vectorPages: vector,
            writesAnnotations: writesAnnotations, progress: Progress(totalUnitCount: 3)
        )
        return Exported(url: url, document: document)
    }

    private func annotations(_ page: PDFPage, _ type: String) -> [PDFAnnotation] {
        page.annotations.filter { NotePDFAnnotations.subtype(of: $0) == type }
    }

    func testAnnotatedExportKeepsVectorPageAndWritesEditableAnnotations() throws {
        let exported = try exportAnnotated()
        let out = try XCTUnwrap(PDFDocument(url: exported.url))
        XCTAssertEqual(out.pageCount, 2)
        let first = try XCTUnwrap(out.page(at: 0))
        // 元の PDF の文字は、画像ではなく文字のまま残る。
        XCTAssertTrue((first.string ?? "").contains("VECTOR PAGE"), "元のページがベクターのまま残っていない")
        XCTAssertEqual(first.bounds(for: .mediaBox).width, 595, accuracy: 0.5)
        XCTAssertEqual(annotations(first, "ink").count, 2, "線は1本ずつの ink 注釈")
        XCTAssertEqual(annotations(first, "freetext").count, 1)
        XCTAssertEqual(annotations(try XCTUnwrap(out.page(at: 1)), "ink").count, 1, "白紙のページの線も注釈")
        XCTAssertEqual(NotePDFAnnotations.convertibleCount(in: out), 4)

        // 赤い線（注釈）は、ノートで書いた所（y=600〜620px → 上から 288〜298pt あたり）に見える。
        let red = try redPixels(in: first)
        XCTAssertGreaterThan(red.count, 300, "注釈の線が見えない")
        // 元の PDF の赤い四角（上から 120〜180pt）と、線（約 293pt）の両方が赤い。線の分だけを数える。
        let lineRows = red.rows.filter { $0 > 240 * 2 && $0 < 340 * 2 }
        XCTAssertGreaterThan(lineRows.count, 300, "線が書いた所に見えない")
        let meanRow = Double(lineRows.reduce(0, +)) / Double(max(lineRows.count, 1))
        XCTAssertEqual(meanRow / 2, Double(610 / k), accuracy: 12)
    }

    func testRoundTripTurnsAnnotationsBackIntoStrokesAndText() throws {
        let exported = try exportAnnotated()
        let stripped = temporaryURL()
        let marks = try XCTUnwrap(NotePDFAnnotations.extractAndStrip(source: exported.url, destination: stripped))
        let page = try XCTUnwrap(marks[0])
        XCTAssertEqual(page.strokes.count, 2)
        XCTAssertEqual(page.texts.count, 1)
        XCTAssertEqual(marks[1]?.strokes.count, 1)

        let original = exported.document.pages[0]
        let pen = try XCTUnwrap(page.strokes.first { !$0.isMarker })
        let source = original.strokes[0]
        XCTAssertEqual(pen.width, source.width, accuracy: 0.2)
        XCTAssertEqual(ARGB.components(pen.color).red, 1, accuracy: 0.02)
        XCTAssertEqual(ARGB.components(pen.color).green, 0, accuracy: 0.02)
        XCTAssertEqual(ARGB.components(pen.color).alpha, 1, accuracy: 0.02)
        assertPoint(try XCTUnwrap(pen.points.first), source.points[0], accuracy: 1.5, "線の始まり")
        assertPoint(try XCTUnwrap(pen.points.last), source.points[2], accuracy: 1.5, "線の終わり")
        // 途中の点も、元の線の近く（曲線で戻ってきても、元の折れ線から大きく外れない）。
        for point in pen.points {
            XCTAssertTrue(point.y > 590 && point.y < 630 && point.x > 195 && point.x < 905, "外れた点 \(point)")
        }

        let marker = try XCTUnwrap(page.strokes.first { $0.isMarker }, "蛍光ペンは蛍光ペンとして戻る")
        XCTAssertEqual(marker.width, 30, accuracy: 0.3)
        XCTAssertEqual(ARGB.components(marker.color).alpha, 1, accuracy: 0.03)
        assertPoint(try XCTUnwrap(marker.points.first), CGPoint(x: 200, y: 900), accuracy: 1.5)

        let text = try XCTUnwrap(page.texts.first)
        XCTAssertEqual(text.text, "メモ abc")
        XCTAssertEqual(text.fontSize, 36, accuracy: 1.5)
        XCTAssertEqual(text.rect.minX, 200, accuracy: 2)
        XCTAssertEqual(text.rect.minY, 1100, accuracy: 2)
        XCTAssertEqual(text.boxStyle, 0)

        // 取り出した注釈は、背景にする PDF から外れる（二重に見えない）。元のページの文字は残る。
        let rest = try XCTUnwrap(PDFDocument(url: stripped))
        let restPage = try XCTUnwrap(rest.page(at: 0))
        XCTAssertEqual(NotePDFAnnotations.convertibleCount(in: rest), 0)
        XCTAssertTrue((restPage.string ?? "").contains("VECTOR PAGE"))
    }

    func testExportWithoutAnnotationsWritesOnlyTheVectorPages() throws {
        let exported = try exportAnnotated(writesAnnotations: false)
        let out = try XCTUnwrap(PDFDocument(url: exported.url))
        XCTAssertEqual(NotePDFAnnotations.convertibleCount(in: out), 0)
        XCTAssertTrue((out.page(at: 0)?.string ?? "").contains("VECTOR PAGE"))
        XCTAssertNil(NotePDFAnnotations.extractAndStrip(source: exported.url, destination: temporaryURL()),
                     "取り出す注釈が無ければ nil（元の PDF をそのまま使う）")
    }

    /// 回したページ（/Rotate 90）の注釈も、画面で見える所のノートの線になる。
    func testImportFromRotatedPageMatchesWhatIsShown() throws {
        let source = try makeSourcePDF(size: CGSize(width: 400, height: 600))
        let document = try XCTUnwrap(PDFDocument(url: source))
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = 90
        // 見た目（600×400 点）の左上寄りに、赤い横線を引く（ノートの座標で書いて、ページの座標に直す）。
        let coordinates = NotePDFCoordinates.of(page)
        XCTAssertEqual(coordinates.displaySize, CGSize(width: 600, height: 400))
        let stroke = Stroke(id: "r", color: 0xFFFF_0000, width: 20, isMarker: false,
                            points: [CGPoint(x: 300, y: 500), CGPoint(x: 1000, y: 500)])
        let ink = try XCTUnwrap(NotePDFAnnotations.inkAnnotation(for: stroke, noteToPage: coordinates.noteToPage))
        page.addAnnotation(ink)
        let rotatedURL = temporaryURL()
        XCTAssertTrue(document.write(to: rotatedURL))

        let reopened = try XCTUnwrap(PDFDocument(url: rotatedURL))
        let shown = try XCTUnwrap(reopened.page(at: 0))
        XCTAssertEqual(shown.rotation, 90)
        // PDFKit が描いた赤（元の四角は回って別の所。線は上から 500px = 240pt あたり）。
        let red = try redPixels(in: shown, box: .cropBox)
        let lineRows = red.rows.filter { $0 > 200 * 2 && $0 < 280 * 2 }
        XCTAssertGreaterThan(lineRows.count, 300, "回したページで線が見える所に無い")

        let marks = try XCTUnwrap(NotePDFAnnotations.extractAndStrip(source: rotatedURL, destination: temporaryURL()))
        let back = try XCTUnwrap(marks[0]?.strokes.first)
        assertPoint(try XCTUnwrap(back.points.first), stroke.points[0], accuracy: 1.5)
        assertPoint(try XCTUnwrap(back.points.last), stroke.points[1], accuracy: 1.5)
    }

    /// 背景をそのまま描く（drawVectorPage）と、PDFKit の見た目（回転・cropBox）と同じ所に描ける。
    func testVectorDrawingMatchesPDFKitForRotatedPages() throws {
        let source = try makeSourcePDF(size: CGSize(width: 400, height: 600))
        let document = try XCTUnwrap(PDFDocument(url: source))
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = 90
        let shown = try redPixels(in: page, box: .cropBox)
        XCTAssertGreaterThan(shown.count, 100)

        // drawVectorPage で 600×400 点のビットマップに描き、赤い所の真ん中を比べる。
        let width = 1200, height = 800
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: 2, y: 2)
        NotePDFAnnotationExporter.drawVectorPage(page, in: CGRect(x: 0, y: 0, width: 600, height: 400), context: context)
        let drawn = Self.red(in: pixels, width: width, height: height)
        XCTAssertGreaterThan(drawn.count, 100)
        XCTAssertEqual(drawn.meanRow, shown.meanRow, accuracy: 6)
        XCTAssertEqual(drawn.meanColumn, shown.meanColumn, accuracy: 6)
    }

    func testExportOptionsDefaultToFlattenedAndOnlyPDFUsesAnnotations() {
        let standard = NoteExportOptions.standardPDF
        XCTAssertFalse(standard.keepsInkAsAnnotations)
        XCTAssertFalse(standard.usesAnnotationExport)
        var options = NoteExportOptions(keepsInkAsAnnotations: true)
        XCTAssertTrue(options.usesAnnotationExport)
        options.format = .png
        XCTAssertFalse(options.usesAnnotationExport)
    }

    // MARK: 画素

    private struct RedPixels {
        var count: Int
        var rows: [Int]
        var meanRow: Double
        var meanColumn: Double
    }

    /// ページを2倍で描き（PDFKit の見た目。注釈も描く）、赤い画素を数える。行は上から。
    private func redPixels(in page: PDFPage, box: PDFDisplayBox = .mediaBox) throws -> RedPixels {
        let size = NotePDFCoordinates.of(page).displaySize
        let width = Int(size.width * 2), height = Int(size.height * 2)
        let image = try XCTUnwrap(page.thumbnail(of: CGSize(width: width, height: height), for: box).cgImage)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Self.red(in: pixels, width: width, height: height)
    }

    private static func red(in pixels: [UInt8], width: Int, height: Int) -> RedPixels {
        var rows: [Int] = []
        var columnSum = 0.0
        for row in 0..<height {
            for column in 0..<width {
                let i = (row * width + column) * 4
                if pixels[i] > 180, pixels[i + 1] < 100, pixels[i + 2] < 100 {
                    rows.append(row)
                    columnSum += Double(column)
                }
            }
        }
        let count = rows.count
        let meanRow = count == 0 ? 0 : Double(rows.reduce(0, +)) / Double(count)
        return RedPixels(count: count, rows: rows, meanRow: meanRow, meanColumn: count == 0 ? 0 : columnSum / Double(count))
    }
}
