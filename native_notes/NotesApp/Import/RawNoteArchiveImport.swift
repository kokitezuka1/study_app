import Foundation

// 元データの zip の読み込み（今のアプリ RawExportService の zip と、このアプリの書き出し）。
// 形は docs/OLD-ZIP-FORMAT.md。
//
// 流れ（UI は NoteArchiveImportFlow.swift）:
// 1. `inspect` … document.json だけを読んで、何冊・どの id・何ページかを調べる（画像はまだほどかない）。
// 2. 呼ぶ側が、id が今のノートと重なるかを見て、冊ごとに保存する id（`Placement`）を決める。
// 3. `build` … 1冊ずつ、画像・PDF を置き場へ写し、保存する JSON を作る。壊れた線・付箋などは、
//    その1つだけを外して残りを取り込み、外したものはページの `importSkipped` にそのまま残す（消さない）。
//    1冊が読めなくても、ほかの冊は取り込む。
//
// zip の中の名前は、ファイルの場所には使わない（画像は新しいキー、PDF は決まった名前で書く）。
// 危ない名前（`..` など）は ZipArchive.Reader が入口で外す。
extension RawNoteArchive {
    /// 取り込んだ時に、元の zip のノートの id を書いておく欄（同じ zip をもう一度読んだ時に「同じノート」と分かるように）。
    static let importedFromKey = "importedFrom"
    /// 取り込めなかった部品・ページを、元の形のまま残しておく欄。
    static let skippedKey = "importSkipped"

    /// zip の中身（本物の zip か、テスト用の名前 → 中身）。
    enum Source: Sendable {
        case zip(ZipArchive.Reader)
        case files([String: Data])

        /// 読める中身の名前（危ない名前・`__MACOSX/` を除く）。
        var names: [String] {
            switch self {
            case .zip(let reader):
                return reader.items.map(\.name)
            case .files(let files):
                return files.keys.filter { ZipArchive.isSafeEntryName($0) && !$0.hasPrefix("__MACOSX/") }.sorted()
            }
        }

        /// 危ない名前で読み飛ばしたもの。
        var skippedNames: [String] {
            switch self {
            case .zip(let reader):
                return reader.skippedNames
            case .files(let files):
                return files.keys.filter { !ZipArchive.isSafeEntryName($0) }.sorted()
            }
        }

        /// 中身（無ければ nil。壊れていれば throw）。
        func data(named name: String) throws -> Data? {
            switch self {
            case .zip(let reader):
                return try reader.data(named: name)
            case .files(let files):
                guard ZipArchive.isSafeEntryName(name), !name.hasPrefix("__MACOSX/") else { return nil }
                return files[name]
            }
        }
    }

    /// zip の中の1冊（中身を写す前に調べたもの）。
    struct Candidate: Equatable, Sendable {
        /// zip の中の場所（"" か "notes/1-英語/"）。
        var prefix: String
        /// zip のノートの id（無ければ ""）。
        var originalID: String
        var title: String
        var pageCount: Int
        /// 同期の版（v・mv など）を持つ（このアプリや同期したノートの書き出し）。
        var hasSyncVersions: Bool
    }

    /// zip を調べた結果。
    struct Inspection: Sendable {
        var candidates: [Candidate]
        /// 読めなかったノート（人に見せる名前）。
        var unreadable: [String]
        /// 危ない名前で読み飛ばした中身。
        var skippedNames: [String]
    }

    /// 1冊をどの id で保存するか。
    struct Placement: Equatable, Sendable {
        var prefix: String
        var targetID: String
    }

    /// 1冊で何を取り込み、何を取り込めなかったか。
    struct NoteSummary: Equatable, Sendable {
        var title: String
        var pages = 0
        var strokes = 0
        var stickers = 0
        var textNotes = 0
        var imageNotes = 0
        var questions = 0
        /// 取り込めなかったもの・直したもの（人に見せる文）。
        var problems: [String] = []
    }

