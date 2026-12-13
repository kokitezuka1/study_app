import Foundation
import XCTest
@testable import PrintNoteNotes

/// 今のアプリ（Flutter）の「生データの書き出し」の zip を読み込む（docs/OLD-ZIP-FORMAT.md・Import/RawNoteArchiveImport.swift）。
/// zip はテストの中で組み立てる（stored と deflate、データ記述子つきも）。
final class OldZipImportTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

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

    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4, 5, 6, 7, 8])
    private let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 8, 7, 6, 5, 4])

    // MARK: zip を組み立てる

    private struct RawEntry {
        var name: String
        var data: Data
        var deflate = true
        /// 大きさと CRC を中身の後ろ（データ記述子）に書く（Dart の archive などが使う形）。
        var descriptor = false
        /// 目次に書く「元の大きさ」を変える（上限のテスト）。
        var claimedSize: UInt32?
    }

    private func makeZip(_ entries: [RawEntry]) throws -> Data {
        func u16(_ d: inout Data, _ v: Int) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func u32(_ d: inout Data, _ v: UInt32) {
            for shift in [0, 8, 16, 24] { d.append(UInt8((v >> UInt32(shift)) & 0xFF)) }
        }
        var zip = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let packed: Data
            if entry.deflate {
                packed = try XCTUnwrap(ZipArchive.deflate(entry.data))
            } else {
                packed = entry.data
            }
            let crc = ZipArchive.crc32(entry.data)
            let method = entry.deflate ? 8 : 0
            let flags = 0x0800 | (entry.descriptor ? 0x0008 : 0)
            let size = entry.claimedSize ?? UInt32(entry.data.count)
            let offset = zip.count
            u32(&zip, 0x0403_4B50); u16(&zip, 20); u16(&zip, flags); u16(&zip, method); u16(&zip, 0); u16(&zip, 0)
            u32(&zip, entry.descriptor ? 0 : crc)
            u32(&zip, entry.descriptor ? 0 : UInt32(packed.count))
            u32(&zip, entry.descriptor ? 0 : size)
            u16(&zip, name.count); u16(&zip, 0)
            zip.append(name)
            zip.append(packed)
            if entry.descriptor {
                u32(&zip, 0x0807_4B50); u32(&zip, crc); u32(&zip, UInt32(packed.count)); u32(&zip, size)
            }
            u32(&central, 0x0201_4B50); u16(&central, 20); u16(&central, 20); u16(&central, flags); u16(&central, method)
            u16(&central, 0); u16(&central, 0)
            u32(&central, crc); u32(&central, UInt32(packed.count)); u32(&central, size)
            u16(&central, name.count); u16(&central, 0); u16(&central, 0); u16(&central, 0); u16(&central, 0)
            u32(&central, 0); u32(&central, UInt32(offset))
            central.append(name)
        }
        let directoryOffset = zip.count
        zip.append(central)
        u32(&zip, 0x0605_4B50); u16(&zip, 0); u16(&zip, 0); u16(&zip, entries.count); u16(&zip, entries.count)
        u32(&zip, UInt32(central.count)); u32(&zip, UInt32(directoryOffset)); u16(&zip, 0)
        return zip
    }

    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// 今のアプリの StudyDocument.toJson と同じ形のノート（画像のキーは拡張子なし）。
    private func flutterDocument() -> [String: Any] {
        let strokeInk: [String: Any] = ["id": "s1", "color": 4278190080, "width": 2.5, "marker": false,
                                        "pts": [100.0, 200.0, 150.5, 220.25, 200.0, 260.0], "prs": [0.4, 0.6, 0.5],
                                        "k": "fountain", "ink": ["sen": 0.5, "gain": 1.2, "shp": 0.3, "op": 1.0, "sp": 1.0]]
        let strokeShape: [String: Any] = ["id": "s2", "color": 4294901760, "width": 6.0, "marker": true,
                                          "pts": [10.0, 10.0, 300.0, 10.0], "shape": "line"]
        let rectSticker: [String: Any] = ["id": "st1", "rect": [10.0, 20.0, 100.0, 40.0], "color": 4294951175,
                                          "label": "語彙", "ok": 2, "ng": 1, "lw": true, "at": "2026-12-01T08:00:00.000",
                                          "ss": 2, "due": "2026-12-20T08:00:00.000", "fs": 3.2, "fd": 5.1,
                                          "cs": "review", "reps": 3, "lapses": 1]
        let markerSticker: [String: Any] = ["id": "st2", "rect": [50.0, 60.0, 200.0, 30.0], "color": 4291989615,
                                            "label": "", "ok": 0, "ng": 0, "lw": false, "at": NSNull(), "ss": 0,
                                            "due": NSNull(), "mask": [0.0, 15.0, 200.0, 15.0], "mw": 27.28,
                                            "hints": [strokeShape], "cs": "newCard", "reps": 0, "lapses": 0]
        let text: [String: Any] = ["id": "t1", "rect": [300.0, 400.0, 240.0, 60.0], "text": "大事", "color": 4278190080,
                                   "fs": 32.0, "b": 1, "bs": 1, "bc": 4294964637]
        let imageNote: [String: Any] = ["id": "i1", "rect": [500.0, 600.0, 200.0, 150.0], "imageKey": "k2", "rotation": 15.0]
        let question: [String: Any] = ["id": "q1", "rect": [700.0, 100.0, 40.0, 40.0], "q": "なぜ？", "resolved": false,
                                       "created": "2026-12-02T10:00:00.000"]
        let page1: [String: Any] = [
            "id": "p1", "img": "k1", "w": 1240.0, "h": 1754.0, "boardExpansion": 0.18,
            "txt": "印刷の文字", "tlk": "txl-k1", "hd": ["見出し"], "rd": ["img": "k1", "hw": "abc"],
            "layers": ["visible": ["background": true, "handwriting": true, "images": true, "text": true, "studyMarks": true],
                       "locked": ["background": true, "handwriting": false, "images": false, "text": false, "studyMarks": false]],
            "originalImageKey": "k0", "backgroundSpacingMm": 8.0,
            "strokes": [strokeInk, strokeShape], "stickers": [rectSticker, markerSticker],
            "textNotes": [text], "imageNotes": [imageNote], "questions": [question],
        ]
        let page2: [String: Any] = [
            "id": "p2", "img": "", "w": 1240.0, "h": 1754.0, "boardExpansion": 0.0, "inf": true, "board": [0.0, 0.0, 120.0, 0.0],
            "layers": ["visible": [String: Any](), "locked": [String: Any]()], "backgroundSpacingMm": 8.0,
            "strokes": [Any](), "stickers": [Any](), "textNotes": [Any](), "imageNotes": [Any](), "questions": [Any](),
        ]
        let review: [String: Any] = ["sid": "st1", "pid": "p1", "label": "語彙", "at": "2026-12-01T08:00:00.000",
                                     "ok": true, "g": 3]
        let toc: [String: Any] = ["id": "c1", "title": "第1章", "lv": 1, "page": "p1", "src": "user"]
        return [
            "id": "old1", "title": "英語 プリント", "subject": "英語", "group": "英語/1学期", "sync": true,
            "pageTurn": "single", "favorite": true,
            "created": "2026-11-30T09:00:00.000", "updated": "2026-12-10T21:15:30.123456",
            "pages": [page1, page2],
            "reviews": [review],
            "aiQuizzes": [Any](), "aiWritten": [Any](), "studyGuides": [Any](),
            "chat": [["role": "user", "text": "ここ分からない", "created": "2026-12-01T08:00:00.000"]],
            "vocabulary": [["id": "v1", "word": "apple"]],
            "toc": [toc],
        ]
    }

    /// 今のアプリの zip（document.json と images/<キー>.<拡張子>）。
    private func flutterZip(document: [String: Any], deflate: Bool, descriptor: Bool = false) throws -> Data {
        try makeZip([
            RawEntry(name: "document.json", data: try json(document), deflate: deflate, descriptor: descriptor),
            RawEntry(name: "images/k1.png", data: pngBytes, deflate: deflate, descriptor: descriptor),
            RawEntry(name: "images/k2.jpg", data: jpgBytes, deflate: deflate, descriptor: descriptor),
        ])
    }

    // MARK: 今のアプリの zip

    func testDeflatedFlutterZipImportsEveryElement() throws {
        let zip = try flutterZip(document: flutterDocument(), deflate: true)
        let source = RawNoteArchive.Source.zip(try ZipArchive.Reader(zip))
        let inspection = try RawNoteArchive.inspect(source)
        XCTAssertEqual(inspection.candidates, [RawNoteArchive.Candidate(
            prefix: "", originalID: "old1", title: "英語 プリント", pageCount: 2, hasSyncVersions: false
        )])

        let locations = try makeLocations()
        let note = try RawNoteArchive.build(from: source, placement: .init(prefix: "", targetID: "new1"),
                                            into: locations, stagePDF: false)
        let document = note.document
        XCTAssertEqual(document.id, "new1")
        XCTAssertEqual(note.originalID, "old1")
        XCTAssertEqual(document.title, "英語 プリント")
        XCTAssertEqual(document.subject, "英語")
        XCTAssertEqual(document.group, "英語/1学期")
        XCTAssertTrue(document.isFavorite)
        XCTAssertEqual(document.extra[RawNoteArchive.importedFromKey], .string("old1"))
        XCTAssertEqual(document.pages.map(\.id), ["p1", "p2"])

        // 線: 筆圧・ペンの種類・図形・インクの設定はそのまま。
        let page = document.pages[0]
        XCTAssertEqual(page.strokes.count, 2)
        XCTAssertEqual(page.strokes[0].pressures, [0.4, 0.6, 0.5])
        XCTAssertEqual(page.strokes[0].kind, "fountain")
        XCTAssertEqual(page.strokes[0].points.count, 3)
        XCTAssertNotNil(page.strokes[0].extra["ink"])
        XCTAssertEqual(page.strokes[1].shape, "line")
        XCTAssertTrue(page.strokes[1].isMarker)
        // 付箋（四角と暗記マーカーの帯）・テキスト・貼った画像・質問の印。
        XCTAssertEqual(page.stickers.count, 2)
        XCTAssertNotNil(page.stickers[1].mask)
        XCTAssertEqual(page.stickers[1].maskWidth, 27.28)
        XCTAssertEqual(page.textNotes.first?.text, "大事")
        XCTAssertEqual(page.imageNotes.count, 1)
        if case .array(let questions)? = page.extra["questions"] {
            XCTAssertEqual(questions.count, 1)
        } else {
            XCTFail("questions が残っていない")
        }

        // 画像は新しいキー（拡張子つき）で置き場へ。
        XCTAssertTrue(page.imageKey.hasSuffix(".png"))
        XCTAssertEqual(try Data(contentsOf: locations.images.appendingPathComponent(page.imageKey)), pngBytes)
        let pasted = try XCTUnwrap(page.imageNotes.first)
        XCTAssertTrue(pasted.imageKey.hasSuffix(".jpg"))
        XCTAssertEqual(pasted.rotation, 15)
        XCTAssertEqual(try Data(contentsOf: locations.images.appendingPathComponent(pasted.imageKey)), jpgBytes)

        // 保存する JSON: 知らない項目（復習・チャット・単語・目次・レイヤー・見出し）が残り、文字の配置の印（blob が無い）と
        // zip に無い元の背景は外れ、文字集めの記録は新しい画像のキーを指す。
        let saved = try object(note.json)
        XCTAssertEqual(saved["id"] as? String, "new1")
        for key in ["reviews", "chat", "vocabulary", "toc", "pageTurn"] { XCTAssertNotNil(saved[key], key) }
        let savedPage = try XCTUnwrap((saved["pages"] as? [[String: Any]])?.first)
        XCTAssertNotNil(savedPage["layers"])
        XCTAssertNotNil(savedPage["hd"])
        XCTAssertNil(savedPage["tlk"])
        XCTAssertNil(savedPage["originalImageKey"])
        XCTAssertEqual((savedPage["rd"] as? [String: Any])?["img"] as? String, page.imageKey)

        XCTAssertEqual(note.summary.pages, 2)
        XCTAssertEqual(note.summary.strokes, 2)
        XCTAssertEqual(note.summary.stickers, 2)
        XCTAssertEqual(note.summary.textNotes, 1)
        XCTAssertEqual(note.summary.imageNotes, 1)
        XCTAssertEqual(note.summary.questions, 1)
        XCTAssertEqual(note.summary.problems, [])
    }

    func testStoredZipWithDataDescriptorsReads() throws {
        let zip = try flutterZip(document: flutterDocument(), deflate: false, descriptor: true)
        let reader = try ZipArchive.Reader(zip)
        XCTAssertEqual(reader.items.map(\.name), ["document.json", "images/k1.png", "images/k2.jpg"])
        XCTAssertEqual(try reader.data(named: "images/k1.png"), pngBytes)
        let note = try RawNoteArchive.build(from: .zip(reader), placement: .init(prefix: "", targetID: "x"),
                                            into: try makeLocations(), stagePDF: false)
        XCTAssertEqual(note.summary.strokes, 2)
    }

    func testDeflatedEntriesWithDataDescriptorsRead() throws {
        let zip = try flutterZip(document: flutterDocument(), deflate: true, descriptor: true)
        let entries = try ZipArchive.read(zip)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[2].data, jpgBytes)
    }

    // MARK: 壊れた中身

    func testBrokenElementsAreSkippedAndKept() throws {
        var document = flutterDocument()
        var pages = try XCTUnwrap(document["pages"] as? [[String: Any]])
        var strokes = try XCTUnwrap(pages[0]["strokes"] as? [Any])
        let badStroke: [String: Any] = ["id": "bad", "color": 1, "width": 1.0]       // pts が無い
        strokes.append(badStroke)
        var stickers = try XCTUnwrap(pages[0]["stickers"] as? [Any])
        let badSticker: [String: Any] = ["id": "bad-st", "rect": "x", "color": 1]    // rect が数の並びでない
        stickers.append(badSticker)
        pages[0]["strokes"] = strokes
        pages[0]["stickers"] = stickers
        var imageNotes = try XCTUnwrap(pages[0]["imageNotes"] as? [Any])
        let missingImage: [String: Any] = ["id": "i9", "rect": [0.0, 0.0, 10.0, 10.0], "imageKey": "nothere"]
        imageNotes.append(missingImage)
        pages[0]["imageNotes"] = imageNotes
        pages[1].removeValue(forKey: "w")                                  // 大きさが無い
        var all: [Any] = pages
        all.append("ページではない")
        document["pages"] = all
        document["created"] = "いつか"

        let zip = try flutterZip(document: document, deflate: true)
        let note = try RawNoteArchive.build(from: .zip(try ZipArchive.Reader(zip)), placement: .init(prefix: "", targetID: "n"),
                                            into: try makeLocations(), stagePDF: false)
        XCTAssertEqual(note.document.pages.count, 2)
        XCTAssertEqual(note.document.pages[0].strokes.map(\.id), ["s1", "s2"])
        XCTAssertEqual(note.document.pages[0].stickers.map(\.id), ["st1", "st2"])
        XCTAssertEqual(note.document.pages[0].imageNotes.map(\.id), ["i1"])
        XCTAssertEqual(note.document.pages[1].imageWidth, StudyPage.blankWidth)
        XCTAssertFalse(note.summary.problems.isEmpty)

        // 外したものは元の形のまま残る。
        let saved = try object(note.json)
        let savedPages = try XCTUnwrap(saved["pages"] as? [[String: Any]])
        let skipped = try XCTUnwrap(savedPages[0][RawNoteArchive.skippedKey] as? [[String: Any]])
        XCTAssertEqual(Set(skipped.compactMap { $0["key"] as? String }), ["strokes", "stickers", "imageNotes"])
        XCTAssertEqual((saved[RawNoteArchive.skippedKey] as? [Any])?.count, 1)
        XCTAssertNotNil(NoteJSON.parseDate(try XCTUnwrap(saved["created"] as? String)))
    }

    func testManyNotesOneUnreadableStillImportsOthers() throws {
        var a = flutterDocument()
        a["id"] = "a"
        a["title"] = "一"
        var c = flutterDocument()
        c["id"] = "c"
        c["title"] = "十"
        let zip = try makeZip([
            RawEntry(name: "notes/1-一/document.json", data: try json(a)),
            RawEntry(name: "notes/1-一/images/k1.png", data: pngBytes),
            RawEntry(name: "notes/2-二/document.json", data: Data("{ 壊れた".utf8)),
            RawEntry(name: "notes/10-十/document.json", data: try json(c)),
        ])
        let inspection = try RawNoteArchive.inspect(.zip(try ZipArchive.Reader(zip)))
        XCTAssertEqual(inspection.candidates.map(\.title), ["一", "十"])
        XCTAssertEqual(inspection.unreadable, ["2-二"])
        let notes = try RawNoteArchive.prepareImport(entries: try ZipArchive.read(zip), into: try makeLocations())
        XCTAssertEqual(notes.count, 2)
        // 「十」の zip には画像が無い: 背景は空き、貼った画像は外れる（ほかのノートの画像を指さない）。
        let ten = try XCTUnwrap(notes.first { $0.document.title == "十" })
        XCTAssertEqual(ten.document.pages[0].imageKey, "")
        XCTAssertTrue(ten.document.pages[0].imageNotes.isEmpty)
        XCTAssertTrue(ten.summary.problems.contains { $0.contains("zip に無い画像") })
    }

    // MARK: 安全

    func testZipSlipNamesAreSkipped() throws {
        let zip = try makeZip([
            RawEntry(name: "document.json", data: try json(flutterDocument())),
            RawEntry(name: "../evil.json", data: Data("x".utf8)),
            RawEntry(name: "/abs/document.json", data: Data("x".utf8)),
            RawEntry(name: "images/../../k1.png", data: pngBytes),
            RawEntry(name: "a\\b.png", data: pngBytes),
        ])
        let reader = try ZipArchive.Reader(zip)
        XCTAssertEqual(reader.items.map(\.name), ["document.json"])
        XCTAssertEqual(reader.skippedNames.count, 4)
        let inspection = try RawNoteArchive.inspect(.zip(reader))
        XCTAssertEqual(inspection.candidates.count, 1)
        XCTAssertEqual(inspection.skippedNames.count, 4)

        XCTAssertTrue(ZipArchive.isSafeEntryName("notes/1-英語/images/abc.png"))
        XCTAssertTrue(ZipArchive.isSafeEntryName("folder/"))
        for bad in ["", "/etc/passwd", "../x", "a/../b", "a/./b", "a//b", "a\\b", "x\u{0}y"] {
            XCTAssertFalse(ZipArchive.isSafeEntryName(bad), bad)
        }
    }

    func testDeclaredHugeSizeIsRejectedBeforeReading() throws {
        let zip = try makeZip([RawEntry(name: "document.json", data: Data("{}".utf8), deflate: false, claimedSize: 0x7FFF_FFFF)])
        XCTAssertThrowsError(try ZipArchive.Reader(zip)) { error in
            guard case ZipArchive.ZipError.limitExceeded? = error as? ZipArchive.ZipError else {
                return XCTFail("上限で止まっていない: \(error)")
            }
        }
    }

    func testZipBombRatioIsRejected() throws {
        let zeros = Data(count: 2 << 20)
        let zip = try makeZip([RawEntry(name: "images/a.png", data: zeros)])
        XCTAssertThrowsError(try ZipArchive.Reader(zip, limits: ZipArchive.Limits(maxRatio: 10))) { error in
            guard case ZipArchive.ZipError.limitExceeded? = error as? ZipArchive.ZipError else {
                return XCTFail("上限で止まっていない: \(error)")
            }
        }
        XCTAssertThrowsError(try ZipArchive.Reader(zip, limits: ZipArchive.Limits(maxEntries: 0)))
        XCTAssertNoThrow(try ZipArchive.Reader(zip, limits: ZipArchive.Limits(maxRatio: 100_000)))
    }

    // MARK: このアプリの書き出しとの往復

    func testOwnExportRoundTripKeepsVersionedID() throws {
        let source = try makeLocations()
        var document = flutterDocument()
        document["id"] = "mine"
        var pages = try XCTUnwrap(document["pages"] as? [[String: Any]])
        pages[0]["v"] = "0001-abc"      // 同期の版（このアプリの保存の形）
        pages[0]["img"] = "k1.png"
        let pasted: [String: Any] = ["id": "i1", "rect": [1.0, 2.0, 3.0, 4.0], "imageKey": "k2.jpg"]
        pages[0]["imageNotes"] = [pasted]
        document["pages"] = pages
        try JSONSerialization.data(withJSONObject: document).write(to: source.notes.appendingPathComponent("mine.json"))
        try pngBytes.write(to: source.images.appendingPathComponent("k1.png"))
        try jpgBytes.write(to: source.images.appendingPathComponent("k2.jpg"))
        try Data("%PDF-1.4 fake".utf8).write(to: DocumentStore.pdfFile(in: source.pdf, noteID: "mine"))
        try Data("{\"p1\":0}".utf8).write(to: DocumentStore.pageMapFile(in: source.pdf, noteID: "mine"))
        let zipURL = try makeFolder().appendingPathComponent("mine.zip")
        try RawNoteArchive.export(noteIDs: ["mine"], from: source, to: zipURL)

        let archive = RawNoteArchive.Source.zip(try ZipArchive.Reader(url: zipURL))
        let candidate = try XCTUnwrap(try RawNoteArchive.inspect(archive).candidates.first)
        XCTAssertTrue(candidate.hasSyncVersions)
        XCTAssertEqual(candidate.originalID, "mine")

        // 置き換えと同じく、PDF は仮の名前に置き、commitStaged で移す。
        let target = try makeLocations()
        try Data("old pdf".utf8).write(to: DocumentStore.pdfFile(in: target.pdf, noteID: "mine"))
        let note = try RawNoteArchive.build(from: archive, placement: .init(prefix: candidate.prefix, targetID: "mine"),
                                            into: target, stagePDF: true)
        XCTAssertEqual(note.document.id, "mine")
        XCTAssertNil(note.document.extra[RawNoteArchive.importedFromKey])
        XCTAssertEqual(try Data(contentsOf: DocumentStore.pdfFile(in: target.pdf, noteID: "mine")), Data("old pdf".utf8))
        try RawNoteArchive.commitStaged(note, into: target)
        XCTAssertEqual(try Data(contentsOf: DocumentStore.pdfFile(in: target.pdf, noteID: "mine")), Data("%PDF-1.4 fake".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: DocumentStore.pageMapFile(in: target.pdf, noteID: "mine").path))
        let page = note.document.pages[0]
        XCTAssertNotEqual(page.imageKey, "k1.png")
        XCTAssertEqual(try Data(contentsOf: target.images.appendingPathComponent(page.imageKey)), pngBytes)
        XCTAssertEqual(try Data(contentsOf: target.images.appendingPathComponent(page.imageNotes[0].imageKey)), jpgBytes)
        XCTAssertEqual(note.summary.strokes, 2)
        // 版は保ったまま（同期で正しく混ざる）。
        let saved = try object(note.json)
        XCTAssertEqual((saved["pages"] as? [[String: Any]])?.first?["v"] as? String, "0001-abc")
    }

    func testFailedBuildRemovesCopiedImages() throws {
        var document = flutterDocument()
        document["title"] = 5                 // 題名が文字でない（直せる）
        document["pages"] = "ページではない"   // ページが配列でない（白紙1枚になる）
        let zip = try flutterZip(document: document, deflate: true)
        let locations = try makeLocations()
        let note = try RawNoteArchive.build(from: .zip(try ZipArchive.Reader(zip)), placement: .init(prefix: "", targetID: "z"),
                                            into: locations, stagePDF: false)
        XCTAssertEqual(note.document.pages.count, 1)
        XCTAssertEqual(note.document.title, "読み込んだノート")
        XCTAssertTrue(note.summary.problems.contains { $0.contains("白紙") })

        // document.json が JSON でなければ、写した画像は残さない。
        let broken = try makeZip([
            RawEntry(name: "document.json", data: Data("nope".utf8)),
            RawEntry(name: "images/k1.png", data: pngBytes),
        ])
        let empty = try makeLocations()
        XCTAssertThrowsError(try RawNoteArchive.build(from: .zip(try ZipArchive.Reader(broken)),
                                                      placement: .init(prefix: "", targetID: "y"), into: empty, stagePDF: false))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: empty.images.path), [])
    }

    // MARK: 知らせの文

    func testSummaryText() {
        var one = RawNoteArchive.NoteSummary(title: "英語")
        one.pages = 3
        one.strokes = 12
        one.stickers = 4
        var two = RawNoteArchive.NoteSummary(title: "数学")
        two.pages = 2
        two.problems = ["壊れた線 1個を外しました"]
        let text = NoteArchiveImportFlow.summaryText(notes: [one, two], replaced: 1, failures: ["「理科」を読めませんでした。"],
                                                     unreadable: [], skippedNames: 2)
        XCTAssertEqual(text.title, "2冊を取り込みました（一部を除く）")
        XCTAssertTrue(text.message.hasPrefix("5ページ・線 12本・付箋 4枚"))
        XCTAssertTrue(text.message.contains("「数学」: 壊れた線 1個を外しました"))
        XCTAssertTrue(text.message.contains("1冊は同じノートを置き換えました"))
        XCTAssertTrue(text.message.contains("「理科」を読めませんでした。"))
        XCTAssertTrue(text.message.contains("2個は飛ばしました"))

        let clean = NoteArchiveImportFlow.summaryText(notes: [one], replaced: 0, failures: [], unreadable: [], skippedNames: 0)
        XCTAssertEqual(clean.title, "1冊を取り込みました")
        XCTAssertEqual(NoteArchiveImportFlow.summaryText(notes: [], replaced: 0, failures: [], unreadable: ["x"], skippedNames: 0).title,
                       "取り込めませんでした")
    }
}
