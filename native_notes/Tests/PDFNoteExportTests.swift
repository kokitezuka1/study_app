import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// PDF の読み込み（ページの大きさ・画像化・ノートのページへの対応）と、ノートの PDF 書き出し。
@MainActor
final class PDFNoteExportTests: XCTestCase {
    /// 書き出し結果の受け取り（完了はメインに戻る）。
    private final class ResultBox: @unchecked Sendable {
        var result: Result<URL, Error>?
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("note-test-\(UUID().uuidString).pdf")
    }

    /// テスト用の2ページの PDF: 1ページ目は A4（595×842 点）、2ページ目は 400×600 点。
    private func makeTwoPagePDF() throws -> PDFPageImporter {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let data = renderer.pdfData { context in
            context.beginPage()
            UIColor.red.setFill()
            context.fill(CGRect(x: 50, y: 50, width: 200, height: 100))
            context.beginPage(withBounds: CGRect(x: 0, y: 0, width: 400, height: 600), pageInfo: [:])
            UIColor.blue.setFill()
            context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
        }
        return try PDFPageImporter(data: data)
    }

    func testPageSizesAreReadPerPage() throws {
        let importer = try makeTwoPagePDF()
        XCTAssertEqual(importer.pageCount, 2)
        let sizes = importer.pageSizes()
        XCTAssertEqual(sizes[0].width, 595, accuracy: 0.01)
        XCTAssertEqual(sizes[0].height, 842, accuracy: 0.01)
        XCTAssertEqual(sizes[1].width, 400, accuracy: 0.01)
        XCTAssertEqual(sizes[1].height, 600, accuracy: 0.01)
        XCTAssertThrowsError(try importer.pageSize(at: 2)) { error in
            XCTAssertEqual(error as? PDFPageImportError, .pageOutOfRange(2))
        }
    }

    func testRenderImageFollowsRequestedScale() throws {
        let importer = try makeTwoPagePDF()
        let first = try importer.renderImage(pageAt: 0, pixelsPerPoint: 2)
        XCTAssertEqual(first.width, 1190)
        XCTAssertEqual(first.height, 1684)
        let second = try importer.renderImage(pageAt: 1, pixelsPerPoint: 2)
        XCTAssertEqual(second.width, 800)
        XCTAssertEqual(second.height, 1200)
    }

    func testNotePagesMapToPDFPagesAndBlankPages() throws {
        let importer = try makeTwoPagePDF()
        let mapped = try PDFNotePageMapping.makeNotePages(
            from: [.pdf(pageIndex: 0), .blank, .pdf(pageIndex: 1)],
            pdfPageSizes: importer.pageSizes()
        )
        XCTAssertEqual(mapped.map(\.pdfPageIndex), [0, nil, 1])

        // PDF のページは 150dpi の座標（A4 = 1239.58×1753.33）。白紙は 1240×1754。
        XCTAssertEqual(mapped[0].page.imageWidth, 595 * 150 / 72, accuracy: 0.01)
        XCTAssertEqual(mapped[0].page.imageHeight, 842 * 150 / 72, accuracy: 0.01)
        XCTAssertEqual(mapped[1].page.imageWidth, 1240)
        XCTAssertEqual(mapped[1].page.imageHeight, 1754)
        XCTAssertEqual(mapped[2].page.imageWidth, 400 * 150 / 72, accuracy: 0.01)

        XCTAssertEqual(mapped[0].page.imageKey, PDFNotePageMapping.backgroundKey(pageID: mapped[0].page.id))
        XCTAssertEqual(mapped[1].page.imageKey, "")
        XCTAssertTrue(mapped[0].page.strokes.isEmpty)
    }

    func testNotePagesRejectMissingPDFPage() throws {
        let importer = try makeTwoPagePDF()
        XCTAssertThrowsError(
            try PDFNotePageMapping.makeNotePages(from: [.pdf(pageIndex: 5)], pdfPageSizes: importer.pageSizes())
        ) { error in
            XCTAssertEqual(error as? PDFPageImportError, .pageOutOfRange(5))
        }
    }

