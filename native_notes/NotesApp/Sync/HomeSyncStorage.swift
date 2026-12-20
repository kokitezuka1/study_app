import Foundation

// 同期エンジンの端末内の保存（今のアプリの Hive の箱 home_sync_v1 と、HomeSyncLocal に当たるもの）。

/// 同期の覚え書き（送り済みの指紋・受信の位置・送り待ち など）。キーと JSON の値。
protocol HomeSyncStateStore: AnyObject, Sendable {
    func value(_ key: String) -> JSONValue?
    func set(_ key: String, _ value: JSONValue?)
    func keys(withPrefix prefix: String) -> [String]
    /// ノートの「基準」（最後に版を付けたときの内容）。版を付けるときの比べる相手。
    func basis(_ noteID: String) -> JSONObject?
    func setBasis(_ noteID: String, _ json: JSONObject?)
    /// まとめて書く（裏へ回る前など）。
    func flush()
}

extension HomeSyncStateStore {
    func string(_ key: String) -> String? { SyncJSON.string(value(key)) }
    func bool(_ key: String) -> Bool { value(key) == .bool(true) }
    func stringList(_ key: String) -> [String] {
        (SyncJSON.array(value(key)) ?? []).compactMap { SyncJSON.string($0) }
    }
}

/// メモリだけの覚え書き（テスト用）。
final class MemoryHomeSyncState: HomeSyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: JSONValue] = [:]
    private var bases: [String: JSONObject] = [:]

    init() {}

    func value(_ key: String) -> JSONValue? { lock.withLock { values[key] } }
    func set(_ key: String, _ value: JSONValue?) { lock.withLock { values[key] = value } }
    func keys(withPrefix prefix: String) -> [String] {
        lock.withLock { values.keys.filter { $0.hasPrefix(prefix) }.sorted() }
    }
    func basis(_ noteID: String) -> JSONObject? { lock.withLock { bases[noteID] } }
    func setBasis(_ noteID: String, _ json: JSONObject?) { lock.withLock { bases[noteID] = json } }
    func flush() {}
}

