import CoreGraphics
import Foundation
import XCTest
@testable import PrintNoteNotes

/// ページのレイヤー（今のアプリの5つの層と、このアプリの手書きのレイヤー）の保存の形と並び順。
final class PageLayersTests: XCTestCase {
    private func stroke(_ id: String, layer: String? = nil) -> Stroke {
        var extra: [String: FlutterJSON] = [:]
        if let layer { extra[PageLayerSettings.strokeLayerKey] = .string(layer) }
        return Stroke(id: id, color: 0xFF000000, width: 2, isMarker: false, points: [CGPoint(x: 1, y: 2)], extra: extra)
    }

    private func page(strokes: [Stroke] = [], extra: [String: FlutterJSON] = [:]) -> StudyPage {
        StudyPage(id: "p", imageKey: "bg.jpg", imageWidth: 100, imageHeight: 100, strokes: strokes, extra: extra)
    }

    // MARK: 今のアプリの形

    func testDefaultsMatchDart() {
        let settings = PageLayerSettings()
        for layer in PageContentLayer.allCases {
            XCTAssertTrue(settings.isVisible(layer))
            XCTAssertEqual(settings.isLocked(layer), layer == .background)
        }
        XCTAssertFalse(settings.isUsable(.background))
        XCTAssertTrue(settings.isUsable(.handwriting))
        XCTAssertEqual(settings.inkLayers.map(\.id), [PageLayerSettings.baseLayerID])
        XCTAssertFalse(settings.hasCustomInkLayers)
    }

    func testReadsDartVisibleAndLocked() {
        let settings = PageLayerSettings(extra: ["layers": .object([
            "visible": .object(["handwriting": .bool(false), "text": .bool(true)]),
            "locked": .object(["background": .bool(false), "images": .bool(true)]),
        ])])
        XCTAssertFalse(settings.isVisible(.handwriting))
        XCTAssertTrue(settings.isVisible(.images))
        XCTAssertFalse(settings.isLocked(.background))
        XCTAssertTrue(settings.isLocked(.images))
        XCTAssertFalse(settings.isLocked(.text))
    }

    func testWritesDartShapeAndKeepsOtherKeys() {
        var extra: [String: FlutterJSON] = ["layers": .object(["future": .string("keep")]), "questions": .array([])]
        var settings = PageLayerSettings()
        settings.visible[.text] = false
        settings.write(into: &extra)
        guard case .object(let object)? = extra["layers"] else { return XCTFail("layers が無い") }
        XCTAssertEqual(object["future"], .string("keep"))
        XCTAssertEqual(object["visible"], .object([
            "background": .bool(true), "handwriting": .bool(true), "images": .bool(true),
            "text": .bool(false), "studyMarks": .bool(true),
        ]))
        XCTAssertEqual(object["locked"], .object([
            "background": .bool(true), "handwriting": .bool(false), "images": .bool(false),
            "text": .bool(false), "studyMarks": .bool(false),
        ]))
        // 手書きのレイヤーが既定なら、ink・active は書かない（今のアプリのデータと同じ形）。
        XCTAssertNil(object["ink"])
        XCTAssertNil(object["active"])
        XCTAssertEqual(extra["questions"], .array([]))
    }

    func testInkLayersRoundTrip() throws {
        var p = page(strokes: [stroke("a")])
        var settings = p.layerSettings
        let top = settings.addInkLayer(id: "L2")
        XCTAssertEqual(top.name, "レイヤー 2")
        settings.updateInkLayer(id: "L2") { $0.locked = true }
        p.layerSettings = settings
        p.strokes.append(stroke("b", layer: "L2"))

        let data = try NoteJSON.encoder().encode(p)
        let decoded = try NoteJSON.decoder().decode(StudyPage.self, from: data)
        let read = decoded.layerSettings
        XCTAssertEqual(read.inkLayers.map(\.id), ["base", "L2"])
        XCTAssertEqual(read.activeInkLayerID, "L2")
        XCTAssertEqual(read.inkLayer(id: "L2")?.locked, true)
        XCTAssertFalse(read.canDrawOnActiveLayer)
        XCTAssertEqual(decoded.strokes.map { read.layerID(of: $0) }, ["base", "L2"])
        // 決まったレイヤーの線は "ly" を持たない。
        XCTAssertNil(decoded.strokes[0].extra["ly"])
        XCTAssertEqual(decoded.strokes[1].extra["ly"], .string("L2"))
    }

