import Foundation

// 小さなデータ（kv）を、家のサーバーの同期につなぐ受け口（今のアプリの各 attach と同じキー・同じ形）。
// - 授業でわからなかったこと: kv `classQuestion:{id}`（class_questions.dart）
// - 暗記の途中経過: kv `quiz:{キー}`（quiz_progress.dart）
// - フォルダ（ノートの無いフォルダ・色・お気に入り）: kv `library:folders`（folder_store.dart）
// どれも今のアプリと同じく、同期をつないだ後にこの端末で変えた分だけを送る（前からある分をまとめて送り直さない）。

/// JSONValue と Codable の型を行き来する道具（同期の値 ⇄ 各機能の型）。
enum SyncCodable {
    static func json<T: Encodable>(_ value: T) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) -> T? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: 授業でわからなかったこと

/// 「授業でわからなかったこと」（ClassQuestionStore）の kv `classQuestion:{id}`。
/// - 送る: この端末で記録・解決したもの（`pendingKv()`。送り待ちはアプリを閉じても残る）。
/// - 受け取る: 届いたほうが新しい（`at` が手元より古くない）ときだけ使う（`applyKv`）。
@MainActor
final class ClassQuestionSyncBridge {
    static let prefix = "classQuestion:"

    let store: ClassQuestionStore

    init(store: ClassQuestionStore) {
        self.store = store
    }

    var hasPending: Bool { !store.pendingKeys.isEmpty }

    /// 他の端末から届いた kv（key は頭を除いた id）。
    func receive(key: String, value: JSONValue?) {
        store.applyKv(key: Self.prefix + key, value: value)
    }

    func attach(to engine: HomeSyncEngine) async {
        await engine.onKv(prefix: Self.prefix) { [weak self] key, value, _ in
            guard let bridge = self else { return }
            await bridge.receive(key: key, value: value)
        }
    }

    /// 送る分を同期エンジンへ渡す（エンジンが覚えて、つながったときに送る）。
    func flush(to engine: HomeSyncEngine) async {
        let pending = store.pendingKv()
        store.markSent()
        for (key, value) in pending {
            await engine.putKv(key, value)
        }
    }
}

// MARK: 暗記の途中経過

/// 暗記の途中経過（QuizProgressStore）の kv `quiz:{キー}`。
/// - 送る: 書いた・終えた分（終えたものは削除の行）。
/// - 受け取る: 2台の進み具合を1つにする（`QuizProgressStore.applyKv`。削除は、手元がそれより新しくなければ消す）。
@MainActor
final class QuizProgressSyncBridge {
    static let prefix = "quiz:"

    let store: QuizProgressStore

    init(store: QuizProgressStore) {
        self.store = store
    }

    var hasPending: Bool { !store.pendingKv().isEmpty }

    /// 他の端末から届いた kv。edited は相手が書いた時刻（行の `edited`、ミリ秒）。
    func receive(key: String, value: JSONValue?, edited: Int64) {
        store.applyKv(key: Self.prefix + key, value: value, edited: edited)
    }

    func attach(to engine: HomeSyncEngine) async {
        await engine.onKv(prefix: Self.prefix) { [weak self] key, value, record in
            guard let bridge = self else { return }
            let edited = SyncJSON.int64(record["edited"]) ?? 0
            await bridge.receive(key: key, value: value, edited: edited)
        }
    }

    func flush(to engine: HomeSyncEngine) async {
        let pending = store.pendingKv()
        store.markSent()
        for (key, value) in pending {
            // null は「終わった」（今のアプリの putKv(key, null) と同じく削除の行にする）。
            await engine.putKv(key, value == .null ? nil : value)
        }
    }
}

// MARK: フォルダ

/// 本棚のフォルダ（FolderStore）の kv `library:folders`（`{folders: {道筋: 色}, favorites: [...]}`）。
/// - 送る: この端末でフォルダを変えたとき（`FolderStore.edited` が、最後に送った・受け取った時刻より新しい）。
/// - 受け取る: 行の `edited` が手元の `edited` より古くなければ使う（`FolderStore.applyRemote`、今のアプリと同じ）。
/// 本棚の画面が開いていれば、その画面の保存（`SecretaryResources.folderStoreProvider`）を使い、無ければファイルを読む。
@MainActor
final class FolderSyncBridge {
    static let prefix = "library:"
    static let kvKey = "library:folders"
    /// 最後に送った・受け取ったフォルダの時刻（ミリ秒、端末ごと）。
    static let syncedEditedKey = "homeSync.foldersSyncedEdited"

    let directory: URL
    private let defaults: UserDefaults
    /// 今使っているフォルダの保存（本棚の画面のもの）。無ければ nil。
    private let liveStore: @MainActor () -> FolderStore?

    /// - Parameter directory: `<notes>/library`（folders.json の置き場）。
    init(directory: URL, defaults: UserDefaults = .standard,
         liveStore: @escaping @MainActor () -> FolderStore? = { SecretaryResources.folderStoreProvider?() as? FolderStore }) {
        self.directory = directory
        self.defaults = defaults
        self.liveStore = liveStore
        // 初めてつないだときは、今の内容を「送り済み」とみなす（今のアプリも前からある分は送らない）。
        if defaults.object(forKey: Self.syncedEditedKey) == nil {
            defaults.set(currentStore().edited, forKey: Self.syncedEditedKey)
        }
    }

    private func currentStore() -> FolderStore {
        liveStore() ?? FolderStore(directory: directory)
    }

    private var syncedEdited: Int {
        get { defaults.integer(forKey: Self.syncedEditedKey) }
        set { defaults.set(newValue, forKey: Self.syncedEditedKey) }
    }

    var hasPending: Bool { currentStore().edited > syncedEdited }

    /// 他の端末から届いた kv（key は `library:` の後ろ）。使ったら true。
    @discardableResult
    func receive(key: String, value: JSONValue?, edited: Int) -> Bool {
        guard key == "folders", let value, let flutter = SyncCodable.decode(FlutterJSON.self, from: value) else {
            return false
        }
        let store = currentStore()
        guard store.applyRemote(flutter, edited: edited) else { return false }
        syncedEdited = max(syncedEdited, store.edited)
        // 本棚・サイドバーを描き直す（秘書がフォルダを変えたときと同じ知らせ）。
        NotificationCenter.default.post(name: .secretaryDidEditFolders, object: nil)
        return true
    }

    func attach(to engine: HomeSyncEngine) async {
        await engine.onKv(prefix: Self.prefix) { [weak self] key, value, record in
            guard let bridge = self else { return }
            let edited = Int(SyncJSON.int64(record["edited"]) ?? 0)
            await bridge.receive(key: key, value: value, edited: edited)
        }
    }

    /// 送る値（変わっていなければ nil）を取り出し、送った印を付ける。
    func takePending() -> JSONValue? {
        let store = currentStore()
        guard store.edited > syncedEdited else { return nil }
        syncedEdited = store.edited
        return SyncCodable.json(store.file.kvValue)
    }

    func flush(to engine: HomeSyncEngine) async {
        guard let value = takePending() else { return }
        await engine.putKv(Self.kvKey, value)
    }
}