    /// 部品の一覧の欄と、人に見せる名前。
    private static let elementKinds: [(key: String, label: String)] = [
        ("strokes", "線"),
        ("stickers", "付箋"),
        ("textNotes", "テキスト"),
        ("imageNotes", "貼った画像"),
        ("questions", "質問の印"),
    ]

    // MARK: 調べる

    /// zip の中のノートを調べる（document.json だけを読む）。ノートが1つも無ければ .noDocument、
    /// どれも読めなければ .unreadableDocument。
    nonisolated static func inspect(_ source: Source) throws -> Inspection {
        let prefixes = source.names
            .filter { $0 == documentName || $0.hasSuffix("/" + documentName) }
            .map { String($0.dropLast(documentName.count)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !prefixes.isEmpty else { throw ArchiveError.noDocument }
        var candidates: [Candidate] = []
        var unreadable: [String] = []
        for prefix in prefixes {
            guard let data = try? source.data(named: prefix + documentName),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                unreadable.append(fallbackTitle(prefix))
                continue
            }
            let title = (object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle(prefix)
            candidates.append(Candidate(
                prefix: prefix,
                originalID: object["id"] as? String ?? "",
                title: title,
                pageCount: (object["pages"] as? [Any])?.count ?? 0,
                hasSyncVersions: hasSyncVersions(object)
            ))
        }
        if candidates.isEmpty { throw ArchiveError.unreadableDocument }
        return Inspection(candidates: candidates, unreadable: unreadable, skippedNames: source.skippedNames)
    }

    /// 同期の版を持つノートか（このアプリの保存の形・同期で来たノート）。今のアプリの書き出しは持たない。
    nonisolated static func hasSyncVersions(_ object: [String: Any]) -> Bool {
        if object["mv"] is [String: Any] || object["pagesGone"] is [String: Any] { return true }
        for page in object["pages"] as? [[String: Any]] ?? [] {
            if page["v"] != nil { return true }
            for kind in elementKinds {
                for item in page[kind.key] as? [[String: Any]] ?? [] where item["v"] != nil { return true }
            }
        }
        return false
    }

    /// zip の中の場所から作る、仮の題名（"notes/2-数学/" → "2-数学"、いちばん上は「読み込んだノート」）。
    nonisolated static func fallbackTitle(_ prefix: String) -> String {
        let parts = prefix.split(separator: "/")
        return parts.last.map(String.init) ?? "読み込んだノート"
    }

    // MARK: 全部を新しいノートにする（テスト・前からの呼び方）

    /// zip を読み、画像・PDF を置き場へ写し、保存する JSON を作る（ノートの JSON の保存は呼ぶ側）。
    /// ノートの id はすべて新しくする。重いので裏で呼ぶ。
    nonisolated static func prepareImport(entries: [ZipArchive.Entry], into locations: Locations) throws -> [ImportedNote] {
        var files: [String: Data] = [:]
        for entry in entries where files[entry.name] == nil {
            files[entry.name] = entry.data
        }
        return try importAllAsNew(.files(files), into: locations)
    }

    nonisolated static func prepareImport(url: URL, into locations: Locations) throws -> [ImportedNote] {
        try importAllAsNew(.zip(ZipArchive.Reader(url: url)), into: locations)
    }

    nonisolated private static func importAllAsNew(_ source: Source, into locations: Locations) throws -> [ImportedNote] {
        let inspection = try inspect(source)
        var notes: [ImportedNote] = []
        for candidate in inspection.candidates {
            let placement = Placement(prefix: candidate.prefix, targetID: NoteID.make())
            if let note = try? build(from: source, placement: placement, into: locations, stagePDF: false) {
                notes.append(note)
            }
        }
        guard !notes.isEmpty else { throw ArchiveError.unreadableDocument }
        return notes
    }

    // MARK: 1冊を作る

    /// 1冊を、決めた id で作る。画像は新しいキーで置き場へ写し、PDF の背景は `stagePDF` なら仮の名前で置く
    /// （置き換えの時、保存の直前に `commitStaged` で移す）。失敗したら、写した画像を消して throw。
    nonisolated static func build(from source: Source, placement: Placement, into locations: Locations,
                                  stagePDF: Bool, now: Date = Date()) throws -> ImportedNote {
        let prefix = placement.prefix
        guard let json = try? source.data(named: prefix + documentName),
              var object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            throw ArchiveError.unreadableDocument
        }
        let originalID = object["id"] as? String ?? ""
        var written: [URL] = []
        do {
            var report = Report()
            let keyMap = try copyImages(object, from: source, prefix: prefix, into: locations, written: &written, report: &report)

            // ノートの欄を直す（型が違う欄は外す。題名・日付が無ければ作る）。
            object["id"] = placement.targetID
            object.removeValue(forKey: StudyDocument.trashedKey)
            if !originalID.isEmpty, originalID != placement.targetID {
                object[importedFromKey] = originalID
            }
            if (object["title"] as? String)?.isEmpty ?? true {
                object["title"] = fallbackTitle(prefix)
            }
            for key in ["created", "updated"] {
                if (object[key] as? String).flatMap(NoteJSON.parseDate) == nil {
                    object[key] = NoteJSON.formatUTC(now)
                }
            }
            for key in ["subject", "group"] where object[key] != nil && !(object[key] is String) {
                object.removeValue(forKey: key)
            }
            if object["sync"] != nil, !isBool(object["sync"]) {
                object.removeValue(forKey: "sync")
            }

            // ページ。
            var pages: [[String: Any]] = []
            var droppedPages: [[String: Any]] = []
            var usedPageIDs: Set<String> = []
            for (index, raw) in (object["pages"] as? [Any] ?? []).enumerated() {
                guard var page = raw as? [String: Any] else {
                    report.droppedPages += 1
                    if JSONSerialization.isValidJSONObject([raw]) { droppedPages.append(skippedPageEntry(index, raw)) }
                    continue
                }
                repairPageFields(&page, usedIDs: &usedPageIDs, keyMap: keyMap, report: &report)
                try copyTextLayout(&page, from: source, prefix: prefix, keyMap: keyMap, into: locations, written: &written)
                if !decodes(page, as: StudyPage.self) {
                    dropBrokenElements(&page, report: &report)
                }
                if decodes(page, as: StudyPage.self) {
                    pages.append(page)
                } else {
                    report.droppedPages += 1
                    if let id = page["id"] as? String { usedPageIDs.remove(id) }
                    droppedPages.append(skippedPageEntry(index, raw))
                }
            }
            if pages.isEmpty {
                pages = [blankPageObject()]
                report.addedBlankPage = true
            }
            object["pages"] = pages
            if !droppedPages.isEmpty {
                var skipped = object[skippedKey] as? [Any] ?? []
                skipped.append(contentsOf: droppedPages as [Any])
                object[skippedKey] = skipped
            }

            guard JSONSerialization.isValidJSONObject(object) else { throw ArchiveError.unreadableDocument }
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            let bundle: FlutterNoteBundle
            do {
                bundle = try FlutterNoteImporter.read(data)
            } catch {
                throw ArchiveError.unreadableDocument
            }

            // PDF の背景（ページの id はそのままなので、ページ対応はそのまま使える）。
            var stagedPDF: URL?
            var stagedPageMap: URL?
            do {
                if let pdf = try source.data(named: prefix + "pdf/background.pdf") {
                    try? FileManager.default.createDirectory(at: locations.pdf, withIntermediateDirectories: true)
                    let stamp = UUID().uuidString
                    let pdfURL = stagePDF
                        ? locations.pdf.appendingPathComponent("\(placement.targetID).importing-\(stamp).pdf")
                        : DocumentStore.pdfFile(in: locations.pdf, noteID: placement.targetID)
                    try pdf.write(to: pdfURL, options: .atomic)
                    written.append(pdfURL)
                    if stagePDF { stagedPDF = pdfURL }
                    if let map = try source.data(named: prefix + "pdf/pages.json"),
                       (try? JSONSerialization.jsonObject(with: map)) is [String: Any] {
                        let mapURL = stagePDF
                            ? locations.pdf.appendingPathComponent("\(placement.targetID).importing-\(stamp).pages.json")
                            : DocumentStore.pageMapFile(in: locations.pdf, noteID: placement.targetID)
                        try map.write(to: mapURL, options: .atomic)
                        written.append(mapURL)
                        if stagePDF { stagedPageMap = mapURL }
                    }
                }
            } catch is ZipArchive.ZipError {
                // PDF が壊れていても、ノートは取り込む（背景が出ないだけ）。
                report.brokenPDF = true
            }

            var summary = NoteSummary(title: bundle.document.title)
            summary.pages = bundle.document.pages.count
            for page in bundle.document.pages {
                summary.strokes += page.strokes.count
                summary.stickers += page.stickers.count
                summary.textNotes += page.textNotes.count
                summary.imageNotes += page.imageNotes.count
                if case .array(let items)? = page.extra["questions"] { summary.questions += items.count }
            }
            summary.problems = report.messages()
            return ImportedNote(document: bundle.document, json: data, originalID: originalID, summary: summary,
                                stagedPDF: stagedPDF, stagedPageMap: stagedPageMap)
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    /// 仮の名前で置いた PDF の背景を、そのノートの場所へ移す（前の PDF・対応表は消す）。保存の直前に呼ぶ。
    nonisolated static func commitStaged(_ note: ImportedNote, into locations: Locations) throws {
        let fileManager = FileManager.default
        let pdfURL = DocumentStore.pdfFile(in: locations.pdf, noteID: note.document.id)
        let mapURL = DocumentStore.pageMapFile(in: locations.pdf, noteID: note.document.id)
        try? fileManager.removeItem(at: pdfURL)
        try? fileManager.removeItem(at: mapURL)
        if let staged = note.stagedPDF {
            try fileManager.moveItem(at: staged, to: pdfURL)
        }
        if let staged = note.stagedPageMap {
            try fileManager.moveItem(at: staged, to: mapURL)
        }
    }

    /// 保存しなかった時に、仮の PDF を消す。
    nonisolated static func discardStaged(_ note: ImportedNote) {
        for url in [note.stagedPDF, note.stagedPageMap].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: 部品

    /// 取り込めなかったものの数え。
    private struct Report {
        var missingImages = 0
        var brokenImages = 0
        var droppedPages = 0
        var repairedPages = 0
        var addedBlankPage = false
        var brokenPDF = false
        var droppedElements: [String: Int] = [:]

        func messages() -> [String] {
            var lines: [String] = []
            if droppedPages > 0 { lines.append("読めないページ \(droppedPages)枚を外しました") }
            if addedBlankPage { lines.append("ページが無かったので、白紙を1枚入れました") }
            for kind in RawNoteArchive.elementKinds {
                if let count = droppedElements[kind.key], count > 0 {
                    lines.append("壊れた\(kind.label) \(count)個を外しました")
                }
            }
            if missingImages > 0 { lines.append("zip に無い画像 \(missingImages)枚は空けました") }
            if brokenImages > 0 { lines.append("壊れた画像 \(brokenImages)枚を読めませんでした") }
            if repairedPages > 0 { lines.append("大きさや id が無いページ \(repairedPages)枚を直しました") }
            if brokenPDF { lines.append("PDF の背景が壊れていて読めませんでした") }
            return lines
        }
    }

    /// ページが使う画像を、新しいキーで置き場へ写す。戻り値は「zip のキー → 新しいキー」。
    nonisolated private static func copyImages(_ object: [String: Any], from source: Source, prefix: String,
                                               into locations: Locations, written: inout [URL], report: inout Report) throws -> [String: String] {
        let referenced = imageKeys(object)
        var keyMap: [String: String] = [:]
        let imagePrefix = prefix + "images/"
        for name in source.names where name.hasPrefix(imagePrefix) {
            let file = String(name.dropFirst(imagePrefix.count))
            guard !file.isEmpty, !file.contains("/") else { continue }
            var oldKey = file
            var ext = ""
            if let dot = file.lastIndex(of: "."), dot != file.startIndex {
                oldKey = String(file[..<dot])
                ext = String(file[file.index(after: dot)...]).lowercased()
            }
            // 拡張子を外した名前が使われていなければ、名前そのものをキーとみる。
            if !referenced.contains(oldKey), referenced.contains(file) { oldKey = file }
            // ページが使っていない画像は入れない（置き場にごみを残さない）。
            guard referenced.contains(oldKey), keyMap[oldKey] == nil else { continue }
            let data: Data
            do {
                guard let read = try source.data(named: name) else { continue }
                data = read
            } catch {
                report.brokenImages += 1
                continue
            }
            let safeExt = (1...5).contains(ext.count) && ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
                ? ext : imageExtension(data)
            let newKey = newImageKey(ext: safeExt, in: locations.images)
            let url = locations.images.appendingPathComponent(newKey)
            try data.write(to: url, options: .atomic)
            written.append(url)
            keyMap[oldKey] = newKey
        }
        return keyMap
    }

    /// 置き場でまだ使われていない、新しい画像のキー。
    nonisolated private static func newImageKey(ext: String, in directory: URL) -> String {
        var key = NoteID.make() + "." + ext
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(key).path) {
            key = NoteID.make() + "." + ext
        }
        return key
    }

    /// ページの欄を直し、画像のキーを付け替える。
    nonisolated private static func repairPageFields(_ page: inout [String: Any], usedIDs: inout Set<String>,
                                                     keyMap: [String: String], report: inout Report) {
        var repaired = false
        // id（無い・重なる時は新しく）。
        if let id = page["id"] as? String, !id.isEmpty, !usedIDs.contains(id) {
            usedIDs.insert(id)
        } else {
            let id = NoteID.make()
            page["id"] = id
            usedIDs.insert(id)
            repaired = true
        }
        // 大きさ（無い・0 以下なら A4 縦）。
        for (key, fallback) in [("w", StudyPage.blankWidth), ("h", StudyPage.blankHeight)] {
            if let value = (page[key] as? NSNumber)?.doubleValue, value.isFinite, value > 0, !isBool(page[key]) { continue }
            page[key] = fallback
            repaired = true
        }
        if repaired { report.repairedPages += 1 }

        // 背景・元の背景。
        let image = page["img"] as? String ?? ""
        if image.isEmpty {
            page["img"] = ""
        } else if let mapped = keyMap[image] {
            page["img"] = mapped
        } else {
            page["img"] = ""
            report.missingImages += 1
        }
        if let original = page["originalImageKey"] as? String, let mapped = keyMap[original] {
            page["originalImageKey"] = mapped
        } else {
            page.removeValue(forKey: "originalImageKey")
        }
        // 文字集めの記録（rd）の画像も付け替える（合わなければ読み直されるだけ）。
        if var mark = page["rd"] as? [String: Any] {
            for key in ["img", "pk"] {
                if let old = mark[key] as? String, let mapped = keyMap[old] { mark[key] = mapped }
            }
            page["rd"] = mark
        }

        // 部品の一覧が配列でなければ、外して残す。
        var skipped = page[skippedKey] as? [Any] ?? []
        for kind in elementKinds {
            guard let value = page[kind.key], !(value is [Any]) else { continue }
            page.removeValue(forKey: kind.key)
            if JSONSerialization.isValidJSONObject([value]) { skipped.append(skipEntry(kind.key, value)) }
            report.droppedElements[kind.key, default: 0] += 1
        }
        // 貼った画像: zip に画像が無いものは外して残す（ほかのノートの画像を指さないように）。
        if let notes = page["imageNotes"] as? [Any] {
            var kept: [Any] = []
            for item in notes {
                if var note = item as? [String: Any], let key = note["imageKey"] as? String, let mapped = keyMap[key] {
                    note["imageKey"] = mapped
                    kept.append(note)
                } else if let note = item as? [String: Any], note["imageKey"] is String {
                    report.missingImages += 1
                    skipped.append(skipEntry("imageNotes", note))
                } else {
                    kept.append(item)
                }
            }
            page["imageNotes"] = kept
        }
        if !skipped.isEmpty { page[skippedKey] = skipped }
    }

    /// 文字の配置（tlk）: zip に入っていれば新しいキーで置き、無ければ印を外す（後で作り直される）。
    nonisolated private static func copyTextLayout(_ page: inout [String: Any], from source: Source, prefix: String,
                                                   keyMap: [String: String], into locations: Locations,
                                                   written: inout [URL]) throws {
        guard let layout = page["tlk"] as? String else {
            page.removeValue(forKey: "tlk")
            return
        }
        guard isSafeKey(layout), let data = try? source.data(named: prefix + "blobs/" + layout) else {
            page.removeValue(forKey: "tlk")
            return
        }
        let image = page["img"] as? String ?? ""
        // 背景を付け替えたなら、配置のキーも「txl-<新しい背景のキー>」に合わせる（今の背景のものと分かるように）。
        let newLayout: String
        if let old = keyMap.first(where: { $0.value == image })?.key, layout == "txl-" + old {
            newLayout = "txl-" + image
        } else {
            newLayout = "txl-" + NoteID.make()
        }
        let url = locations.images.appendingPathComponent(newLayout)
        try data.write(to: url, options: .atomic)
        written.append(url)
        page["tlk"] = newLayout
    }

    /// ページを読めない時、読めない部品だけを外して `importSkipped` に残す。
    nonisolated private static func dropBrokenElements(_ page: inout [String: Any], report: inout Report) {
        var skipped = page[skippedKey] as? [Any] ?? []
        for kind in elementKinds {
            guard let items = page[kind.key] as? [Any] else { continue }
            var kept: [Any] = []
            for item in items {
                if let element = item as? [String: Any], elementDecodes(element, key: kind.key) {
                    kept.append(element)
                } else {
                    report.droppedElements[kind.key, default: 0] += 1
                    if JSONSerialization.isValidJSONObject([item]) { skipped.append(skipEntry(kind.key, item)) }
                }
            }
            page[kind.key] = kept
        }
        if !skipped.isEmpty { page[skippedKey] = skipped }
    }

    /// 外した部品の記録（どの欄の、元の形のままの値）。
    nonisolated private static func skipEntry(_ key: String, _ item: Any) -> [String: Any] {
        var entry: [String: Any] = [:]
        entry["key"] = key
        entry["item"] = item
        return entry
    }

    /// 外したページの記録（何枚目の、元の形のままの値）。
    nonisolated private static func skippedPageEntry(_ index: Int, _ item: Any) -> [String: Any] {
        var entry: [String: Any] = [:]
        entry["page"] = index
        entry["item"] = item
        return entry
    }

    /// 1つの部品が、このアプリのモデルで読めるか。
    nonisolated private static func elementDecodes(_ element: [String: Any], key: String) -> Bool {
        switch key {
        case "strokes": return decodes(element, as: Stroke.self)
        case "stickers": return decodes(element, as: MarkerSticker.self)
        case "textNotes": return decodes(element, as: TextNote.self)
        case "imageNotes": return decodes(element, as: ImageNote.self)
        default: return true
        }
    }

    /// JSON のオブジェクトが、その型で読めるか。
    nonisolated private static func decodes<T: Decodable>(_ object: [String: Any], as type: T.Type) -> Bool {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return (try? NoteJSON.decoder().decode(type, from: data)) != nil
    }

    /// JSON の true/false か（NSNumber の数と分ける）。
    nonisolated private static func isBool(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// 白紙のページ（今のアプリの形）。
    nonisolated private static func blankPageObject() -> [String: Any] {
        [
            "id": NoteID.make(),
            "img": "",
            "w": StudyPage.blankWidth,
            "h": StudyPage.blankHeight,
            "strokes": [Any](),
            "stickers": [Any](),
            "textNotes": [Any](),
            "imageNotes": [Any](),
        ]
    }
}
