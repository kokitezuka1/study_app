import UIKit
import XCTest
@testable import PrintNoteNotes

/// figure_add の図の絵（本物の描き方。Mac のシミュレーターで動かす）。
final class SecretaryFigureRendererTests: XCTestCase {
    @MainActor
    func testPictureIsTransparentAndHasTheLines() throws {
        let raw = try XCTUnwrap(SecretaryJSON.parse(Data(SecretaryFigureTests.throwFigures.utf8))?.array)
        for (i, item) in raw.enumerated() {
            let figure = try SecretaryFigureActions.figure(try XCTUnwrap(item.object))
            let drawing = try FigureLayout.drawing(figure, width: 400, height: nil, measure: FigureRenderer.measure)
            let image = try XCTUnwrap(FigureRenderer.png(drawing).flatMap { UIImage(data: $0) })
            // 目で見るために残す（テストの結果の添付）。
            let attachment = XCTAttachment(image: image)
            attachment.name = "図\(i + 1)"
            attachment.lifetime = .keepAlways
            add(attachment)

            let cg = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(Double(cg.width), 1200, accuracy: 1)
            XCTAssertEqual(try pixel(cg, x: 1, y: 1).alpha, 0, "何も無い所は透明")
            let k = Double(cg.width) / Double(drawing.size.width)
            let axis = CGPoint(x: Double(drawing.plot.minX) * k, y: Double(drawing.plot.midY) * k)
            XCTAssertGreaterThan(try pixel(cg, x: Int(axis.x), y: Int(axis.y)).alpha, 200, "縦の軸")
        }
    }

    @MainActor
    func testDarkPaperUsesALightLine() throws {
        let raw = try XCTUnwrap(SecretaryJSON.parse(Data(#"{"axes":false,"dark":true,"x":[0,2],"y":[0,2],"draw":[{"line":[[0,1],[2,1]],"w":4}]}"#.utf8))?.object)
        let drawing = try FigureLayout.drawing(try SecretaryFigureActions.figure(raw), width: 200, height: 100, measure: FigureRenderer.measure)
        let cg = try XCTUnwrap(FigureRenderer.png(drawing).flatMap { UIImage(data: $0)?.cgImage })
        XCTAssertGreaterThan(try pixel(cg, x: cg.width / 2, y: cg.height / 2).red, 200)
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> (red: Int, alpha: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            // CGContext は左下が原点。
            context.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
        }
        return (Int(bytes[0]), Int(bytes[3]))
    }
}
