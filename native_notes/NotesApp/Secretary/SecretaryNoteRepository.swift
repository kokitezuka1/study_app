import Foundation

/// 秘書の命令が読む・書くノートの置き場所。今は `DocumentStore`（端末のファイル）。
/// 別の置き場所（同期つきの倉庫など）に替えるときは、この約束を満たす型を作って渡す。
@MainActor
protocol SecretaryNoteRepository: AnyObject {
    /// すべてのノート（ゴミ箱のノートも含む）。
    func allNotes() -> [StudyDocument]
    func note(id: String) -> StudyDocument?
    /// 書く（すぐディスクへ）。
    func save(_ document: StudyDocument) throws
}

extension Notification.Name {
    /// 秘書の命令がノートを書き換えた（userInfo["id"] にノートの id）。開いている編集画面は読み直す。
    static let secretaryDidEditNote = Notification.Name("SecretaryDidEditNote")
}

/// `DocumentStore` につなぐ本物。
@MainActor
final class DocumentStoreSecretaryRepository: SecretaryNoteRepository {
    let store: DocumentStore

    init(store: DocumentStore) {
        self.store = store
    }

    func allNotes() -> [StudyDocument] { store.listNotes() }

    func note(id: String) -> StudyDocument? {
        guard store.exists(id: id) else { return nil }
        return try? store.load(id: id)
    }

    func save(_ document: StudyDocument) throws {
        store.scheduleSave(document)
        store.flushAndWait()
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