/// ファイルに書く覚え書き（`<folder>/state.json` と `<folder>/basis/<ノートid>.json`）。
/// 値を変えたら少し後（裏のキュー）にまとめて書く。
final class FileHomeSyncState: HomeSyncStateStore, @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private var values: [String: JSONValue]
    private var dirty = false
    private let queue = DispatchQueue(label: "notes.sync.state", qos: .utility)

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("basis", isDirectory: true),
                                                 withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("state.json")
        values = (try? Data(contentsOf: url)).flatMap(SyncJSON.decodeObject) ?? [:]
    }

    static func defaultFolder() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("home-sync", isDirectory: true)
    }

    func value(_ key: String) -> JSONValue? { lock.withLock { values[key] } }

    func set(_ key: String, _ value: JSONValue?) {
        let schedule: Bool = lock.withLock {
            if values[key] == value { return false }
            values[key] = value
            let wasDirty = dirty
            dirty = true
            return !wasDirty
        }
        if schedule {
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.writeIfDirty() }
        }
    }

    func keys(withPrefix prefix: String) -> [String] {
        lock.withLock { values.keys.filter { $0.hasPrefix(prefix) }.sorted() }
    }

    private func writeIfDirty() {
        let snapshot: JSONObject? = lock.withLock {
            guard dirty else { return nil }
            dirty = false
            return values
        }
        guard let snapshot else { return }
        try? SyncJSON.encode(snapshot).write(to: folder.appendingPathComponent("state.json"), options: .atomic)
    }

    func flush() {
        queue.sync { writeIfDirty() }
    }

    private func basisURL(_ noteID: String) -> URL {
        folder.appendingPathComponent("basis", isDirectory: true)
            .appendingPathComponent(HomeSyncFiles.safeName(noteID) + ".json")
    }

    func basis(_ noteID: String) -> JSONObject? {
        (try? Data(contentsOf: basisURL(noteID))).flatMap(SyncJSON.decodeObject)
    }

    func setBasis(_ noteID: String, _ json: JSONObject?) {
        let url = basisURL(noteID)
        if let json {
            try? SyncJSON.encode(json).write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

enum HomeSyncFiles {
    /// ファイル名に使える形（英数字と -_. 以外は %XXXX）。
    static func safeName(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-_.")
        let escaped = text.unicodeScalars.map { s -> String in
            allowed.contains(s) ? String(s) : String(format: "%%%04X", s.value)
        }.joined()
        return escaped.hasPrefix(".") ? "%002E" + escaped.dropFirst() : escaped
    }

    /// ファイル（画像・文字の配置）のキーとして手元に置いてよいか（ほかのフォルダを指さない名前）。
    static func isSafeBlobKey(_ key: String) -> Bool {
        !key.isEmpty && key != "." && key != ".." && !key.contains("/") && !key.contains("\\") && !key.hasPrefix(".")
    }
}

// MARK: 端末の中のノートとファイル

/// 同期エンジンが端末内のデータを読み書きする窓口（今のアプリの HomeSyncLocal）。
protocol HomeSyncLocal: AnyObject, Sendable {
    func documentIDs() -> [String]
    /// ノートの JSON（今のアプリと同じ形・同じキー）。
    func document(_ id: String) -> JSONObject?
    /// 読み込み・混ぜ合わせ・書き込みを一続きで行う。body は今の内容を受け取り、書く内容を返す（nil なら書かない）。
    /// 書いた内容を返す。
    @discardableResult
    func updateDocument(_ id: String, _ body: (JSONObject?) -> JSONObject?) -> JSONObject?
    func removeDocument(_ id: String)
    /// 画像・文字の配置のファイル。
    func blob(_ key: String) -> Data?
    func hasBlob(_ key: String) -> Bool
    func writeBlob(_ key: String, _ data: Data)
    /// ノートのファイルの見分け（中身が変われば変わる文字列。無ければ nil）。
    func documentStamp(_ id: String) -> String?
}

extension HomeSyncLocal {
    /// ページが参照する画像のキー（背景・元の背景・貼った画像。今のアプリの imageKeysOfJson）。
    func imageKeys(of json: JSONObject) -> Set<String> { HomeSyncKeys.imageKeys(json) }

    /// ノートのファイルの見分け（中身が変われば変わる文字列）。分からなければ nil（毎回読む）。
    func documentStamp(_ id: String) -> String? { nil }
}

enum HomeSyncKeys {
    static func imageKeys(_ json: JSONObject) -> Set<String> {
        var keys: Set<String> = []
        for page in SyncJSON.maps(json["pages"]) {
            if let img = SyncJSON.string(page["img"]) { keys.insert(img) }
            if let original = SyncJSON.string(page["originalImageKey"]) { keys.insert(original) }
            for note in SyncJSON.maps(page["imageNotes"]) {
                if let key = SyncJSON.string(note["imageKey"]) { keys.insert(key) }
            }
        }
        keys.remove("")
        return keys
    }

    /// 自動の文字起こしで置いた「文字の配置」のキー（ページの `tlk`、`txl-<画像のキー>`）。
    static func textLayoutKeys(_ json: JSONObject) -> Set<String> {
        var keys: Set<String> = []
        for page in SyncJSON.maps(json["pages"]) {
            if let key = SyncJSON.string(page["tlk"]) { keys.insert(key) }
        }
        keys.remove("")
        return keys
    }

    /// 画像のキーから、文字の配置の blob のキー。
    static func textLayoutKey(forImage imageKey: String) -> String { "txl-\(imageKey)" }
}

/// ファイルの上のノート（`Documents/notes/<id>.json`）と画像（`Documents/notes/images/<キー>`）。
/// DocumentStore と同じ場所・同じ形で読み書きし、知らない項目もそのまま残す。
/// ノートのファイルの鍵と読んだ中身の覚えは、DocumentStore と共通（NoteFileCoordinator）。
final class FileHomeSyncLocal: HomeSyncLocal, @unchecked Sendable {
    let notesDirectory: URL
    let imagesDirectory: URL
    /// PDF の背景（ノートを消したら一緒に消す）。
    let pdfDirectory: URL?
    private let files: NoteFileCoordinator

    init(notesDirectory: URL, imagesDirectory: URL, pdfDirectory: URL? = nil,
         files: NoteFileCoordinator = .shared) {
        self.notesDirectory = notesDirectory
        self.imagesDirectory = imagesDirectory
        self.pdfDirectory = pdfDirectory
        self.files = files
        try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
    }

    private func url(_ id: String) -> URL? {
        guard HomeSyncFiles.isSafeBlobKey(id) else { return nil }
        return notesDirectory.appendingPathComponent("\(id).json")
    }

    func documentIDs() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: notesDirectory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    func document(_ id: String) -> JSONObject? {
        guard let url = url(id) else { return nil }
        return files.readJSON(url)
    }

    func documentStamp(_ id: String) -> String? {
        guard let url = url(id), let stamp = NoteFileCoordinator.stamp(of: url) else { return nil }
        return "\(stamp.size):\(stamp.modified.timeIntervalSince1970):\(stamp.fileNumber)"
    }

    @discardableResult
    func updateDocument(_ id: String, _ body: (JSONObject?) -> JSONObject?) -> JSONObject? {
        guard let url = url(id) else { return nil }
        let files = self.files
        return files.withLock(url) { () -> JSONObject? in
            let current = files.readJSON(url)
            guard let next = body(current) else { return nil }
            do {
                try SyncJSON.encode(next).write(to: url, options: .atomic)
                files.didWrite(url, json: next)
                return next
            } catch {
                return nil
            }
        }
    }

    func removeDocument(_ id: String) {
        guard let url = url(id) else { return }
        files.withLock(url) {
            try? FileManager.default.removeItem(at: url)
            files.forget(url)
            if let pdfDirectory {
                try? FileManager.default.removeItem(at: pdfDirectory.appendingPathComponent("\(id).pdf"))
                try? FileManager.default.removeItem(at: pdfDirectory.appendingPathComponent("\(id).pages.json"))
            }
        }
    }

    private func blobURL(_ key: String) -> URL? {
        guard HomeSyncFiles.isSafeBlobKey(key) else { return nil }
        return imagesDirectory.appendingPathComponent(key)
    }

    func blob(_ key: String) -> Data? {
        blobURL(key).flatMap { try? Data(contentsOf: $0) }
    }

    func hasBlob(_ key: String) -> Bool {
        guard let url = blobURL(key) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func writeBlob(_ key: String, _ data: Data) {
        guard let url = blobURL(key) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
