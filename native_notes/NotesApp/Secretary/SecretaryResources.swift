import Foundation

// 秘書の命令が、ノートのほかに触るもの（フォルダ・単語カード・予定・目標・録音・画像と PDF の置き場所・サーバーのファイル置き場）。
// アプリでは `AppServices` から作る。テストではメモリだけのものを渡す（`SecretaryResources.override`）。
// 無いもの（nil）を使う命令は「この端末ではまだ使えません」で断る。

/// フォルダの保存（ノートの無いフォルダ・色・お気に入り）。`FolderStore` がこの形を満たす。
@MainActor
protocol SecretaryFolderStoring: AnyObject {
    var tree: FolderTree { get }
    func update(_ newTree: FolderTree, now: Date)
}

extension FolderStore: SecretaryFolderStoring {}

/// メモリだけのフォルダ（テスト・プレビュー用）。
@MainActor
final class InMemorySecretaryFolders: SecretaryFolderStoring {
    private(set) var tree: FolderTree
    private(set) var updateCount = 0

    init(_ tree: FolderTree = FolderTree()) {
        self.tree = tree
    }

    func update(_ newTree: FolderTree, now: Date) {
        tree = newTree
        updateCount += 1
    }
}

extension Notification.Name {
    /// 秘書の命令がフォルダ（色・お気に入り・ノートの無いフォルダ）を書き換えた。本棚は読み直す。
    static let secretaryDidEditFolders = Notification.Name("SecretaryDidEditFolders")
}

@MainActor
final class SecretaryResources {
    var folders: SecretaryFolderStoring?
    var cards: CardStore?
    var agenda: AgendaService?
    var goals: StudyGoals?
    var recordings: RecordingStore?
    /// 貼った画像・ページの背景の画像の置き場所（`DocumentStore.images.directory`）。
    var imageDirectory: URL?
    /// 読み込んだ PDF の置き場所（`DocumentStore.pdfDirectory`）。ノートの複製で背景の PDF も写す。
    var pdfDirectory: URL?
    /// 家のサーバーのファイル置き場（blobs）から1つ取ってくる口（無いキーは nil）。PDF の取り込み（`blob`）で使う。
    var blobLoader: (@MainActor (String) async throws -> Data?)?

    init(folders: SecretaryFolderStoring? = nil, cards: CardStore? = nil, agenda: AgendaService? = nil,
         goals: StudyGoals? = nil, recordings: RecordingStore? = nil, imageDirectory: URL? = nil, pdfDirectory: URL? = nil,
         blobLoader: (@MainActor (String) async throws -> Data?)? = nil) {
        self.folders = folders
        self.cards = cards
        self.agenda = agenda
        self.goals = goals
        self.recordings = recordings
        self.imageDirectory = imageDirectory
        self.pdfDirectory = pdfDirectory
        self.blobLoader = blobLoader
    }

    /// テストなどで差し替える（nil ならアプリのもの）。
    static var override: SecretaryResources?
    /// 本棚の画面が持っているフォルダの保存を使わせる口（外枠が付ける）。無ければ、ファイルから毎回読む。
    static var folderStoreProvider: (@MainActor () -> SecretaryFolderStoring?)?

    /// 今使うもの。
    static var current: SecretaryResources { override ?? app() }

    /// アプリのもの（`AppServices` が起動していなければ、何も無い）。
    static func app() -> SecretaryResources {
        guard let services = AppServices.shared else { return SecretaryResources() }
        let store = services.store
        let folders = folderStoreProvider?()
            ?? FolderStore(directory: store.directory.appendingPathComponent("library", isDirectory: true))
        return SecretaryResources(
            folders: folders,
            cards: services.cards.store,
            agenda: services.agenda.agenda,
            goals: services.agenda.goals,
            recordings: RecordingStore.shared,
            imageDirectory: store.images.directory,
            pdfDirectory: store.pdfDirectory,
            // 朝の音声と同じ、家のサーバーへの接続（設定の「つなぐ先」の値を、使うたびに読む）。
            blobLoader: { key in
                let client = NotifyHomeServerClient()
                return try await client.downloadBlob(key)
            }
        )
    }

    // MARK: 無ければ断る

    func requireFolders() throws -> SecretaryFolderStoring {
        guard let folders else { throw SecretaryActionError("フォルダはこの端末ではまだ使えません") }
        return folders
    }

    func requireCards() throws -> CardStore {
        guard let cards else { throw SecretaryActionError("単語カードはこの端末ではまだ使えません") }
        return cards
    }

    func requireAgenda() throws -> AgendaService {
        guard let agenda else { throw SecretaryActionError("学習の予定はこの端末ではまだ使えません") }
        return agenda
    }

    func requireGoals() throws -> StudyGoals {
        guard let goals else { throw SecretaryActionError("目標はこの端末ではまだ使えません") }
        return goals
    }

    func requireImageDirectory() throws -> URL {
        guard let imageDirectory else { throw SecretaryActionError("画像の置き場所がありません（この端末では画像を扱えません）") }
        return imageDirectory
    }

    /// フォルダを書き換えて、本棚に知らせる。
    func updateFolders(_ tree: FolderTree, now: Date) throws {
        let store = try requireFolders()
        store.update(tree, now: now)
        NotificationCenter.default.post(name: .secretaryDidEditFolders, object: nil)
    }
}

// MARK: - JSON の型どうしの写し（秘書の JSON ⇄ カード・予定の JSON ⇄ ノートの JSON）

enum SecretaryJSONBridge {
    static func secretary(_ v: JSONValue) -> SecretaryJSON {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map { secretary($0) })
        case .object(let o): .object(o.mapValues { secretary($0) })
        }
    }

    static func value(_ v: SecretaryJSON) -> JSONValue {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map { value($0) })
        case .object(let o): .object(o.mapValues { value($0) })
        }
    }

    static func secretary(_ v: FlutterJSON) -> SecretaryJSON {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map { secretary($0) })
        case .object(let o): .object(o.mapValues { secretary($0) })
        }
    }

    static func flutter(_ v: SecretaryJSON) -> FlutterJSON {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map { flutter($0) })
        case .object(let o): .object(o.mapValues { flutter($0) })
        }
    }
}
