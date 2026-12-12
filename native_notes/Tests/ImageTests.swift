import CoreGraphics
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 画像（段2b）: JSON の形（Dart の ImageNote と同じキー・知らない項目は持って書き戻す）、
/// 取り込み（縮める・透ける画像は PNG）、ノートを消した時の画像の後始末、位置と大きさの計算、
/// 拡大しても画像と線の相対位置が同じこと。
@MainActor
final class ImageTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("image-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func numbers(_ value: Any?) -> [Double]? {
        (value as? [NSNumber])?.map(\.doubleValue)
    }

    /// 写真のような不透明の画像（JPEG）。
    private func opaqueImageData(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.jpegData(compressionQuality: 0.9)!
    }

    /// 透ける部分がある画像（PNG）。
    private func transparentImageData(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        }
        return image.pngData()!
    }

    // MARK: JSON

    func testImageNoteEncodesDartKeysAndRoundsNumbers() throws {
        let note = ImageNote(id: "img1", rect: CGRect(x: 10.456, y: 20, width: 300, height: 200), imageKey: "a.jpg")
        let object = try jsonObject(try NoteJSON.encoder().encode(note))
        XCTAssertEqual(object["id"] as? String, "img1")
        XCTAssertEqual(numbers(object["rect"]), [10.46, 20, 300, 200])
        XCTAssertEqual(object["imageKey"] as? String, "a.jpg")
        XCTAssertEqual(Set(object.keys), ["id", "rect", "imageKey"], "回転が0のときは書かない（Dart と同じ）")
    }

    func testRotationIsReadAndWrittenBackWhenNotZero() throws {
        let text = #"{"id":"r","rect":[0,0,10,10],"imageKey":"k.png","rotation":30}"#
        let note = try NoteJSON.decoder().decode(ImageNote.self, from: Data(text.utf8))
        XCTAssertEqual(note.rotation, 30)
        let object = try jsonObject(try NoteJSON.encoder().encode(note))
        XCTAssertEqual(object["rotation"] as? Double, 30)
    }

    func testUnknownKeysAreKeptAndWrittenBack() throws {
        let text = #"{"id":"i","rect":[1,2,3,4],"imageKey":"k.jpg","futureKey":{"a":[1,"x",true,null]},"zoom":1.5}"#
        let note = try NoteJSON.decoder().decode(ImageNote.self, from: Data(text.utf8))
        XCTAssertEqual(note.extra["zoom"], .number(1.5))
        let object = try jsonObject(try NoteJSON.encoder().encode(note))
        XCTAssertEqual(object["zoom"] as? Double, 1.5, "知らない項目を捨てている")
        let future = try XCTUnwrap(object["futureKey"] as? [String: Any])
        XCTAssertEqual((future["a"] as? [Any])?.count, 4)
    }

    func testStudyPageReadsAndWritesDartImageNotes() throws {
        let text = #"{"id":"p","img":"","w":1240,"h":1754,"strokes":[],"imageNotes":[{"id":"i","rect":[100,200,300,150],"imageKey":"k.jpg"}]}"#
        let page = try NoteJSON.decoder().decode(StudyPage.self, from: Data(text.utf8))
        XCTAssertEqual(page.imageNotes.map(\.rect), [CGRect(x: 100, y: 200, width: 300, height: 150)])
        let object = try jsonObject(try NoteJSON.encoder().encode(page))
        XCTAssertEqual((object["imageNotes"] as? [Any])?.count, 1)
    }

    // MARK: 取り込み（縮める・形式）

    func testLargePhotoIsShrunkToTheDisplaySizeAndKeepsAspect() throws {
        let store = try ImageStore(directory: root)
        let imported = try XCTUnwrap(ImageStore.importImage(opaqueImageData(width: 4000, height: 3000), into: store.directory))
        XCTAssertEqual(imported.pixelWidth, 2048)
        XCTAssertEqual(imported.pixelHeight, 1536)
        XCTAssertTrue(imported.key.hasSuffix(".jpg"), "写真は JPEG")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url(for: imported.key).path))
    }

    func testSmallImageIsNotEnlarged() throws {
        let store = try ImageStore(directory: root)
        let imported = try XCTUnwrap(ImageStore.importImage(opaqueImageData(width: 300, height: 200), into: store.directory))
        XCTAssertEqual(imported.pixelWidth, 300)
        XCTAssertEqual(imported.pixelHeight, 200)
    }

    func testImageWithTransparencyIsStoredAsPNG() throws {
        let store = try ImageStore(directory: root)
        let imported = try XCTUnwrap(ImageStore.importImage(transparentImageData(width: 300, height: 200), into: store.directory))
        XCTAssertTrue(imported.key.hasSuffix(".png"), "透ける画像は PNG のまま")
    }

    func testUnreadableDataIsRejected() throws {
        let store = try ImageStore(directory: root)
        XCTAssertNil(ImageStore.importImage(Data("not an image".utf8), into: store.directory))
    }

    // MARK: 消す（ノートを消すと、そのノートの画像も消える）

    func testDeletingNoteRemovesItsImageFiles() throws {
        let store = try DocumentStore(directory: root.appendingPathComponent("notes", isDirectory: true))
        var document = try store.create(title: "画像の後始末")
        let imported = try XCTUnwrap(ImageStore.importImage(opaqueImageData(width: 400, height: 300), into: store.images.directory))
        document.pages[0].imageNotes = [ImageNote(id: "i", rect: CGRect(x: 0, y: 0, width: 100, height: 75), imageKey: imported.key)]
        try DocumentStore.encodeAndWrite(document, to: store.directory.appendingPathComponent("\(document.id).json"))
        let imagePath = store.images.url(for: imported.key).path
        XCTAssertTrue(FileManager.default.fileExists(atPath: imagePath))

        try store.delete(id: document.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: imagePath), "ノートを消したのに画像が残っている")
    }

    // MARK: 位置・大きさの計算

    func testFittedKeepsAspectAndNeverEnlarges() {
        let big = ImageGeometry.fitted(natural: CGSize(width: 4000, height: 3000), within: CGSize(width: 620, height: 877))
        XCTAssertEqual(big.width, 620, accuracy: 0.001)
        XCTAssertEqual(big.height, 465, accuracy: 0.001)
        let small = ImageGeometry.fitted(natural: CGSize(width: 100, height: 50), within: CGSize(width: 620, height: 877))
        XCTAssertEqual(small, CGSize(width: 100, height: 50))
    }

    func testResizeFromBottomRightKeepsTheTopLeftCorner() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let result = ImageGeometry.resized(rect, dragging: .bottomRight, to: CGPoint(x: 400, y: 130), minWidth: 24)
        XCTAssertEqual(result, CGRect(x: 100, y: 100, width: 300, height: 150), "縦横比（2対1）を保つ")
    }

    func testResizeFromTopLeftKeepsTheBottomRightCorner() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let result = ImageGeometry.resized(rect, dragging: .topLeft, to: CGPoint(x: 50, y: 60), minWidth: 24)
        XCTAssertEqual(result, CGRect(x: 50, y: 75, width: 250, height: 125))
    }

    func testResizeStopsAtMinimumWidth() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let result = ImageGeometry.resized(rect, dragging: .bottomRight, to: CGPoint(x: 101, y: 101), minWidth: 24)
        XCTAssertEqual(result.width, 24)
        XCTAssertEqual(result.height, 12)
        XCTAssertEqual(result.origin, CGPoint(x: 100, y: 100))
    }

    func testCornerIsFoundOnlyNearACorner() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(ImageGeometry.corner(of: rect, near: CGPoint(x: 101, y: 99), radius: 10), .topLeft)
        XCTAssertEqual(ImageGeometry.corner(of: rect, near: CGPoint(x: 300, y: 200), radius: 10), .bottomRight)
        XCTAssertNil(ImageGeometry.corner(of: rect, near: CGPoint(x: 200, y: 150), radius: 10), "真ん中は角ではない")
    }
}

