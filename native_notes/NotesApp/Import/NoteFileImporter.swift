import UIKit

/// 「ファイル」から選んだ、今のアプリのノート（JSON）または PDF と、画像を、新しいノートにする。
///
/// - JSON: FlutterNoteImporter で読む。id が既にあれば新しい id にする。選んだ画像は
///   `images` に入れ、ファイル名（imageKey）が一致するものは、そのまま結びつく。
///   画像が無くても開ける（見えないだけ）。
/// - PDF: 1ページずつノートのページにする（大きさは PDF と同じ 150dpi の座標）。
///   PDF は `pdf/<id>.pdf`、ページ id → PDF のページ番号は `pdf/<id>.pages.json`。
///   背景の表示は別の担当が後でつなぐ。
enum NoteFileImporter {
    enum ImportError: Error, Equatable {
        /// JSON も PDF も選ばれていない。
        case noNoteFile
        /// JSON や PDF が2つ以上選ばれた（一度に読めるのは1つ）。
        case multipleNoteFiles
    }

    private enum Kind {
        case flutterJSON
        case pdf
        case image
        case other
    }

    private enum Prepared: Sendable {
        case flutter(FlutterNoteBundle)
        case pdf(StudyDocument)
    }

    private static func kind(of url: URL) -> Kind {
        switch url.pathExtension.lowercased() {
        case "json": return .flutterJSON
        case "pdf": return .pdf
        case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp": return .image
        default: return .other
        }
    }

    /// 選んだファイルから新しいノートを作って保存し、そのノートを返す。重い読み込みは裏で行う。
    /// `inkMode` が `.editable` なら、PDF の書き込み（注釈）を線・テキストボックスにする（NotePDFAnnotations）。
    /// `window` は帯を出すウインドウ（nil なら前に出ているウインドウ）。
    @MainActor
    static func importFiles(_ urls: [URL], into store: DocumentStore,
                            inkMode: PDFInkImportMode = .background,
                            window: UIWindow? = nil) async throws -> StudyDocument {
        let noteFiles = urls.filter { [Kind.flutterJSON, .pdf].contains(kind(of: $0)) }
        guard let noteURL = noteFiles.first else { throw ImportError.noNoteFile }
        guard noteFiles.count == 1 else { throw ImportError.multipleNoteFiles }
        let isPDF = kind(of: noteURL) == .pdf
        let imageURLs = urls.filter { kind(of: $0) == .image }
        let imageDirectory = store.images.directory
        let pdfDirectory = store.pdfDirectory

        // 画面の上の細い帯で、読み込んでいることを知らせる（大きな PDF は時間がかかる。Platform/ActivityStrip.swift）。
        let activity = ActivityCenter.shared.begin(ImportActivityText.fileLabel(isPDF: isPDF), in: window)
        defer { activity.finish() }

        // ファイルアプリの外のファイルは、読んでいる間だけ開いておく。
        let opened = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }

        let prepared = try await Task.detached(priority: .utility) {
            try prepare(
                noteURL: noteURL,
                isPDF: isPDF,
                imageURLs: imageURLs,
                imageDirectory: imageDirectory,
                pdfDirectory: pdfDirectory,
                inkMode: inkMode
            )
        }.value

        switch prepared {
        case .flutter(var bundle):
            if store.exists(id: bundle.document.id) {
                bundle.document.id = NoteID.make()
            }
            let data = try bundle.encodedData()
            try store.saveImported(bundle.document, rawJSON: data)
            return bundle.document
        case .pdf(let document):
            try store.saveImported(document, rawJSON: nil)
            return document
        }
    }

    // MARK: 裏で行う部分（UI に触らない）

    nonisolated private static func prepare(
        noteURL: URL,
        isPDF: Bool,
        imageURLs: [URL],
        imageDirectory: URL,
        pdfDirectory: URL,
        inkMode: PDFInkImportMode
    ) throws -> Prepared {
        let keys = copyImages(imageURLs, into: imageDirectory)

        if isPDF {
            let importer = try PDFPageImporter(url: noteURL)
            let sources = (0..<importer.pageCount).map { NotePageSource.pdf(pageIndex: $0) }
            let mapped = try PDFNotePageMapping.makeNotePages(from: sources, pdfPageSizes: importer.pageSizes())
            let id = NoteID.make()
            var document = StudyDocument.blank(
                title: noteURL.deletingPathExtension().lastPathComponent,
                id: id
            )
            let pdfFile = DocumentStore.pdfFile(in: pdfDirectory, noteID: id)
            // 書き込みを線にする時は、取り出した注釈を除いた PDF を背景にする（二重に見えないように）。
            var marks: [Int: PDFImportedMarks] = [:]
            if inkMode == .editable, let extracted = NotePDFAnnotations.extractAndStrip(source: noteURL, destination: pdfFile) {
                marks = extracted
            } else {
                // 書けなかった時の作りかけは消してから、元の PDF をそのまま写す。
                try? FileManager.default.removeItem(at: pdfFile)
                try FileManager.default.copyItem(at: noteURL, to: pdfFile)
            }
            document.pages = mapped.map { item in
                var page = item.page
                if let index = item.pdfPageIndex, let found = marks[index] {
                    page.strokes = found.strokes
                    page.textNotes = found.texts
                }
                return page
            }
            let pageMap = Dictionary(uniqueKeysWithValues: mapped.compactMap { item in
                item.pdfPageIndex.map { (item.page.id, $0) }
            })
            try JSONEncoder().encode(pageMap).write(
                to: DocumentStore.pageMapFile(in: pdfDirectory, noteID: id),
                options: .atomic
            )
            return .pdf(document)
        }

        var bundle = try FlutterNoteImporter.read(url: noteURL)
        remapImageKeys(&bundle.document, keys)
        return .flutter(bundle)
    }

    /// 選んだ画像を `directory` に写す。同じ名前のファイルが既にあれば新しい名前にする。
    /// 戻り値は「選んだ時の名前 → 写した後の名前」。
    nonisolated private static func copyImages(_ urls: [URL], into directory: URL) -> [String: String] {
        let fileManager = FileManager.default
        var keys: [String: String] = [:]
        for url in urls {
            let name = url.lastPathComponent
            var key = name
            if fileManager.fileExists(atPath: directory.appendingPathComponent(key).path) {
                let ext = url.pathExtension
                key = NoteID.make() + (ext.isEmpty ? "" : ".\(ext)")
            }
            do {
                try fileManager.copyItem(at: url, to: directory.appendingPathComponent(key))
                keys[name] = key
            } catch {
                continue
            }
        }
        return keys
    }

    /// 写した画像の名前に合わせて、ページの背景と貼った画像のキーを付け替える。
    nonisolated private static func remapImageKeys(_ document: inout StudyDocument, _ keys: [String: String]) {
        guard !keys.isEmpty else { return }
        for pageIndex in document.pages.indices {
            if let key = keys[document.pages[pageIndex].imageKey] {
                document.pages[pageIndex].imageKey = key
            }
            for noteIndex in document.pages[pageIndex].imageNotes.indices {
                let old = document.pages[pageIndex].imageNotes[noteIndex].imageKey
                if let key = keys[old] {
                    document.pages[pageIndex].imageNotes[noteIndex].imageKey = key
                }
            }
        }
    }
}