    func testExportWritesPagesWithTheirSizesAndBackground() throws {
        let importer = try makeTwoPagePDF()
        let mapped = try PDFNotePageMapping.makeNotePages(
            from: [.pdf(pageIndex: 0), .blank, .pdf(pageIndex: 1)],
            pdfPageSizes: importer.pageSizes()
        )
        var document = StudyDocument.blank(title: "書き出し")
        document.pages = mapped.map(\.page)
        document.pages[0].strokes = [
            Stroke(id: "s1", color: 0xFFFF0000, width: 6, isMarker: false,
                   points: [CGPoint(x: 100, y: 100), CGPoint(x: 600, y: 900)]),
        ]
        let indexByKey = Dictionary(uniqueKeysWithValues: mapped.compactMap { item in
            item.pdfPageIndex.map { (item.page.imageKey, $0) }
        })

        let url = temporaryURL()
        let box = ResultBox()
        let finished = expectation(description: "書き出し完了")
        let job = NotePDFExporter.start(
            document: document,
            to: url,
            background: { page in
                guard let index = indexByKey[page.imageKey] else { return nil }
                return try? importer.renderImage(pageAt: index, pixelsPerPoint: 2)
            },
            completion: { result in
                box.result = result
                finished.fulfill()
            }
        )
        wait(for: [finished], timeout: 60)

        guard case .success(let written)? = box.result else {
            return XCTFail("書き出しに失敗: \(String(describing: box.result))")
        }
        XCTAssertEqual(written, url)
        XCTAssertEqual(job.progress.completedUnitCount, 3)
        XCTAssertEqual(job.progress.fractionCompleted, 1, accuracy: 0.001)

        let out = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(out.pageCount, 3)
        // ノートの1ページ = 画像ピクセル × 72/150 の PDF の点。
        let sizes = (0..<out.pageCount).map { out.page(at: $0)!.bounds(for: .mediaBox).size }
        XCTAssertEqual(sizes[0].width, 595, accuracy: 0.5)
        XCTAssertEqual(sizes[0].height, 842, accuracy: 0.5)
        XCTAssertEqual(sizes[1].width, 595.2, accuracy: 0.5)
        XCTAssertEqual(sizes[1].height, 841.92, accuracy: 0.5)
        XCTAssertEqual(sizes[2].width, 400, accuracy: 0.5)
        XCTAssertEqual(sizes[2].height, 600, accuracy: 0.5)
        try? FileManager.default.removeItem(at: url)
    }

    func testCancelStopsBeforeTheNextPageAndRemovesFile() throws {
        var document = StudyDocument.blank(title: "止める")
        document.pages += [.blank(), .blank()]
        let url = temporaryURL()
        let gate = DispatchSemaphore(value: 0)
        var layers = NotePDFLayers()
        // 1ページ目の描画で止めておき、その間にキャンセルする。
        layers.studyMarks = { _, _ in gate.wait() }

        let box = ResultBox()
        let finished = expectation(description: "キャンセル完了")
        let job = NotePDFExporter.start(document: document, to: url, layers: layers) { result in
            box.result = result
            finished.fulfill()
        }
        job.cancel()
        gate.signal()
        wait(for: [finished], timeout: 60)

        guard case .failure(let error)? = box.result else {
            return XCTFail("キャンセルされずに終わった: \(String(describing: box.result))")
        }
        XCTAssertEqual(error as? NotePDFExporter.ExportError, .cancelled)
        XCTAssertTrue(job.isCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testExportRejectsEmptyDocument() {
        var document = StudyDocument.blank(title: "空")
        document.pages = []
        let finished = expectation(description: "空の書き出し")
        let box = ResultBox()
        NotePDFExporter.start(document: document, to: temporaryURL()) { result in
            box.result = result
            finished.fulfill()
        }
        wait(for: [finished], timeout: 30)
        guard case .failure(let error)? = box.result else {
            return XCTFail("空の書き出しが成功した")
        }
        XCTAssertEqual(error as? NotePDFExporter.ExportError, .noPages)
    }
}