/// 画像と線の拡大（段2b）。拡大の前後で、画像と線の位置が、ページの中で同じ割合のところにあること。
@MainActor
final class ImageLayoutTests: XCTestCase {
    /// 変わった知らせを受け取るだけの相手。
    private final class Spy: PageCanvasDelegate {
        var imageChanges: [[ImageNote]] = []
        var selections = 0
        func pageCanvas(_ page: PageCanvasView, didChangeStrokes strokes: [Stroke]) {}
        func pageCanvas(_ page: PageCanvasView, didChangeImagesFrom before: [ImageNote]) {
            imageChanges.append(before)
        }
        func pageCanvasDidSelectImage(_ page: PageCanvasView) {
            selections += 1
        }
        func pageCanvas(_ page: PageCanvasView, didChangeStickersFrom before: [MarkerSticker]) {}
        func pageCanvas(_ page: PageCanvasView, didToggleRevealOf stickerID: String) {}
        func pageCanvasDidSelectSticker(_ page: PageCanvasView) {}
    }

    private let imageSize = CGSize(width: 1240, height: 1754)
    private var spy: Spy!

    private func makePage(_ notes: [ImageNote] = [], strokes: [Stroke] = []) -> PageCanvasView {
        let page = PageCanvasView(
            pageID: "p",
            imageSize: imageSize,
            strokes: strokes,
            tool: .pen(PenSettings(color: 0xFF000000, width: 3)),
            imageNotes: notes
        )
        spy = Spy()
        page.delegate = spy
        return page
    }

