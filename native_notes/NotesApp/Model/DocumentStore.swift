import Foundation

enum DocumentStoreError: Error, Equatable {
    case notFound(String)
}

extension Notification.Name {
    /// ノートのファイルを消した。userInfo["noteID"] に id。object は DocumentStore。
    /// 別のウインドウでそのノートを開いている編集画面は、これを見て閉じる（消したノートを書き戻さないため）。
    static let documentStoreDidDeleteNote = Notification.Name("DocumentStoreDidDeleteNote")
}

/// ノートの保存先（Documents/notes/<id>.json）。
/// 書き込みは「最後の変更から0.5秒後」にまとめて行い、JSONを作って書くのは裏のキューで行う。
/// 保存を待っているノートは id ごとに持つ（iPad の別ウインドウで2冊を同時に書いても、片方の変更を落とさない）。
@MainActor
final class DocumentStore {
    static let debounceNanoseconds: UInt64 = 500_000_000

    let directory: URL
    /// 貼った画像のファイル（directory/images）。
    let images: ImageStore
    /// 読み込んだ PDF（Documents/notes/pdf）。ノートごとに `<id>.pdf` と、ページ対応の `<id>.pages.json`。
    let pdfDirectory: URL
    private let writeQueue = DispatchQueue(label: "notes.store.write", qos: .utility)
    /// まだ書いていない最新の版（id ごと）。`load` はこれを先に返す（ディスクより新しいため）。
    private var pending: [String: StudyDocument] = [:]
    private var saveTasks: [String: Task<Void, Never>] = [:]
    /// 裏のキューへ送ったが、書き終わったかまだ確かめていないノート。読む・消す前に書き終わりを待つ。
    private var flushedIDs: Set<String> = []
    /// 一覧で読んだノート（ファイルの見分けが同じ間は使い回す）。
    private var listCache: [String: (stamp: NoteFileCoordinator.FileStamp, document: StudyDocument)] = [:]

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

    // MARK: 起動の時の一覧の先読み

    /// 一覧の先読みで読んだ1冊（裏のキューから渡す）。
    struct ListEntry: Sendable {
        var path: String
        var stamp: NoteFileCoordinator.FileStamp
        var document: StudyDocument
    }

    /// 一覧を一度でも読み終えたか（先読みか listNotes で）。
    private(set) var isListWarm = false
    private var isWarming = false
    private var warmWaiters: [@MainActor () -> Void] = []

    /// 起動の時に、全部のノートの JSON を裏のキューで読んでおく（12/20「起動が遅い」）。
    /// 読み終えたら done を呼ぶ。そのあとの listNotes は、変わっていないファイルを読み直さないので速い。
    /// これまでは起動してすぐ、画面を出す前に全部をメインで読んでいて、その間ずっと黒い画面だった。
    func warmList(then done: @escaping @MainActor () -> Void) {
        if isListWarm {
            done()
            return
        }
        warmWaiters.append(done)
        guard !isWarming else { return }
        isWarming = true
        let directory = self.directory
        Task.detached(priority: .userInitiated) { [weak self] in
            let entries = Self.readListEntries(in: directory)
            await self?.finishWarm(entries)
        }
    }

    private func finishWarm(_ entries: [ListEntry]) {
        for entry in entries where listCache[entry.path] == nil {
            listCache[entry.path] = (entry.stamp, entry.document)
        }
        isListWarm = true
        isWarming = false
        let waiters = warmWaiters
        warmWaiters = []
        for waiter in waiters { waiter() }
    }

