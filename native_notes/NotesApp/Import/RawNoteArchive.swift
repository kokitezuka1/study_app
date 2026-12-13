import Foundation

/// ノートの「元データ」の zip（今のアプリの RawExportService / RawImportService と同じ形）。
///
/// 1冊の zip（今のアプリと同じ）:
/// - `document.json` … ノートの JSON（保存しているファイルそのまま。知らない項目も残る）
/// - `images/<画像のキー>.<png|jpg>` … ページの背景・元の背景・貼った画像
/// このアプリだけが足すもの（今のアプリは読み飛ばす）:
/// - `pdf/background.pdf`・`pdf/pages.json` … PDF の背景と、ページ id → PDF のページ番号
/// - `blobs/<キー>` … 自動の文字起こしの「文字の配置」（ページの `tlk`）
///
/// 何冊もの zip（選んだノート・本棚の全部）は、1冊ずつ `notes/<番号>-<題名>/` の中に同じ形で入れる。
/// 読むときは `document.json` のある場所ごとに1冊として読む（どちらの形も読める）。
///
/// 読み込むと、画像のキーはすべて新しくする。ノートの id は、安全な時だけ zip のまま使う（RawNoteArchiveImport.swift）。
/// ゴミ箱の印は外す。フォルダ（group）・お気に入り・教科はそのまま。形は docs/OLD-ZIP-FORMAT.md。
/// 入れないもの: 録音・ノートの履歴・ロック・単語帳（カード）。
///
/// 画像のファイル名について: このアプリの画像のキーは拡張子つき（「abc.jpg」）なので、`images/abc.jpg.jpg` のように
/// 拡張子を重ねて書く。今のアプリは最後の拡張子を外してキーにするので、どちらのアプリで読んでもキーが合う。
enum RawNoteArchive {
    enum ArchiveError: Error, Equatable {
        /// zip の中に document.json が無い。
        case noDocument
        /// どのノートも読めなかった。
        case unreadableDocument
        /// 書き出せるノートが無い。
        case nothingToExport
        case cancelled
    }

    /// ノート・画像・PDF の置き場。
    struct Locations: Sendable {
        var notes: URL
        var images: URL
        var pdf: URL
    }

    /// 読み込んだ1冊（保存は呼ぶ側が main で DocumentStore に頼む）。
    struct ImportedNote: Sendable {
        var document: StudyDocument
        /// 保存する JSON（id と画像のキーを付け替えたもの）。
        var json: Data
        /// zip の中のノートの id（無ければ ""）。
        var originalID: String = ""
        /// 何を取り込み、何を取り込めなかったか。
        var summary = NoteSummary(title: "")
        /// まだ置き場所に移していない PDF の背景と対応表（置き換える時は、保存の直前に移す）。
        var stagedPDF: URL?
        var stagedPageMap: URL?
    }

    static let documentName = "document.json"

    // MARK: 書き出す

