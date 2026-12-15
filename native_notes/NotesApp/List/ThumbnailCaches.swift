import CryptoKit
import Foundation
import PDFKit
import UIKit

// 小さな絵（本棚の表紙・ページ一覧）を速く出すための覚え方。
// - LRUCache: 最近使ったものだけを数で覚える（開いた PDF など）。
// - PDFImporterCache: 開いた PDF と対応表を、ファイルが変わるまで使い回す（前は描くたびに PDF を開き直していた）。
// - ThumbnailFingerprint: ページの中身から作る指紋（同じ中身なら、どの端末・起動でも同じ）。
// - ThumbnailDiskCache: 描いた絵を Caches/ に置き、次に開いた時は描かずに読む。

/// 最近使ったものだけを `capacity` 個まで覚える（いちばん長く使っていないものから忘れる）。
/// スレッドに安全ではない（1つのキューの中だけで使う）。
struct LRUCache<Key: Hashable, Value> {
    let capacity: Int
    private var values: [Key: Value] = [:]
    /// 古い → 新しい。
    private(set) var order: [Key] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { values.count }

    /// 値を返し、最近使ったことにする。
    mutating func value(for key: Key) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    /// 入れる（あふれたら古いものを忘れる）。
    mutating func set(_ value: Value, for key: Key) {
        values[key] = value
        touch(key)
        while order.count > capacity {
            let oldest = order.removeFirst()
            values[oldest] = nil
        }
    }

    mutating func removeValue(for key: Key) {
        values[key] = nil
        order.removeAll { $0 == key }
    }

    mutating func removeAll() {
        values = [:]
        order = []
    }

    private mutating func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// 開いた PDF と対応表を、ファイルが変わる（同期で届き直す）までの間、使い回す。
/// スレッドに安全ではない（サムネイルの直列キューの中だけで使う。PDFDocument も同時に複数のスレッドで使わない）。
final class PDFImporterCache {
    private var importers: LRUCache<String, PDFPageImporter>
    private var maps: LRUCache<String, [String: Int]>

    init(documents: Int = 4, maps: Int = 8) {
        importers = LRUCache(capacity: documents)
        self.maps = LRUCache(capacity: maps)
    }

    /// 開いた PDF（無ければ開く。ファイルが無い・読めなければ nil）。
    func importer(at url: URL) -> PDFPageImporter? {
        guard let stamp = Self.stamp(of: url) else { return nil }
        let key = url.path + "#" + stamp
        if let importer = importers.value(for: key) { return importer }
        guard let importer = try? PDFPageImporter(url: url) else { return nil }
        importers.set(importer, for: key)
        return importer
    }

    /// ページの id → PDF のページ番号（無ければ空）。
    func pageMap(at url: URL) -> [String: Int] {
        guard let stamp = Self.stamp(of: url) else { return [:] }
        let key = url.path + "#" + stamp
        if let map = maps.value(for: key) { return map }
        let map = PDFPageMapFile.read(url)
        maps.set(map, for: key)
        return map
    }

    /// 開いている PDF を手放す（メモリが足りない時など）。
    func removeAll() {
        importers.removeAll()
        maps.removeAll()
    }

    /// ファイルの「版」（更新日時と大きさ）。ファイルが無ければ nil。
    /// URL の resourceValues は URL ごとに覚えてしまうので、FileManager で毎回読む。
    static func stamp(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return "\(modified)-\(size)"
    }
}

/// 小さな絵の指紋。ページの中身（線・画像・付箋・テキスト・層）の JSON と、背景の PDF の版から作る。
enum ThumbnailFingerprint {
    /// 描き方を変えた時に上げる（前の絵を使わないため）。
    static let version = "1"