    /// 保存先の JSON を全部読む（メインの外で呼ぶ）。読めないファイル・読んでいる間に変わったファイルは飛ばす。
    nonisolated static func readListEntries(in directory: URL) -> [ListEntry] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = NoteJSON.decoder()
        var result: [ListEntry] = []
        for url in urls where url.pathExtension == "json" {
            guard let stamp = NoteFileCoordinator.stamp(of: url),
                  let data = try? Data(contentsOf: url),
                  let document = try? decoder.decode(StudyDocument.self, from: data),
                  NoteFileCoordinator.stamp(of: url) == stamp else { continue }
            result.append(ListEntry(path: url.standardizedFileURL.path, stamp: stamp, document: document))
        }
        return result
    }

    // MARK: 読む・作る・消す

    /// 一覧（新しく更新された順）。読めないファイルは飛ばす。
    /// 変わっていないファイルは読み直さない（同期でノートが届くたびに全部を読み直すと、とても重くなるため）。
    func listNotes() -> [StudyDocument] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var seen: Set<String> = []
        var result: [StudyDocument] = []
        for url in urls where url.pathExtension == "json" {
            let path = url.standardizedFileURL.path
            seen.insert(path)
            guard let stamp = NoteFileCoordinator.stamp(of: url) else {
                listCache[path] = nil
                continue
            }
            if let cached = listCache[path], cached.stamp == stamp {
                result.append(cached.document)
                continue
            }
            guard let data = try? Data(contentsOf: url),
                  let document = try? NoteJSON.decoder().decode(StudyDocument.self, from: data) else {
                listCache[path] = nil
                continue
            }
            // 読んでいる間に書き換わっていたら覚えない（次に読み直す）。
            if NoteFileCoordinator.stamp(of: url) == stamp {
                listCache[path] = (stamp, document)
            } else {
                listCache[path] = nil
            }
            result.append(document)
        }
        for path in listCache.keys where !seen.contains(path) {
            listCache[path] = nil
        }
        isListWarm = true
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// listNotes() と同じ一覧を、読む所はメインの外で作る（秘書の読むだけの命令用。書いている画面を止めない）。
    /// 変わっていないファイルは、前に読んだものを使う。読んだものは、次の listNotes() のためにも覚える。
    func listNotesInBackground() async -> [StudyDocument] {
        flush()
        let directory = self.directory, known = listCache, queue = writeQueue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
        let read = await Task.detached(priority: .userInitiated) { Self.readChanged(in: directory, known: known) }.value
        for entry in read.changed {
            // 待っている間にメインが新しく読んでいたら、そちらを残す。
            if let now = listCache[entry.path], now.stamp != known[entry.path]?.stamp { continue }
            listCache[entry.path] = (entry.stamp, entry.document)
        }
        return read.documents
    }

    private nonisolated static func readChanged(
        in directory: URL, known: [String: (stamp: NoteFileCoordinator.FileStamp, document: StudyDocument)]
    ) -> (documents: [StudyDocument], changed: [ListEntry]) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = NoteJSON.decoder()
        var documents: [StudyDocument] = [], changed: [ListEntry] = []
        for url in urls where url.pathExtension == "json" {
            let path = url.standardizedFileURL.path
            guard let stamp = NoteFileCoordinator.stamp(of: url) else { continue }
            if let cached = known[path], cached.stamp == stamp {
                documents.append(cached.document)
                continue
            }
            guard let data = try? Data(contentsOf: url),
                  let document = try? decoder.decode(StudyDocument.self, from: data) else { continue }
            documents.append(document)
            // 読んでいる間に書き換わっていたら、使うだけで覚えない（次に読み直す）。
            if NoteFileCoordinator.stamp(of: url) == stamp {
                changed.append(ListEntry(path: path, stamp: stamp, document: document))
            }
        }
        return (documents.sorted { $0.updatedAt > $1.updatedAt }, changed)
    }

    /// ノートを読む。保存を待っている版があればそれを返す（別のウインドウが開いても、最新の中身から始める）。
    func load(id: String) throws -> StudyDocument {
        if let document = pending[id] { return document }
        waitForWrites(of: id)
        // ファイルが前に読んだ時のままなら、読み直さない（Sync/NoteFileCoordinator.swift）。
        guard let document = try NoteFileCoordinator.shared.readDocument(fileURL(id)) else {
            throw DocumentStoreError.notFound(id)
        }
        return document
    }

    /// ファイルから読み直し、読んだファイルの見分けも返す（保存を待っている版を返した時は、見分けは無い）。
    /// 同期に「どの中身まで画面が知っているか」を知らせるため（HomeSyncController.noteReloaded）。
    func loadWithStamp(id: String) throws -> (document: StudyDocument, stamp: String?) {
        if let document = pending[id] { return (document, nil) }
        waitForWrites(of: id)
        let url = fileURL(id)
        return try NoteFileCoordinator.shared.withLock(url) {
            (try load(id: id), NoteFileCoordinator.stamp(of: url)?.text)
        }
    }

    /// 白紙の新しいノートを作り、すぐ書く。
    func create(title: String) throws -> StudyDocument {
        let document = StudyDocument.blank(title: title)
        try writeNow(document)
        return document
    }

    func rename(id: String, to title: String) throws {
        pending[id]?.title = title
        var document = try load(id: id)
        document.title = title
        try writeNow(document)
    }

    func delete(id: String) throws {
        pending[id] = nil
        saveTasks.removeValue(forKey: id)?.cancel()
        // 裏で書いている途中の版が、消した後にファイルを作り直さないように待つ。
        waitForWrites(of: id)
        // このノートが使っている画像も消す（ほかのノートは同じ画像を使わないので安全）。
        if let document = try? load(id: id) {
            images.delete(keys: document.pages.flatMap { $0.imageNotes.map(\.imageKey) })
        }
        let url = fileURL(id)
        let files = NoteFileCoordinator.shared
        try files.withLock(url) {
            try FileManager.default.removeItem(at: url)
            files.forget(url)
        }
        // ノートの PDF と対応表も消す（無くてもよい）。
        try? FileManager.default.removeItem(at: pdfURL(noteID: id))
        try? FileManager.default.removeItem(at: pageMapURL(noteID: id))
        NotificationCenter.default.post(name: .documentStoreDidDeleteNote, object: self, userInfo: ["noteID": id])
    }

    /// 読み込んだノートを書く。`rawJSON` があれば、その内容をそのまま書く（今のアプリの項目を残すため）。
    func saveImported(_ document: StudyDocument, rawJSON: Data?) throws {
        if let rawJSON {
            let url = fileURL(document.id)
            let files = NoteFileCoordinator.shared
            try files.withLock(url) {
                try rawJSON.write(to: url, options: .atomic)
                files.forget(url)
            }
        } else {
            try writeNow(document)
        }
    }

    // MARK: 書く

    /// 書く予定にする。0.5秒の間に次の変更が来たら、その時からまた0.5秒待つ。
    /// 待つ時間はノートごと（別のウインドウで別のノートを書き続けても、こちらの保存は遅れない）。
    func scheduleSave(_ document: StudyDocument) {
        let id = document.id
        pending[id] = document
        saveTasks[id]?.cancel()
        saveTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: DocumentStore.debounceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.flush(id: id)
        }
    }

    /// 予定されている保存（全部のノート）を、いま裏のキューへ送る（書き終わるのは待たない）。
    func flush() {
        for id in Array(pending.keys) { flush(id: id) }
    }

    /// 1冊だけ、予定されている保存を裏のキューへ送る。
    func flush(id: String) {
        saveTasks.removeValue(forKey: id)?.cancel()
        guard let document = pending.removeValue(forKey: id) else { return }
        flushedIDs.insert(id)
        let url = fileURL(id)
        writeQueue.async {
            try? DocumentStore.encodeAndWrite(document, to: url)
        }
    }

    /// 保存を待っているノートがあるか（テスト・確認用）。
    func hasPendingSave(id: String) -> Bool {
        pending[id] != nil
    }

    /// 裏へ送ったこのノートの書き込みが終わるまで待つ（送っていなければ待たない）。
    private func waitForWrites(of id: String) {
        guard flushedIDs.remove(id) != nil else { return }
        writeQueue.sync {}
    }

    /// 予定されている保存を送り、書き終わるまで待つ（アプリが裏へ回る時に使う）。
    func flushAndWait() {
        flush()
        writeQueue.sync {}
        flushedIDs.removeAll()
    }

    private func writeNow(_ document: StudyDocument) throws {
        try DocumentStore.encodeAndWrite(document, to: fileURL(document.id))
    }

    /// 書く前に、ディスクにある前の版から「モデルに無い項目」を付け直す（今のアプリの項目を消さないため）。
    /// 前の版が無い・読めない時は、そのまま書く（新しいノートの形は変わらない）。
    /// 読む・書くは、同期と同じファイルの鍵の中で行う（同期の混ぜ合わせと入れ違いにならないように）。
    /// 前の版は、ファイルが変わっていなければ前に書いた値を使う（保存のたびに読み直さない）。
    nonisolated static func encodeAndWrite(_ document: StudyDocument, to url: URL) throws {
        let files = NoteFileCoordinator.shared
        try files.withLock(url) {
            let carried = ExtraCarry.carry(document, from: files.readForCarry(url))
            let data = try NoteJSON.encoder().encode(carried)
            try data.write(to: url, options: .atomic)
            files.didWrite(url, written: carried)
        }
    }
}