    private func layout(_ page: PageCanvasView, width: CGFloat) {
        page.frame = CGRect(x: 0, y: 0, width: width, height: width * imageSize.height / imageSize.width)
        page.layoutIfNeeded()
    }

    func testImageAndInkKeepTheirRelativePositionWhenZoomed() throws {
        let note = ImageNote(id: "i", rect: CGRect(x: 100, y: 200, width: 400, height: 300), imageKey: "missing.jpg")
        let point = CGPoint(x: 900, y: 1200)
        let stroke = Stroke(id: "s", color: 0xFF000000, width: 6, isMarker: false, points: [CGPoint(x: 150, y: 250), point])
        let page = makePage([note], strokes: [stroke])

        for width: CGFloat in [620, 1860] {   // 1倍と3倍
            layout(page, width: width)
            page.attachCanvas(undoManager: UndoManager())
            page.layoutIfNeeded()

            let canvas = try XCTUnwrap(page.canvas)
            XCTAssertEqual(canvas.drawing.strokes.count, 1, "線が読み込まれていない")
            let imageRect = try XCTUnwrap(page.displayedImageRect(id: "i"))

            // 画像の左端は、ページの幅のうち rect.minX / 画像の幅 の所にある。
            XCTAssertEqual(imageRect.minX / page.bounds.width, note.rect.minX / imageSize.width, accuracy: 0.0005, "画像の位置が \(width) で合わない")
            XCTAssertEqual(imageRect.width / page.bounds.width, note.rect.width / imageSize.width, accuracy: 0.0005)
            // 線の点は、キャンバスの拡大率で描かれるので、ページの幅のうち point.x / 画像の幅 の所にある。
            XCTAssertEqual(canvas.zoomScale * point.x / page.bounds.width, point.x / imageSize.width, accuracy: 0.0005, "線の位置が \(width) で合わない")
            page.detachCanvas()
            page.setImageNotes([note])
        }
    }

    func testImageHitTestingPicksTheFrontmostImage() {
        let back = ImageNote(id: "back", rect: CGRect(x: 0, y: 0, width: 400, height: 400), imageKey: "a.jpg")
        let front = ImageNote(id: "front", rect: CGRect(x: 100, y: 100, width: 200, height: 200), imageKey: "b.jpg")
        let page = makePage([back, front])
        layout(page, width: 620)
        let inside = CGPoint(x: 150 * 620 / 1240, y: 150 * 620 / 1240)
        XCTAssertEqual(page.imageID(at: inside), "front")
        XCTAssertNil(page.imageID(at: CGPoint(x: 600, y: 800)))
    }

    func testAddingAnImageSelectsItAndReportsTheChange() {
        let page = makePage()
        layout(page, width: 620)
        page.addImage(ImageNote(id: "new", rect: CGRect(x: 10, y: 10, width: 100, height: 100), imageKey: "k.jpg"))
        XCTAssertEqual(page.selectedImageID, "new")
        XCTAssertEqual(spy.selections, 1)
        XCTAssertEqual(spy.imageChanges.last?.count, 0, "貼る前の状態（空）を知らせる")
    }

    func testFrontAndBackChangeTheOrder() {
        let a = ImageNote(id: "a", rect: CGRect(x: 0, y: 0, width: 50, height: 50), imageKey: "a.jpg")
        let b = ImageNote(id: "b", rect: CGRect(x: 0, y: 0, width: 50, height: 50), imageKey: "b.jpg")
        let page = makePage([a, b])
        layout(page, width: 620)
        page.selectImage("a")
        page.bringSelectedImageToFront()
        XCTAssertEqual(page.imageNotes.map(\.id), ["b", "a"])
        page.sendSelectedImageToBack()
        XCTAssertEqual(page.imageNotes.map(\.id), ["a", "b"])
        XCTAssertEqual(spy.imageChanges.count, 2)
    }

    func testDeletingTheSelectedImageReportsItsPreviousList() {
        let a = ImageNote(id: "a", rect: CGRect(x: 0, y: 0, width: 50, height: 50), imageKey: "a.jpg")
        let page = makePage([a])
        layout(page, width: 620)
        page.selectImage("a")
        page.deleteSelectedImage()
        XCTAssertTrue(page.imageNotes.isEmpty)
        XCTAssertNil(page.selectedImageID)
        XCTAssertEqual(spy.imageChanges.last?.map(\.id), ["a"])
    }
}
