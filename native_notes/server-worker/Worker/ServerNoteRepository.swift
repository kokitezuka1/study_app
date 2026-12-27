import CoreShims

/// 秘書の命令が読み書きするノートの置き場所（家のサーバーの写し）。
///
/// アプリの置き場所（DocumentStoreSecretaryRepository）と違う所:
/// - 書く時に、変えた部品の、変えた項目だけを、元の JSON に当てる。
///   このサーバーの版がアプリより古くて知らない項目があっても、読んで書き直すだけで丸められる値があっても、
///   触っていない線・文字には「変わった」印（版）が付かない。本人の書き込みを、古い形で上書きしないため。
/// - 一覧（探す・一覧）には線を持たない軽い形を使う（全部のノートの線をメモリに載せない）。
@MainActor
final class ServerNoteRepository: SecretaryNoteRepository {
    let directory: URL
    private let files: NoteFileCoordinator
    /// 命令が書いたノート（送ったら空にする）。
    private(set) var edited: [String] = []
    /// 読んだばかりのノート（書いた後も、読み直さずに続けて直せるように）。
    private var recent: [(id: String, stamp: NoteFileCoordinator.FileStamp, document: StudyDocument)] = []
    private var light: [String: (stamp: NoteFileCoordinator.FileStamp, document: StudyDocument)] = [:]
    static let recentLimit = 3
    /// 本人がロックしたノート。無いものとして扱う（読めない・一覧に出ない・書けない）。
    var hidden: Set<String> = []

    init(directory: URL, files: NoteFileCoordinator = .shared) {
        self.directory = directory
        self.files = files
    }

    private func url(_ id: String) -> URL? {
        HomeSyncFiles.isSafeBlobKey(id) ? directory.appendingPathComponent("\(id).json") : nil
    }

    func takeEdited() -> [String] {
        defer { edited = [] }
        return edited
    }

    // MARK: 読む

    /// 線を持たない一覧（題・文字・付箋・画像の枠は入る）。
    func allNotes() -> [StudyDocument] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".json") }
        var seen: Set<String> = []
        for name in names {
            guard !hidden.contains(String(name.dropLast(5))) else { continue }
            let file = directory.appendingPathComponent(name)
            guard let stamp = NoteFileCoordinator.stamp(of: file) else { continue }
            seen.insert(name)
            if light[name]?.stamp == stamp { continue }
            autoreleasepoolIfNeeded {
                guard let data = try? Data(contentsOf: file),
                      var document = try? NoteJSON.decoder().decode(StudyDocument.self, from: data) else { return }
                for i in document.pages.indices { document.pages[i].strokes = [] }
                light[name] = (stamp, document)
            }
        }
        for name in light.keys where !seen.contains(name) { light[name] = nil }
        return light.values.map(\.document).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 隠しているノートのうち、写しがあるものの数。
    var hiddenCount: Int { hidden.filter { id in url(id).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }.count }

    func note(id: String) -> StudyDocument? {
        guard !hidden.contains(id), let url = url(id), let stamp = NoteFileCoordinator.stamp(of: url) else { return nil }
        if let hit = recent.first(where: { $0.id == id && $0.stamp == stamp }) { return hit.document }
        guard let document = try? files.readDocument(url) else { return nil }
        remember(id, stamp, document)
        return document
    }

    private func remember(_ id: String, _ stamp: NoteFileCoordinator.FileStamp, _ document: StudyDocument) {
        recent.removeAll { $0.id == id }
        recent.append((id, stamp, document))
        if recent.count > Self.recentLimit { recent.removeFirst() }
    }

    // MARK: 書く

    func save(_ document: StudyDocument) throws {
        guard !hidden.contains(document.id), let url = url(document.id) else { throw SecretaryActionError("ノートの id が使えません") }
        try files.withLock(url) {
            let next: JSONObject
            if let original = files.readJSON(url) {
                // 読んでから書くまでに同期が書いていることは無い（命令と受信は、同じ列で1つずつ動く）が、念のため今の中身から作る。
                guard let before = note(id: document.id) else { throw SecretaryActionError("ノートを読めないので書きませんでした") }
                next = try Self.patch(original, before: before, after: document)
            } else {
                next = try Self.json(document)
            }
            try SyncJSON.encode(next).write(to: url, options: .atomic)
            files.didWrite(url, json: next)
            if let stamp = NoteFileCoordinator.stamp(of: url) { remember(document.id, stamp, document) }
        }
        if !edited.contains(document.id) { edited.append(document.id) }
    }

    nonisolated static func json<T: Encodable>(_ value: T) throws -> JSONObject {
        guard let object = SyncJSON.decodeObject(try NoteJSON.encoder().encode(value)) else {
            throw SecretaryActionError("ノートを書く形にできませんでした")
        }
        return object
    }

    /// original（元の JSON）に、before → after で変わった所だけを当てる。
    nonisolated static func patch(_ original: JSONObject, before: StudyDocument, after: StudyDocument) throws -> JSONObject {
        var b = before, a = after
        b.pages = []
        a.pages = []
        var out = fields(original, try json(b), try json(a), skip: ["pages"])

        var rawPages: [String: JSONObject] = [:]
        for page in SyncJSON.maps(original["pages"]) { rawPages[DocCRDT.idKey(page)] = page }
        let oldPages = Dictionary(before.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        out["pages"] = SyncJSON.list(try after.pages.map { page in
            guard let raw = rawPages[page.id], let old = oldPages[page.id] else { return try json(page) }
            return page == old ? raw : try patchPage(raw, before: old, after: page)
        })
        return out
    }

    private nonisolated static func patchPage(_ raw: JSONObject, before: StudyPage, after: StudyPage) throws -> JSONObject {
        var b = before, a = after
        b.strokes = []; b.imageNotes = []; b.stickers = []; b.textNotes = []
        a.strokes = []; a.imageNotes = []; a.stickers = []; a.textNotes = []
        let lists: Set<String> = ["strokes", "imageNotes", "stickers", "textNotes"]
        var out = fields(raw, try json(b), try json(a), skip: lists)
        func list<T: Encodable & Equatable & Identifiable>(_ key: String, _ old: [T], _ new: [T]) throws where T.ID == String {
            // 触っていない一覧は、無ければ無いまま・あればそのまま。
            if old == new { return }
            var rawByID: [String: JSONObject] = [:]
            for e in SyncJSON.maps(raw[key]) { rawByID[DocCRDT.idKey(e)] = e }
            let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            out[key] = SyncJSON.list(try new.map { item in
                guard let rawItem = rawByID[item.id], let oldItem = oldByID[item.id] else { return try json(item) }
                return item == oldItem ? rawItem : fields(rawItem, try json(oldItem), try json(item), skip: [])
            })
        }
        try list("strokes", before.strokes, after.strokes)
        try list("imageNotes", before.imageNotes, after.imageNotes)
        try list("stickers", before.stickers, after.stickers)
        try list("textNotes", before.textNotes, after.textNotes)
        return out
    }

    /// 項目ごとに、before と after が同じなら元の値のまま、違えば after の値にする。
    private nonisolated static func fields(_ raw: JSONObject, _ before: JSONObject, _ after: JSONObject, skip: Set<String>) -> JSONObject {
        var out = raw
        for key in Set(before.keys).union(after.keys) where !skip.contains(key) && before[key] != after[key] {
            out[key] = after[key]
        }
        return out
    }
}

/// Linux には autoreleasepool が無い（要らない）。
private func autoreleasepoolIfNeeded(_ body: () -> Void) { body() }