/// 前の版（ディスクの JSON）の「モデルに無い項目」を、新しい版へ付け直す。
/// - ノート・ページ・画像: 同じ id のものにだけ付ける。
/// - 線: 同じ id の線にだけ付ける（PencilKit の往復で id が変われば付かない）。
///   モデルにある shape・k（PencilKit に持たせられない）と蛍光ペンの印も、同じ線なら前の値を残す。
/// - 消された線・ページ・画像の項目は、新しい版に無いので捨てられる。
enum ExtraCarry {
    nonisolated static func carry(_ document: StudyDocument, from previous: StudyDocument?) -> StudyDocument {
        guard let previous else { return document }

        var oldPages: [String: StudyPage] = [:]
        var oldStrokes: [String: Stroke] = [:]
        var oldNotes: [String: ImageNote] = [:]
        for page in previous.pages {
            oldPages[page.id] = oldPages[page.id] ?? page
            for stroke in page.strokes where oldStrokes[stroke.id] == nil { oldStrokes[stroke.id] = stroke }
            for note in page.imageNotes where oldNotes[note.id] == nil { oldNotes[note.id] = note }
        }

        var result = document
        result.extra = merged(previous.extra, document.extra)
        result.pages = document.pages.map { page in
            var carried = page
            if let before = oldPages[page.id] {
                carried.extra = merged(before.extra, page.extra)
            }
            carried.strokes = page.strokes.map { stroke in
                guard let before = oldStrokes[stroke.id] else { return stroke }
                var kept = stroke
                kept.extra = merged(before.extra, stroke.extra)
                kept.shape = stroke.shape ?? before.shape
                kept.kind = stroke.kind ?? before.kind
                kept.isMarker = stroke.isMarker || before.isMarker
                return kept
            }
            carried.imageNotes = page.imageNotes.map { note in
                guard let before = oldNotes[note.id] else { return note }
                var kept = note
                kept.extra = merged(before.extra, note.extra)
                return kept
            }
            return carried
        }
        return result
    }

    /// 前の版の項目に、新しい版の項目を重ねる（同じキーは新しい版を取る）。
    nonisolated private static func merged<V>(_ before: [String: V], _ now: [String: V]) -> [String: V] {
        before.merging(now) { _, new in new }
    }
}
