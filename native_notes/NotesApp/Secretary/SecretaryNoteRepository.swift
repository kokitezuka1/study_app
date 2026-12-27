import Foundation

/// 秘書の命令が読む・書くノートの置き場所。今は `DocumentStore`（端末のファイル）。
/// 別の置き場所（同期つきの倉庫など）に替えるときは、この約束を満たす型を作って渡す。
@MainActor
protocol SecretaryNoteRepository: AnyObject {
    /// すべてのノート（ゴミ箱のノートも含む）。
    func allNotes() -> [StudyDocument]
    /// allNotes() と同じ中身を、ファイルを読む所はメインの外で読む（読むだけの命令用。書いている画面を止めない）。
    func allNotesInBackground() async -> [StudyDocument]
    func note(id: String) -> StudyDocument?
    /// 書く（すぐディスクへ）。
    func save(_ document: StudyDocument) throws
}

extension SecretaryNoteRepository {
    func allNotesInBackground() async -> [StudyDocument] { allNotes() }
}

extension Notification.Name {
    /// 秘書の命令がノートを書き換えた（userInfo["id"] にノートの id）。開いている編集画面は読み直す。
    static let secretaryDidEditNote = Notification.Name("SecretaryDidEditNote")
}

/// `DocumentStore` につなぐ本物。
@MainActor
final class DocumentStoreSecretaryRepository: SecretaryNoteRepository {
    let store: DocumentStore
    private let registry: OpenNoteRegistry
    /// 最後に読んだノートと、その時のファイルの見分け（書く時に、間にほかの所が書いていないかを見る）。
    private var lastRead: (document: StudyDocument, stamp: NoteFileCoordinator.FileStamp)?

    init(store: DocumentStore, registry: OpenNoteRegistry = .shared) {
        self.store = store
        self.registry = registry
    }

    private func fileURL(_ id: String) -> URL { store.directory.appendingPathComponent("\(id).json") }

    /// 読む前に、編集画面のまだ書いていない保存を書く（古い中身に秘書の変更を重ねて、本人の変更を消さないため）。
    func allNotes() -> [StudyDocument] {
        store.flushAndWait()
        return store.listNotes()
    }

    func allNotesInBackground() async -> [StudyDocument] { await store.listNotesInBackground() }

    func note(id: String) -> StudyDocument? {
        store.flushAndWait()
        guard store.exists(id: id) else { return nil }
        let stamp = NoteFileCoordinator.stamp(of: fileURL(id))
        guard let document = try? store.load(id: id) else { return nil }
        lastRead = stamp.map { (document, $0) }
        return document
    }

    /// 秘書は、ノートを丸ごと読んで（知らない項目も extra に入る）直してから書くので、前の版の項目を付け直さずに
    /// そのまま書く。付け直すと、消した項目（ゴミ箱の印・テンプレートの印など）が前の版から戻ってしまうため。
    func save(_ document: StudyDocument) throws {
        // ほかのノートの、まだ書いていない保存を先に書く（予定の保存は1冊分しか持てないので、上書きしない）。
        store.flushAndWait()
        let url = fileURL(document.id)
        let files = NoteFileCoordinator.shared
        var written = document
        // 同期の混ぜ合わせ（裏のキュー）と同じ鍵の中で書く。
        try files.withLock(url) {
            // 読んでから書くまでに同期が書いていたら、その変更を消さないように、部品ごとに合わせる。
            if let read = lastRead, read.document.id == document.id, NoteFileCoordinator.stamp(of: url) != read.stamp,
               let current = (try? Data(contentsOf: url)).flatMap({ try? NoteJSON.decoder().decode(StudyDocument.self, from: $0) }) {
                written = OpenNoteMerge.merge(base: read.document, local: document, remote: current, byElement: true)
            }
            try NoteJSON.encoder().encode(written).write(to: url, options: .atomic)
            files.forget(url)
        }
        lastRead = nil
        // 開いている編集画面が次に保存する時、この変更の上に合わせて書くように（古い版で上書きしない）。
        registry.noteWrittenOutside(written)
        NotificationCenter.default.post(name: .secretaryDidEditNote, object: nil, userInfo: ["id": document.id])
    }
}

/// メモリだけの置き場所（テスト・プレビュー用）。
@MainActor
final class InMemorySecretaryRepository: SecretaryNoteRepository {
    private(set) var notes: [String: StudyDocument] = [:]
    private(set) var saveCount = 0

    init(_ documents: [StudyDocument] = []) {
        for d in documents { notes[d.id] = d }
    }

    func allNotes() -> [StudyDocument] { notes.values.sorted { $0.updatedAt > $1.updatedAt } }
    func note(id: String) -> StudyDocument? { notes[id] }

    func save(_ document: StudyDocument) throws {
        notes[document.id] = document
        saveCount += 1
    }
}

extension StudyDocument {
    /// ゴミ箱に入れた時刻（今のアプリの `trashed`。無ければ nil）。
    var secretaryTrashedAt: String? {
        get {
            if case .string(let s)? = extra["trashed"] { return s }
            return nil
        }
        set {
            if let newValue { extra["trashed"] = .string(newValue) } else { extra["trashed"] = nil }
        }
    }
}