    /// ページの指紋（16進 32 文字）。`extra` には背景の PDF の版・絵の幅など、ページの外で絵に効くものを入れる。
    /// Hasher と違い、起動し直しても同じ値になる（ディスクに置く鍵に使える）。
    static func of(_ page: StudyPage, extra: String) -> String {
        let encoder = NoteJSON.encoder()
        encoder.outputFormatting = .sortedKeys
        var data = (try? encoder.encode(page)) ?? Data()
        data.append(contentsOf: Array("|\(version)|\(extra)".utf8))
        return hex(SHA256.hash(data: data))
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// 描いた小さな絵を Caches/ に置く（JPEG）。ノートごとのフォルダに、指紋の名前で置く。
/// 端末の空きが少ないと OS が消すことがある（その時は描き直すだけ）。
///
/// どのスレッドからでも呼べる（ファイルの読み書きだけ。同じ名前は同じ中身なので、書き合っても壊れない）。
final class ThumbnailDiskCache: @unchecked Sendable {
    /// 置いておく絵の数の上限（超えたら古く使ったものから消す）。
    let maxFiles: Int
    /// 1冊に1枚だけ置く（本棚の表紙。新しい絵を置いたら、そのノートの前の絵を消す）。
    let keepsOnePerNote: Bool
    let directory: URL
    private let lock = NSLock()
    private var writesSincePrune = 0

    init(directory: URL, maxFiles: Int, keepsOnePerNote: Bool) {
        self.directory = directory
        self.maxFiles = max(1, maxFiles)
        self.keepsOnePerNote = keepsOnePerNote
    }

    /// Caches/Thumbnails/<名前>/ に置く。
    convenience init(name: String, maxFiles: Int, keepsOnePerNote: Bool) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.init(
            directory: caches.appendingPathComponent("Thumbnails", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true),
            maxFiles: maxFiles, keepsOnePerNote: keepsOnePerNote
        )
    }

    /// フォルダの名前に使えるノートの id（英数字・-・_ 以外は _ にする）。空なら "_"。
    static func folderName(noteID: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let cleaned = String(noteID.map { allowed.contains($0) ? $0 : "_" })
        return cleaned.isEmpty ? "_" : String(cleaned.prefix(120))
    }

    /// 絵のファイルの場所。
    func fileURL(noteID: String, fingerprint: String) -> URL {
        directory
            .appendingPathComponent(Self.folderName(noteID: noteID), isDirectory: true)
            .appendingPathComponent(fingerprint + ".jpg", isDirectory: false)
    }

    /// 置いてある絵を読む（画面に出す前に、裏で解いておく）。無ければ nil。
    func image(noteID: String, fingerprint: String) -> UIImage? {
        let url = fileURL(noteID: noteID, fingerprint: fingerprint)
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        // 最近使ったことにする（古いものから消す時のため）。
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return image.preparingForDisplay() ?? image
    }

    /// 絵を置く。
    func store(_ image: UIImage, noteID: String, fingerprint: String) {
        guard let data = image.jpegData(compressionQuality: 0.9) else { return }
        let url = fileURL(noteID: noteID, fingerprint: fingerprint)
        let folder = url.deletingLastPathComponent()
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if keepsOnePerNote, let old = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for file in old where file.lastPathComponent != url.lastPathComponent {
                try? manager.removeItem(at: file)
            }
        }
        try? data.write(to: url, options: .atomic)
        lock.lock()
        writesSincePrune += 1
        let shouldPrune = writesSincePrune >= 50
        if shouldPrune { writesSincePrune = 0 }
        lock.unlock()
        if shouldPrune { prune() }
    }

    /// そのノートの絵を全部消す。
    func removeAll(noteID: String) {
        try? FileManager.default.removeItem(
            at: directory.appendingPathComponent(Self.folderName(noteID: noteID), isDirectory: true)
        )
    }

    /// 絵が `maxFiles` を超えていたら、古く使ったものから消して 8 割にする。
    func prune() {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        var files: [(url: URL, date: Date)] = []
        for folder in folders {
            guard let entries = try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }
            for file in entries {
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                files.append((file, date ?? .distantPast))
            }
        }
        let excess = Self.filesToRemove(count: files.count, maxFiles: maxFiles)
        guard excess > 0 else { return }
        files.sort { $0.date < $1.date }
        for file in files.prefix(excess) {
            try? manager.removeItem(at: file.url)
        }
    }

    /// 消す数（上限を超えたら 8 割まで減らす）。
    static func filesToRemove(count: Int, maxFiles: Int) -> Int {
        guard count > maxFiles else { return 0 }
        return count - maxFiles * 8 / 10
    }
}
