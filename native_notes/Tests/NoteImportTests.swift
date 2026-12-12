import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 「ファイル」からの読み込み（JSON・PDF・画像）と、読み込んだ後の一覧に出ること。
@MainActor
final class NoteImportTests: XCTestCase {
    private var directory: URL!
    private var store: DocumentStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-test-\(UUID().uuidString)", isDirectory: true)
        store = try DocumentStore(directory: directory.appendingPathComponent("notes", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fixtureURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flutter_note_sample.json")
    }

    /// 画像ファイルを作る（JPEG）。名前は imageKey に合わせる。
    private func makeImageFile(named name: String) throws -> URL {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30))
        let image = renderer.image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        // 選んだファイルの名前は、そのまま name にする（imageKey と合わせるため）。
        let folder = directory.appendingPathComponent("picked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try XCTUnwrap(image.jpegData(compressionQuality: 0.9)).write(to: url)
        return url
    }

    /// 2ページの PDF（1ページ目 595×842 点、2ページ目 400×600 点）。
    private func makePDF() throws -> URL {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let data = renderer.pdfData { context in
            context.beginPage()
            UIColor.red.setFill()
            context.fill(CGRect(x: 50, y: 50, width: 200, height: 100))
            context.beginPage(withBounds: CGRect(x: 0, y: 0, width: 400, height: 600), pageInfo: [:])
            UIColor.blue.setFill()
            context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
        }
        let url = directory.appendingPathComponent("sample-\(UUID().uuidString).pdf")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    // MARK: JSON

    func testFlutterJSONBecomesANewNote() async throws {
        let note = try await NoteFileImporter.importFiles([fixtureURL()], into: store)

        XCTAssertEqual(note.id, "flutter1", "重ならないので元の id のまま")
        XCTAssertEqual(note.title, "英語 長文 (Flutter)")
        XCTAssertEqual(note.pages.count, 2)
        XCTAssertEqual(note.pages[0].strokes.map(\.id), ["s1", "s2"])

        let listed = store.listNotes()
        XCTAssertEqual(listed.map(\.id), ["flutter1"])
        let loaded = try store.load(id: "flutter1")
        XCTAssertEqual(loaded.pages[0].strokes.count, 2)
        // 今のアプリの項目（stickers など）は、読み込んだ時点の JSON に残っている。
        let raw = try String(contentsOf: store.directory.appendingPathComponent("flutter1.json"), encoding: .utf8)
        XCTAssertTrue(raw.contains("stickers"))
        XCTAssertTrue(raw.contains("textNotes"))
    }

    func testSameIDGetsANewIDAndBothAreListed() async throws {
        let first = try await NoteFileImporter.importFiles([fixtureURL()], into: store)
        let second = try await NoteFileImporter.importFiles([fixtureURL()], into: store)

        XCTAssertEqual(first.id, "flutter1")
        XCTAssertNotEqual(second.id, "flutter1", "同じ id は新しい id にする")
        XCTAssertFalse(second.id.isEmpty)
        XCTAssertEqual(Set(store.listNotes().map(\.id)), ["flutter1", second.id])
        XCTAssertEqual(try store.load(id: second.id).pages.count, 2)
    }

    func testImageFileLinksByImageKey() async throws {
        let image = try makeImageFile(named: "img-1.jpg")
        let note = try await NoteFileImporter.importFiles([fixtureURL(), image], into: store)

        let key = try XCTUnwrap(note.pages[0].imageNotes.first?.imageKey)
        XCTAssertEqual(key, "img-1.jpg", "選んだ画像の名前が imageKey と合えば、そのまま結びつく")
        XCTAssertNotNil(ImageStore.loadThumbnail(at: store.images.url(for: key)), "画像が読める")
    }

    func testNoteOpensWithoutImageFile() async throws {
        let note = try await NoteFileImporter.importFiles([fixtureURL()], into: store)

        XCTAssertEqual(note.pages[0].imageNotes.first?.imageKey, "img-1.jpg")
        XCTAssertNil(ImageStore.loadThumbnail(at: store.images.url(for: "img-1.jpg")), "画像は無くてもよい")
        XCTAssertEqual(try store.load(id: note.id).pages.count, 2)
    }

    func testImageNameCollisionGetsANewKey() async throws {
        // 既に同じ名前の画像がある（別のノートの画像）。
        let existing = store.images.url(for: "img-1.jpg")
        try FileManager.default.createDirectory(at: store.images.directory, withIntermediateDirectories: true)
        try Data("別の画像".utf8).write(to: existing)

        let image = try makeImageFile(named: "img-1.jpg")
        let note = try await NoteFileImporter.importFiles([fixtureURL(), image], into: store)

        let key = try XCTUnwrap(note.pages[0].imageNotes.first?.imageKey)
        XCTAssertNotEqual(key, "img-1.jpg")
        XCTAssertNotNil(ImageStore.loadThumbnail(at: store.images.url(for: key)))
        XCTAssertEqual(try Data(contentsOf: existing), Data("別の画像".utf8), "既存の画像は書き換えない")
    }

    // MARK: PDF

    func testPDFBecomesPagesOfTheSameSize() async throws {
        let pdf = try makePDF()
        let note = try await NoteFileImporter.importFiles([pdf], into: store)

        XCTAssertEqual(note.title, pdf.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(note.pages.count, 2)
        XCTAssertEqual(note.pages[0].imageWidth, 595 * 150 / 72, accuracy: 0.01)
        XCTAssertEqual(note.pages[0].imageHeight, 842 * 150 / 72, accuracy: 0.01)
        XCTAssertEqual(note.pages[1].imageWidth, 400 * 150 / 72, accuracy: 0.01)
        XCTAssertEqual(note.pages[1].imageHeight, 600 * 150 / 72, accuracy: 0.01)
        for page in note.pages {
            XCTAssertEqual(page.imageKey, PDFNotePageMapping.backgroundKey(pageID: page.id))
        }
        XCTAssertEqual(store.listNotes().map(\.id), [note.id])
    }

    func testPDFIsSavedWithPageMap() async throws {
        let note = try await NoteFileImporter.importFiles([try makePDF()], into: store)

        XCTAssertTrue(FileManager.default.fileExists(atPath: store.pdfURL(noteID: note.id).path))
        let data = try Data(contentsOf: store.pageMapURL(noteID: note.id))
        let map = try JSONDecoder().decode([String: Int].self, from: data)
        XCTAssertEqual(map, [note.pages[0].id: 0, note.pages[1].id: 1])

        // 削除すると、PDF と対応表も消える。
        try store.delete(id: note.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.pdfURL(noteID: note.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.pageMapURL(noteID: note.id).path))
    }

    // MARK: 選び方の誤り

    func testNothingToReadIsAnError() async {
        let image = try? makeImageFile(named: "only.jpg")
        do {
            _ = try await NoteFileImporter.importFiles([image!], into: store)
            XCTFail("ノートのファイルが無いのに読めた")
        } catch {
            XCTAssertEqual(error as? NoteFileImporter.ImportError, .noNoteFile)
        }
    }

    func testTwoNoteFilesAreAnError() async throws {
        do {
            _ = try await NoteFileImporter.importFiles([fixtureURL(), try makePDF()], into: store)
            XCTFail("ノートのファイルを2つ同時に読めた")
        } catch {
            XCTAssertEqual(error as? NoteFileImporter.ImportError, .multipleNoteFiles)
        }
        XCTAssertTrue(store.listNotes().isEmpty, "失敗したら何も作らない")
    }
}
