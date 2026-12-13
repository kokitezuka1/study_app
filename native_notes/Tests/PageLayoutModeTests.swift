import XCTest
@testable import PrintNoteNotes

/// ページのめくり方（縦スクロール・横めくり・見開き・右とじ）の並べ方の計算と保存。今のアプリの PageTurnMode・rightToLeft と同じ。
final class PageLayoutModeTests: XCTestCase {
    private let a4 = CGSize(width: 1240, height: 1754)
    private let button = CGSize(width: 100, height: 40)

    private func assertRect(_ r: CGRect, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.minX, expected.minX, accuracy: 0.01, "x", file: file, line: line)
        XCTAssertEqual(r.minY, expected.minY, accuracy: 0.01, "y", file: file, line: line)
        XCTAssertEqual(r.width, expected.width, accuracy: 0.01, "幅", file: file, line: line)
        XCTAssertEqual(r.height, expected.height, accuracy: 0.01, "高さ", file: file, line: line)
    }

    // MARK: 縦スクロール（今までの並べ方と同じ）

    func testVerticalStacksPagesAtScreenWidth() {
        let layout = PageLayoutMath.vertical(
            viewportWidth: 400, zoom: 1, pageSizes: [CGSize(width: 100, height: 200), CGSize(width: 200, height: 100)],
            buttonSize: CGSize(width: 50, height: 20), sideInset: 16, pageGap: 6
        )
        assertRect(layout.pageFrames[0], CGRect(x: 16, y: 16, width: 368, height: 736))
        assertRect(layout.pageFrames[1], CGRect(x: 16, y: 758, width: 368, height: 184))
        // ボタンは最後のページの下の真ん中。
        assertRect(layout.buttonFrame, CGRect(x: 175, y: 960, width: 50, height: 20))
        XCTAssertEqual(layout.contentSize.width, 400, accuracy: 0.01)
        XCTAssertEqual(layout.contentSize.height, 996, accuracy: 0.01)
        XCTAssertFalse(layout.isPaged)
    }

    func testVerticalScalesMarginsWithZoom() {
        let layout = PageLayoutMath.vertical(
            viewportWidth: 400, zoom: 2, pageSizes: [CGSize(width: 100, height: 100)],
            buttonSize: CGSize(width: 50, height: 20), sideInset: 16, pageGap: 6
        )
        assertRect(layout.pageFrames[0], CGRect(x: 32, y: 32, width: 736, height: 736))
        // ボタンの大きさは拡大率で変えない。
        XCTAssertEqual(layout.buttonFrame.size, CGSize(width: 50, height: 20))
        XCTAssertEqual(layout.contentSize.width, 800, accuracy: 0.01)
    }

    // MARK: 横めくり

    private func horizontal(rtl: Bool, zoom: CGFloat = 1, addSlot: Bool = true, pages: Int = 3) -> PageLayoutResult {
        PageLayoutMath.paged(
            mode: .horizontal, rightToLeft: rtl, viewport: CGSize(width: 1000, height: 800),
            safeTop: 50, safeBottom: 0, zoom: zoom, pageSizes: Array(repeating: a4, count: pages),
            buttonSize: button, addSlot: addSlot, sideInset: 16, pageGap: 6
        )
    }

    /// A4 を 968×718 の所に入れた大きさ（高さに合わせる）。
    private var fittedA4: CGSize {
        let k = min(968 / a4.width, 718 / a4.height)
        return CGSize(width: a4.width * k, height: a4.height * k)
    }

    func testHorizontalPutsOnePagePerScreenCentered() {
        let layout = horizontal(rtl: false)
        let f = fittedA4
        XCTAssertEqual(layout.slotCount, 4, "3ページ＋ページを追加の枠")
        XCTAssertEqual(layout.slotWidth, 1000, accuracy: 0.01)
        XCTAssertEqual(layout.contentSize, CGSize(width: 4000, height: 800))
        XCTAssertEqual(layout.pageSlots, [0, 1, 2])
        for i in 0..<3 {
            // バーの下（50）と余白（16）を避けて、残りの真ん中に置く。
            assertRect(layout.pageFrames[i], CGRect(x: CGFloat(i) * 1000 + 16 + (968 - f.width) / 2, y: 66, width: f.width, height: f.height))
        }
        assertRect(layout.buttonFrame, CGRect(x: 3450, y: 380, width: 100, height: 40))
        XCTAssertTrue(layout.isPaged)
        XCTAssertTrue(layout.snapsToSlots)
    }

    func testHorizontalRightToLeftReversesOrder() {
        let layout = horizontal(rtl: true)
        // 右とじ: 1ページ目が右の端、ページを追加の枠は左の端。
        XCTAssertEqual(layout.pageSlots, [3, 2, 1])
        XCTAssertEqual(layout.buttonFrame.minX, 450, accuracy: 0.01)
        XCTAssertGreaterThan(layout.pageFrames[0].minX, layout.pageFrames[1].minX)
        XCTAssertEqual(layout.slot(forPage: 0), 3)
        XCTAssertEqual(layout.slot(forPage: 99), 1, "範囲の外は最後のページ")
    }

    func testPresentationHasNoAddSlot() {
        let layout = horizontal(rtl: true, addSlot: false)
        XCTAssertEqual(layout.slotCount, 3)
        XCTAssertEqual(layout.pageSlots, [2, 1, 0])
        XCTAssertEqual(layout.buttonFrame, .zero)
    }

    func testHorizontalZoomScalesSlotAndPage() {
        let layout = horizontal(rtl: false, zoom: 2)
        let f = fittedA4
        XCTAssertEqual(layout.slotWidth, 2000, accuracy: 0.01)
        XCTAssertEqual(layout.contentSize, CGSize(width: 8000, height: 1600))
        assertRect(layout.pageFrames[1], CGRect(x: 2000 + (16 + (968 - f.width) / 2) * 2, y: 132, width: f.width * 2, height: f.height * 2))
        XCTAssertFalse(layout.snapsToSlots, "拡大中は枠に止めない")
    }

    // MARK: 見開き

    private func spread(rtl: Bool, pages: Int = 3) -> PageLayoutResult {
        PageLayoutMath.paged(
            mode: .twoPage, rightToLeft: rtl, viewport: CGSize(width: 1200, height: 800),
            safeTop: 0, safeBottom: 0, zoom: 1, pageSizes: Array(repeating: a4, count: pages),
            buttonSize: button, addSlot: true, sideInset: 16, pageGap: 6
        )
    }

    func testSpreadPlacesPairsAgainstTheSpine() {
        let layout = spread(rtl: false)
        // 3ページ → 見開き2つ＋ページを追加の枠。
        XCTAssertEqual(layout.slotCount, 3)
        XCTAssertEqual(layout.pageSlots, [0, 0, 1])
        let half: CGFloat = (1168 - 12) / 2
        let k = min(half / a4.width, 768 / a4.height)
        let w = a4.width * k
        // 若いページ（1ページ目）は左で、右の端を綴じ目に寄せる。2ページ目は綴じ目の右。
        XCTAssertEqual(layout.pageFrames[0].maxX, 16 + half, accuracy: 0.01)
        XCTAssertEqual(layout.pageFrames[1].minX, 16 + half + 12, accuracy: 0.01)
        XCTAssertEqual(layout.pageFrames[0].width, w, accuracy: 0.01)
        // 3ページ目は次の見開きの左。
        XCTAssertEqual(layout.pageFrames[2].maxX, 1200 + 16 + half, accuracy: 0.01)
        XCTAssertEqual(layout.buttonFrame.midX, 2400 + 600, accuracy: 0.01)
    }

    func testSpreadRightToLeftPutsYoungerPageOnTheRight() {
        let layout = spread(rtl: true)
        XCTAssertEqual(layout.pageSlots, [2, 2, 1])
        let half: CGFloat = (1168 - 12) / 2
        // 右とじ: 1ページ目は見開きの右、2ページ目は左。見開きの並びも右から。
        XCTAssertEqual(layout.pageFrames[0].minX, 2400 + 16 + half + 12, accuracy: 0.01)
        XCTAssertEqual(layout.pageFrames[1].maxX, 2400 + 16 + half, accuracy: 0.01)
        XCTAssertEqual(layout.pageFrames[2].minX, 1200 + 16 + half + 12, accuracy: 0.01)
        XCTAssertEqual(layout.buttonFrame.midX, 600, accuracy: 0.01)
    }

    func testSpreadOnlyInLandscape() {
        XCTAssertEqual(PageTurnMode.twoPage.effective(viewport: CGSize(width: 1200, height: 800), presenting: false), .twoPage)
        XCTAssertEqual(PageTurnMode.twoPage.effective(viewport: CGSize(width: 800, height: 1200), presenting: false), .horizontal)
        XCTAssertEqual(PageTurnMode.vertical.effective(viewport: CGSize(width: 800, height: 1200), presenting: false), .vertical)
        // プレゼンテーションは縦スクロールでも1ページずつ。
        XCTAssertEqual(PageTurnMode.vertical.effective(viewport: CGSize(width: 800, height: 1200), presenting: true), .horizontal)
        XCTAssertEqual(PageTurnMode.twoPage.effective(viewport: CGSize(width: 1200, height: 800), presenting: true), .twoPage)
    }

    // MARK: 指を離した時に止まる枠

    func testSnapsToNextSlotInFlickDirection() {
        let layout = horizontal(rtl: false)
        XCTAssertEqual(layout.snappedSlot(offsetX: 1100, velocityX: 0), 1, "ゆっくり離したら近い枠")
        XCTAssertEqual(layout.snappedSlot(offsetX: 1600, velocityX: 0), 2)
        XCTAssertEqual(layout.snappedSlot(offsetX: 1100, velocityX: 0.6), 2, "右へはじいたら次の枠")
        XCTAssertEqual(layout.snappedSlot(offsetX: 1900, velocityX: -0.6), 1, "左へはじいたら前の枠")
        XCTAssertEqual(layout.snappedSlot(offsetX: 3900, velocityX: 2), 3, "端より先へは行かない")
        XCTAssertEqual(layout.snappedSlot(offsetX: -80, velocityX: -2), 0)
        XCTAssertEqual(layout.nearestSlot(offsetX: 2490), 2)
    }

    func testOffsetForSlotClampsToContent() {
        let layout = horizontal(rtl: false)
        XCTAssertEqual(layout.offset(forSlot: 2, current: CGPoint(x: 0, y: 30), viewportWidth: 1000), CGPoint(x: 2000, y: 0))
        XCTAssertEqual(layout.offset(forSlot: 9, current: .zero, viewportWidth: 1000), CGPoint(x: 3000, y: 0))
        let zoomed = horizontal(rtl: false, zoom: 2)
        // 拡大中は高さの位置をそのまま、横は最後の枠の右の端まで。
        XCTAssertEqual(zoomed.offset(forSlot: 3, current: CGPoint(x: 0, y: 300), viewportWidth: 1000), CGPoint(x: 6000, y: 300))
    }

    // MARK: 保存（今のアプリと同じキー）

    func testNoteModeAndBindingKeys() {
        var extra: [String: FlutterJSON] = [:]
        XCTAssertNil(PageTurnSettings.noteMode(extra))
        PageTurnSettings.setNoteMode(.twoPage, in: &extra)
        XCTAssertEqual(extra["pageTurn"], .string("twoPage"))
        XCTAssertEqual(PageTurnSettings.noteMode(extra), .twoPage)
        PageTurnSettings.setNoteMode(nil, in: &extra)
        XCTAssertNil(extra["pageTurn"])
        // 知らない名前は「決めていない」（今のアプリの fromName と同じ）。
        extra["pageTurn"] = .string("single")
        XCTAssertNil(PageTurnSettings.noteMode(extra))

        XCTAssertFalse(PageTurnSettings.isRightToLeft(extra))
        PageTurnSettings.setRightToLeft(true, in: &extra)
        XCTAssertEqual(extra["rtl"], .bool(true))
        XCTAssertTrue(PageTurnSettings.isRightToLeft(extra))
        PageTurnSettings.setRightToLeft(false, in: &extra)
        XCTAssertNil(extra["rtl"], "左とじは書かない")
        extra["rtl"] = .number(1)
        XCTAssertFalse(PageTurnSettings.isRightToLeft(extra), "true のときだけ右とじ")
    }

    func testDefaultModeFallsBackToVertical() throws {
        let name = "PageLayoutModeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(PageTurnSettings.defaultMode(defaults), .vertical)
        PageTurnSettings.setDefaultMode(.horizontal, defaults)
        XCTAssertEqual(PageTurnSettings.defaultMode(defaults), .horizontal)
        // ノートで決めていればそれ、決めていなければ既定。
        XCTAssertEqual(PageTurnSettings.mode(for: [:], defaults: defaults), .horizontal)
        XCTAssertEqual(PageTurnSettings.mode(for: ["pageTurn": .string("vertical")], defaults: defaults), .vertical)
    }
}
