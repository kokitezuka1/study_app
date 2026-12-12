import CoreGraphics
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 「囲んで質問」: 囲んだ線からページの枠を決める計算、枠の中の文字、依頼文、問い合わせ（通信は偽物）。
final class CircleAskTests: XCTestCase {
    private let a4 = CGSize(width: 1240, height: 1754)

    private func hits(_ points: [(CGFloat, CGFloat)], page: String = "p1", size: CGSize? = nil) -> [CircleAskPageHit] {
        points.map { CircleAskPageHit(pageID: page, point: CGPoint(x: $0.0, y: $0.1), pageSize: size ?? a4) }
    }

    /// 円の点の並び（閉じた囲み）。
    private func circle(center: CGPoint, radius: CGFloat, count: Int = 40) -> [CGPoint] {
        (0...count).map { i in
            let t = CGFloat(i) / CGFloat(count) * 2 * .pi
            return CGPoint(x: center.x + radius * cos(t), y: center.y + radius * sin(t))
        }
    }

    // MARK: 線の判定

    func testTapIsDetected() {
        XCTAssertTrue(CircleAskGeometry.isTap([CGPoint(x: 10, y: 10)]))
        XCTAssertTrue(CircleAskGeometry.isTap([CGPoint(x: 10, y: 10), CGPoint(x: 13, y: 12)]))
        XCTAssertTrue(CircleAskGeometry.isTap([]))
        XCTAssertFalse(CircleAskGeometry.isTap([CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0)]))
    }

    func testUsableLoopNeedsLengthAndSize() {
        XCTAssertTrue(CircleAskGeometry.isUsableLoop(circle(center: CGPoint(x: 200, y: 200), radius: 40)))
        XCTAssertFalse(CircleAskGeometry.isUsableLoop(circle(center: CGPoint(x: 200, y: 200), radius: 5)))
        // 下線（まっすぐな線）でも長ければ使える。
        let underline = (0...20).map { CGPoint(x: 100 + CGFloat($0) * 5, y: 300) }
        XCTAssertTrue(CircleAskGeometry.isUsableLoop(underline))
        XCTAssertFalse(CircleAskGeometry.isUsableLoop([CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]))
    }

    func testClosedLoopVersusLine() {
        XCTAssertTrue(CircleAskGeometry.isClosedLoop(circle(center: CGPoint(x: 100, y: 100), radius: 50)))
        let underline = (0...20).map { CGPoint(x: CGFloat($0) * 10, y: 50) }
        XCTAssertFalse(CircleAskGeometry.isClosedLoop(underline))
        // 半円（始めと終わりが遠い）は閉じていない。
        let half = (0...20).map { i -> CGPoint in
            let t = CGFloat(i) / 20 * .pi
            return CGPoint(x: 100 + 50 * cos(t), y: 100 + 50 * sin(t))
        }
        XCTAssertFalse(CircleAskGeometry.isClosedLoop(half))
    }

    func testBoundingRectAndLength() {
        let points = [CGPoint(x: 10, y: 20), CGPoint(x: 40, y: 20), CGPoint(x: 40, y: 60)]
        XCTAssertEqual(CircleAskGeometry.boundingRect(points), CGRect(x: 10, y: 20, width: 30, height: 40))
        XCTAssertEqual(CircleAskGeometry.pathLength(points), 70, accuracy: 0.001)
        XCTAssertTrue(CircleAskGeometry.boundingRect([]).isNull)
    }

    // MARK: 枠

    func testRegionPadsAndKeepsPolygonForClosedLoop() throws {
        let loop = circle(center: CGPoint(x: 600, y: 800), radius: 150)
        let region = try XCTUnwrap(CircleAskGeometry.region(from: hits(loop.map { ($0.x, $0.y) })))
        XCTAssertEqual(region.pageID, "p1")
        let pad = max(CircleAskGeometry.minimumPadding, a4.width * CircleAskGeometry.paddingFraction)
        XCTAssertEqual(region.rect.minX, 450 - pad, accuracy: 0.01)
        XCTAssertEqual(region.rect.minY, 650 - pad, accuracy: 0.01)
        XCTAssertEqual(region.rect.width, 300 + pad * 2, accuracy: 0.01)
        XCTAssertEqual(region.polygon.count, loop.count)
        XCTAssertEqual(region.pageSize, a4)
    }

    func testRegionClampsToPageByShifting() throws {
        // 左上の角に寄った囲み: 余白でページの外へ出た分は内側へずらし、中身は全部入ったまま。
        let loop = circle(center: CGPoint(x: 40, y: 40), radius: 35)
        let region = try XCTUnwrap(CircleAskGeometry.region(from: hits(loop.map { ($0.x, $0.y) })))
        XCTAssertEqual(region.rect.minX, 0, accuracy: 0.001)
        XCTAssertEqual(region.rect.minY, 0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(region.rect.maxX, 75)
        XCTAssertGreaterThanOrEqual(region.rect.maxY, 75)
        XCTAssertTrue(CGRect(origin: .zero, size: a4).contains(region.rect))
    }

    func testRegionPointsOutsidePageAreClamped() throws {
        // ページのすき間まではみ出した点は、ページの縁に収める。
        let points: [(CGFloat, CGFloat)] = [(1200, 1700), (1300, 1700), (1300, 1800), (1200, 1800), (1200, 1700)]
        let region = try XCTUnwrap(CircleAskGeometry.region(from: hits(points)))
        XCTAssertLessThanOrEqual(region.rect.maxX, a4.width + 0.001)
        XCTAssertLessThanOrEqual(region.rect.maxY, a4.height + 0.001)
        XCTAssertTrue(region.polygon.allSatisfy { $0.x <= a4.width && $0.y <= a4.height })
    }

    func testRegionWidensTinySelections() throws {
        // 下線（高さ0）は、短い辺の最小まで広げる。線なので囲みの形は持たない。
        let underline = (0...20).map { (CGFloat(500 + $0 * 10), CGFloat(900)) }
        let region = try XCTUnwrap(CircleAskGeometry.region(from: hits(underline)))
        XCTAssertGreaterThanOrEqual(region.rect.height, a4.width * CircleAskGeometry.minimumSideFraction - 0.01)
        XCTAssertEqual(region.rect.midY, 900, accuracy: 0.5)
        XCTAssertTrue(region.polygon.isEmpty)
    }

    func testDominantPageWins() throws {
        var all = hits([(100, 100), (200, 100), (200, 200)], page: "a")
        all += hits([(100, 1600), (300, 1600), (300, 1700), (100, 1700), (100, 1600)], page: "b")
        XCTAssertEqual(CircleAskGeometry.dominantPage(all), "b")
        let region = try XCTUnwrap(CircleAskGeometry.region(from: all))
        XCTAssertEqual(region.pageID, "b")
        XCTAssertNil(CircleAskGeometry.region(from: []))
        // 同じ数なら先に出てきたページ。
        XCTAssertEqual(CircleAskGeometry.dominantPage(hits([(1, 1)], page: "x") + hits([(1, 1)], page: "y")), "x")
    }

    func testClampRectLargerThanPage() {
        let r = CircleAskGeometry.clamp(CGRect(x: -100, y: -100, width: 5000, height: 50), to: CGSize(width: 1000, height: 1000))
        XCTAssertEqual(r, CGRect(x: 0, y: 0, width: 1000, height: 50))
        XCTAssertTrue(CircleAskGeometry.clamp(.null, to: a4).isNull)
    }

    func testLassoRegionFromRect() throws {
        let region = try XCTUnwrap(CircleAskGeometry.region(pageID: "p", rect: CGRect(x: 100, y: 100, width: 300, height: 200), pageSize: a4))
        XCTAssertTrue(region.rect.contains(CGRect(x: 100, y: 100, width: 300, height: 200)))
        XCTAssertTrue(region.polygon.isEmpty)
    }

    func testPixelPolygonMapsCropToImage() {
        let polygon = [CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 400)]
        let mapped = CircleAskGeometry.pixelPolygon(polygon, crop: CGRect(x: 100, y: 200, width: 200, height: 200),
                                                    size: CGSize(width: 1000, height: 1000))
        XCTAssertEqual(mapped, [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 1000)])
    }

    func testRenderScale() {
        XCTAssertEqual(CircleAskGeometry.renderScale(for: CGRect(x: 0, y: 0, width: 1024, height: 200), maxPixel: 2048), 2, accuracy: 0.0001)
        // 小さい枠は4倍まで。
        XCTAssertEqual(CircleAskGeometry.renderScale(for: CGRect(x: 0, y: 0, width: 50, height: 50), maxPixel: 2048), 4, accuracy: 0.0001)
    }

    func testTextBoxPlacement() {
        // 右に空きがあれば右。
        let right = CircleAskGeometry.textBoxRect(nextTo: CGRect(x: 100, y: 300, width: 400, height: 200), pageSize: a4, fontSize: 24)
        XCTAssertGreaterThan(right.minX, 500)
        XCTAssertEqual(right.minY, 300, accuracy: 0.001)
        XCTAssertLessThanOrEqual(right.maxX, a4.width + 0.001)
        // 右が無く左があれば左。
        let left = CircleAskGeometry.textBoxRect(nextTo: CGRect(x: 700, y: 300, width: 500, height: 200), pageSize: a4, fontSize: 24)
        XCTAssertLessThan(left.maxX, 700)
        XCTAssertGreaterThanOrEqual(left.minX, 0)
        // 横いっぱいなら下。
        let below = CircleAskGeometry.textBoxRect(nextTo: CGRect(x: 0, y: 300, width: 1240, height: 200), pageSize: a4, fontSize: 24)
        XCTAssertGreaterThan(below.minY, 500)
        // 下も無ければ上。
        let above = CircleAskGeometry.textBoxRect(nextTo: CGRect(x: 0, y: 1600, width: 1240, height: 154), pageSize: a4, fontSize: 24)
        XCTAssertLessThan(above.maxY, 1600)
        XCTAssertTrue(CGRect(origin: .zero, size: a4).contains(above))
    }

    // MARK: 枠の中の文字

    func testCollectTextFromBoxesAndLayout() {
        var page = StudyPage(id: "p", imageKey: "", imageWidth: 1240, imageHeight: 1754)
        page.textNotes = [
            TextNote(id: "t2", rect: CGRect(x: 120, y: 400, width: 200, height: 40), text: "下の箱", color: TextNote.defaultColor, fontSize: 24),
            TextNote(id: "t1", rect: CGRect(x: 120, y: 120, width: 200, height: 40), text: "上の箱", color: TextNote.defaultColor, fontSize: 24),
            TextNote(id: "t3", rect: CGRect(x: 900, y: 900, width: 200, height: 40), text: "外の箱", color: TextNote.defaultColor, fontSize: 24),
        ]
        // 「ABCD」の行のうち、枠に入るのは AB だけ。
        let line = TextLine(text: "ABCD", bounds: CGRect(x: 100, y: 250, width: 400, height: 30), chars: [
            CGRect(x: 100, y: 250, width: 100, height: 30), CGRect(x: 200, y: 250, width: 100, height: 30),
            CGRect(x: 300, y: 250, width: 100, height: 30), CGRect(x: 400, y: 250, width: 100, height: 30),
        ])
        let text = CircleAskText.collect(page: page, rect: CGRect(x: 100, y: 100, width: 220, height: 400), layout: PageTextLayout([line]))
        XCTAssertEqual(text, "上の箱\n下の箱\nAB")
    }

    func testPageContext() {
        var doc = StudyDocument(id: "d", title: "化学", createdAt: Date(), updatedAt: Date())
        doc.subject = "理科"
        var second = StudyPage(id: "p2", imageKey: "", imageWidth: 1240, imageHeight: 1754)
        second.textNotes = [TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 100, height: 30), text: "モル", color: TextNote.defaultColor, fontSize: 24)]
        doc.pages = [StudyPage.blank(id: "p1"), second]
        let layout = PageTextLayout([TextLine(text: "物質量", bounds: CGRect(x: 0, y: 100, width: 90, height: 30), chars: [])])
        let context = CircleAskText.pageContext(document: doc, pageID: "p2", layout: layout)
        XCTAssertEqual(context.pageNumber, 2)
        XCTAssertEqual(context.pageCount, 2)
        XCTAssertEqual(context.noteTitle, "化学")
        XCTAssertEqual(context.subject, "理科")
        XCTAssertEqual(context.pageText, "物質量\nモル")
        XCTAssertEqual(CircleAskText.pageContext(document: doc, pageID: "none", layout: nil).pageText, "")
    }

    // MARK: 依頼文

    private func material(ocr: String = "x² + 2x + 1 = 0", items: String = "", image: Bool = true) -> CircleAskMaterial {
        CircleAskMaterial(
            context: CircleAskPageContext(noteTitle: "数学Ⅰ", subject: "数学", pageNumber: 3, pageCount: 10, pageText: "第2章 二次方程式"),
            ocrText: ocr, itemsText: items, hasImage: image, fadedOutside: true
        )
    }

    func testFirstPromptIncludesPlaceTextsAndQuestion() {
        let prompt = CircleAskPrompt.firstPrompt(material: material(), question: "解き方を教えて")
        XCTAssertTrue(prompt.contains("ノート「数学Ⅰ」（数学）の3ページ目（全10ページ）"))
        XCTAssertTrue(prompt.contains("囲みの外側は薄くしてあります。"))
        XCTAssertTrue(prompt.contains("端末で読み取った囲みの中の文字"))
        XCTAssertTrue(prompt.contains("x² + 2x + 1 = 0"))
        XCTAssertTrue(prompt.contains("第2章 二次方程式"))
        XCTAssertTrue(prompt.hasSuffix("質問: 解き方を教えて"))
    }

    func testFirstPromptWithoutImageOrTexts() {
        let prompt = CircleAskPrompt.firstPrompt(material: material(ocr: "", image: false), question: "これは何？")
        XCTAssertTrue(prompt.contains("画像は送れませんでした"))
        XCTAssertFalse(prompt.contains("端末で読み取った"))
        XCTAssertFalse(prompt.contains("添付画像"))
    }

    func testDuplicateOCRIsNotRepeated() {
        let prompt = CircleAskPrompt.firstPrompt(material: material(ocr: "同じ", items: "同じ"), question: "q")
        XCTAssertTrue(prompt.contains("テキストボックス・手書きの文字"))
        XCTAssertFalse(prompt.contains("端末で読み取った"))
    }

    func testTrimmedCutsLongText() {
        XCTAssertEqual(CircleAskPrompt.trimmed("  abc  ", limit: 10), "abc")
        XCTAssertEqual(CircleAskPrompt.trimmed("abcdef", limit: 3), "abc…")
    }

    func testQuickInstructions() {
        XCTAssertEqual(CircleAskQuick.allCases.map(\.title), ["わかりやすく説明", "解き方を教えて", "要点をまとめる", "英語↔日本語", "確認問題を作る"])
        XCTAssertTrue(CircleAskQuick.translate.instruction(cropText: "This is a pen.").contains("日本語に訳して"))
        XCTAssertTrue(CircleAskQuick.translate.instruction(cropText: "これはペンです。").contains("英語に訳して"))
        XCTAssertTrue(CircleAskQuick.translate.instruction(cropText: "").contains("英語なら日本語に"))
        for quick in CircleAskQuick.allCases {
            XCTAssertFalse(quick.instruction(cropText: "").isEmpty)
            XCTAssertNotNil(UIImage(systemName: quick.symbol), quick.symbol)
        }
    }

    func testSessionKeyIsStablePerNonce() {
        let rect = CGRect(x: 10, y: 20, width: 30, height: 40)
        let a = CircleAskPrompt.sessionKey(noteID: "n", pageID: "p", rect: rect, nonce: "1")
        XCTAssertEqual(a, CircleAskPrompt.sessionKey(noteID: "n", pageID: "p", rect: rect, nonce: "1"))
        XCTAssertNotEqual(a, CircleAskPrompt.sessionKey(noteID: "n", pageID: "p", rect: rect, nonce: "2"))
        XCTAssertTrue(a.hasPrefix("circle:n:"))
    }

    func testRequestFirstAndFollowup() {
        let history = [AIHistoryTurn(role: "user", text: "q1"), AIHistoryTurn(role: "model", text: "a1")]
        let image = Data([0xFF, 0xD8, 0x01])
        let first = CircleAskPrompt.request(material: material(), history: history, question: "q2", images: [image], session: "s", fresh: true)
        XCTAssertTrue(first.fresh)
        XCTAssertTrue(first.stream)
        XCTAssertTrue(first.lean)
        XCTAssertEqual(first.images, [image])
        XCTAssertEqual(first.history, history)
        XCTAssertEqual(first.session, "s")
        XCTAssertTrue(first.followup?.hasPrefix("q2") ?? false)

        let followup = CircleAskPrompt.request(material: material(), history: history, question: "q2", images: [image], session: "s", fresh: false)
        XCTAssertFalse(followup.fresh)
        XCTAssertTrue(followup.images.isEmpty)
        XCTAssertTrue(followup.history.isEmpty)
    }

    func testCardFront() {
        XCTAssertEqual(CircleAskPrompt.cardFront(question: "x", quick: .explain, cropText: "光合成\nとは"), "光合成 とは")
        XCTAssertEqual(CircleAskPrompt.cardFront(question: "x", quick: .summarize, cropText: ""), "要点をまとめる")
        XCTAssertEqual(CircleAskPrompt.cardFront(question: "なぜ？", quick: nil, cropText: "光合成"), "なぜ？\n「光合成」")
        XCTAssertEqual(CircleAskPrompt.cardFront(question: " なぜ？ ", quick: nil, cropText: ""), "なぜ？")
    }

    func testPlainTextStripsMarkdown() {
        let markdown = "## 要点\n\n\n- **光合成**は`葉緑体`で行う\n  * 二酸化炭素を使う\n\n"
        XCTAssertEqual(CircleAskPrompt.plainText(markdown), "要点\n\n・光合成は葉緑体で行う\n  ・二酸化炭素を使う")
    }

    // MARK: 問い合わせ（偽物の通信）

    private let settings = AIServerSettings(baseURL: "https://home.example", alternateURL: "", token: "secret-word", rootCertificatePEM: "")

    func testServiceStreamsFirstTurnWithImage() async throws {
        let fake = FakeAITransport([.lines([
            "data: {\"delta\":\"答え\"}",
            "data: {\"delta\":\"です\"}",
            "data: {\"done\":true,\"text\":\"答えです\"}",
        ])])
        let service = CircleAskService(client: AIClient(settings: settings, transport: fake))
        let partials = PartialRecorder()
        let answer = try await service.ask(
            material: material(), history: [], question: "説明して", images: [Data([1, 2, 3])],
            session: "circle:n:abc", firstTurn: true
        ) { partials.add($0) }
        XCTAssertEqual(answer, "答えです")
        XCTAssertEqual(partials.values, ["答え", "答えです"])
        let body = try XCTUnwrap(fake.sentBodies.first)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["fresh"] as? Bool, true)
        XCTAssertEqual(body["session"] as? String, "circle:n:abc")
        XCTAssertEqual((body["images"] as? [Any])?.count, 1)
        XCTAssertTrue((body["prompt"] as? String ?? "").hasSuffix("質問: 説明して"))
    }

    func testServiceResendsWithImageWhenSessionExpired() async throws {
        let fake = FakeAITransport([
            .json(409, ["error": "no session"]),
            .lines(["data: {\"done\":true,\"text\":\"続きの答え\"}"]),
        ])
        let service = CircleAskService(client: AIClient(settings: settings, transport: fake))
        let history = [AIHistoryTurn(role: "user", text: "q1"), AIHistoryTurn(role: "model", text: "a1")]
        let answer = try await service.ask(
            material: material(), history: history, question: "もっと詳しく", images: [Data([9])],
            session: "s", firstTurn: false
        ) { _ in }
        XCTAssertEqual(answer, "続きの答え")
        let bodies = fake.sentBodies
        XCTAssertEqual(bodies.count, 2)
        XCTAssertNil(bodies[0]["fresh"])
        XCTAssertEqual((bodies[0]["images"] as? [Any])?.count, 0)
        XCTAssertEqual(bodies[1]["fresh"] as? Bool, true)
        XCTAssertEqual((bodies[1]["images"] as? [Any])?.count, 1)
        XCTAssertEqual((bodies[1]["history"] as? [Any])?.count, 2)
    }

    func testServiceWithoutSettingsDoesNotSend() async {
        let fake = FakeAITransport([])
        let service = CircleAskService(client: AIClient(settings: AIServerSettings(), transport: fake))
        do {
            _ = try await service.ask(material: material(), history: [], question: "q", images: [], session: "s", firstTurn: true) { _ in }
            XCTFail("設定が無いのに送った")
        } catch {
            XCTAssertEqual(error as? AIError, .notConfigured)
        }
        XCTAssertTrue(fake.requests.isEmpty)
    }

    // MARK: 絵

    func testFadeKeepsInsideAndWhitensOutside() throws {
        // 黒一色の 100×100 の絵。真ん中の四角の外を薄くすると、角は明るく、真ん中は黒のまま。
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let black = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let source = try XCTUnwrap(black.cgImage)
        let square = [CGPoint(x: 40, y: 40), CGPoint(x: 60, y: 40), CGPoint(x: 60, y: 60), CGPoint(x: 40, y: 60)]
        let faded = try XCTUnwrap(CircleAskImageProcessing.fade(source, crop: CGRect(x: 0, y: 0, width: 100, height: 100),
                                                                polygon: square, amount: 0.8))
        XCTAssertGreaterThan(brightness(faded, x: 2, y: 2), 0.6)
        XCTAssertLessThan(brightness(faded, x: 50, y: 50), 0.1)
        XCTAssertNil(CircleAskImageProcessing.fade(source, crop: CGRect(x: 0, y: 0, width: 100, height: 100), polygon: [], amount: 0.8))
    }

    /// 1画素の明るさ（0〜1）。
    private func brightness(_ image: CGImage, x: Int, y: Int) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // 左上が原点の (x, y) の画素を、1×1 の面に写す。
            context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        }
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / (3 * 255)
    }
}

/// 書かれていく途中の答えを集める（どのスレッドからでも）。
private final class PartialRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func add(_ value: String) {
        lock.lock(); stored.append(value); lock.unlock()
    }

    var values: [String] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }
}
