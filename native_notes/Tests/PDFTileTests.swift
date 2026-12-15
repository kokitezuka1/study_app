import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 拡大した PDF の背景のタイル（並べ方・段の選び方・鍵・描き方・残し方）。
@MainActor
final class PDFTileTests: XCTestCase {
    private let a4 = PDFPageSize(width: 595, height: 842)
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-tiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 上半分が赤・下半分が青の A4 の PDF（1ページ）。
    private func makePDF() throws -> URL {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let data = renderer.pdfData { context in
            context.beginPage()
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 595, height: 421))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 421, width: 595, height: 421))
        }
        let url = directory.appendingPathComponent("tiles.pdf")
        try data.write(to: url)
        return url
    }

    // MARK: 段の選び方

    func testNoTilesWhileTheWholePageImageIsSharpEnough() {
        XCTAssertNil(PDFTileGeometry.level(needed: 2, base: 2))
        // 少し足りないだけ（15% まで）なら下の画像で済ませる。
        XCTAssertNil(PDFTileGeometry.level(needed: 3.4, base: 3))
        XCTAssertNil(PDFTileGeometry.level(needed: 0, base: 3))
        XCTAssertNil(PDFTileGeometry.level(needed: .infinity, base: 3))
    }

    func testLevelRoundsUpToTheNextStepAndIsCappedAtTheLargest() {
        XCTAssertEqual(PDFTileGeometry.level(needed: 3.5, base: 3), 4)
        XCTAssertEqual(PDFTileGeometry.level(needed: 4, base: 3), 4)
        XCTAssertEqual(PDFTileGeometry.level(needed: 13.9, base: 3), 16)
        XCTAssertEqual(PDFTileGeometry.level(needed: 500, base: 3), PDFTileGeometry.levels.last)
    }

    func testMaxZoomOnALargeIPadNeedsTilesFarBeyondTheWholePageCap() {
        // iPad 13インチ（幅 1032 点・2倍）で 5 倍に拡大: 1点あたり 17 ピクセルほど要る。
        let needed = PDFBackgroundResolution.neededPixelsPerPoint(viewWidth: 1032 * 5, displayScale: 2, pageSize: a4)
        let base = PDFBackgroundResolution.pixelsPerPoint(viewWidth: 1032 * 5, displayScale: 2, pageSize: a4)
        XCTAssertGreaterThan(needed, 17)
        XCTAssertLessThanOrEqual(595 * base * 842 * base, PDFPageBackgrounds.maxPixelsPerPage)
        XCTAssertEqual(PDFTileGeometry.level(needed: needed, base: base), 24)
    }

    // MARK: 並べ方

    func testGridCoversThePage() {
        // 2倍: 1枚 256 点。595 → 3列、842 → 4行。
        let grid = PDFTileGeometry.gridSize(pageSize: a4, level: 2)
        XCTAssertEqual(grid.columns, 3)
        XCTAssertEqual(grid.rows, 4)
        // ちょうど割り切れる時は、幅 0 の列を足さない。
        let exact = PDFTileGeometry.gridSize(pageSize: PDFPageSize(width: 512, height: 256), level: 2)
        XCTAssertEqual(exact.columns, 2)
        XCTAssertEqual(exact.rows, 1)
    }

    func testVisibleTilesAreThoseUnderTheVisibleRectCenterFirst() {
        // 2倍（1枚 256 点）で、(200, 200)〜(300, 300) は列 0〜1・行 0〜1 の4枚。
        let tiles = PDFTileGeometry.tiles(visible: CGRect(x: 200, y: 200, width: 100, height: 100), pageSize: a4, level: 2)
        XCTAssertEqual(Set(tiles), Set([
            PDFTile(level: 2, column: 0, row: 0), PDFTile(level: 2, column: 1, row: 0),
            PDFTile(level: 2, column: 0, row: 1), PDFTile(level: 2, column: 1, row: 1),
        ]))
        // 見えている所の真ん中（250, 250）に近い順。(0,0) の真ん中 (128, 128) が (1,1) の (384, 384) より近い。
        XCTAssertEqual(tiles.first, PDFTile(level: 2, column: 0, row: 0))

        let near = PDFTileGeometry.tiles(visible: CGRect(x: 300, y: 300, width: 100, height: 100), pageSize: a4, level: 2)
        XCTAssertEqual(near.first, PDFTile(level: 2, column: 1, row: 1))
    }

    func testVisibleRectIsClippedToThePage() {
        XCTAssertTrue(PDFTileGeometry.tiles(visible: CGRect(x: 700, y: 0, width: 100, height: 100), pageSize: a4, level: 2).isEmpty)
        XCTAssertTrue(PDFTileGeometry.tiles(visible: .null, pageSize: a4, level: 2).isEmpty)
        let all = PDFTileGeometry.tiles(visible: CGRect(x: -500, y: -500, width: 3000, height: 3000), pageSize: a4, level: 2)
        XCTAssertEqual(all.count, 12)
    }

    func testTooManyTilesAreCappedNearestFirst() {
        // 64倍でページ全体を見ると 75×106 枚。真ん中から上限の枚数だけ。
        let tiles = PDFTileGeometry.tiles(visible: CGRect(x: 0, y: 0, width: 595, height: 842), pageSize: a4, level: 64)
        XCTAssertEqual(tiles.count, PDFTileGeometry.maxTilesPerPage)
        let center = CGPoint(x: 297.5, y: 421)
        let first = PDFTileGeometry.rect(of: tiles[0], pageSize: a4)
        XCTAssertTrue(first.insetBy(dx: -1, dy: -1).contains(center))
    }

    func testEdgeTilesAreCutAtThePageEdge() {
        let last = PDFTile(level: 2, column: 2, row: 3)
        let rect = PDFTileGeometry.rect(of: last, pageSize: a4)
        XCTAssertEqual(rect.minX, 512, accuracy: 0.0001)
        XCTAssertEqual(rect.maxX, 595, accuracy: 0.0001)
        XCTAssertEqual(rect.minY, 768, accuracy: 0.0001)
        XCTAssertEqual(rect.maxY, 842, accuracy: 0.0001)
        let size = PDFTileGeometry.pixelSize(of: last, pageSize: a4)
        XCTAssertEqual(size.width, 166)
        XCTAssertEqual(size.height, 148)
        let inner = PDFTileGeometry.pixelSize(of: PDFTile(level: 2, column: 0, row: 0), pageSize: a4)
        XCTAssertEqual(inner.width, 512)
        XCTAssertEqual(inner.height, 512)
    }

    func testNeighbouringTilesShareTheirEdges() {
        let level = 24.0
        let left = PDFTileGeometry.rect(of: PDFTile(level: level, column: 3, row: 5), pageSize: a4)
        let right = PDFTileGeometry.rect(of: PDFTile(level: level, column: 4, row: 5), pageSize: a4)
        let below = PDFTileGeometry.rect(of: PDFTile(level: level, column: 3, row: 6), pageSize: a4)
        XCTAssertEqual(left.maxX, right.minX, accuracy: 0.000001)
        XCTAssertEqual(left.maxY, below.minY, accuracy: 0.000001)
    }

    // MARK: 鍵

    func testCacheKeysDifferByPageLevelAndPosition() {
        let tile = PDFTile(level: 4, column: 1, row: 2)
        let key = PDFTileGeometry.cacheKey(pdfPageIndex: 3, tile: tile)
        XCTAssertEqual(key, PDFTileGeometry.cacheKey(pdfPageIndex: 3, tile: PDFTile(level: 4, column: 1, row: 2)))
        XCTAssertNotEqual(key, PDFTileGeometry.cacheKey(pdfPageIndex: 4, tile: tile))
        XCTAssertNotEqual(key, PDFTileGeometry.cacheKey(pdfPageIndex: 3, tile: PDFTile(level: 6, column: 1, row: 2)))
        XCTAssertNotEqual(key, PDFTileGeometry.cacheKey(pdfPageIndex: 3, tile: PDFTile(level: 4, column: 2, row: 1)))
        // 列と行が入れ替わっても、数字の並びが同じにならない。
        XCTAssertNotEqual(
            PDFTileGeometry.cacheKey(pdfPageIndex: 1, tile: PDFTile(level: 2, column: 11, row: 1)),
            PDFTileGeometry.cacheKey(pdfPageIndex: 1, tile: PDFTile(level: 2, column: 1, row: 11))
        )
    }

    // MARK: 残し方（ちらつかない）

    func testOldLevelTilesStayUntilTheNewLevelIsComplete() {
        let visible = CGRect(x: 0, y: 0, width: 200, height: 200)
        let old = PDFTile(level: 2, column: 0, row: 0)
        let far = PDFTile(level: 2, column: 2, row: 3)
        let new1 = PDFTile(level: 4, column: 0, row: 0)
        let new2 = PDFTile(level: 4, column: 1, row: 0)
        let wanted: Set<PDFTile> = [new1, new2]

        // 新しい段がまだ1枚だけ: 見えている所の前の段のタイルは残す。見えていない所のは外す。
        let partial = PDFTileGeometry.tilesToKeep(shown: [old, far, new1], wanted: wanted, level: 4, visible: visible, pageSize: a4)
        XCTAssertEqual(partial, [old, new1])

        // そろったら前の段は外す。
        let complete = PDFTileGeometry.tilesToKeep(shown: [old, new1, new2], wanted: wanted, level: 4, visible: visible, pageSize: a4)
        XCTAssertEqual(complete, [new1, new2])

        // いまの段でも、見えなくなったタイルは外す。
        let scrolled = PDFTileGeometry.tilesToKeep(shown: [new1, new2], wanted: [new2], level: 4, visible: visible, pageSize: a4)
        XCTAssertEqual(scrolled, [new2])
    }

    // MARK: 描き方

    func testPageDrawRectPlacesTheRegionInTheBitmap() {
        let full = PDFTileGeometry.pageDrawRect(
            region: CGRect(x: 0, y: 0, width: 595, height: 842), pageSize: a4, pixelWidth: 1190, pixelHeight: 1684
        )
        XCTAssertEqual(full, CGRect(x: 0, y: 0, width: 1190, height: 1684))
        // 左上のタイル（y が下向きで 0〜256）: ビットマップ（y が上向き）の上端に、ページの上端が来る。
        let topLeft = PDFTileGeometry.pageDrawRect(
            region: CGRect(x: 0, y: 0, width: 256, height: 256), pageSize: a4, pixelWidth: 512, pixelHeight: 512
        )
        XCTAssertEqual(topLeft.minX, 0, accuracy: 0.0001)
        XCTAssertEqual(topLeft.maxY, 512, accuracy: 0.0001)
        XCTAssertEqual(topLeft.width, 1190, accuracy: 0.0001)
        // 右下のタイル: ページの右下の角がビットマップの右下（0）に来る。
        let bottomRight = PDFTileGeometry.pageDrawRect(
            region: CGRect(x: 512, y: 768, width: 83, height: 74), pageSize: a4, pixelWidth: 166, pixelHeight: 148
        )
        XCTAssertEqual(bottomRight.maxX, 166, accuracy: 0.0001)
        XCTAssertEqual(bottomRight.minY, 0, accuracy: 0.0001)
    }

    func testDrawingATileShowsTheRightPartOfThePage() throws {
        let document = try XCTUnwrap(PDFDocument(url: try makePDF()))
        let page = try XCTUnwrap(document.page(at: 0))
        // 上のタイルは赤、下のタイルは青。
        let top = try XCTUnwrap(PDFPageImporter.draw(page, pageSize: a4, region: CGRect(x: 100, y: 100, width: 100, height: 100),
                                                     pixelWidth: 400, pixelHeight: 400))
        XCTAssertEqual(top.width, 400)
        XCTAssertEqual(top.height, 400)
        let topPixel = try XCTUnwrap(Self.centerPixel(of: top))
        XCTAssertGreaterThan(topPixel.red, 200)
        XCTAssertLessThan(topPixel.blue, 40)
        let bottom = try XCTUnwrap(PDFPageImporter.draw(page, pageSize: a4, region: CGRect(x: 100, y: 700, width: 100, height: 100),
                                                        pixelWidth: 400, pixelHeight: 400))
        let bottomPixel = try XCTUnwrap(Self.centerPixel(of: bottom))
        XCTAssertLessThan(bottomPixel.red, 40)
        XCTAssertGreaterThan(bottomPixel.blue, 200)
    }

    func testRotatedPagesAreDrawnTurned() throws {
        let document = try XCTUnwrap(PDFDocument(url: try makePDF()))
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = 90
        // 時計回りに 90 度: 上半分（赤）が右半分に来る。見た目の大きさは 842×595。
        let size = PDFPageSize(width: 842, height: 595)
        let image = try XCTUnwrap(PDFPageImporter.draw(page, pageSize: size, region: CGRect(x: 0, y: 0, width: 842, height: 595),
                                                       pixelWidth: 842, pixelHeight: 595))
        let right = try XCTUnwrap(Self.pixel(of: image, x: 700, y: 300))
        let left = try XCTUnwrap(Self.pixel(of: image, x: 140, y: 300))
        XCTAssertGreaterThan(right.red, 200)
        XCTAssertGreaterThan(left.blue, 200)
    }

    func testWholePageImageHasTheRoundedSize() throws {
        let importer = try PDFPageImporter(url: try makePDF())
        let image = try importer.renderImage(pageAt: 0, pixelsPerPoint: 0.5)
        XCTAssertEqual(image.width, 298)
        XCTAssertEqual(image.height, 421)
    }

    // MARK: 裏で描く・重ねる

    func testRendererDrawsRequestedTilesAndRemembersThem() throws {
        let renderer = PDFTileRenderer(url: try makePDF())
        let tile = PDFTile(level: 2, column: 0, row: 0)
        let done = expectation(description: "描けた")
        let box = TileBox()
        renderer.request(owner: "a", pdfPageIndex: 0, pageSize: a4, tiles: [tile]) { drawn, rendered in
            box.tiles.append(drawn)
            box.size = (rendered.image.width, rendered.image.height)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(box.tiles, [tile])
        XCTAssertEqual(box.size?.0, 512)
        XCTAssertEqual(box.size?.1, 512)
        XCTAssertNotNil(renderer.cachedTile(pdfPageIndex: 0, tile: tile))
        XCTAssertNil(renderer.cachedTile(pdfPageIndex: 0, tile: PDFTile(level: 2, column: 1, row: 0)))

        renderer.purge()
        XCTAssertNil(renderer.cachedTile(pdfPageIndex: 0, tile: tile))
        XCTAssertEqual(renderer.pendingCount, 0)
    }

    func testNewRequestReplacesTheOwnersPendingTiles() throws {
        let renderer = PDFTileRenderer(url: try makePDF())
        // 描く前に取りやめれば、まだの分は残らない。
        renderer.request(owner: "a", pdfPageIndex: 0, pageSize: a4,
                         tiles: PDFTileGeometry.tiles(visible: CGRect(x: 0, y: 0, width: 595, height: 842), pageSize: a4, level: 16)) { _, _ in }
        renderer.request(owner: "a", pdfPageIndex: 0, pageSize: a4, tiles: []) { _, _ in }
        XCTAssertEqual(renderer.pendingCount, 0)
        renderer.request(owner: "b", pdfPageIndex: 0, pageSize: a4,
                         tiles: PDFTileGeometry.tiles(visible: CGRect(x: 0, y: 0, width: 595, height: 842), pageSize: a4, level: 16)) { _, _ in }
        renderer.cancel(owner: "b")
        XCTAssertEqual(renderer.pendingCount, 0)
    }

    func testTileViewShowsRememberedTilesAndClears() throws {
        let renderer = PDFTileRenderer(url: try makePDF())
        let tile = PDFTile(level: 2, column: 0, row: 0)
        let done = expectation(description: "描けた")
        renderer.request(owner: "warm", pdfPageIndex: 0, pageSize: a4, tiles: [tile]) { _, _ in done.fulfill() }
        wait(for: [done], timeout: 10)

        // 1点 = PDF の1点の大きさの絵。左上の 100×100 点だけ見えている。
        let view = PDFTileView(pdfPageIndex: 0, pageSize: a4, renderer: renderer)
        view.frame = CGRect(x: 0, y: 0, width: 595, height: 842)
        view.update(visible: CGRect(x: 0, y: 0, width: 100, height: 100), level: 2, rendersMissing: false)
        XCTAssertEqual(view.shownTiles, [tile])
        XCTAssertEqual(view.level, 2)

        // 段が変わっても、新しい段がそろうまで前の段を残す（描かないので、そろわない）。
        view.update(visible: CGRect(x: 0, y: 0, width: 100, height: 100), level: 4, rendersMissing: false)
        XCTAssertEqual(view.shownTiles, [tile])

        view.clear()
        XCTAssertEqual(view.shownTileCount, 0)
        XCTAssertNil(view.level)
    }

    func testPageCanvasInstallsAndRemovesTheTileView() throws {
        let renderer = PDFTileRenderer(url: try makePDF())
        let page = PageCanvasView(pageID: "p1", imageSize: CGSize(width: 1240, height: 1754), strokes: [], tool: .eraser)
        XCTAssertNil(page.pdfTileView)
        let view = page.installPDFTiles(pdfPageIndex: 0, pageSize: a4, renderer: renderer)
        XCTAssertTrue(page.pdfTileView === view)
        XCTAssertTrue(view.superview === page.backgroundView)
        page.removePDFTiles()
        XCTAssertNil(page.pdfTileView)
    }

    // MARK: 道具

    private static func centerPixel(of image: CGImage) -> (red: Int, green: Int, blue: Int)? {
        pixel(of: image, x: image.width / 2, y: image.height / 2)
    }

    /// (x, y) は左上が原点のピクセル。
    private static func pixel(of image: CGImage, x: Int, y: Int) -> (red: Int, green: Int, blue: Int)? {
        var data = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // CGContext は y が上向き: 左上から y ピクセル下の点は、下から (height - 1 - y)。
        let fromBottom = image.height - 1 - y
        context.draw(image, in: CGRect(x: -x, y: -fromBottom, width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }
}

/// 裏から返った結果を受け取る入れ物（メインスレッドだけで触る）。
@MainActor
private final class TileBox {
    var tiles: [PDFTile] = []
    var size: (Int, Int)?
}
