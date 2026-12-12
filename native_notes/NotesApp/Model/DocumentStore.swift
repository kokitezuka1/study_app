import Foundation

enum DocumentStoreError: Error, Equatable {
    case notFound(String)
}

/// ノートの保存先（Documents/notes/<id>.json）。
/// 書き込みは「最後の変更から0.5秒後」にまとめて行い、JSONを作って書くのは裏のキューで行う。
@MainActor
final class DocumentStore {
    static let debounceNanoseconds: UInt64 = 500_000_000

    let directory: URL
    /// 貼った画像のファイル（directory/images）。
    let images: ImageStore
    /// 読み込んだ PDF（Documents/notes/pdf）。ノートごとに `<id>.pdf` と、ページ対応の `<id>.pages.json`。
    let pdfDirectory: URL
    private let writeQueue = DispatchQueue(label: "notes.store.write", qos: .utility)
    private var pending: StudyDocument?
    private var saveTask: Task<Void, Never>?

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.images = try ImageStore(directory: directory.appendingPathComponent("images", isDirectory: true))
        self.pdfDirectory = directory.appendingPathComponent("pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: pdfDirectory, withIntermediateDirectories: true)
    }

    static func defaultDirectory() throws -> URL {
        try FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("notes", isDirectory: true)
    }

    private func fileURL(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    /// ノートの PDF（背景）の場所。
    func pdfURL(noteID: String) -> URL {
        Self.pdfFile(in: pdfDirectory, noteID: noteID)
    }

    /// ページの id → PDF のページ番号（0始まり）の対応表の場所。
    func pageMapURL(noteID: String) -> URL {
        Self.pageMapFile(in: pdfDirectory, noteID: noteID)
    }

    nonisolated static func pdfFile(in directory: URL, noteID: String) -> URL {
        directory.appendingPathComponent("\(noteID).pdf")
    }

    nonisolated static func pageMapFile(in directory: URL, noteID: String) -> URL {
        directory.appendingPathComponent("\(noteID).pages.json")
    }

    /// 同じ id のノートが既にあるか。
    func exists(id: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(id).path)
    }

    // MARK: 読む・作る・消す

    /// 一覧（新しく更新された順）。読めないファイルは飛ばす。
    func listNotes() -> [StudyDocument] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> StudyDocument? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? NoteJSON.decoder().decode(StudyDocument.self, from: data)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func load(id: String) throws -> StudyDocument {
        let url = fileURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DocumentStoreError.notFound(id)
        }
        return try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: url))
    }

    /// 白紙の新しいノートを作り、すぐ書く。
    func create(title: String) throws -> StudyDocument {
        let document = StudyDocument.blank(title: title)
        try writeNow(document)
        return document
    }

    func rename(id: String, to title: String) throws {
        if pending?.id == id { pending?.title = title }
        var document = try load(id: id)
        document.title = title
        try writeNow(document)
    }

    func delete(id: String) throws {
        if pending?.id == id {
            pending = nil
            saveTask?.cancel()
        }
        // このノートが使っている画像も消す（ほかのノートは同じ画像を使わないので安全）。
        if let document = try? load(id: id) {
            images.delete(keys: document.pages.flatMap { $0.imageNotes.map(\.imageKey) })
        }
        try FileManager.default.removeItem(at: fileURL(id))
        // ノートの PDF と対応表も消す（無くてもよい）。
        try? FileManager.default.removeItem(at: pdfURL(noteID: id))
        try? FileManager.default.removeItem(at: pageMapURL(noteID: id))
    }

    /// 読み込んだノートを書く。`rawJSON` があれば、その内容をそのまま書く（今のアプリの項目を残すため）。
    func saveImported(_ document: StudyDocument, rawJSON: Data?) throws {
        if let rawJSON {
            try rawJSON.write(to: fileURL(document.id), options: .atomic)
        } else {
            try writeNow(document)
        }
    }

    // MARK: 書く

    /// 書く予定にする。0.5秒の間に次の変更が来たら、その時からまた0.5秒待つ。
    func scheduleSave(_ document: StudyDocument) {
        pending = document
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: DocumentStore.debounceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.flush()
        }
    }

    /// 予定されている保存を、いま裏のキューへ送る（書き終わるのは待たない）。
    func flush() {
        guard let document = pending else { return }
        pending = nil
        let url = fileURL(document.id)
        writeQueue.async {
            try? DocumentStore.encodeAndWrite(document, to: url)
        }
    }

    /// 予定されている保存を送り、書き終わるまで待つ（アプリが裏へ回る時に使う）。
    func flushAndWait() {
        flush()
        writeQueue.sync {}
    }

    private func writeNow(_ document: StudyDocument) throws {
        try DocumentStore.encodeAndWrite(document, to: fileURL(document.id))
    }

    nonisolated static func encodeAndWrite(_ document: StudyDocument, to url: URL) throws {
        let data = try NoteJSON.encoder().encode(document)
        try data.write(to: url, options: .atomic)
    }
}
