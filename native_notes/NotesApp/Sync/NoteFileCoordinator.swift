import Foundation

/// ノートのファイル（Documents/notes/<id>.json）を「読んで・直して・書く」所の、共通の鍵と小さな覚え。
///
/// 画面の保存（DocumentStore の裏のキュー）と同期の混ぜ合わせ（FileHomeSyncLocal）が同じファイルを書く。
/// 前はそれぞれ別の鍵だったので、同期が読んだ後・書く前に画面の保存が入ると、画面の変更が同期の書き込みで
/// 消えることがあった。ここでファイルごとに1つの鍵を持ち、どちらも「読んで・直して・書く」をこの鍵の中で行う。
///
/// 読んだ中身は、ファイルが変わっていなければ（大きさ・更新時刻・ファイル番号が同じ）使い回す
/// （同期の送信のたびに、同じファイルを何度も読み直さないため）。覚えるのは最近の数冊だけ（メモリのため）。
/// 読むだけなら鍵は要らない（書き込みは .atomic で入れ替えるので、途中の中身は見えない）。
final class NoteFileCoordinator: @unchecked Sendable {
    static let shared = NoteFileCoordinator()

    /// ファイルの見分け。中身が変われば、どれかが変わる（.atomic の書き込みはファイル番号も変わる）。
    struct FileStamp: Equatable, Sendable {
        var size: Int64
        var modified: Date
        var fileNumber: UInt64

        /// 文字にした見分け（HomeSyncLocal.documentStamp と、画面の読み直しの知らせで同じものを使う）。
        var text: String { "\(size):\(modified.timeIntervalSince1970):\(fileNumber)" }
    }

    private struct Cached {
        var stamp: FileStamp
        /// 同期が読み書きする形（JSON のまま）。
        var json: JSONObject?
        /// ファイルを読んで作ったノート（DocumentStore.load がそのまま返してよいもの）。
        var decoded: StudyDocument?
        /// 画面の保存が書いたノート（書いた値そのもの。前の版から項目を付け直す時だけに使う）。
        var written: StudyDocument?
    }

    private let tableLock = NSLock()
    private var locks: [String: NSRecursiveLock] = [:]
    private var cache: [String: Cached] = [:]
    /// 覚えている順（古い順）。
    private var order: [String] = []
    let cacheLimit: Int

    init(cacheLimit: Int = 6) {
        self.cacheLimit = max(0, cacheLimit)
    }

    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// 今のファイルの見分け（無ければ nil）。
    static func stamp(of url: URL) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        let modified = attributes[.modificationDate] as? Date ?? .distantPast
        let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileStamp(size: size, modified: modified, fileNumber: number)
    }

    // MARK: 鍵

    private func lock(for url: URL) -> NSRecursiveLock {
        let key = Self.key(url)
        tableLock.lock()
        defer { tableLock.unlock() }
        if let existing = locks[key] { return existing }
        let made = NSRecursiveLock()
        locks[key] = made
        return made
    }

    /// このファイルの鍵の中で body を行う（同じファイルを書くほかの所は、終わるまで待つ）。
    /// 同じスレッドからなら入れ子にしてよい。
    func withLock<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        let fileLock = lock(for: url)
        fileLock.lock()
        defer { fileLock.unlock() }
        return try body()
    }

    // MARK: 覚え

    private func lookup(_ url: URL, _ stamp: FileStamp) -> Cached? {
        let key = Self.key(url)
        tableLock.lock()
        defer { tableLock.unlock() }
        guard let entry = cache[key] else { return nil }
        guard entry.stamp == stamp else {
            cache[key] = nil
            order.removeAll { $0 == key }
            return nil
        }
        return entry
    }

    private func remember(_ url: URL, _ stamp: FileStamp, _ update: (inout Cached) -> Void) {
        guard cacheLimit > 0 else { return }
        let key = Self.key(url)
        tableLock.lock()
        defer { tableLock.unlock() }
        var entry = cache[key].flatMap { $0.stamp == stamp ? $0 : nil } ?? Cached(stamp: stamp)
        update(&entry)
        cache[key] = entry
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > cacheLimit {
            cache[order.removeFirst()] = nil
        }
    }

    /// 覚えた中身を捨てる（ファイルを消した・外から書いた時）。
    func forget(_ url: URL) {
        let key = Self.key(url)
        tableLock.lock()
        defer { tableLock.unlock() }
        cache[key] = nil
        order.removeAll { $0 == key }
    }

    /// 覚えている冊数（テスト用）。
    var cachedCount: Int {
        tableLock.lock()
        defer { tableLock.unlock() }
        return cache.count
    }

    // MARK: 読む

    /// JSON のまま読む（同期が使う）。ファイルが変わっていなければ、前に読んだ・書いた中身を返す。
    func readJSON(_ url: URL) -> JSONObject? {
        guard let stamp = Self.stamp(of: url) else {
            forget(url)
            return nil
        }
        if let json = lookup(url, stamp)?.json { return json }
        guard let data = try? Data(contentsOf: url), let json = SyncJSON.decodeObject(data) else { return nil }
        // 読んでいる間に書き換わっていたら覚えない（次に読む時に読み直す）。
        if Self.stamp(of: url) == stamp {
            remember(url, stamp) { $0.json = json }
        }
        return json
    }

    /// ノートとして読む（無ければ nil。読めなければ投げる）。ファイルが変わっていなければ、前に読んだ中身を返す。
    func readDocument(_ url: URL) throws -> StudyDocument? {
        guard let stamp = Self.stamp(of: url) else {
            forget(url)
            return nil
        }
        if let document = lookup(url, stamp)?.decoded { return document }
        let document = try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: url))
        if Self.stamp(of: url) == stamp {
            remember(url, stamp) { $0.decoded = document }
        }
        return document
    }

    /// 前の版（モデルに無い項目を付け直すためのもと）。画面が書いたばかりなら、書いた値を使う（読み直さない）。
    func readForCarry(_ url: URL) -> StudyDocument? {
        guard let stamp = Self.stamp(of: url) else { return nil }
        if let entry = lookup(url, stamp), let document = entry.decoded ?? entry.written { return document }
        return try? readDocument(url)
    }

    // MARK: 書いた後

    /// 同期が JSON を書いた。
    func didWrite(_ url: URL, json: JSONObject) {
        guard let stamp = Self.stamp(of: url) else { return }
        remember(url, stamp) { entry in
            entry = Cached(stamp: stamp, json: json)
        }
    }

    /// 画面の保存がノートを書いた。
    func didWrite(_ url: URL, written document: StudyDocument) {
        guard let stamp = Self.stamp(of: url) else { return }
        remember(url, stamp) { entry in
            entry = Cached(stamp: stamp, written: document)
        }
    }
}
