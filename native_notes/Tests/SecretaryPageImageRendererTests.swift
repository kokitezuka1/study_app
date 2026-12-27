import UIKit
import XCTest
@testable import PrintNoteNotes

/// page_image の絵そのもの（色を読んで、重なりと大きさを確かめる）。
final class SecretaryPageImageRendererTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("page-image-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var renderer: SecretaryPageImageRenderer {
        SecretaryPageImageRenderer(imageDirectory: folder, pdfURL: folder.appendingPathComponent("none.pdf"),
                                   pageMapURL: folder.appendingPathComponent("none.json"))
    }

    /// 上半分が青、下半分が緑のプリント（上下が逆になっていないかも分かる）。
    private func makePage(background: Bool = true) throws -> StudyPage {
        var page = StudyPage.blank(id: "p1")
        page.imageWidth = 1000
        page.imageHeight = 1400
        guard background else { return page }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1400), format: format).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 700))
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 700, width: 1000, height: 700))
        }
        try png.write(to: folder.appendingPathComponent("print.png"))
        page.imageKey = "print.png"
        return page
    }

    /// 絵の、割合 (x, y) の所の色。
    private func color(_ image: SecretaryPageImage, _ x: Double, _ y: Double) throws -> (r: Int, g: Int, b: Int) {
        let cg = try XCTUnwrap(UIImage(data: image.jpeg)?.cgImage)
        XCTAssertEqual(cg.width, image.width)
        XCTAssertEqual(cg.height, image.height)
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(cg, in: CGRect(x: -x * Double(cg.width), y: -(1 - y) * Double(cg.height),
                                        width: Double(cg.width), height: Double(cg.height)))
        }
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    func testBackgroundIsUprightAndTheSizeIsLimited() throws {
        let image = try XCTUnwrap(renderer.image(SecretaryPageImageRequest(noteID: "n", page: makePage())))
        XCTAssertEqual(image.height, 1568)
        XCTAssertEqual(image.width, 1120)
        XCTAssertLessThanOrEqual(image.jpeg.count, SecretaryPageImageRenderer.maxBytes)
        XCTAssertFalse(image.backgroundMissing)
        let top = try color(image, 0.5, 0.2), bottom = try color(image, 0.5, 0.8)
        XCTAssertGreaterThan(top.b, 180)
        XCTAssertLessThan(top.g, 80)
        XCTAssertGreaterThan(bottom.g, 180)
        XCTAssertLessThan(bottom.b, 80)
    }

    func testPensMarkersAndStickersAreAllDrawn() throws {
        var page = try makePage(background: false)
        page.strokes = [
            Stroke(id: "pen", color: 0xFFFF0000, width: 60, isMarker: false,
                   points: [CGPoint(x: 100, y: 200), CGPoint(x: 500, y: 200), CGPoint(x: 900, y: 200)]),
            Stroke(id: "marker", color: 0x80FFE000, width: 80, isMarker: true,
                   points: [CGPoint(x: 100, y: 500), CGPoint(x: 500, y: 500), CGPoint(x: 900, y: 500)]),
        ]
        page.stickers = [
            MarkerSticker(id: "hidden", rect: CGRect(x: 100, y: 800, width: 800, height: 100), color: 0xFF0000FF),
            MarkerSticker(id: "shown", rect: CGRect(x: 100, y: 1100, width: 800, height: 100), color: 0xFF0000FF),
            MarkerSticker.band(points: [CGPoint(x: 100, y: 1300), CGPoint(x: 900, y: 1300)], width: 60, color: 0xFF0000FF, id: "band"),
        ]
        let image = try XCTUnwrap(renderer.image(SecretaryPageImageRequest(noteID: "n", page: page, revealedStickers: ["shown"])))
        XCTAssertFalse(image.backgroundMissing)
        let pen = try color(image, 0.5, 200.0 / 1400)
        XCTAssertGreaterThan(pen.r, 180)
        XCTAssertLessThan(pen.g, 100)
        let marker = try color(image, 0.5, 500.0 / 1400)
        XCTAssertGreaterThan(marker.r, 180)
        XCTAssertLessThan(marker.b, 220, "蛍光ペンも描く")
        let hidden = try color(image, 0.5, 850.0 / 1400), shown = try color(image, 0.5, 1150.0 / 1400)
        XCTAssertLessThan(hidden.r, 40)
        XCTAssertGreaterThan(shown.r, 120, "めくってある付箋は薄い")
        XCTAssertLessThan(shown.r, 200)
        let band = try color(image, 0.5, 1300.0 / 1400)
        XCTAssertLessThan(band.r, 40)
        let blank = try color(image, 0.5, 0.02)
        XCTAssertGreaterThan(min(blank.r, blank.g, blank.b), 240)
    }

    func testBlackInkStaysBlackInDarkMode() throws {
        var page = try makePage(background: false)
        page.strokes = [Stroke(id: "pen", color: 0xFF000000, width: 60, isMarker: false,
                               points: [CGPoint(x: 100, y: 700), CGPoint(x: 500, y: 700), CGPoint(x: 900, y: 700)])]
        var made: SecretaryPageImage?
        UITraitCollection(userInterfaceStyle: .dark).performAsCurrent {
            made = renderer.image(SecretaryPageImageRequest(noteID: "n", page: page))
        }
        let ink = try color(try XCTUnwrap(made), 0.5, 0.5)
        XCTAssertLessThan(max(ink.r, ink.g, ink.b), 80)
    }

    func testCropEnlargesThatPart() throws {
        let crop = CGRect(x: 0, y: 0.4, width: 0.5, height: 0.2)
        let image = try XCTUnwrap(renderer.image(SecretaryPageImageRequest(noteID: "n", page: makePage(), crop: crop)))
        // 500×280 の枠を、長い辺 1568 まで大きくする。
        XCTAssertEqual(image.width, 1568)
        XCTAssertEqual(image.height, 878)
        XCTAssertGreaterThan(try color(image, 0.5, 0.1).b, 180)
        XCTAssertGreaterThan(try color(image, 0.5, 0.9).g, 180)
    }

    func testAMissingBackgroundFileIsReported() throws {
        var page = try makePage(background: false)
        page.imageKey = "not-here.png"
        let image = try XCTUnwrap(renderer.image(SecretaryPageImageRequest(noteID: "n", page: page)))
        XCTAssertTrue(image.backgroundMissing)
    }
}
