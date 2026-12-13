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
/// 読み込むと、ノートの id・画像のキーはすべて新しくする（同じ zip を何度読んでも、今のノートを上書きしない）。
/// ゴミ箱の印は外す。フォルダ（group）・お気に入り・教科はそのまま。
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

    /// zip を読み、画像・PDF を置き場へ写し、保存する JSON を作る（ノートの JSON の保存は呼ぶ側）。
    /// 重いので裏で呼ぶ。
    nonisolated static func prepareImport(entries: [ZipArchive.Entry], into locations: Locations) throws -> [ImportedNote] {
        var byName: [String: Data] = [:]
        for entry in entries where !entry.name.hasPrefix("__MACOSX/") {
            byName[entry.name] = entry.data
        }
        // document.json のある場所ごとに1冊。
        let prefixes = byName.keys
            .filter { $0 == documentName || $0.hasSuffix("/" + documentName) }
            .map { String($0.dropLast(documentName.count)) }
            .sorted()
        guard !prefixes.isEmpty else { throw ArchiveError.noDocument }
        var notes: [ImportedNote] = []
        for prefix in prefixes {
            if let note = try? importNote(prefix: prefix, files: byName, into: locations) {
                notes.append(note)
            }
        }
        guard !notes.isEmpty else { throw ArchiveError.unreadableDocument }
        return notes
    }

    nonisolated static func prepareImport(url: URL, into locations: Locations) throws -> [ImportedNote] {
        try prepareImport(entries: ZipArchive.read(url: url), into: locations)
    }

    /// 1冊を読む。
    nonisolated private static func importNote(prefix: String, files: [String: Data], into locations: Locations) throws -> ImportedNote {
        guard let json = files[prefix + documentName],
              var object = (try JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            throw ArchiveError.unreadableDocument
        }
        let fileManager = FileManager.default
        // 画像: images/<古いキー>.<拡張子> → 新しいキー（拡張子つき）。
        var keyMap: [String: String] = [:]
        let imagePrefix = prefix + "images/"
        for (name, data) in files where name.hasPrefix(imagePrefix) {
            let file = String(name.dropFirst(imagePrefix.count))
            guard !file.isEmpty, !file.contains("/") else { continue }
            let oldKey: String
            let ext: String
            if let dot = file.lastIndex(of: "."), dot != file.startIndex {
                oldKey = String(file[..<dot])
                ext = String(file[file.index(after: dot)...]).lowercased()
            } else {
                oldKey = file
                ext = imageExtension(data)
            }
            let newKey = NoteID.make() + "." + (ext.isEmpty ? imageExtension(data) : ext)
            try data.write(to: locations.images.appendingPathComponent(newKey), options: .atomic)
            keyMap[oldKey] = newKey
        }

        let newID = NoteID.make()
        object["id"] = newID
        object.removeValue(forKey: StudyDocument.trashedKey)
        if var pages = object["pages"] as? [[String: Any]] {
            for index in pages.indices {
                var page = pages[index]
                let oldImage = page["img"] as? String ?? ""
                if let mapped = keyMap[oldImage] { page["img"] = mapped }
                if let original = page["originalImageKey"] as? String, let mapped = keyMap[original] {
                    page["originalImageKey"] = mapped
                }
                if var notes = page["imageNotes"] as? [[String: Any]] {
                    for n in notes.indices {
                        if let key = notes[n]["imageKey"] as? String, let mapped = keyMap[key] { notes[n]["imageKey"] = mapped }
                    }
                    page["imageNotes"] = notes
                }
                // 文字の配置: 入っていれば新しいキーで置き、無ければ印を外す（後で作り直される）。
                if let layout = page["tlk"] as? String {
                    if isSafeKey(layout), let data = files[prefix + "blobs/" + layout] {
                        let newLayout: String
                        if let mapped = keyMap[oldImage], layout == "txl-" + oldImage {
                            newLayout = "txl-" + mapped
                        } else {
                            newLayout = "txl-" + NoteID.make()
                        }
                        try data.write(to: locations.images.appendingPathComponent(newLayout), options: .atomic)
                        page["tlk"] = newLayout
                    } else {
                        page.removeValue(forKey: "tlk")
                    }
                }
                pages[index] = page
            }
            object["pages"] = pages
        }

        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let bundle = try FlutterNoteImporter.read(data)

        // PDF の背景（ページの id は変えないので、ページ対応はそのまま使える）。
        if let pdf = files[prefix + "pdf/background.pdf"] {
            try? fileManager.createDirectory(at: locations.pdf, withIntermediateDirectories: true)
            try pdf.write(to: DocumentStore.pdfFile(in: locations.pdf, noteID: newID), options: .atomic)
            if let map = files[prefix + "pdf/pages.json"] {
                try map.write(to: DocumentStore.pageMapFile(in: locations.pdf, noteID: newID), options: .atomic)
            }
        }
        return ImportedNote(document: bundle.document, json: data)
    }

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
