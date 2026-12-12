import CoreGraphics
import PencilKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 暗記マーカー（段2c）: JSON の形（Dart の Sticker と同じキー・知らない項目は持って書き戻す）、
/// なぞりから帯を作る計算と当たり判定、元に戻す、拡大しても帯と線が同じ場所にいること。
@MainActor
final class MarkerStickerTests: XCTestCase {
    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func numbers(_ value: Any?) -> [Double]? {
        (value as? [NSNumber])?.map(\.doubleValue)
    }

    private func decodeSticker(_ text: String) throws -> MarkerSticker {
        try JSONDecoder().decode(MarkerSticker.self, from: Data(text.utf8))
    }

    // MARK: JSON

    /// 今のアプリで書いた帯（mask・mw・復習の記録・ヒント）を読んで、書き戻しても項目が消えない。
    /// 前の鮮やかな色は、今のビンテージ調の色に置き換わる（Dart の読み込みと同じ）。
    func testReadsFlutterBandKeepsRecordFieldsAndMapsOldColor() throws {
        let text = """
        {"id":"st1","rect":[10,20,100,40],"color":4294951175,"mask":[15,25,50,30,100,35],"mw":12.5,
         "label":"語彙","ok":2,"ng":1,"lw":true,"at":"2026-12-11T10:00:00.000","ss":3,"due":null,
         "cs":"review","reps":4,"lapses":1,"fs":2.5,"fd":4.0,
         "hints":[{"id":"h1","color":4278190080,"width":2.0,"pts":[1,2,3,4]}]}
        """
        let band = try decodeSticker(text)
        XCTAssertTrue(band.isBand)
        XCTAssertEqual(band.rect, CGRect(x: 10, y: 20, width: 100, height: 40))
        XCTAssertEqual(band.mask, [CGPoint(x: 15, y: 25), CGPoint(x: 50, y: 30), CGPoint(x: 100, y: 35)])
        XCTAssertEqual(band.maskWidth, 12.5)
        XCTAssertEqual(band.color, 0xFFD4A84B, "前の鮮やかな黄は、今のビンテージ調の色に置き換わる")

        let data = try NoteJSON.encoder().encode(band)
        let object = try jsonObject(data)
        XCTAssertEqual(object["id"] as? String, "st1")
        XCTAssertEqual(numbers(object["rect"]), [10, 20, 100, 40])
        XCTAssertEqual(numbers(object["mask"]), [15, 25, 50, 30, 100, 35])
        XCTAssertEqual(object["mw"] as? Double, 12.5)
        XCTAssertEqual(object["label"] as? String, "語彙")
        XCTAssertEqual(object["ok"] as? Int, 2)
        XCTAssertEqual(object["cs"] as? String, "review")
        XCTAssertEqual(object["fs"] as? Double, 2.5)
        XCTAssertEqual((object["hints"] as? [Any])?.count, 1, "ヒントは読んだ形のまま残る")
        XCTAssertTrue(object["due"] is NSNull)
    }