    func testBrokenInkListFallsBackToBaseLayer() {
        let settings = PageLayerSettings(extra: ["layers": .object([
            "ink": .array([.string("x"), .object(["name": .string("no id")])]),
            "active": .string("nope"),
        ])])
        XCTAssertEqual(settings.inkLayers, [PageLayerSettings.baseLayer])
        XCTAssertEqual(settings.activeInkLayerID, "base")
    }

    func testDuplicateIDsAndUnknownActiveAreFixed() {
        let settings = PageLayerSettings(inkLayers: [
            InkLayer(id: "a", name: "A"), InkLayer(id: "a", name: "A2"), InkLayer(id: "b", name: "B"),
        ], active: "zzz")
        XCTAssertEqual(settings.inkLayers.map(\.name), ["A", "B"])
        XCTAssertEqual(settings.activeInkLayerID, "b")
    }

    // MARK: 線とレイヤー

    func testUnknownLayerStrokesGoToBase() {
        let settings = PageLayerSettings(inkLayers: [InkLayer(id: "base", name: "1"), InkLayer(id: "x", name: "2")], active: "x")
        XCTAssertEqual(settings.layerID(of: stroke("a", layer: "gone")), "base")
        XCTAssertEqual(settings.layerID(of: stroke("b", layer: "x")), "x")
        // 決まったレイヤーが無い時は、いちばん下。
        let noBase = PageLayerSettings(inkLayers: [InkLayer(id: "q", name: "1"), InkLayer(id: "r", name: "2")], active: "r")
        XCTAssertEqual(noBase.layerID(of: stroke("c")), "q")
    }

    func testOrderedAndVisibleStrokesFollowLayerOrder() {
        var settings = PageLayerSettings(inkLayers: [
            InkLayer(id: "base", name: "1"), InkLayer(id: "top", name: "2"),
        ], active: "base")
        let strokes = [stroke("t1", layer: "top"), stroke("b1"), stroke("t2", layer: "top"), stroke("b2")]
        XCTAssertEqual(settings.ordered(strokes).map(\.id), ["b1", "b2", "t1", "t2"])
        settings.moveInkLayer(from: 1, to: 0)
        XCTAssertEqual(settings.ordered(strokes).map(\.id), ["t1", "t2", "b1", "b2"])
        settings.updateInkLayer(id: "top") { $0.visible = false }
        XCTAssertEqual(settings.visibleStrokes(strokes).map(\.id), ["b1", "b2"])
        settings.visible[.handwriting] = false
        XCTAssertEqual(settings.visibleStrokes(strokes), [])
    }

    func testMergedTagsExportedStrokesAndKeepsMissingLayers() {
        let settings = PageLayerSettings(inkLayers: [InkLayer(id: "base", name: "1"), InkLayer(id: "top", name: "2")], active: "top")
        let previous = [stroke("b1"), stroke("t1", layer: "top")]
        // 上のレイヤーだけ書き出した（決まったレイヤーは前のまま）。
        let merged = settings.merged(["top": [stroke("t2"), stroke("t3", layer: "base")]], previous: previous)
        XCTAssertEqual(merged.map(\.id), ["b1", "t2", "t3"])
        XCTAssertEqual(merged.map { settings.layerID(of: $0) }, ["base", "top", "top"])
        // 決まったレイヤーに書き出した線は印を外す。
        let back = settings.merged(["base": [stroke("x", layer: "top")], "top": []], previous: previous)
        XCTAssertEqual(back.map(\.id), ["x"])
        XCTAssertNil(back[0].extra["ly"])
    }

