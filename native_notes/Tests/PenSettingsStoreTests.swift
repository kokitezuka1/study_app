import PencilKit
import XCTest
@testable import PrintNoteNotes

/// ペンの設定の保存（Pens/PenStore.swift）と、道具箱の操作（Pens/PenToolbox.swift）。
@MainActor
final class PenSettingsStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "PenSettingsStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private var store: PenStore { PenStore(defaults: defaults) }

    // MARK: ペンケース

    func testFirstLaunchHasTwoPensAndAHighlighter() {
        let pens = store.loadPens()
        XCTAssertEqual(pens.map(\.type), [.pen, .pen, .highlighter])
        XCTAssertEqual(pens.map(\.color), [0xFF00_0000, 0xFF1E_63D6, 0xFFFF_EB3B])
        XCTAssertEqual(pens[0].width, 3, accuracy: 0.0001, "前と同じ太さ（白紙の A4 ページで 3）")
        XCTAssertEqual(Set(pens.map(\.id)).count, 3, "id は重ならない")
    }

    func testPensSurviveSaveAndLoad() {
        var pens = PenStore.defaultPens()
        pens[1].type = .pencil
        pens[1].color = 0xFF12_3456
        pens[1].size = 4.2
        pens[1].opacity = 0.6
        pens[1].holdToShape = false
        pens.append(PenSettings(id: "hl", type: .highlighter, color: 0xFF4F_C3F7, size: 14, straightLine: true))
        store.savePens(pens)
        XCTAssertEqual(store.loadPens(), pens)
    }

    func testSavedJSONUsesTheFlutterPenSlotKeys() throws {
        let data = try JSONEncoder().encode(PenSettings(id: "ball-red", type: .ball, color: 0xFFD9_3025, size: 1.4))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["id", "type", "color", "size", "opacity", "holdToShape", "straightLine"])
        XCTAssertEqual(object["type"] as? String, "ball")
        XCTAssertEqual(object["color"] as? Int, 0xFFD9_3025)
    }

    /// 前の形（ペン1・ペン2の {color, width}）は、普通のペン2本と蛍光ペンに読み替える。
    func testOldTwoPenSettingsAreMigrated() throws {
        let old = #"[{"color":4278190080,"width":6},{"color":4280173526,"width":1.5}]"#
        defaults.set(Data(old.utf8), forKey: PenStore.legacyPensKey)
        let pens = store.loadPens()
        XCTAssertEqual(pens.map(\.type), [.pen, .pen, .highlighter])
        XCTAssertEqual(pens[0].color, 0xFF00_0000)
        XCTAssertEqual(pens[0].width, 6, accuracy: 0.0001)
        XCTAssertEqual(pens[1].width, 1.5, accuracy: 0.0001)
    }

    /// 今のアプリのペンケース（消しゴム・投げ縄・レーザーを含む並び）も読める。線を書かない道具は飛ばす。
    func testFlutterPenCaseIsReadAndNonInkToolsAreSkipped() {
        let json = #"""
        [{"id":"pen","type":"flow","color":4280295716,"size":1.6,"stability":3,"tip":0.6,"sensitivity":0.4,"opacity":1.0,"pattern":"solid","holdToShape":true,"straightLine":false},
         {"id":"eraser","type":"eraser","color":4294967295,"size":7.0},
         {"id":"art-red","type":"art","color":4292423717,"size":99,"opacity":0.01,"holdToShape":false},
         {"id":"lasso","type":"lasso","color":4279923688,"size":1.0},
         {"id":"highlighter","type":"highlighter","color":4294961979,"size":8.0,"straightLine":true}]
        """#
        defaults.set(Data(json.utf8), forKey: PenStore.penCaseKey)
        let pens = store.loadPens()
        XCTAssertEqual(pens.map(\.id), ["pen", "art-red", "highlighter"])
        XCTAssertEqual(pens.map(\.type), [.pen, .art, .highlighter], "フローペンは普通のペン")
        XCTAssertEqual(pens[1].size, PenSettings.maxSize, "太さは 0.2〜20 に収める")
        XCTAssertEqual(pens[1].opacity, PenSettings.minOpacity, "濃さは 0.1〜1 に収める")
        XCTAssertFalse(pens[1].holdToShape)
        XCTAssertTrue(pens[2].straightLine)
    }

    // MARK: 太さ・色

    func testWidthFollowsThePageWidthLikeFlutter() {
        let pen = PenSettings(id: "p", type: .pen, color: 0xFF00_0000, size: 1.4)
        XCTAssertEqual(pen.width(onPageWidth: 1240), 3.472, accuracy: 0.0001)
        XCTAssertEqual(pen.width(onPageWidth: 2480), 6.944, accuracy: 0.0001, "写真の大きいページでは太くなる（見た目はそろう）")
        XCTAssertEqual(PenSettings(color: 0xFF00_0000, width: 3).width, 3, accuracy: 0.0001)
    }

    func testOpacityGoesIntoTheInkAlphaExceptForHighlighters() {
        var pen = PenSettings(id: "p", type: .pencil, color: 0xFF11_2233, size: 1.6, opacity: 0.5)
        XCTAssertEqual(pen.inkColor, 0x8011_2233)
        pen.type = .highlighter
        XCTAssertEqual(pen.inkColor, 0xFF11_2233, "蛍光ペンは PencilKit のマーカーが半透明なので掛けない")
    }

    func testCustomColorsAreDedupedAndCapped() {
        var colors: [Int] = []
        for c in 0..<15 { colors = PenPalette.adding(0xFF00_0000 | c, to: colors) }
        XCTAssertEqual(colors.count, PenPalette.maxCustomColors)
        XCTAssertEqual(colors.first, 0xFF00_0003, "古い色から消える")
        colors = PenPalette.adding(0xFF00_0005, to: colors)
        XCTAssertEqual(colors.last, 0xFF00_0005, "同じ色は後ろへ動く")
        XCTAssertEqual(colors.filter { $0 == 0xFF00_0005 }.count, 1)

        store.saveCustomColors(colors)
        XCTAssertEqual(store.loadCustomColors(), colors)
    }

    func testPresetsPerPenTypeSaveAndReset() {
        var presets = PenPresets()
        XCTAssertEqual(presets.colors(for: .highlighter).first, 0xFFFF_EB3B)
        XCTAssertEqual(presets.sizes(for: .pencil), [0.8, 1.6, 3])
        presets.setColor(0xFF12_3456, at: 2, for: .ball)
        presets.setSize(5, at: 0, for: .ball)
        XCTAssertEqual(presets.colors(for: .ball)[2], 0xFF12_3456)
        XCTAssertEqual(presets.sizes(for: .ball)[0], 5)
        XCTAssertEqual(presets.colors(for: .pen), PenType.pen.defaultPresetColors, "ほかの種類は変わらない")

        store.savePresets(presets)
        XCTAssertEqual(store.loadPresets(), presets)
        presets.reset(.ball)
        XCTAssertEqual(presets.colors(for: .ball), PenType.ball.defaultPresetColors)
    }

    func testEraserSettingsSaveAndLoad() {
        XCTAssertEqual(store.loadEraser(), EraserSettings(), "初めは今までどおり、線ごと消す")
        XCTAssertEqual(store.loadEraser().type, .stroke)
        let eraser = EraserSettings(type: .precise, width: 40, autoDeselect: true)
        store.saveEraser(eraser)
        XCTAssertEqual(store.loadEraser(), eraser)
        XCTAssertEqual(EraserType.precise.pencilKitType, .fixedWidthBitmap)
        XCTAssertEqual(EraserType.standard.pencilKitType, .bitmap)
        XCTAssertEqual(EraserType.stroke.pencilKitType, .vector)
    }

    // MARK: 道具箱

    func testToolboxAddsDuplicatesAndRemovesPens() throws {
        let toolbox = PenToolbox(store: store)
        XCTAssertEqual(toolbox.pens.count, 3)
        let added = try XCTUnwrap(toolbox.addPen(.pencil))
        XCTAssertEqual(toolbox.pens[added].type, .pencil)
        let copy = try XCTUnwrap(toolbox.duplicatePen(at: 0))
        XCTAssertEqual(copy, 1)
        XCTAssertEqual(toolbox.pens[1].color, toolbox.pens[0].color)
        XCTAssertNotEqual(toolbox.pens[1].id, toolbox.pens[0].id)
        XCTAssertEqual(PenToolbox(store: store).pens, toolbox.pens, "変えるたびに保存する")

        while toolbox.pens.count < PenStore.maxPens { toolbox.addPen(.ball) }
        XCTAssertNil(toolbox.addPen(.ball), "8本より多くは足さない")
        while toolbox.pens.count > 1 { toolbox.removePen(at: 0) }
        toolbox.removePen(at: 0)
        XCTAssertEqual(toolbox.pens.count, 1, "最後の1本は消さない")
    }

    func testChangingTypeToHighlighterTakesItsColorAndSize() {
        let toolbox = PenToolbox(store: store)
        toolbox.setType(.highlighter, at: 0)
        XCTAssertEqual(toolbox.pens[0].type, .highlighter)
        XCTAssertEqual(toolbox.pens[0].color, PenType.highlighter.defaultColor)
        XCTAssertEqual(toolbox.pens[0].size, PenType.highlighter.defaultSize)
        toolbox.setType(.art, at: 1)
        XCTAssertEqual(toolbox.pens[1].color, 0xFF1E_63D6, "ペンどうしの変更では色を保つ")
    }

    func testEraserChangesAreSaved() {
        let toolbox = PenToolbox(store: store)
        toolbox.updateEraser { $0.type = .standard; $0.width = 10 }
        XCTAssertEqual(PenToolbox(store: store).eraser, EraserSettings(type: .standard, width: 10))
    }
}
