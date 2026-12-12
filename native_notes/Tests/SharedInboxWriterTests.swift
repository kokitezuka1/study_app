import XCTest
@testable import PrintNoteNotes

/// 共有シート（Share Extension）が書く受信箱を、アプリの SharedInboxStore がそのまま読めるか。
final class SharedInboxWriterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-writer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func makeSource(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent("source-\(UUID().uuidString)-\(name)")
        try Data(text.utf8).write(to: url)
        return url
    }

    func testWrittenBatchRoundTripsThroughTheStore() throws {
        let writer = try XCTUnwrap(SharedInboxWriter(baseURL: folder))
        let store = try XCTUnwrap(SharedInboxStore(baseURL: folder))
        let batch = UUID().uuidString
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

        let pdf = try writer.stageFile(
            at: try makeSource("plan.pdf", "%PDF-1.4 fake"),
            batchId: batch, inputIndex: 0, type: .pdf, name: "第3回/プリント.pdf",
            mimeType: "application/pdf", destinationTitle: " 世界史 ", now: now
        )
        let image = try writer.stageData(Data([1, 2, 3]), batchId: batch, inputIndex: 1, type: .image, name: "photo.png", mimeType: "image/png", now: now)
        let text = try writer.stageText("一行目\n二行目", batchId: batch, inputIndex: 2, now: now)
        let link = try writer.stageURL(XCTUnwrap(URL(string: "https://example.com/a?b=1")), batchId: batch, inputIndex: 3, now: now)

        // manifest を書くまでは、アプリからは見えない。
        XCTAssertEqual(store.pendingItems(), [])
        try writer.commit([link, text, image, pdf])

        let pending = store.pendingItems()
        XCTAssertEqual(pending.map(\.id), [pdf.id, image.id, text.id, link.id])
        XCTAssertEqual(pending, [pdf, image, text, link])
        XCTAssertEqual(pending.map(\.type), [.pdf, .image, .text, .url])
        XCTAssertTrue(pending.allSatisfy { $0.batchId == batch && $0.createdAt == now })

        // ファイルは Payloads/<id>-<名前>。名前の / は - に。
        XCTAssertEqual(pending[0].name, "第3回-プリント.pdf")
        XCTAssertEqual(pending[0].path, store.payloadsURL.appendingPathComponent("\(pdf.id)-第3回-プリント.pdf").path)
        XCTAssertEqual(pending[0].mimeType, "application/pdf")
        XCTAssertEqual(pending[0].destinationTitle, "世界史")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(pending[0].path))), Data("%PDF-1.4 fake".utf8))
        // 文字はファイルに（題は共有元が付けたときだけ）。リンクはファイル無し。
        XCTAssertNil(pending[2].name)
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(pending[2].path), encoding: .utf8), "一行目\n二行目")
        XCTAssertNil(pending[3].path)
        XCTAssertEqual(pending[3].url, "https://example.com/a?b=1")
        XCTAssertEqual(pending[3].mimeType, "text/uri-list")

        // 写しかけの隠しファイルは残らない。
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.payloadsURL.path).filter { $0.hasSuffix(".partial") }
        XCTAssertEqual(leftovers, [])

        // 取り込み済みにすると、manifest もファイルも消える。
        store.complete(ids: pending.map(\.id))
        XCTAssertEqual(store.pendingItems(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.payloadsURL.path), [])
    }

    func testManifestUsesTheSameKeysAsTheFlutterExtension() throws {
        let writer = try XCTUnwrap(SharedInboxWriter(baseURL: folder))
        let item = try writer.stageText("本文", batchId: "B", inputIndex: 0, title: "メモ")
        try writer.commit([item])
        let data = try Data(contentsOf: writer.manifestsURL.appendingPathComponent("\(item.id).json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["id"] as? String, item.id)
        XCTAssertEqual(object["batchId"] as? String, "B")
        XCTAssertEqual(object["type"] as? String, "text")
        XCTAssertEqual(object["inputIndex"] as? Int, 0)
        XCTAssertEqual(object["name"] as? String, "メモ")
        XCTAssertEqual(object["mimeType"] as? String, "text/plain")
        XCTAssertNotNil(object["createdAt"] as? Double)
        XCTAssertNotNil(object["path"] as? String)
        XCTAssertNil(object["url"])
    }

    func testRejectsEmptyAndUnsupported() throws {
        let writer = try XCTUnwrap(SharedInboxWriter(baseURL: folder))
        XCTAssertThrowsError(try writer.stageFile(at: try makeSource("empty.pdf", ""), batchId: "B", inputIndex: 0, type: .pdf, name: nil)) {
            XCTAssertEqual($0 as? SharedInboxWriter.WriteError, .emptyPayload)
        }
        XCTAssertThrowsError(try writer.stageFile(at: folder, batchId: "B", inputIndex: 0, type: .pdf, name: nil))
        XCTAssertThrowsError(try writer.stageText("  \n ", batchId: "B", inputIndex: 0))
        XCTAssertThrowsError(try writer.stageData(Data(), batchId: "B", inputIndex: 0, type: .image, name: "a.png"))
        XCTAssertThrowsError(try writer.stageURL(URL(fileURLWithPath: "/tmp/a.pdf"), batchId: "B", inputIndex: 0))
        XCTAssertThrowsError(try writer.stageURL(XCTUnwrap(URL(string: "mailto:a@example.com")), batchId: "B", inputIndex: 0))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: writer.payloadsURL.path), [])
    }

    func testDiscardRemovesStagedFiles() throws {
        let writer = try XCTUnwrap(SharedInboxWriter(baseURL: folder))
        let store = try XCTUnwrap(SharedInboxStore(baseURL: folder))
        let one = try writer.stageFile(at: try makeSource("a.png", "png"), batchId: "B", inputIndex: 0, type: .image, name: nil)
        let two = try writer.stageText("text", batchId: "B", inputIndex: 1)
        writer.discard([one, two])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: writer.payloadsURL.path), [])
        XCTAssertEqual(store.pendingItems(), [])
    }

    func testSweepRemovesOnlyOldUnreferencedFiles() throws {
        let writer = try XCTUnwrap(SharedInboxWriter(baseURL: folder))
        let kept = try writer.stageText("渡したもの", batchId: "B", inputIndex: 0)
        try writer.commit([kept])
        let orphan = try writer.stageText("途中で終わったもの", batchId: "C", inputIndex: 0)
        let fresh = try writer.stageText("今写しているもの", batchId: "D", inputIndex: 0)
        let old = Date().addingTimeInterval(-3 * 24 * 60 * 60)
        for path in [kept.path, orphan.path] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: try XCTUnwrap(path))
        }

        XCTAssertEqual(writer.sweepOrphans(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(kept.path)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(orphan.path)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(fresh.path)))
    }

    func testSafeFileNames() {
        XCTAssertEqual(SharedInboxWriter.safeFileName("a/b\\c:d.pdf", fallbackExtension: nil), "a-b-c-d.pdf")
        XCTAssertEqual(SharedInboxWriter.safeFileName("  ", fallbackExtension: "png"), "shared-item.png")
        XCTAssertEqual(SharedInboxWriter.safeFileName(nil, fallbackExtension: nil), "shared-item")
        XCTAssertEqual(SharedInboxWriter.safeFileName("IMG_0001", fallbackExtension: "heic"), "IMG_0001.heic")
        XCTAssertEqual(SharedInboxWriter.safeFileName("scan.jpg", fallbackExtension: "png"), "scan.jpg")
        XCTAssertEqual(SharedInboxWriter.safeFileName(String(repeating: "あ", count: 150), fallbackExtension: nil).count, 100)
    }
}
