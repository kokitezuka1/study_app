import Foundation

// アプリ全体の検索の索引。ノートの JSON を裏のキューで読み、探す対象（SearchableNote）にして覚えておく。
// 変わったファイル（更新日時が違う）だけ読み直す。探すのも同じ裏のキューで、古い問い合わせの結果は捨てる。

/// 索引の今の様子（画面の下の帯に出す）。
struct GlobalSearchIndexStatus: Equatable, Sendable {
    var noteCount = 0
    /// この端末でまだ読み取っていないページがあるノート。
    var ocrPendingNoteIDs: [String] = []
    /// まだ読み取っていないページの数。
    var ocrPendingPages = 0
}

/// この端末で読み取った文字の覚え（`Library/Caches/global-search-ocr.json`）。
/// ノートの JSON には書かない（開いている編集画面の保存とぶつからないように）。
/// ページの絵が変わると（`signature` が変わると）使わない。
final class GlobalSearchOCRCache: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var signature: String
        var text: String
    }

    private let url: URL?
    private let lock = NSLock()
    private var entries: [String: [String: Entry]] = [:]
    private var loaded = false

    /// `url` が nil なら、覚えるのはメモリの中だけ（テスト用）。
    init(url: URL?) {
        self.url = url
    }

    static func defaultURL() -> URL? {
        try? FileManager.default
            .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("global-search-ocr.json")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let url, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [String: Entry]].self, from: data)
        else { return }
        entries = decoded
    }

    /// ページの id → 読み取った文字（絵が変わっていないページだけ）。
    func recognized(for document: StudyDocument) -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let stored = entries[document.id] else { return [:] }
        var result: [String: String] = [:]
        for page in document.pages {
            if let entry = stored[page.id], entry.signature == Self.signature(page), !entry.text.isEmpty {
                result[page.id] = entry.text
            }
        }
        return result
    }

    /// 読み取ったか（絵が変わっていないか）。
    func hasEntry(noteID: String, page: StudyPage) -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return entries[noteID]?[page.id]?.signature == Self.signature(page)
    }

    /// 1冊ぶんを書く（今のページに無い id は捨てる）。
    func store(noteID: String, pages: [StudyPage], texts: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        var stored = entries[noteID] ?? [:]
        let alive = Set(pages.map(\.id))
        stored = stored.filter { alive.contains($0.key) }
        for page in pages {
            if let text = texts[page.id] {
                stored[page.id] = Entry(signature: Self.signature(page), text: text)
            }
        }
        entries[noteID] = stored
    }

    /// 無くなったノートの分を捨てる。
    func prune(keeping noteIDs: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        entries = entries.filter { noteIDs.contains($0.key) }
    }

    func save() {
        lock.lock()
        let snapshot = entries
        lock.unlock()
        guard let url, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 起動をまたいでも変わらない、ページの絵の印（PageTextIndex.signature は起動ごとに変わる Hasher なので使えない）。
    /// 背景・テンプレート・手書きの線（id・点の数・最初の点）から作る FNV-1a 64bit。
    nonisolated static func signature(_ page: StudyPage) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            hash ^= 0xff
            hash = hash &* 0x0000_0100_0000_01b3
        }
        mix(page.imageKey)
        mix(page.templateStyle?.rawValue ?? "")
        mix(page.extractedText == nil ? "-" : "t")
        for stroke in page.strokes where !stroke.isMarker {
            mix(stroke.id)
            mix(String(stroke.points.count))
            if let first = stroke.points.first {
                mix(String(Int((first.x * 10).rounded())))
                mix(String(Int((first.y * 10).rounded())))
            }
        }
        return String(hash, radix: 16)
    }

    /// この端末で読み取る意味があるページか（手書きがある、または背景の絵・PDF があってまだ文字が無い）。
    nonisolated static func wantsRecognition(_ page: StudyPage, noteHasPDF: Bool) -> Bool {
        if page.strokes.contains(where: { !$0.isMarker }) { return true }
        if page.extractedText != nil || page.usesTemplate { return false }
        return !page.imageKey.isEmpty || noteHasPDF
    }
}

final class GlobalSearchIndex: @unchecked Sendable {
    private struct FileEntry {
        var modified: Date
        var note: SearchableNote
        var ocrPending: Int
    }

    private let queue = DispatchQueue(label: "notes.global-search", qos: .userInitiated)
    private let directory: URL
    private let pdfDirectory: URL
    let ocrCache: GlobalSearchOCRCache