    func testAddRemoveAndActiveLayer() {
        var settings = PageLayerSettings()
        settings.addInkLayer(id: "two")
        settings.addInkLayer(id: "three")
        XCTAssertEqual(settings.inkLayers.map(\.name), ["レイヤー 1", "レイヤー 2", "レイヤー 3"])
        XCTAssertEqual(settings.activeInkLayerID, "three")
        XCTAssertTrue(settings.removeInkLayer(id: "three"))
        // 書くレイヤーを消したら、すぐ下が書くレイヤーになる。
        XCTAssertEqual(settings.activeInkLayerID, "two")
        settings.setActive("missing")
        XCTAssertEqual(settings.activeInkLayerID, "two")
        XCTAssertTrue(settings.removeInkLayer(id: "base"))
        XCTAssertFalse(settings.removeInkLayer(id: "two"), "最後の1つは消せない")
        XCTAssertEqual(settings.inkLayers.map(\.id), ["two"])
        // 名前が重ならないように番号を進める（残っている「レイヤー 2」と重ねない）。
        settings.addInkLayer(id: "n")
        XCTAssertEqual(settings.inkLayer(id: "n")?.name, "レイヤー 3")
        settings.updateInkLayer(id: "two") { $0.name = "レイヤー 4" }
        settings.addInkLayer(id: "m")
        XCTAssertEqual(settings.inkLayer(id: "m")?.name, "レイヤー 5")
        XCTAssertEqual(settings.inkLayer(id: "two")?.id, "two", "名前を変えても id は変わらない")
    }

    func testPageRemoveLayerDeletesItsStrokes() {
        var p = page(strokes: [stroke("b1"), stroke("t1", layer: "top"), stroke("b2")])
        p.layerSettings = PageLayerSettings(inkLayers: [PageLayerSettings.baseLayer, InkLayer(id: "top", name: "2")], active: "top")
        XCTAssertTrue(p.removeInkLayer(id: "top"))
        XCTAssertEqual(p.strokes.map(\.id), ["b1", "b2"])
        XCTAssertEqual(p.layerSettings.activeInkLayerID, "base")
        XCTAssertFalse(p.layerSettings.hasCustomInkLayers)
        XCTAssertFalse(p.removeInkLayer(id: "base"))
    }

    func testPageMoveLayerReordersStrokes() {
        var p = page(strokes: [stroke("b1"), stroke("t1", layer: "top")])
        p.layerSettings = PageLayerSettings(inkLayers: [InkLayer(id: "base", name: "1"), InkLayer(id: "top", name: "2")], active: "base")
        p.moveInkLayer(from: 1, to: 0)
        XCTAssertEqual(p.layerSettings.inkLayers.map(\.id), ["top", "base"])
        XCTAssertEqual(p.strokes.map(\.id), ["t1", "b1"])
    }

    // MARK: 描く物（書き出し・サムネイル・AI・検索）

    func testVisibleForRenderingWithoutLayersIsUnchanged() {
        let p = page(strokes: [stroke("a")])
        XCTAssertEqual(p.visibleForRendering, p)
        XCTAssertTrue(p.showsBackground)
    }

    func testVisibleForRenderingHidesLayers() {
        var p = page(strokes: [stroke("b1"), stroke("t1", layer: "top")])
        p.textNotes = [TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 10, height: 10), text: "x", color: 1, fontSize: 16)]
        p.extra["questions"] = .array([.object(["id": .string("q")])])
        var settings = PageLayerSettings(inkLayers: [InkLayer(id: "base", name: "1"), InkLayer(id: "top", name: "2", visible: false)], active: "base")
        settings.visible[.text] = false
        settings.visible[.studyMarks] = false
        settings.visible[.background] = false
        p.layerSettings = settings

        let shown = p.visibleForRendering
        XCTAssertEqual(shown.strokes.map(\.id), ["b1"])
        XCTAssertEqual(shown.textNotes, [])
        XCTAssertEqual(shown.extra["questions"], .array([]))
        XCTAssertEqual(shown.imageKey, "")
        XCTAssertFalse(p.showsBackground)
        // 元のページは変えない。
        XCTAssertEqual(p.strokes.count, 2)
        XCTAssertEqual(p.imageKey, "bg.jpg")
    }

    func testDartFixtureLayersObjectStillReads() throws {
        // 今のアプリが書く空の layers（{}）でも既定で読める。
        let json = """
        {"id":"p1","img":"","w":100.0,"h":100.0,"boardExpansion":0,"layers":{},
         "strokes":[{"id":"s1","color":4278190080,"width":2.0,"marker":false,"pts":[1.0,2.0]}],
         "stickers":[],"textNotes":[],"imageNotes":[]}
        """
        let decoded = try NoteJSON.decoder().decode(StudyPage.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.layerSettings, PageLayerSettings())
        XCTAssertEqual(decoded.visibleForRendering.strokes.map(\.id), ["s1"])
        XCTAssertFalse(decoded.freeboard.isExpanded)
    }
}
