import UIKit
import XCTest
@testable import PrintNoteNotes

/// 共有シートからの取り込み（受信箱の形・種類の決め方・ノートの題・テキストのページ分け・取り込み）と、
/// Podcast の作業の保存・省電力の判定。
@MainActor
final class SharedImportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    // MARK: 受信箱の形

    func testDecodesTheShareExtensionManifest() throws {
        // Share Extension（PrintNoteSharedStore）が JSONEncoder の既定で書く形。
        let json = """
        {"batchId":"B","createdAt":787000000.5,"destinationDocumentId":"  ","id":"A","inputIndex":2,
         "mimeType":"application/pdf","name":"plan.pdf","path":"/x/Payloads/A-plan.pdf","type":"pdf"}
        """
        let item = try JSONDecoder().decode(SharedInboxItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.id, "A")
        XCTAssertEqual(item.batchId, "B")
        XCTAssertEqual(item.type, .pdf)
        XCTAssertEqual(item.inputIndex, 2)
        XCTAssertEqual(item.name, "plan.pdf")
        XCTAssertNil(item.destinationDocumentId)
        XCTAssertEqual(item.createdAt, Date(timeIntervalSinceReferenceDate: 787000000.5))
    }

    func testDictionaryParseLikeTryParse() {
        XCTAssertNil(SharedInboxItem(dictionary: ["type": "image"]))
        let item = SharedInboxItem(dictionary: ["id": "1", "type": "VIDEO", "url": " https://example.com/a "])
        XCTAssertEqual(item?.type, .file)
        XCTAssertEqual(item?.batchId, "1")
        XCTAssertEqual(item?.url, "https://example.com/a")
    }

    func testResolvesFileTypes() {
        func type(_ name: String, mime: String? = nil) -> SharedInboxItemType {
            SharedIncomingFiles.resolvedType(SharedInboxItem(id: "x", type: .file, name: name, mimeType: mime))
        }
        XCTAssertEqual(type("a.PDF"), .pdf)
        XCTAssertEqual(type("photo.HEIC"), .image)
        XCTAssertEqual(type("note.md"), .text)
        XCTAssertEqual(type("blob", mime: "image/png"), .image)
        XCTAssertEqual(type("blob", mime: "text/plain"), .text)
        XCTAssertEqual(type("movie.mov"), .file)
        XCTAssertEqual(SharedIncomingFiles.resolvedType(SharedInboxItem(id: "x", type: .url, name: "a.pdf")), .url)
    }

    func testDocumentTitles() {
        let now = ReminderSchedule.localCalendar().date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9))!
        XCTAssertEqual(SharedContentImporter.documentTitle([SharedInboxItem(id: "1", type: .image, name: "x.jpg", destinationTitle: "世界史")], now: now), "世界史")
        XCTAssertEqual(SharedContentImporter.documentTitle([SharedInboxItem(id: "1", type: .pdf, name: "第3回.プリント.pdf")], now: now), "第3回.プリント")
        XCTAssertEqual(SharedContentImporter.documentTitle([SharedInboxItem(id: "1", type: .url, url: "https://www.example.com/a")], now: now), "www.example.com")
        XCTAssertEqual(SharedContentImporter.documentTitle([SharedInboxItem(id: "1", type: .image, path: "/tmp/scan.png")], now: now), "scan")
        XCTAssertEqual(SharedContentImporter.documentTitle([SharedInboxItem(id: "1", type: .text)], now: now), "共有ノート 12/3")
        XCTAssertEqual(SharedContentImporter.withoutExtension(".hidden"), ".hidden")
    }

    // MARK: テキストのページ

    func testTextChunksSplitOnFormFeedAndLength() {
        XCTAssertEqual(SharedTextPages.chunks("  \r\n "), [])
        XCTAssertEqual(SharedTextPages.chunks("一\r\n二\u{0C}\u{0C}三"), ["一\n二", "三"])
        let long = (1...60).map { "\($0)行目" }.joined(separator: "\n")
        let pages = SharedTextPages.chunks(long)
        XCTAssertEqual(pages.count, 3)
        XCTAssertEqual(pages.joined(), long)
        XCTAssertTrue(pages[1].hasPrefix("28行目"))
    }

    func testRendersATextPage() throws {
        let png = try XCTUnwrap(SharedTextPages.render("本文", title: "題", pageNumber: 1, pageCount: 2))
        let image = try XCTUnwrap(UIImage(data: png))
        XCTAssertEqual(image.size.width * image.scale, 1600)
        XCTAssertEqual(image.size.height * image.scale, 2100)
    }

    // MARK: 受信箱の読み書き

    func testInboxReadsInOrderAndCompletes() throws {
        let store = try XCTUnwrap(SharedInboxStore(baseURL: folder))
        let batch = UUID().uuidString
        func stage(_ index: Int, name: String) throws -> String {
            let id = UUID().uuidString
            let payload = store.payloadsURL.appendingPathComponent("\(id)-\(name)")
            try Data("hello \(index)".utf8).write(to: payload)
            let item = SharedInboxItem(id: id, batchId: batch, type: .text, path: payload.path, name: name, inputIndex: index, createdAt: Date())
            try JSONEncoder().encode(item).write(to: store.manifestsURL.appendingPathComponent("\(id).json"))
            return id
        }
        let second = try stage(1, name: "b.txt")
        let first = try stage(0, name: "a.txt")
        // 外を指す・中身の無い項目は読まない。
        let outside = SharedInboxItem(id: UUID().uuidString, type: .image, path: "/etc/hosts")
        try JSONEncoder().encode(outside).write(to: store.manifestsURL.appendingPathComponent("\(outside.id).json"))
        try Data("broken".utf8).write(to: store.manifestsURL.appendingPathComponent("broken.json"))

        XCTAssertEqual(store.pendingItems().map(\.id), [first, second])
        store.complete(ids: [first])
        XCTAssertEqual(store.pendingItems().map(\.id), [second])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.payloadsURL.appendingPathComponent("\(first)-a.txt").path))
    }

    func testQuickActionIsTakenOnce() throws {
        let store = try XCTUnwrap(SharedInboxStore(baseURL: folder))
        try Data(#"{"version":1,"action":"morningAudio","createdAt":0}"#.utf8).write(to: store.quickActionURL)
        XCTAssertEqual(store.takePendingQuickAction(), .morningAudio)
        XCTAssertNil(store.takePendingQuickAction())
        XCTAssertEqual(SharedQuickAction.parse("scan"), .scan)
        XCTAssertNil(SharedQuickAction.parse("nope"))
    }

    // MARK: 取り込み

    func testImportsTextAndImageIntoANewNote() async throws {
        let store = try DocumentStore(directory: folder.appendingPathComponent("notes", isDirectory: true))
        let textFile = folder.appendingPathComponent("memo.txt")
        try Data("覚えること\n二行目".utf8).write(to: textFile)
        let imageFile = folder.appendingPathComponent("photo.png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        try png.write(to: imageFile)
        let items = [
            SharedInboxItem(id: "t", batchId: "B", type: .file, path: textFile.path, name: "memo.txt"),
            SharedInboxItem(id: "i", batchId: "B", type: .file, path: imageFile.path, name: "photo.png"),
            SharedInboxItem(id: "m", batchId: "B", type: .file, path: imageFile.path, name: "movie.mov"),
        ]
        let result = await SharedContentImporter.importBatch(items, into: store)
        let document = try XCTUnwrap(result.document)
        XCTAssertTrue(result.createdNewDocument)
        XCTAssertEqual(result.completedItemIds, ["t", "i"])
        XCTAssertEqual(result.failures.map(\.item.id), ["m"])
        XCTAssertEqual(result.failures.first?.message, "「movie.mov」の形式にはまだ対応していません")
        XCTAssertEqual(document.title, "memo")
        XCTAssertEqual(document.pages.count, 2)
        XCTAssertEqual(document.pages[0].imageWidth, 1600)
        XCTAssertEqual(document.pages[0].extra["txt"], FlutterJSON.string("覚えること\n二行目"))
        XCTAssertEqual(document.pages[1].imageWidth, 40)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.images.url(for: document.pages[1].imageKey).path))
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.pages.map(\.imageKey), document.pages.map(\.imageKey))
    }

    func testAddsToAnExistingNoteAndFallsBackWhenItIsGone() async throws {
        let store = try DocumentStore(directory: folder.appendingPathComponent("notes", isDirectory: true))
        let existing = try store.create(title: "英語")
        let item = SharedInboxItem(id: "u", type: .url, url: "https://example.com/page", destinationDocumentId: existing.id)
        let added = await SharedContentImporter.importBatch([item], into: store)
        XCTAssertFalse(added.createdNewDocument)
        XCTAssertEqual(added.document?.id, existing.id)
        XCTAssertEqual(try store.load(id: existing.id).pages.count, 2)

        let gone = SharedInboxItem(id: "g", type: .text, text: "メモ", destinationDocumentId: "deleted-note")
        let fallback = await SharedContentImporter.importBatch([gone], into: store)
        XCTAssertTrue(fallback.createdNewDocument)
        XCTAssertNotEqual(fallback.document?.id, "deleted-note")
    }

    func testNothingImportableReturnsNoDocument() async throws {
        let store = try DocumentStore(directory: folder.appendingPathComponent("notes", isDirectory: true))
        let result = await SharedContentImporter.importBatch(
            [SharedInboxItem(id: "x", type: .image, path: folder.appendingPathComponent("missing.png").path)],
            into: store
        )
        XCTAssertNil(result.document)
        XCTAssertEqual(result.completedItemIds, [])
        XCTAssertEqual(result.failures.first?.message, "共有項目を取り込めませんでした")
    }

    // MARK: Podcast・省電力

    func testPodcastJobRoundTrip() throws {
        let job = PodcastJob(id: "j", docId: "d", title: "世界史（深掘り）", startedAt: Date(timeIntervalSince1970: 1_700_000_000.123), pageIndex: 4)
        let back = try XCTUnwrap(PodcastJob(dictionary: job.dictionary))
        XCTAssertEqual(back.id, "j")
        XCTAssertEqual(back.docId, "d")
        XCTAssertEqual(back.title, "世界史（深掘り）")
        XCTAssertEqual(back.pageIndex, 4)
        XCTAssertEqual(back.startedAt.timeIntervalSince1970, 1_700_000_000.123, accuracy: 0.001)
        XCTAssertEqual(back.state, "queued")
        XCTAssertNil(PodcastJob(dictionary: ["title": "x"]))
        XCTAssertEqual(PodcastFormat.deepDive.rawValue, "deep_dive")
        XCTAssertEqual(PodcastLength.standard.rawValue, "default")
    }

    func testPodcastRequestBody() throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1000)).pngData { _ in }
        let body = try PodcastService.requestBody(title: "t", format: .debate, length: .long, instructions: "年号", images: [png])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["format"] as? String, "debate")
        XCTAssertEqual(json["length"] as? String, "long")
        XCTAssertEqual(json["language"] as? String, "ja")
        let images = try XCTUnwrap(json["images"] as? [[String: String]])
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first?["mediaType"], "image/jpeg")
        let jpeg = try XCTUnwrap(Data(base64Encoded: images.first?["data"] ?? ""))
        let image = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertEqual(max(image.size.width, image.size.height) * image.scale, 1568)
    }

    func testPowerSaverRule() {
        XCTAssertTrue(PowerSaver.shouldSave(lowPower: true, batteryState: .unplugged))
        XCTAssertFalse(PowerSaver.shouldSave(lowPower: true, batteryState: .charging))
        XCTAssertFalse(PowerSaver.shouldSave(lowPower: true, batteryState: .full))
        XCTAssertFalse(PowerSaver.shouldSave(lowPower: false, batteryState: .unplugged))

        var low = true
        var clock = Date(timeIntervalSince1970: 0)
        let saver = PowerSaver(lowPower: { low }, batteryState: { .unplugged }, now: { clock })
        XCTAssertTrue(saver.refresh())
        low = false
        clock = clock.addingTimeInterval(5)
        XCTAssertTrue(saver.shouldDefer(), "20秒の間は前の結果")
        clock = clock.addingTimeInterval(30)
        XCTAssertFalse(saver.shouldDefer())
    }
}