    // ここから下は queue の中だけで触る。
    private var files: [String: FileEntry] = [:]
    private var cards: [SearchableCard] = []

    private let lock = NSLock()
    /// 問い合わせの番号。新しい問い合わせが来たら、古い結果は捨てる。
    private var latestQuery = 0

    init(directory: URL, pdfDirectory: URL, ocrCache: GlobalSearchOCRCache) {
        self.directory = directory
        self.pdfDirectory = pdfDirectory
        self.ocrCache = ocrCache
    }

    /// ノートを読み直す（変わったファイルだけ）。カードは丸ごと入れ替える。終わったらメインスレッドで completion。
    func refresh(cards newCards: [SearchableCard], completion: @escaping @MainActor @Sendable (GlobalSearchIndexStatus) -> Void) {
        queue.async { [self] in
            cards = newCards
            reloadFiles()
            let status = currentStatus()
            Task { @MainActor in completion(status) }
        }
    }

    /// そのノートを次の refresh で読み直す（この端末で読み取った文字が増えた時など）。
    func invalidate(noteID: String) {
        queue.async { [self] in
            files[noteID] = nil
        }
    }

    /// 探す。新しい問い合わせが後から来ていれば、結果は渡さない。
    func search(_ query: String, scope: GlobalSearchScope, completion: @escaping @MainActor @Sendable (GlobalSearchResults) -> Void) {
        lock.lock(); latestQuery += 1; let ticket = latestQuery; lock.unlock()
        queue.async { [self] in
            guard isLatest(ticket) else { return }
            let results = GlobalSearchEngine.search(query, scope: scope, notes: sortedNotes(), cards: cards)
            guard isLatest(ticket) else { return }
            Task { @MainActor in
                guard self.isLatest(ticket) else { return }
                completion(results)
            }
        }
    }

    /// テスト用: 裏のキューの仕事が終わるまで待つ。
    func waitUntilIdle() {
        queue.sync {}
    }

    private func isLatest(_ ticket: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ticket == latestQuery
    }

    // MARK: queue の中

    private func sortedNotes() -> [SearchableNote] {
        files.values.map(\.note).sorted { $0.updatedAt > $1.updatedAt }
    }

    private func currentStatus() -> GlobalSearchIndexStatus {
        var status = GlobalSearchIndexStatus(noteCount: files.count)
        for (id, entry) in files where entry.ocrPending > 0 {
            status.ocrPendingNoteIDs.append(id)
            status.ocrPendingPages += entry.ocrPending
        }
        // 新しく更新されたノートから読む。
        status.ocrPendingNoteIDs.sort { (files[$0]?.note.updatedAt ?? .distantPast) > (files[$1]?.note.updatedAt ?? .distantPast) }
        return status
    }

    private func reloadFiles() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        // 一覧が読めない時は、今の索引をそのまま使う（読み取った文字の覚えも消さない）。
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var seen: Set<String> = []
        for url in urls where url.pathExtension == "json" {
            let id = url.deletingPathExtension().lastPathComponent
            let modified = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            if let entry = files[id], entry.modified == modified {
                seen.insert(entry.note.id)
                continue
            }
            guard let data = try? Data(contentsOf: url),
                  let document = try? NoteJSON.decoder().decode(StudyDocument.self, from: data)
            else {
                files[id] = nil
                continue
            }
            if SearchableNote.isTrashed(document) {
                files[id] = nil
                continue
            }
            let entry = makeEntry(document, modified: modified)
            files[id] = entry
            seen.insert(document.id)
        }
        files = files.filter { seen.contains($0.value.note.id) }
        ocrCache.prune(keeping: Set(files.values.map(\.note.id)))
    }

    private func makeEntry(_ document: StudyDocument, modified: Date) -> FileEntry {
        let hasPDF = FileManager.default.fileExists(atPath: DocumentStore.pdfFile(in: pdfDirectory, noteID: document.id).path)
        let pending = document.pages.filter {
            GlobalSearchOCRCache.wantsRecognition($0, noteHasPDF: hasPDF) && !ocrCache.hasEntry(noteID: document.id, page: $0)
        }.count
        return FileEntry(
            modified: modified,
            note: SearchableNote.make(document, recognized: ocrCache.recognized(for: document)),
            ocrPending: pending
        )
    }
}
