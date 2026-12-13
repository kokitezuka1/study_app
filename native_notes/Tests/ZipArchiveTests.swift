import Foundation
import XCTest
@testable import PrintNoteNotes

/// 小さな ZIP の読み書き（Import/ZipArchive.swift）と、元データの zip（Import/RawNoteArchive.swift）。
final class ZipArchiveTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    /// ノート・画像・PDF の置き場を作る。
    private func makeLocations() throws -> RawNoteArchive.Locations {
        let root = try makeFolder()
        let locations = RawNoteArchive.Locations(
            notes: root.appendingPathComponent("notes", isDirectory: true),
            images: root.appendingPathComponent("notes/images", isDirectory: true),
            pdf: root.appendingPathComponent("notes/pdf", isDirectory: true)
        )
        for url in [locations.notes, locations.images, locations.pdf] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return locations
    }

    private func fixtureObject() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flutter_note_sample.json")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// PNG の印で始まるだけの、画像のつもりのデータ。
    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
    private let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 8, 7, 6])

    /// 見本のノートを置き場に書く（id と題名を替えられる）。
    private func writeNote(id: String, title: String, extra: [String: Any] = [:], into locations: RawNoteArchive.Locations) throws {
        var object = try fixtureObject()
        object["id"] = id
        object["title"] = title
        for (key, value) in extra { object[key] = value }
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: locations.notes.appendingPathComponent("\(id).json"))
        try pngBytes.write(to: locations.images.appendingPathComponent("blob-pa.png"))
        try jpgBytes.write(to: locations.images.appendingPathComponent("img-1.jpg"))
    }

    // MARK: ZIP

    func testCRC32MatchesKnownValue() {
        XCTAssertEqual(ZipArchive.crc32(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(ZipArchive.crc32(Data()), 0)
    }

    func testStoredZipRoundTripKeepsJapaneseNamesAndBytes() throws {
        let url = try makeFolder().appendingPathComponent("a.zip")
        let entries = [
            ZipArchive.Entry(name: "document.json", data: Data("{\"title\":\"英語\"}".utf8)),
            ZipArchive.Entry(name: "notes/1-数学 ノート/images/画像.png", data: pngBytes),
            ZipArchive.Entry(name: "empty.txt", data: Data()),
        ]
        try ZipArchive.write(entries, to: url)
        let read = try ZipArchive.read(url: url)
        XCTAssertEqual(read, entries)
    }

    func testWriterSkipsDuplicateNames() throws {
        let url = try makeFolder().appendingPathComponent("dup.zip")
        let writer = try ZipArchive.Writer(url: url)
        try writer.add(name: "a.txt", data: Data("1".utf8))
        try writer.add(name: "a.txt", data: Data("2".utf8))
        XCTAssertEqual(writer.count, 1)
        try writer.finish()
        XCTAssertEqual(try ZipArchive.read(url: url).map(\.data), [Data("1".utf8)])
    }

    /// 今のアプリの zip（deflate で縮めたもの）も読める。手で ZIP を組み立てて確かめる。
    func testReadsDeflatedEntries() throws {
        let original = Data(String(repeating: "ノートの中身 ", count: 200).utf8)
        let packed = try XCTUnwrap(ZipArchive.deflate(original))
        XCTAssertLessThan(packed.count, original.count)
        let name = Data("document.json".utf8)
        let crc = ZipArchive.crc32(original)

        var zip = Data()
        func u16(_ v: Int) { zip.append(UInt8(v & 0xFF)); zip.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32) { for shift in [0, 8, 16, 24] { zip.append(UInt8((v >> UInt32(shift)) & 0xFF)) } }
        // ファイルの見出し
        u32(0x0403_4B50); u16(20); u16(0); u16(8); u16(0); u16(0)
        u32(crc); u32(UInt32(packed.count)); u32(UInt32(original.count)); u16(name.count); u16(0)
        zip.append(name)
        zip.append(packed)
        // 目次
        let directoryOffset = zip.count
        u32(0x0201_4B50); u16(20); u16(20); u16(0); u16(8); u16(0); u16(0)
        u32(crc); u32(UInt32(packed.count)); u32(UInt32(original.count)); u16(name.count); u16(0); u16(0)
        u16(0); u16(0); u32(0); u32(0)
        zip.append(name)
        let directorySize = zip.count - directoryOffset
        // 終わりの印
        u32(0x0605_4B50); u16(0); u16(0); u16(1); u16(1)
        u32(UInt32(directorySize)); u32(UInt32(directoryOffset)); u16(0)

        let entries = try ZipArchive.read(zip)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.name, "document.json")
        XCTAssertEqual(entries.first?.data, original)
    }

    func testRejectsNonZipData() {
        XCTAssertThrowsError(try ZipArchive.read(Data("not a zip at all, just some text bytes".utf8))) { error in
            XCTAssertEqual(error as? ZipArchive.ZipError, .notAZip)
        }
    }

    func testDetectsCorruptedContent() throws {
        let url = try makeFolder().appendingPathComponent("bad.zip")
        try ZipArchive.write([ZipArchive.Entry(name: "a.txt", data: Data("hello world".utf8))], to: url)
        var data = try Data(contentsOf: url)
        // 中身（見出し 30 + 名前 5 の後ろ）の1文字目を書き換える。
        data[35] = UInt8(ascii: "J")
        XCTAssertThrowsError(try ZipArchive.read(data)) { error in
            XCTAssertEqual(error as? ZipArchive.ZipError, .checksumMismatch("a.txt"))
        }
    }

    func testDOSDateTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9, minute: 30, second: 41))!
        let stamp = ZipArchive.dosDateTime(date, calendar: calendar)
        XCTAssertEqual(stamp.time, UInt16(9 << 11 | 30 << 5 | 20))
        XCTAssertEqual(stamp.date, UInt16((2026 - 1980) << 9 | 12 << 5 | 13))
    }

    // MARK: 元データの zip

    func testExportOneNoteUsesFlutterLayout() throws {
        let source = try makeLocations()
        try writeNote(id: "n1", title: "英語 長文", into: source)
        try Data("%PDF-1.4 fake".utf8).write(to: DocumentStore.pdfFile(in: source.pdf, noteID: "n1"))
        try Data("{\"pa\":0}".utf8).write(to: DocumentStore.pageMapFile(in: source.pdf, noteID: "n1"))
        let zip = try makeFolder().appendingPathComponent("one.zip")

        let count = try RawNoteArchive.export(noteIDs: ["n1", "missing"], from: source, to: zip)
        XCTAssertEqual(count, 1)
        let names = Set(try ZipArchive.read(url: zip).map(\.name))
        XCTAssertEqual(names, [
            "document.json",
            "images/blob-pa.png.png",
            "images/img-1.jpg.jpg",
            "pdf/background.pdf",
            "pdf/pages.json",
        ])
    }

    func testRoundTripGivesNewIDsAndRemapsImages() throws {
        let source = try makeLocations()
        try writeNote(id: "n1", title: "英語 長文", extra: ["trashed": "2026-12-01T00:00:00.000Z"], into: source)
        try Data("%PDF-1.4 fake".utf8).write(to: DocumentStore.pdfFile(in: source.pdf, noteID: "n1"))
        let zip = try makeFolder().appendingPathComponent("one.zip")
        try RawNoteArchive.export(noteIDs: ["n1"], from: source, to: zip)

        let target = try makeLocations()
        let notes = try RawNoteArchive.prepareImport(url: zip, into: target)
        XCTAssertEqual(notes.count, 1)
        let note = try XCTUnwrap(notes.first)
        XCTAssertNotEqual(note.document.id, "n1")
        XCTAssertEqual(note.document.title, "英語 長文")
        XCTAssertFalse(note.document.isTrashed)

        let page = note.document.pages[0]
        XCTAssertNotEqual(page.imageKey, "blob-pa.png")
        XCTAssertTrue(page.imageKey.hasSuffix(".png"))
        XCTAssertEqual(try Data(contentsOf: target.images.appendingPathComponent(page.imageKey)), pngBytes)
        let imageNote = try XCTUnwrap(page.imageNotes.first)
        XCTAssertNotEqual(imageNote.imageKey, "img-1.jpg")
        XCTAssertTrue(imageNote.imageKey.hasSuffix(".jpg"))
        XCTAssertEqual(try Data(contentsOf: target.images.appendingPathComponent(imageNote.imageKey)), jpgBytes)
        // PDF の背景は新しい id で置く。
        XCTAssertTrue(FileManager.default.fileExists(atPath: DocumentStore.pdfFile(in: target.pdf, noteID: note.document.id).path))
        // 保存する JSON にも新しい id・キーが入り、知らない項目（chat など）が残る。
        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: note.json) as? [String: Any])
        XCTAssertEqual(saved["id"] as? String, note.document.id)
        XCTAssertNil(saved["trashed"])
        XCTAssertNotNil(saved["chat"])
    }

    func testExportManyNotesUsesFoldersAndImportsEach() throws {
        let source = try makeLocations()
        try writeNote(id: "n1", title: "数学", into: source)
        try writeNote(id: "n2", title: "数学", into: source)
        let zip = try makeFolder().appendingPathComponent("many.zip")
        XCTAssertEqual(try RawNoteArchive.export(noteIDs: ["n1", "n2"], from: source, to: zip), 2)
        let names = try ZipArchive.read(url: zip).map(\.name)
        XCTAssertTrue(names.contains("notes/1-数学/document.json"))
        XCTAssertTrue(names.contains("notes/2-数学/document.json"))
        XCTAssertTrue(names.contains("notes/2-数学/images/blob-pa.png.png"))

        let notes = try RawNoteArchive.prepareImport(url: zip, into: try makeLocations())
        XCTAssertEqual(notes.count, 2)
        XCTAssertNotEqual(notes[0].document.id, notes[1].document.id)
        XCTAssertNotEqual(notes[0].document.pages[0].imageKey, notes[1].document.pages[0].imageKey)
    }

    /// 今のアプリの zip（画像のキーに拡張子が無い）も読める。
    func testImportsFlutterArchiveWithExtensionlessKeys() throws {
        var object = try fixtureObject()
        var pages = try XCTUnwrap(object["pages"] as? [[String: Any]])
        pages[0]["img"] = "abc"
        pages[0]["imageNotes"] = []
        object["pages"] = pages
        let json = try JSONSerialization.data(withJSONObject: object)
        let entries = [
            ZipArchive.Entry(name: "document.json", data: json),
            ZipArchive.Entry(name: "images/abc.png", data: pngBytes),
            ZipArchive.Entry(name: "__MACOSX/._document.json", data: Data([0])),
        ]
        let target = try makeLocations()
        let notes = try RawNoteArchive.prepareImport(entries: entries, into: target)
        let key = try XCTUnwrap(notes.first?.document.pages[0].imageKey)
        XCTAssertNotEqual(key, "abc")
        XCTAssertTrue(key.hasSuffix(".png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.images.appendingPathComponent(key).path))
    }

    func testImportWithoutDocumentFails() throws {
        let entries = [ZipArchive.Entry(name: "images/a.png", data: pngBytes)]
        XCTAssertThrowsError(try RawNoteArchive.prepareImport(entries: entries, into: try makeLocations())) { error in
            XCTAssertEqual(error as? RawNoteArchive.ArchiveError, .noDocument)
        }
    }

    func testExportWithNothingFails() throws {
        let zip = try makeFolder().appendingPathComponent("none.zip")
        XCTAssertThrowsError(try RawNoteArchive.export(noteIDs: ["missing"], from: try makeLocations(), to: zip)) { error in
            XCTAssertEqual(error as? RawNoteArchive.ArchiveError, .nothingToExport)
        }
    }

    func testSafeKeysAndNames() {
        XCTAssertTrue(RawNoteArchive.isSafeKey("abc.png"))
        XCTAssertFalse(RawNoteArchive.isSafeKey("../x"))
        XCTAssertFalse(RawNoteArchive.isSafeKey(".hidden"))
        XCTAssertFalse(RawNoteArchive.isSafeKey(""))
        XCTAssertEqual(RawNoteArchive.safeName("a/b:c"), "a-b-c")
        XCTAssertEqual(RawNoteArchive.safeName("  "), "ノート")
        XCTAssertEqual(RawNoteArchive.imageExtension(pngBytes), "png")
        XCTAssertEqual(RawNoteArchive.imageExtension(jpgBytes), "jpg")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3))!
        XCTAssertEqual(RawNoteArchive.archiveName(titles: ["英語"], date: date, calendar: calendar), "英語")
        XCTAssertEqual(RawNoteArchive.archiveName(titles: ["a", "b"], date: date, calendar: calendar), "ノート2冊-2026-12-03")
    }
}
