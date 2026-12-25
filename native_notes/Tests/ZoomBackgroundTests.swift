import UIKit
import XCTest
@testable import PrintNoteNotes

/// 拡大縮小で、見えているページの背景とキャンバスを外さない（12/26「拡大縮小するたびに背景がフラッシュする」）。
/// 長いテキストを開く重さも、ここで測る。
@MainActor
final class ZoomBackgroundTests: XCTestCase {
    private var directory: URL!
    private var window: UIWindow?

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("zoom-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// PDF から作ったノート（ページごとに番号を書いた PDF と、対応表）。
    private func makePDFNote(pages: Int, in store: DocumentStore) throws -> StudyDocument {
        var document = StudyDocument.blank(title: "テキスト")
        document.pages = (0..<pages).map { _ in StudyPage.blank() }
        let bounds = CGRect(x: 0, y: 0, width: StudyPage.blankWidth * NotePageGeometry.pointsPerPixel,
                            height: StudyPage.blankHeight * NotePageGeometry.pointsPerPixel)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: store.pdfURL(noteID: document.id)) { context in
            for i in 0..<pages {
                context.beginPage()
                ("ページ \(i + 1)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 40)])
            }
        }
        let map = Dictionary(uniqueKeysWithValues: document.pages.enumerated().map { ($0.element.id, $0.offset) })
        try JSONEncoder().encode(map).write(to: store.pageMapURL(noteID: document.id))
        try store.saveImported(document, rawJSON: nil)
        return document
    }

    private func open(_ document: StudyDocument, in store: DocumentStore) -> NoteEditorViewController {
        let editor = NoteEditorViewController(store: store, document: document)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
        return editor
    }

    private func onScreen(_ editor: NoteEditorViewController) -> [PageCanvasView] {
        let visible = editor.pageContainer.convert(editor.scrollView.bounds, from: editor.scrollView)
        return editor.pageViews.filter { $0.frame.intersects(visible) }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("待っても \(what) にならない")
    }

    func testZoomingDeepInATextKeepsTheBackgroundsOnScreen() async throws {
        let store = try DocumentStore(directory: directory)
        let editor = open(try makePDFNote(pages: 40, in: store), in: store)
        try await Task.sleep(nanoseconds: 300_000_000)
        editor.scrollToPage(at: 25, animated: false)
        try await waitUntil("背景が出る") { onScreen(editor).allSatisfy { $0.backgroundImage != nil } }

        for scale: CGFloat in [2, 0.5] {
            let scrollView = editor.scrollView
            scrollView.zoomScale = scale
            let before = onScreen(editor)
            XCTAssertFalse(before.isEmpty)
            let canvases = before.map { $0.canvas.map(ObjectIdentifier.init) }
            editor.scrollViewDidEndZooming(scrollView, with: editor.pageContainer, atScale: scrollView.zoomScale)
            // 指を離した直後（次の描き直しを待たない）に、画面にあったページの背景とキャンバスがそのまま残っている。
            XCTAssertEqual(scrollView.zoomScale, 1, accuracy: 0.0001)
            for (i, page) in before.enumerated() where onScreen(editor).contains(page) {
                XCTAssertNotNil(page.backgroundImage, "拡大率 \(scale): 背景が外れた")
                XCTAssertEqual(page.canvas.map(ObjectIdentifier.init), canvases[i], "拡大率 \(scale): キャンバスを作り直した")
            }
            XCTAssertFalse(onScreen(editor).filter { before.contains($0) }.isEmpty, "見ていた場所が変わった")
            try await waitUntil("新しい細かさの背景が出る") { onScreen(editor).allSatisfy { $0.backgroundImage != nil } }
        }
    }

    /// 450ページのテキストを開くのにかかる時間を書き出す（直す前と後を比べる用。上限はゆるく置く）。
    func testOpeningAHugeText() async throws {
        let store = try DocumentStore(directory: directory)
        let document = try makePDFNote(pages: 450, in: store)
        let start = Date()
        _ = open(document, in: store)
        let seconds = Date().timeIntervalSince(start)
        print("HUGE_TEXT_OPEN_SECONDS \(String(format: "%.3f", seconds))")
        XCTAssertLessThan(seconds, 10)
    }

    func testLecturePageIsRememberedForTheSamePDF() throws {
        let store = try DocumentStore(directory: directory)
        let url = store.pdfURL(noteID: "t")
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { context in
            for i in 1...3 {
                context.beginPage()
                ("第\(i)講" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 40)])
            }
        }
        let suite = "lecture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SapuriTextFinder.rememberedPDFPageIndex(of: 2, noteID: "t", pdfURL: url, defaults: defaults), 1)
        XCTAssertEqual((defaults.dictionary(forKey: "sapuri.lecturePages") ?? [:]).count, 1)
        XCTAssertEqual(SapuriTextFinder.rememberedPDFPageIndex(of: 2, noteID: "t", pdfURL: url, defaults: defaults), 1)
        XCTAssertNil(SapuriTextFinder.rememberedPDFPageIndex(of: 9, noteID: "t", pdfURL: url, defaults: defaults))
    }
}
