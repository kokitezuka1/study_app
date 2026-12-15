import UIKit
import XCTest
@testable import PrintNoteNotes

/// 小さな絵の覚え方（最近使ったもの・指紋・ディスク・PDF の使い回し）。
@MainActor
final class ThumbnailCacheTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumb-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 最近使ったもの

    func testLRUForgetsTheLeastRecentlyUsed() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.set(1, for: "a")
        cache.set(2, for: "b")
        XCTAssertEqual(cache.value(for: "a"), 1) // a を使ったので、次に忘れるのは b
        cache.set(3, for: "c")
        XCTAssertNil(cache.value(for: "b"))
        XCTAssertEqual(cache.value(for: "a"), 1)
        XCTAssertEqual(cache.value(for: "c"), 3)
        XCTAssertEqual(cache.count, 2)
        cache.removeValue(for: "a")
        XCTAssertNil(cache.value(for: "a"))
        XCTAssertEqual(cache.order, ["c"])
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
    }

    func testLRUReplacingAKeyDoesNotGrow() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache.set(1, for: "a")
        cache.set(2, for: "a")
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.order, ["a"])
        XCTAssertEqual(cache.value(for: "a"), 2)
    }

    // MARK: 指紋

    func testFingerprintIsStableAndFollowsTheContent() {
        var page = StudyPage.blank(id: "p1")
        let first = ThumbnailFingerprint.of(page, extra: "x")
        XCTAssertEqual(first, ThumbnailFingerprint.of(page, extra: "x"))
        XCTAssertEqual(first.count, 32)
        // 背景の PDF の版など、ページの外のものが変われば変わる。
        XCTAssertNotEqual(first, ThumbnailFingerprint.of(page, extra: "y"))
        // 中身が変われば変わる。
        page.imageWidth += 1
        XCTAssertNotEqual(first, ThumbnailFingerprint.of(page, extra: "x"))
    }

    // MARK: ディスク

    func testDiskCacheStoresAndReadsByNoteAndFingerprint() throws {
        let disk = ThumbnailDiskCache(directory: directory, maxFiles: 10, keepsOnePerNote: false)
        let image = try XCTUnwrap(Self.image())
        XCTAssertNil(disk.image(noteID: "n1", fingerprint: "abc"))
        disk.store(image, noteID: "n1", fingerprint: "abc")
        let read = try XCTUnwrap(disk.image(noteID: "n1", fingerprint: "abc"))
        XCTAssertEqual(read.size.width * read.scale, 8)
        XCTAssertNil(disk.image(noteID: "n2", fingerprint: "abc"))
        XCTAssertNil(disk.image(noteID: "n1", fingerprint: "def"))

        disk.removeAll(noteID: "n1")
        XCTAssertNil(disk.image(noteID: "n1", fingerprint: "abc"))
    }

    func testOnePerNoteRemovesTheOlderPicture() throws {
        let disk = ThumbnailDiskCache(directory: directory, maxFiles: 10, keepsOnePerNote: true)
        let image = try XCTUnwrap(Self.image())
        disk.store(image, noteID: "n1", fingerprint: "old")
        disk.store(image, noteID: "n1", fingerprint: "new")
        XCTAssertNil(disk.image(noteID: "n1", fingerprint: "old"))
        XCTAssertNotNil(disk.image(noteID: "n1", fingerprint: "new"))
    }

    func testPruneKeepsTheNewestWhenOverTheLimit() throws {
        let disk = ThumbnailDiskCache(directory: directory, maxFiles: 5, keepsOnePerNote: false)
        let image = try XCTUnwrap(Self.image())
        for index in 0..<7 {
            disk.store(image, noteID: "n", fingerprint: "f\(index)")
            let url = disk.fileURL(noteID: "n", fingerprint: "f\(index)")
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceReferenceDate: Double(index) * 100)], ofItemAtPath: url.path
            )
        }
        disk.prune()
        // 7枚 → 上限 5 の 8 割（4枚）まで、古いほうから消す。
        XCTAssertNil(disk.image(noteID: "n", fingerprint: "f0"))
        XCTAssertNil(disk.image(noteID: "n", fingerprint: "f2"))
        XCTAssertNotNil(disk.image(noteID: "n", fingerprint: "f3"))
        XCTAssertNotNil(disk.image(noteID: "n", fingerprint: "f6"))
        XCTAssertEqual(ThumbnailDiskCache.filesToRemove(count: 7, maxFiles: 5), 3)
        XCTAssertEqual(ThumbnailDiskCache.filesToRemove(count: 5, maxFiles: 5), 0)
    }

    func testFolderNamesAreSafe() {
        XCTAssertEqual(ThumbnailDiskCache.folderName(noteID: "abc-12_Z"), "abc-12_Z")
        XCTAssertEqual(ThumbnailDiskCache.folderName(noteID: "../a/b"), "___a_b")
        XCTAssertEqual(ThumbnailDiskCache.folderName(noteID: ""), "_")
    }

    // MARK: ページ一覧の鍵

    func testPageThumbnailKeysUseThePageAndTheFingerprint() {
        XCTAssertEqual(PageThumbnailRenderer.key(pageID: "p1", fingerprint: "ff"), "p1#ff")
        XCTAssertNotEqual(PageThumbnailRenderer.key(pageID: "p1", fingerprint: "ff"),
                          PageThumbnailRenderer.key(pageID: "p2", fingerprint: "ff"))
        XCTAssertEqual(PageThumbnailRenderer.diskName(pageID: "p/1", fingerprint: "ff"), "p_1-ff")
    }

    // MARK: PDF の使い回し

    func testImporterCacheReopensOnlyWhenTheFileChanges() throws {
        let url = directory.appendingPathComponent("a.pdf")
        try Self.pdfData(pages: 1).write(to: url)
        let cache = PDFImporterCache()
        let first = try XCTUnwrap(cache.importer(at: url))
        XCTAssertTrue(cache.importer(at: url) === first)

        // 届き直した（大きさ・日時が変わった）PDF は開き直す。
        try Self.pdfData(pages: 2).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        let second = try XCTUnwrap(cache.importer(at: url))
        XCTAssertFalse(second === first)
        XCTAssertEqual(second.pageCount, 2)

        XCTAssertNil(cache.importer(at: directory.appendingPathComponent("none.pdf")))
        XCTAssertNil(PDFImporterCache.stamp(of: directory.appendingPathComponent("none.pdf")))
    }

    func testPageMapIsReadAgainWhenItChanges() throws {
        let url = directory.appendingPathComponent("a.pages.json")
        try JSONEncoder().encode(["p1": 0]).write(to: url)
        let cache = PDFImporterCache()
        XCTAssertEqual(cache.pageMap(at: url), ["p1": 0])
        try JSONEncoder().encode(["p1": 0, "p2": 0]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        XCTAssertEqual(cache.pageMap(at: url), ["p1": 0, "p2": 0])
    }

    // MARK: 道具

    private static func image() -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private static func pdfData(pages: Int) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 300)).pdfData { context in
            for _ in 0..<pages {
                context.beginPage()
            }
        }
    }
}
