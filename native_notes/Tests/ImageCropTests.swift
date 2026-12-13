import CoreGraphics
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 取り込んだ画像の切り抜き・回転（ImageTransform.swift）、書類スキャンのページ（ScanPages）、
/// 苦手ヒートマップの計算（WeakHeatmap.spots）。
final class ImageCropTests: XCTestCase {
    private func assertPoint(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 1e-6, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, file: file, line: line)
    }

    private func assertCrop(_ a: CropRect, _ b: CropRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.left, b.left, accuracy: 1e-9, "left", file: file, line: line)
        XCTAssertEqual(a.top, b.top, accuracy: 1e-9, "top", file: file, line: line)
        XCTAssertEqual(a.right, b.right, accuracy: 1e-9, "right", file: file, line: line)
        XCTAssertEqual(a.bottom, b.bottom, accuracy: 1e-9, "bottom", file: file, line: line)
    }

    // MARK: 回転

    func testNormalizedDegrees() {
        XCTAssertEqual(ImageGeometry.normalizedDegrees(450), 90)
        XCTAssertEqual(ImageGeometry.normalizedDegrees(-90), 270)
        XCTAssertEqual(ImageGeometry.normalizedDegrees(360), 0)
        XCTAssertEqual(ImageGeometry.normalizedDegrees(.nan), 0)
    }

    func testRotateIsClockwiseOnScreen() {
        // y が下向きの画面で、右（1, 0）を時計回りに90度回すと下（0, 1）。
        assertPoint(ImageGeometry.rotate(CGPoint(x: 1, y: 0), around: .zero, degrees: 90), CGPoint(x: 0, y: 1))
        assertPoint(ImageGeometry.rotate(CGPoint(x: 12, y: 10), around: CGPoint(x: 10, y: 10), degrees: 180), CGPoint(x: 8, y: 10))
        // UIKit の回転（CGAffineTransform）と同じ向き。
        let t = CGAffineTransform(rotationAngle: .pi / 2)
        assertPoint(CGPoint(x: 1, y: 0).applying(t), CGPoint(x: 0, y: 1))
    }

    func testContainsAndCornersOfRotatedRect() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)   // 中心 (100, 50)
        // 回す前は中にある点が、90度回すと外になる（横長が縦長になる）。
        XCTAssertTrue(ImageGeometry.contains(rect, rotation: 0, point: CGPoint(x: 190, y: 50)))
        XCTAssertFalse(ImageGeometry.contains(rect, rotation: 90, point: CGPoint(x: 190, y: 50)))
        XCTAssertTrue(ImageGeometry.contains(rect, rotation: 90, point: CGPoint(x: 100, y: 140)))
        // 左上の角は、時計回りに90度回すと右上へ。
        assertPoint(ImageGeometry.cornerPoint(.topLeft, of: rect, rotation: 90), CGPoint(x: 150, y: -50))
        XCTAssertEqual(ImageGeometry.corner(of: rect, rotation: 90, near: CGPoint(x: 148, y: -48), radius: 10), .topLeft)
        XCTAssertNil(ImageGeometry.corner(of: rect, rotation: 90, near: CGPoint(x: 0, y: 0), radius: 10))
    }

    func testResizeRotatedKeepsOppositeCornerOnScreen() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let rotation = 30.0
        let anchorBefore = ImageGeometry.cornerPoint(.topLeft, of: rect, rotation: rotation)
        let resized = ImageGeometry.resized(rect, rotation: rotation, dragging: .bottomRight,
                                            by: CGPoint(x: 40, y: 25), minWidth: 24)
        let anchorAfter = ImageGeometry.cornerPoint(.topLeft, of: resized, rotation: rotation)
        assertPoint(anchorBefore, anchorAfter, accuracy: 1e-6)
        // 縦横比は保つ。
        XCTAssertEqual(resized.width / resized.height, 2, accuracy: 1e-9)
        XCTAssertGreaterThan(resized.width, rect.width)
        // 回していなければ、前の計算と同じ。
        let plain = ImageGeometry.resized(rect, rotation: 0, dragging: .bottomRight, by: CGPoint(x: 40, y: 25), minWidth: 24)
        XCTAssertEqual(plain, ImageGeometry.resized(rect, dragging: .bottomRight, to: CGPoint(x: 240, y: 125), minWidth: 24))
    }

    // MARK: 切り抜く範囲

    func testCropRectDragClampsAndKeepsMinimum() {
        let full = CropRect.full
        assertCrop(full.dragged(.left, dx: 0.3, dy: 0), CropRect(left: 0.3, top: 0, right: 1, bottom: 1))
        // 反対の辺を越えない（一番小さい辺は minSide）。
        assertCrop(full.dragged(.topLeft, dx: 2, dy: 2), CropRect(left: 1 - CropRect.minSide, top: 1 - CropRect.minSide, right: 1, bottom: 1))
        // 外へは出ない。
        assertCrop(full.dragged(.right, dx: 0.5, dy: 0), full)
        // 中をつかむと形を保って動き、端で止まる。
        let small = CropRect(left: 0.2, top: 0.2, right: 0.6, bottom: 0.5)
        assertCrop(small.dragged(.move, dx: 0.9, dy: -0.9), CropRect(left: 0.6, top: 0, right: 1, bottom: 0.3))
    }

    func testCropRectHandlePicking() {
        let r = CropRect(left: 0.2, top: 0.2, right: 0.8, bottom: 0.8)
        let tol = CGSize(width: 0.05, height: 0.05)
        XCTAssertEqual(r.handle(at: CGPoint(x: 0.21, y: 0.19), tolerance: tol), .topLeft)
        XCTAssertEqual(r.handle(at: CGPoint(x: 0.79, y: 0.81), tolerance: tol), .bottomRight)
        XCTAssertEqual(r.handle(at: CGPoint(x: 0.5, y: 0.2), tolerance: tol), .top)
        XCTAssertEqual(r.handle(at: CGPoint(x: 0.81, y: 0.5), tolerance: tol), .right)
        XCTAssertEqual(r.handle(at: CGPoint(x: 0.5, y: 0.5), tolerance: tol), .move)
        XCTAssertNil(r.handle(at: CGPoint(x: 0.05, y: 0.5), tolerance: tol))
    }

    func testDisplayedAndSourceRectsRoundTrip() {
        let displayed = CropRect(left: 0.1, top: 0.2, right: 0.5, bottom: 0.9)
        for turns in -1...5 {
            let source = ImageCropGeometry.sourceRect(fromDisplayed: displayed, quarterTurns: turns)
            assertCrop(ImageCropGeometry.displayedRect(fromSource: source, quarterTurns: turns), displayed)
            XCTAssertGreaterThan(source.width, 0)
            XCTAssertGreaterThan(source.height, 0)
        }
        // 時計回り90度: 見えている左上の角は、元の画像の左下。
        let corner = CropRect(left: 0, top: 0, right: 0.25, bottom: 0.5)
        assertCrop(ImageCropGeometry.sourceRect(fromDisplayed: corner, quarterTurns: 1),
                   CropRect(left: 0, top: 0.75, right: 0.5, bottom: 1))
        // 180度: 見えている左上は元の右下。
        assertCrop(ImageCropGeometry.sourceRect(fromDisplayed: corner, quarterTurns: 2),
                   CropRect(left: 0.75, top: 0.5, right: 1, bottom: 1))
        // 270度（左に90度）: 見えている左上は元の右上。
        assertCrop(ImageCropGeometry.sourceRect(fromDisplayed: corner, quarterTurns: 3),
                   CropRect(left: 0.5, top: 0, right: 1, bottom: 0.25))
    }

    func testRotatedSizeAndQuarterTurns() {
        XCTAssertEqual(ImageCropGeometry.rotatedSize(CGSize(width: 4, height: 3), quarterTurns: 1), CGSize(width: 3, height: 4))
        XCTAssertEqual(ImageCropGeometry.rotatedSize(CGSize(width: 4, height: 3), quarterTurns: 2), CGSize(width: 4, height: 3))
        XCTAssertEqual(ImageCropGeometry.normalizedTurns(-1), 3)
        XCTAssertEqual(ImageCropGeometry.normalizedTurns(5), 1)
        XCTAssertEqual(ImageCropGeometry.quarterTurns(of: 90), 1)
        XCTAssertEqual(ImageCropGeometry.quarterTurns(of: -90), 3)
        XCTAssertEqual(ImageCropGeometry.quarterTurns(of: 45), 0)
    }

    func testPixelRectClamps() {
        XCTAssertEqual(ImageCropGeometry.pixelRect(CropRect(left: 0.25, top: 0, right: 0.75, bottom: 0.5), imageWidth: 100, imageHeight: 40),
                       CGRect(x: 25, y: 0, width: 50, height: 20))
        // 1画素より小さくしない・外へ出ない。
        let tiny = ImageCropGeometry.pixelRect(CropRect(left: 1, top: 1, right: 1, bottom: 1), imageWidth: 10, imageHeight: 10)
        XCTAssertEqual(tiny, CGRect(x: 9, y: 9, width: 1, height: 1))
    }

    // MARK: 画素への焼き込み

    /// 左半分が赤・右半分が青の画像（幅 w・高さ h）。
    private func halfRedHalfBlue(width w: Int, height h: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: w / 2, y: 0, width: w - w / 2, height: h))
        return context.makeImage()!
    }

    /// 画像の (x, y)（左上が原点）の画素の赤・青。
    private func redBlue(_ image: CGImage, x: Int, y: Int) -> (red: UInt8, blue: UInt8) {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // ビットマップの1行目が画像の上（CGContext に描いた画像は、メモリでは上の行から並ぶ）。
        let i = (y * w + x) * 4
        return (pixels[i], pixels[i + 2])
    }

    func testRenderCropsToTheChosenHalf() throws {
        let image = halfRedHalfBlue(width: 40, height: 20)
        let right = try XCTUnwrap(ImageCropGeometry.render(image, crop: CropRect(left: 0.5, top: 0, right: 1, bottom: 1), quarterTurns: 0))
        XCTAssertEqual(right.width, 20)
        XCTAssertEqual(right.height, 20)
        let center = redBlue(right, x: 10, y: 10)
        XCTAssertGreaterThan(center.blue, 200)
        XCTAssertLessThan(center.red, 50)
    }

    func testRenderRotatesClockwise() throws {
        // 左が赤・右が青の横長を時計回りに90度回すと、縦長で上が赤・下が青。
        let image = halfRedHalfBlue(width: 40, height: 20)
        let rotated = try XCTUnwrap(ImageCropGeometry.render(image, crop: .full, quarterTurns: 1))
        XCTAssertEqual(rotated.width, 20)
        XCTAssertEqual(rotated.height, 40)
        let top = redBlue(rotated, x: 10, y: 5)
        let bottom = redBlue(rotated, x: 10, y: 35)
        XCTAssertGreaterThan(top.red, 200)
        XCTAssertGreaterThan(bottom.blue, 200)
        // 左に90度（3回）なら、上が青・下が赤。
        let left = try XCTUnwrap(ImageCropGeometry.render(image, crop: .full, quarterTurns: 3))
        XCTAssertGreaterThan(redBlue(left, x: 10, y: 5).blue, 200)
        XCTAssertGreaterThan(redBlue(left, x: 10, y: 35).red, 200)
    }

    func testCroppedNoteKeepsCenterAndAddsRotation() {
        let note = ImageNote(id: "a", rect: CGRect(x: 100, y: 100, width: 200, height: 100), imageKey: "old.jpg", rotation: 270)
        let cropped = ImageCropGeometry.croppedNote(note, crop: CropRect(left: 0, top: 0, right: 0.5, bottom: 0.5),
                                                    addedQuarterTurns: 1, newKey: "new.jpg")
        XCTAssertEqual(cropped.id, "a")
        XCTAssertEqual(cropped.imageKey, "new.jpg")
        XCTAssertEqual(cropped.rect, CGRect(x: 150, y: 125, width: 100, height: 50))
        XCTAssertEqual(cropped.rotation, 0)
    }

    func testRotationIsWrittenToJSON() throws {
        let note = ImageNote(id: "a", rect: CGRect(x: 0, y: 0, width: 10, height: 10), imageKey: "k.png",
                             rotation: ImageGeometry.normalizedDegrees(-90))
        let data = try JSONEncoder().encode(note)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((object["rotation"] as? NSNumber)?.doubleValue, 270)
        XCTAssertEqual(try JSONDecoder().decode(ImageNote.self, from: data).rotation, 270)
    }

    // MARK: 書類スキャン

    func testScanPagesUseImageSizeAndInsertAfterCurrent() {
        let images = [
            ImportedImage(key: "s1.jpg", pixelWidth: 1500, pixelHeight: 2048),
            ImportedImage(key: "s2.jpg", pixelWidth: 2048, pixelHeight: 1500),
        ]
        let pages = ScanPages.pages(from: images)
        XCTAssertEqual(pages.map(\.imageKey), ["s1.jpg", "s2.jpg"])
        XCTAssertEqual(pages[0].imageWidth, 1500)
        XCTAssertEqual(pages[0].imageHeight, 2048)
        XCTAssertNotEqual(pages[0].id, pages[1].id)

        var document = StudyDocument.blank(title: "t")
        document.pages.append(StudyPage.blank())
        let firstID = document.pages[0].id
        let at = ScanPages.insert(pages, into: &document, at: 1)
        XCTAssertEqual(at, 1)
        XCTAssertEqual(document.pages.count, 4)
        XCTAssertEqual(document.pages[0].id, firstID)
        XCTAssertEqual(document.pages[1].imageKey, "s1.jpg")
        XCTAssertEqual(document.pages[2].imageKey, "s2.jpg")
        // 範囲の外は端に寄せる。
        XCTAssertEqual(ScanPages.insert([StudyPage.blank()], into: &document, at: 99), 4)
    }

    func testScanNoteTitle() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9))!
        XCTAssertEqual(ScanPages.noteTitle(now: date, calendar: calendar), "スキャン 12/12")
    }

    // MARK: 苦手ヒートマップ

    func testHeatmapSpotsOnlyForWrongStickers() {
        var never = MarkerSticker(id: "n", rect: CGRect(x: 0, y: 0, width: 100, height: 20), color: MarkerPalette.defaultColor)
        never.extra = MarkerSticker.newRecordFields
        var once = MarkerSticker(id: "o", rect: CGRect(x: 100, y: 100, width: 100, height: 20), color: MarkerPalette.defaultColor)
        once.extra = MarkerSticker.newRecordFields
        once.extra["ok"] = .number(3)
        once.extra["ng"] = .number(1)
        var always = MarkerSticker(id: "a", rect: CGRect(x: 0, y: 300, width: 50, height: 20), color: MarkerPalette.defaultColor)
        always.extra["ng"] = .number(2)

        let spots = WeakHeatmap.spots(stickers: [never, once, always], pageWidth: 1000)
        XCTAssertEqual(spots.count, 2)
        // 枠はページの幅の 2.5%（25）だけ広げる。
        XCTAssertEqual(spots[0].rect, CGRect(x: 75, y: 75, width: 150, height: 70))
        // まちがえた割合 1/4 → 0.18 + 0.25 × 0.42。
        XCTAssertEqual(spots[0].strength, 0.18 + 0.25 * 0.42, accuracy: 1e-9)
        // 全部まちがえた → 一番濃い 0.60。
        XCTAssertEqual(spots[1].strength, 0.60, accuracy: 1e-9)

        var document = StudyDocument.blank(title: "t")
        document.pages[0].stickers = [never, once, always]
        XCTAssertEqual(WeakHeatmap.weakStickerCount(in: document), 2)
    }
}
