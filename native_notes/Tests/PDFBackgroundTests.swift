import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 編集画面の PDF の背景（細かさの決め方・対応表の読み込み・裏での描画・ページへの敷き方）。
@MainActor
final class PDFBackgroundTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-background-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makePDF() throws -> URL {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let data = renderer.pdfData { context in
            context.beginPage()
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
            context.beginPage()
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
        }
        let url = directory.appendingPathComponent("note.pdf")
        try data.write(to: url)
        return url
    }

    private func writeMap(_ map: [String: Int]) throws -> URL {
        let url = directory.appendingPathComponent("note.pages.json")
        try JSONEncoder().encode(map).write(to: url)
        return url
    }

    // MARK: 細かさ

    func testResolutionMatchesTheScreenAndRoundsUpToAStep() {
        let a4 = PDFPageSize(width: 595, height: 842)
        // 画面の幅 595 点・Retina 2倍 → 1点あたり 2 ピクセル。
        XCTAssertEqual(PDFBackgroundResolution.pixelsPerPoint(viewWidth: 595, displayScale: 2, pageSize: a4), 2)
        // 少しだけ大きい時は、次の段（3）に丸める。
        XCTAssertEqual(PDFBackgroundResolution.pixelsPerPoint(viewWidth: 650, displayScale: 2, pageSize: a4), 3)
        // 縮小した時は小さい段で済ませる。
        XCTAssertEqual(PDFBackgroundResolution.pixelsPerPoint(viewWidth: 297, displayScale: 2, pageSize: a4), 1)
    }

    func testResolutionIsCappedSoOnePageDoesNotUseTooMuchMemory() {
        let a4 = PDFPageSize(width: 595, height: 842)
        let ppp = PDFBackgroundResolution.pixelsPerPoint(viewWidth: 595 * 5, displayScale: 2, pageSize: a4)
        let pixels = 595 * ppp * 842 * ppp
        XCTAssertLessThanOrEqual(pixels, PDFPageBackgrounds.maxPixelsPerPage)
        XCTAssertGreaterThanOrEqual(ppp, 3)
    }

    func testResolutionHandlesEmptySizes() {
        XCTAssertEqual(
            PDFBackgroundResolution.pixelsPerPoint(viewWidth: 0, displayScale: 2, pageSize: PDFPageSize(width: 595, height: 842)),
            PDFBackgroundResolution.steps[0]
        )
        XCTAssertEqual(
            PDFBackgroundResolution.pixelsPerPoint(viewWidth: 500, displayScale: 2, pageSize: PDFPageSize(width: 0, height: 0)),
            PDFBackgroundResolution.steps[0]
        )
    }

    func testPDFPageSizeIsRecoveredFromTheNotePageSize() {
        // 読み込み時に 150dpi にしたページ（A4 なら 1240×1754 前後）から、PDF の点に戻せる。
        let size = PDFBackgroundResolution.pdfPageSize(imageSize: CGSize(width: 1240, height: 1754))
        XCTAssertEqual(size.width, 1240 * 72 / 150, accuracy: 0.001)
        XCTAssertEqual(size.height, 1754 * 72 / 150, accuracy: 0.001)
    }

    // MARK: 読み込み

    func testLoadReturnsNilWithoutAPDF() throws {
        let map = try writeMap(["p1": 0])
        XCTAssertNil(PDFPageBackgrounds.load(pdfURL: directory.appendingPathComponent("none.pdf"), pageMapURL: map))
    }

    func testLoadDropsPagesThatPointOutsideThePDF() throws {
        let pdf = try makePDF()
        let map = try writeMap(["p1": 0, "p2": 1, "bad": 7, "neg": -1])
        let backgrounds = try XCTUnwrap(PDFPageBackgrounds.load(pdfURL: pdf, pageMapURL: map))
        XCTAssertEqual(backgrounds.pdfPageIndex(pageID: "p1"), 0)
        XCTAssertEqual(backgrounds.pdfPageIndex(pageID: "p2"), 1)
        XCTAssertFalse(backgrounds.hasBackground(pageID: "bad"))
        XCTAssertFalse(backgrounds.hasBackground(pageID: "neg"))
        XCTAssertFalse(backgrounds.hasBackground(pageID: "blank"))
    }

    // MARK: 描画

    func testRenderDrawsTheMappedPageAtTheWantedResolution() throws {
        let backgrounds = try XCTUnwrap(PDFPageBackgrounds.load(pdfURL: try makePDF(), pageMapURL: try writeMap(["p2": 1])))
        backgrounds.setWanted(["p2": 1])
        let done = expectation(description: "描けた")
        let box = ResultBox()
        backgrounds.render(pageID: "p2", pixelsPerPoint: 1) { rendered in
            box.value = rendered
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        let rendered = try XCTUnwrap(box.value)
        XCTAssertEqual(rendered.pixelsPerPoint, 1)
        XCTAssertEqual(rendered.image.width, 595)
        XCTAssertEqual(rendered.image.height, 842)
        // 2ページ目（青）が描かれている。
        let pixel = try XCTUnwrap(Self.centerPixel(of: rendered.image))
        XCTAssertLessThan(pixel.red, 40)
        XCTAssertGreaterThan(pixel.blue, 200)
        // 2回目は覚えている画像を使う。
        XCTAssertNotNil(backgrounds.cachedImage(pageID: "p2", pixelsPerPoint: 1))
    }

    func testRenderSkipsPagesThatAreNoLongerWanted() throws {
        let backgrounds = try XCTUnwrap(PDFPageBackgrounds.load(pdfURL: try makePDF(), pageMapURL: try writeMap(["p1": 0])))
        backgrounds.setWanted([:])
        let skipped = expectation(description: "描かない")
        skipped.isInverted = true
        backgrounds.render(pageID: "p1", pixelsPerPoint: 1) { _ in skipped.fulfill() }
        wait(for: [skipped], timeout: 1)
        XCTAssertNil(backgrounds.cachedImage(pageID: "p1", pixelsPerPoint: 1))
    }

    // MARK: ページへの敷き方

    func testPageShowsAndRemovesTheBackground() throws {
        let page = PageCanvasView(pageID: "p1", imageSize: CGSize(width: 1240, height: 1754), strokes: [], tool: .eraser)
        XCTAssertNil(page.backgroundImage)
        XCTAssertNil(page.backgroundPixelsPerPoint)

        let image = try XCTUnwrap(Self.solidImage())
        page.setBackground(RenderedBackground(image: image, pixelsPerPoint: 2))
        XCTAssertNotNil(page.backgroundImage)
        XCTAssertEqual(page.backgroundPixelsPerPoint, 2)

        page.setBackground(nil)
        XCTAssertNil(page.backgroundImage)
        XCTAssertNil(page.backgroundPixelsPerPoint)
    }

    // MARK: 道具

    private static func solidImage() -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }.cgImage
    }

    private static func centerPixel(of image: CGImage) -> (red: Int, green: Int, blue: Int)? {
        var data = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let x = CGFloat(image.width) / 2
        let y = CGFloat(image.height) / 2
        context.draw(image, in: CGRect(x: -x, y: -y, width: CGFloat(image.width), height: CGFloat(image.height)))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }
}

/// 裏から返った結果を受け取る入れ物（メインスレッドだけで触る）。
@MainActor
private final class ResultBox {
    var value: RenderedBackground?
}