    /// 四角形の付箋（mask が無い）は、帯として扱わず、枠だけで持つ。
    func testRectangleStickerHasNoMask() throws {
        let rect = try decodeSticker(#"{"id":"r1","rect":[1,2,30,40],"color":4293848814,"ok":0}"#)
        XCTAssertFalse(rect.isBand)
        XCTAssertNil(rect.mask)
        let object = try jsonObject(try NoteJSON.encoder().encode(rect))
        XCTAssertNil(object["mask"], "四角形に mask を書かない")
        XCTAssertNil(object["mw"])
    }

    /// 作ったばかりの帯は、Dart が読める形（復習の記録の既定値つき）で書く。
    func testNewBandWritesDartDefaults() throws {
        let band = MarkerSticker.band(points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 30)], width: 20, color: MarkerPalette.defaultColor, id: "b1")
        let object = try jsonObject(try NoteJSON.encoder().encode(band))
        XCTAssertEqual(object["ok"] as? Int, 0)
        XCTAssertEqual(object["ng"] as? Int, 0)
        XCTAssertEqual(object["lw"] as? Bool, false)
        XCTAssertEqual(object["cs"] as? String, "newCard")
        XCTAssertEqual(object["label"] as? String, "")
    }

    // MARK: 作り方と当たり判定

    /// 帯の枠は、なぞった点の範囲を太さの半分ずつ広げたもの。中心線は枠の左上からの相対座標。
    func testBandBoundsAndMaskRelativeToTopLeft() {
        let band = MarkerSticker.band(points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 30)], width: 20, color: 0xFF000000, id: "b")
        XCTAssertEqual(band.rect, CGRect(x: 0, y: 0, width: 60, height: 40))
        XCTAssertEqual(band.mask, [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 30)])
        XCTAssertEqual(band.centerline(), [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 30)])
    }

    /// 帯の中心線から太さの半分まで（指の余白を足すと、その分まで）が当たる。
    func testHitTestFollowsBandWidth() {
        let band = MarkerSticker.band(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)], width: 20, color: 0xFF000000, id: "b")
        XCTAssertTrue(band.contains(CGPoint(x: 200, y: 109)), "中心線から9だけ離れていれば当たる")
        XCTAssertFalse(band.contains(CGPoint(x: 200, y: 111)), "中心線から11離れていれば当たらない")
        XCTAssertTrue(band.contains(CGPoint(x: 200, y: 115), tolerance: 6), "余白を足すと当たる")
        XCTAssertFalse(band.contains(CGPoint(x: 200, y: 200)))
    }

    func testRectangleHitTestIsTheRect() {
        let rect = MarkerSticker(id: "r", rect: CGRect(x: 10, y: 10, width: 50, height: 20), color: 0xFF000000)
        XCTAssertTrue(rect.contains(CGPoint(x: 30, y: 20)))
        XCTAssertFalse(rect.contains(CGPoint(x: 70, y: 20)))
    }

    // MARK: ページの上で（描く・見せる・元に戻す・拡大）

    private func makePage(stickers: [MarkerSticker] = [], strokes: [Stroke] = []) -> PageCanvasView {
        let page = PageCanvasView(
            pageID: "p",
            imageSize: CGSize(width: 1240, height: 1754),
            strokes: strokes,
            tool: .marker(color: MarkerPalette.defaultColor),
            stickers: stickers
        )
        page.frame = CGRect(x: 0, y: 0, width: 620, height: 877)
        page.layoutIfNeeded()
        return page
    }

    private final class Recorder: PageCanvasDelegate {
        var stickerChanges: [[MarkerSticker]] = []
        var toggled: [String] = []
        var selectedSticker = 0
        func pageCanvas(_ page: PageCanvasView, didChangeStrokes strokes: [Stroke]) {}
        func pageCanvas(_ page: PageCanvasView, didChangeImagesFrom before: [ImageNote]) {}
        func pageCanvasDidSelectImage(_ page: PageCanvasView) {}
        func pageCanvas(_ page: PageCanvasView, didChangeStickersFrom before: [MarkerSticker]) {
            stickerChanges.append(before)
        }
        func pageCanvas(_ page: PageCanvasView, didToggleRevealOf stickerID: String) {
            toggled.append(stickerID)
        }
        func pageCanvasDidSelectSticker(_ page: PageCanvasView) {
            selectedSticker += 1
        }
    }

    /// なぞって帯を作ると、選ばれて、1回の変更として知らせる。元に戻す（before に戻す）と消える。
    func testBandIsAddedSelectedAndReportedForUndo() {
        let page = makePage()
        let recorder = Recorder()
        page.delegate = recorder
        page.addMarkerBand(points: [CGPoint(x: 200, y: 300), CGPoint(x: 800, y: 300)], color: MarkerPalette.defaultColor)

        XCTAssertEqual(page.stickers.count, 1)
        XCTAssertEqual(page.selectedStickerID, page.stickers[0].id)
        XCTAssertEqual(recorder.stickerChanges, [[]], "作る前の状態を1回だけ知らせる")
        XCTAssertNotNil(page.stickerViewFrame(id: page.stickers[0].id))

        page.setStickers(recorder.stickerChanges[0])
        XCTAssertTrue(page.stickers.isEmpty, "元に戻すと帯が消える")
        XCTAssertNil(page.selectedStickerID)
    }

    /// 見せる集合に入っている帯は「見えている」、入っていない帯は「隠れている」。
    func testRevealedStateIsReflectedOnTheBand() throws {
        let band = MarkerSticker.band(points: [CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 100)], width: 30, color: 0xFF6E8FA6, id: "b")
        let page = makePage(stickers: [band])
        let id = try XCTUnwrap(page.stickerID(at: CGPoint(x: 200 * 620 / 1240, y: 100 * 620 / 1240)))
        XCTAssertEqual(id, "b", "帯の上の点で、その帯が選ばれる")

        page.setRevealedStickerIDs(["b"])
        XCTAssertEqual(page.revealedStickerIDs, ["b"])
        page.setRevealedStickerIDs([])
        XCTAssertTrue(page.revealedStickerIDs.isEmpty)
    }

    /// 拡大（ページの幅が大きくなる）の前後で、帯の位置と大きさは、ページに対して同じ割合のまま。
    /// 線（PencilKit）も同じ画像座標にあるので、帯と線は同じ場所に重なる。
    func testBandAndInkStayInTheSameSpotWhenZoomed() throws {
        let stroke = Stroke(
            id: "s1", color: 0xFF000000, width: 3, isMarker: false,
            points: [CGPoint(x: 200, y: 300), CGPoint(x: 800, y: 320)], pressures: nil
        )
        let band = MarkerSticker.band(points: [CGPoint(x: 200, y: 300), CGPoint(x: 800, y: 320)], width: 60, color: 0xFFE53935, id: "b")
        let page = makePage(stickers: [band], strokes: [stroke])
        page.attachCanvas(undoManager: UndoManager())

        let before = try XCTUnwrap(page.stickerViewFrame(id: "b"))
        let pageBefore = page.bounds
        let canvasBefore = try XCTUnwrap(page.canvas?.drawing.bounds)

        // ページを3倍の幅にする（拡大と同じく、ページの枠が大きくなる）。
        page.frame = CGRect(x: 0, y: 0, width: 1860, height: 2631)
        page.layoutIfNeeded()
        let after = try XCTUnwrap(page.stickerViewFrame(id: "b"))
        let pageAfter = page.bounds

        XCTAssertEqual(after.minX / pageAfter.width, before.minX / pageBefore.width, accuracy: 0.0001, "拡大で帯の位置がずれた")
        XCTAssertEqual(after.minY / pageAfter.height, before.minY / pageBefore.height, accuracy: 0.0001)
        XCTAssertEqual(after.width / pageAfter.width, before.width / pageBefore.width, accuracy: 0.0001)
        XCTAssertEqual(after.height / pageAfter.height, before.height / pageBefore.height, accuracy: 0.0001)

        // 線は画像座標のまま（拡大しても画像の上の位置は変わらない）。帯と線の画像座標も一致する。
        let canvasAfter = try XCTUnwrap(page.canvas?.drawing.bounds)
        XCTAssertEqual(canvasAfter.minX, canvasBefore.minX, accuracy: 0.01)
        XCTAssertEqual(canvasAfter.minY, canvasBefore.minY, accuracy: 0.01)
        // 帯の中心線（画像座標）の中点と、線の中点が同じ場所にある。
        let center = band.centerline()
        XCTAssertEqual(canvasAfter.midX, (center[0].x + center[1].x) / 2, accuracy: 3, "帯と線が画像の上で同じ場所にいる")
        XCTAssertEqual(canvasAfter.midY, (center[0].y + center[1].y) / 2, accuracy: 3)
    }
}