    /// ノートを zip に書き出す。1冊なら今のアプリと同じ形、何冊もならノートごとのフォルダに入れる。
    /// 読めないノートは飛ばす。書いた冊数を返す。progress があれば1冊ごとに進め、止められたら .cancelled。
    @discardableResult
    nonisolated static func export(noteIDs: [String], from locations: Locations, to url: URL, progress: Progress? = nil) throws -> Int {
        let ids = noteIDs.filter { FileManager.default.fileExists(atPath: noteURL($0, in: locations).path) }
        guard !ids.isEmpty else { throw ArchiveError.nothingToExport }
        let writer = try ZipArchive.Writer(url: url)
        var written = 0
        var usedFolders: [String] = []
        for (index, id) in ids.enumerated() {
            if progress?.isCancelled == true {
                try? writer.finish()
                try? FileManager.default.removeItem(at: url)
                throw ArchiveError.cancelled
            }
            try autoreleasepool {
                guard let json = try? Data(contentsOf: noteURL(id, in: locations)),
                      let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return }
                let prefix: String
                if ids.count == 1 {
                    prefix = ""
                } else {
                    var folder = "\(index + 1)-\(safeName(object["title"] as? String ?? ""))"
                    if usedFolders.contains(folder) { folder += "-\(id)" }
                    usedFolders.append(folder)
                    prefix = "notes/\(folder)/"
                }
                try add(noteID: id, json: json, object: object, prefix: prefix, from: locations, to: writer)
                written += 1
            }
            progress?.completedUnitCount = Int64(index + 1)
        }
        try writer.finish()
        guard written > 0 else {
            try? FileManager.default.removeItem(at: url)
            throw ArchiveError.nothingToExport
        }
        return written
    }

    /// 1冊分を入れる。
    nonisolated private static func add(noteID: String, json: Data, object: [String: Any], prefix: String,
                                        from locations: Locations, to writer: ZipArchive.Writer) throws {
        try writer.add(name: prefix + documentName, data: json)
        for key in imageKeys(object).sorted() {
            guard isSafeKey(key), let data = try? Data(contentsOf: locations.images.appendingPathComponent(key)) else { continue }
            try writer.add(name: prefix + "images/\(key).\(imageExtension(data))", data: data)
        }
        for key in textLayoutKeys(object).sorted() {
            guard isSafeKey(key), let data = try? Data(contentsOf: locations.images.appendingPathComponent(key)) else { continue }
            try writer.add(name: prefix + "blobs/\(key)", data: data)
        }
        if let pdf = try? Data(contentsOf: DocumentStore.pdfFile(in: locations.pdf, noteID: noteID), options: .mappedIfSafe) {
            try writer.add(name: prefix + "pdf/background.pdf", data: pdf)
            if let map = try? Data(contentsOf: DocumentStore.pageMapFile(in: locations.pdf, noteID: noteID)) {
                try writer.add(name: prefix + "pdf/pages.json", data: map)
            }
        }
    }

    // MARK: 読み込む
    // 読み込みは RawNoteArchiveImport.swift（zip を調べる・1冊ずつ作る・取り込めなかったものを数える）。

    // MARK: 中身を調べる

    nonisolated static func noteURL(_ id: String, in locations: Locations) -> URL {
        locations.notes.appendingPathComponent("\(id).json")
    }

    /// ページが使う画像のキー（背景・元の背景・貼った画像。同期の HomeSyncKeys.imageKeys と同じ）。
    nonisolated static func imageKeys(_ object: [String: Any]) -> Set<String> {
        var keys: Set<String> = []
        for page in object["pages"] as? [[String: Any]] ?? [] {
            if let img = page["img"] as? String { keys.insert(img) }
            if let original = page["originalImageKey"] as? String { keys.insert(original) }
            for note in page["imageNotes"] as? [[String: Any]] ?? [] {
                if let key = note["imageKey"] as? String { keys.insert(key) }
            }
        }
        keys.remove("")
        return keys
    }

    /// 文字の配置のキー（ページの `tlk`）。
    nonisolated static func textLayoutKeys(_ object: [String: Any]) -> Set<String> {
        var keys: Set<String> = []
        for page in object["pages"] as? [[String: Any]] ?? [] {
            if let key = page["tlk"] as? String { keys.insert(key) }
        }
        keys.remove("")
        return keys
    }

    /// 画像の中身から拡張子を決める（今のアプリと同じく、PNG の印が無ければ jpg）。
    nonisolated static func imageExtension(_ data: Data) -> String {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        return data.count >= 8 && Array(data.prefix(4)) == png ? "png" : "jpg"
    }

    /// フォルダの外を指さないキーか。
    nonisolated static func isSafeKey(_ key: String) -> Bool {
        !key.isEmpty && key != "." && key != ".." && !key.contains("/") && !key.contains("\\") && !key.hasPrefix(".")
    }

    /// zip の中のフォルダ名に使える題名（使えない文字を置き換え、長すぎれば切る）。
    nonisolated static func safeName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let short = String(cleaned.prefix(60))
        return short.isEmpty ? "ノート" : short
    }

    /// 書き出す zip の名前（拡張子なし）。
    nonisolated static func archiveName(titles: [String], date: Date = Date(), calendar: Calendar = .current) -> String {
        if titles.count == 1 { return safeName(titles[0]) }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let stamp = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return "ノート\(titles.count)冊-\(stamp)"
    }
}
