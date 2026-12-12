import XCTest
@testable import PrintNoteNotes

/// ページの背景テンプレート（今のアプリの notebook_template.dart と同じ）と、ページの背景画像。
final class PageTemplateTests: XCTestCase {
    func testStyleNamesMatchTheFlutterApp() {
        XCTAssertEqual(PageTemplateStyle.allCases.map(\.rawValue), ["blank", "horizontalLines", "verticalLines", "grid", "dotGrid"])
        XCTAssertEqual(PagePaper.yellow.background, 0xFFFBF4D2)
        XCTAssertEqual(PagePaper.white.line, 0xFFD6DFEA)
    }

    func testSavesAndLoadsTheLastTemplate() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PageTemplateTests"))
        defaults.removePersistentDomain(forName: "PageTemplateTests")
        XCTAssertEqual(PageTemplate.load(defaults), PageTemplate())
        let t = PageTemplate(style: .grid, paper: .yellow, spacingMm: 5)
        t.save(defaults)
        XCTAssertEqual(PageTemplate.load(defaults), t)
        XCTAssertFalse(PageTemplate().needsImage)
        XCTAssertTrue(PageTemplate(style: .blank, paper: .yellow).needsImage)
        XCTAssertTrue(PageTemplate(style: .dotGrid).needsImage)
    }

    /// 横罫は、間隔ごとに線の色、その間は紙の色。
    func testRendersHorizontalLinesAtTheSpacing() throws {
        let image = try XCTUnwrap(PageTemplateRenderer.image(PageTemplate(style: .horizontalLines, spacingMm: 10), width: 840, height: 1000))
        XCTAssertEqual(image.width, 840)
        XCTAssertEqual(image.height, 1000)
        // 840 / 210 × 10 = 40 ピクセルごと。
        let line = try pixel(image, x: 100, y: 40)
        let paper = try pixel(image, x: 100, y: 20)
        XCTAssertEqual(paper.r, 255)
        XCTAssertLessThan(line.r, 245, "線の行が紙の色のまま")
        let top = try pixel(image, x: 100, y: 0)
        XCTAssertEqual(top.r, 255, "上の端に線がある（上下が逆）")
    }

    func testSizeIsClamped() throws {
        let image = try XCTUnwrap(PageTemplateRenderer.image(PageTemplate(style: .grid), width: 10, height: 9000))
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 4096)
    }

    func testWritesAPNGIntoTheImageFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = try XCTUnwrap(PageTemplateRenderer.write(PageTemplate(style: .dotGrid), width: 600, height: 800, into: dir))
        XCTAssertTrue(key.hasSuffix(".png"))
        var page = StudyPage.blank()
        page.imageKey = key
        page.imageWidth = 600
        page.imageHeight = 800
        let loaded = try XCTUnwrap(PageBackgroundImage.load(page, directory: dir))
        XCTAssertEqual(loaded.width, 600)
        // 空のキー・フォルダの外を指すキーは読まない。
        page.imageKey = ""
        XCTAssertNil(PageBackgroundImage.load(page, directory: dir))
        page.imageKey = "../\(key)"
        XCTAssertNil(PageBackgroundImage.load(page, directory: dir))
    }

    func testApplyAndRestoreKeepTheOriginalImage() {
        var page = StudyPage.blank(id: "p")
        page.imageKey = "print.jpg"
        page.applyTemplate(PageTemplate(style: .grid, spacingMm: 5), imageKey: "t1.png")
        XCTAssertEqual(page.imageKey, "t1.png")
        XCTAssertEqual(page.templateStyle, .grid)
        XCTAssertEqual(page.originalImageKey, "print.jpg")
        XCTAssertEqual(page.extra["backgroundSpacingMm"], .number(5))
        // 2回目のテンプレートでも、元の画像は最初のプリントのまま。
        page.applyTemplate(PageTemplate(style: .dotGrid), imageKey: "t2.png")
        XCTAssertEqual(page.originalImageKey, "print.jpg")
        XCTAssertTrue(page.restoreOriginalBackground())
        XCTAssertEqual(page.imageKey, "print.jpg")
        XCTAssertNil(page.templateStyle)
        XCTAssertNil(page.originalImageKey)
        XCTAssertFalse(page.restoreOriginalBackground())

        // 白紙のページは戻す先が無い。PDF の背景のページは空文字を残して戻せる。
        var blank = StudyPage.blank()
        blank.applyTemplate(PageTemplate(style: .grid), imageKey: "t.png")
        XCTAssertNil(blank.originalImageKey)
        var pdf = StudyPage.blank()
        pdf.applyTemplate(PageTemplate(style: .grid), imageKey: "t.png", hasPDFBackground: true)
        XCTAssertEqual(pdf.originalImageKey, "")
        XCTAssertTrue(pdf.usesTemplate)
        XCTAssertTrue(pdf.restoreOriginalBackground())
        XCTAssertEqual(pdf.imageKey, "")
        XCTAssertFalse(pdf.usesTemplate)
    }

    func testInsertsATemplatePage() {
        var doc = StudyDocument.blank(title: "t")
        let page = doc.insertPage(at: 1, template: PageTemplate(style: .horizontalLines), imageKey: "lines.png")
        XCTAssertEqual(doc.pages.count, 2)
        XCTAssertEqual(doc.pages[1].id, page.id)
        XCTAssertEqual(doc.pages[1].imageKey, "lines.png")
        XCTAssertEqual(doc.pages[1].templateStyle, .horizontalLines)
        let plain = doc.insertPage(at: 0, template: PageTemplate(), imageKey: nil)
        XCTAssertEqual(plain.imageKey, "")
        XCTAssertNil(plain.templateStyle)
    }

    /// 書き出しの背景は、PDF → ページの画像の順。テンプレートに替えたページは PDF を使わない。
    func testFirstBackgroundFallsBackInOrder() {
        let first: NoteBackground = { $0.id == "a" ? PageTemplateRenderer.image(PageTemplate(paper: .yellow), width: 320, height: 320) : nil }
        let second: NoteBackground = { _ in PageTemplateRenderer.image(PageTemplate(paper: .dark), width: 320, height: 320) }
        let combined = NotePDFExporter.firstBackground([first, second])
        XCTAssertNotNil(combined(StudyPage.blank(id: "a")))
        XCTAssertNotNil(combined(StudyPage.blank(id: "b")))
        XCTAssertNil(NotePDFExporter.firstBackground([])(StudyPage.blank(id: "b")))
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // 画像の (x, y)（左上が原点）の1点だけを描き写す。CGContext は左下が原点。
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }
}
