import Foundation

/// 保存した履歴バージョン1件の軽い記録（本体の JSON は別のファイル）。
/// 今のアプリ（`lib/data/version_history.dart` の `NoteVersion`）と同じ項目・同じキー（id・at・label・pages・imgs）。
struct NoteVersion: Equatable, Identifiable, Sendable {
    /// 保存した時刻のマイクロ秒（今のアプリと同じ作り方）。
    var id: String
    var noteID: String
    var savedAt: Date
    /// 「手動で保存」「自動保存」「復元前」など。
    var label: String
    var pageCount: Int
    /// このバージョンが使っているページ画像・貼った画像のキー。
    var imageKeys: [String]
}

/// 履歴バージョンの名前（今のアプリと同じ文字）。
enum NoteVersionLabel {
    static let manual = "手動で保存"
    static let automatic = "自動保存"
    static let beforeRestore = "復元前"
    /// 秘書（Duet）が中身を変える直前。
    static let beforeSecretary = "Duetが変える前"
}

enum NoteHistoryError: Error, Equatable {
    case invalidNoteID(String)
    case versionNotFound(String)
}

/// ノートの履歴バージョンを端末に保存する（同期はしない。今のアプリと同じ）。
///
/// 置き場所: `<directory>/<ノートの id>/<バージョンの id>.json`（ノート全体の JSON。ノートの保存と同じ形）と
/// `<バージョンの id>.meta.json`（軽い記録 {id, at, label, pages, imgs}）。一覧は軽い記録だけを読む。
/// 本体を先に書き、記録を後に書く（記録があるものだけがバージョン）。
///
/// 決まりは今のアプリと同じ:
/// - 1冊につき最大 20 件。超えたら古いもの（at の小さいもの）から消す。
/// - 自動保存は、最後の保存から1日以上たっていれば1つ（`autoSaveIfStale`）。
/// - 復元するときは、先に今の状態を「復元前」として保存する（`restore`）。
///
/// 中の関数はどれも同期でファイルを読み書きする（裏のキューから呼ぶ）。画面からは `...InBackground` を使う。
final class NoteHistoryStore: @unchecked Sendable {
    static let maxVersions = 20
    /// 自動保存の間隔（1日）。
    static let autoSaveInterval: TimeInterval = 24 * 60 * 60
    /// 「Duetが変える前」の間隔と、残す数（自動・手動の版を押し出さないように、別に数える）。
    static let beforeSecretaryInterval: TimeInterval = 10 * 60
    static let maxBeforeSecretary = 6

    let directory: URL
    /// ノートの保存先（Documents/notes）。あれば、保存する前にディスクの版から「モデルに無い項目」を付け直す。
    private let notesDirectory: URL?
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "notes.history", qos: .utility)
    private let lock = NSLock()

    init(directory: URL, notesDirectory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.notesDirectory = notesDirectory
        self.now = now
    }

    // MARK: 一覧

    /// このノートのバージョン（新しい順）。記録か本体が読めないものは飛ばす。
    func list(noteID: String) -> [NoteVersion] {
        lock.lock()
        defer { lock.unlock() }
        return unlockedList(noteID: noteID)
    }

    /// 最後の保存の時刻（無ければ nil）。本体は読まない。
    func lastSavedAt(noteID: String) -> Date? {
        list(noteID: noteID).first?.savedAt
    }

    /// どれかのバージョンが使っている画像か（ページを消しても画像を残すかどうかに使う）。
    func usesImage(noteID: String, key: String) -> Bool {
        list(noteID: noteID).contains { $0.imageKeys.contains(key) }
    }

    // MARK: 保存

    /// ノート全体を1つのバージョンとして保存し、最大数を超えた古いものを消す。
    @discardableResult
    func save(_ document: StudyDocument, label: String) throws -> NoteVersion {
        lock.lock()
        defer { lock.unlock() }
        return try unlockedSave(document, label: label)
    }

    /// 最後の保存から1日以上たっていれば（または1つも無ければ）、「自動保存」を1つ保存する。保存しなければ nil。
    @discardableResult
    func autoSaveIfStale(_ document: StudyDocument) throws -> NoteVersion? {
        lock.lock()
        defer { lock.unlock() }
        if let last = unlockedList(noteID: document.id).first?.savedAt,
           now().timeIntervalSince(last) < Self.autoSaveInterval {
            return nil
        }
        return try unlockedSave(document, label: NoteVersionLabel.automatic)
    }

    /// 秘書の命令が中身を変える直前の版を残す。続けて何度も変える時は、`beforeSecretaryInterval` に1つ。
    @discardableResult
    func saveBeforeSecretary(_ document: StudyDocument) throws -> NoteVersion? {
        lock.lock()
        defer { lock.unlock() }
        if let last = unlockedList(noteID: document.id).first(where: { $0.label == NoteVersionLabel.beforeSecretary })?.savedAt,
           now().timeIntervalSince(last) < Self.beforeSecretaryInterval {
            return nil
        }
        // ディスクから読んだ版なので、モデルに無い項目は付け直さない（もう変えたあとの版から付けてしまわないように）。
        return try unlockedSave(document, label: NoteVersionLabel.beforeSecretary, carrying: false)
    }

    func saveBeforeSecretaryInBackground(_ document: StudyDocument) {
        queue.async { [self] in _ = try? saveBeforeSecretary(document) }
    }

    // MARK: 読む・戻す・消す

    /// バージョンのノート全体を読む。
    func load(_ version: NoteVersion) throws -> StudyDocument {
        let url = try bodyURL(noteID: version.noteID, versionID: version.id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NoteHistoryError.versionNotFound(version.id)
        }
        return try NoteJSON.decoder().decode(StudyDocument.self, from: Data(contentsOf: url))
    }

    /// `version` の状態に戻したノートを返す。先に `current`（今の状態）を「復元前」として保存する。
    /// ノートの id・作った日・グループ・同期の設定は今のまま（今のアプリの `_replaceContent` と同じく中身だけ入れ替える）。
    /// 返したノートを書くのは呼ぶ側（編集画面なら、ページを入れ替えて保存を予定する）。
    func restore(_ version: NoteVersion, current: StudyDocument) throws -> StudyDocument {
        lock.lock()
        defer { lock.unlock() }
        let saved = try load(version)
        try unlockedSave(current, label: NoteVersionLabel.beforeRestore)
        return Self.restored(saved, onto: current, at: now())
    }

    /// バージョンの中身を今のノートに載せる（id などは今のまま）。
    nonisolated static func restored(_ saved: StudyDocument, onto current: StudyDocument, at date: Date) -> StudyDocument {
        var result = saved
        result.id = current.id
        result.createdAt = current.createdAt
        result.group = current.group
        result.syncEnabled = current.syncEnabled
        result.updatedAt = date
        return result
    }

    func delete(_ version: NoteVersion) {
        delete(noteID: version.noteID, versionID: version.id)
    }

    func delete(noteID: String, versionID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let meta = try? metaURL(noteID: noteID, versionID: versionID),
              let body = try? bodyURL(noteID: noteID, versionID: versionID)
        else { return }
        // 記録を先に消す（記録だけ残ると一覧に壊れた行が出るので）。
        try? FileManager.default.removeItem(at: meta)
        try? FileManager.default.removeItem(at: body)
    }

    /// ノートを消した時: そのノートの履歴を全部消す。
    func deleteAll(noteID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let folder = try? noteFolder(noteID) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: 画面から（裏のキューで）

    func listInBackground(noteID: String, completion: @escaping @MainActor @Sendable ([NoteVersion]) -> Void) {
        queue.async { [self] in
            let versions = list(noteID: noteID)
            Task { @MainActor in completion(versions) }
        }
    }

    func saveInBackground(_ document: StudyDocument, label: String, completion: (@MainActor @Sendable (NoteVersion?) -> Void)? = nil) {
        queue.async { [self] in
            let version = try? save(document, label: label)
            guard let completion else { return }
            Task { @MainActor in completion(version) }
        }
    }

    func autoSaveIfStaleInBackground(_ document: StudyDocument, completion: (@MainActor @Sendable (NoteVersion?) -> Void)? = nil) {
        queue.async { [self] in
            let version = (try? autoSaveIfStale(document)) ?? nil
            guard let completion else { return }
            Task { @MainActor in completion(version) }
        }
    }

    func restoreInBackground(_ version: NoteVersion, current: StudyDocument, completion: @escaping @MainActor @Sendable (Result<StudyDocument, any Error>) -> Void) {
        queue.async { [self] in
            let result = Result { try restore(version, current: current) }
            Task { @MainActor in completion(result) }
        }
    }

    func deleteInBackground(_ version: NoteVersion, completion: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [self] in
            delete(version)
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    // MARK: 中身（lock を持った状態で呼ぶ）

    private func unlockedList(noteID: String) -> [NoteVersion] {
        guard let folder = try? noteFolder(noteID),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        let versions = urls
            .filter { $0.lastPathComponent.hasSuffix(Self.metaSuffix) }
            .compactMap { url -> NoteVersion? in
                guard let data = try? Data(contentsOf: url),
                      let version = Self.decodeMeta(data, noteID: noteID),
                      let body = try? bodyURL(noteID: noteID, versionID: version.id),
                      FileManager.default.fileExists(atPath: body.path)
                else { return nil }
                return version
            }
        return Self.newestFirst(versions)
    }

    @discardableResult
    private func unlockedSave(_ document: StudyDocument, label: String, carrying: Bool = true) throws -> NoteVersion {
        let folder = try noteFolder(document.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // ディスクにあるノートの版から、モデルに無い項目（線の shape など）を付け直す。
        var snapshot = document
        if carrying, let notesDirectory {
            let noteURL = notesDirectory.appendingPathComponent("\(document.id).json")
            let previous = (try? Data(contentsOf: noteURL)).flatMap { try? NoteJSON.decoder().decode(StudyDocument.self, from: $0) }
            snapshot = ExtraCarry.carry(document, from: previous)
        }

        let date = now()
        var micros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        // 同じマイクロ秒に2つ保存したときは、ずらして別の id にする。
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(micros)\(Self.metaSuffix)").path) {
            micros += 1
        }
        // 記録にはミリ秒で書くので、返す値もミリ秒にそろえる（一覧から読んだ値と同じになる）。
        let savedAt = Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
        let version = NoteVersion(
            id: String(micros),
            noteID: document.id,
            savedAt: savedAt,
            label: label,
            pageCount: document.pages.count,
            imageKeys: Self.imageKeys(of: snapshot)
        )
        let body = try NoteJSON.encoder().encode(snapshot)
        try body.write(to: try bodyURL(noteID: document.id, versionID: version.id), options: .atomic)
        try Self.encodeMeta(version).write(to: try metaURL(noteID: document.id, versionID: version.id), options: .atomic)

        // 古いものから消して、最大数に収める。
        let all = unlockedList(noteID: document.id)
        for old in Self.overflow(all) {
            if let meta = try? metaURL(noteID: old.noteID, versionID: old.id) { try? FileManager.default.removeItem(at: meta) }
            if let body = try? bodyURL(noteID: old.noteID, versionID: old.id) { try? FileManager.default.removeItem(at: body) }
        }
        return version
    }

    // MARK: 場所

    static let metaSuffix = ".meta.json"

    private func noteFolder(_ noteID: String) throws -> URL {
        guard Self.isSafeComponent(noteID) else { throw NoteHistoryError.invalidNoteID(noteID) }
        return directory.appendingPathComponent(noteID, isDirectory: true)
    }

    private func bodyURL(noteID: String, versionID: String) throws -> URL {
        guard Self.isSafeComponent(versionID) else { throw NoteHistoryError.versionNotFound(versionID) }
        return try noteFolder(noteID).appendingPathComponent("\(versionID).json")
    }

    private func metaURL(noteID: String, versionID: String) throws -> URL {
        guard Self.isSafeComponent(versionID) else { throw NoteHistoryError.versionNotFound(versionID) }
        return try noteFolder(noteID).appendingPathComponent("\(versionID)\(Self.metaSuffix)")
    }

    /// フォルダの名前に使ってよい id か（空・「.」「..」・区切り文字を含むものは使わない）。
    nonisolated static func isSafeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
    }

    // MARK: 決まり（純粋な関数）

    /// 新しい順（同じ時刻なら id の大きい順）。
    nonisolated static func newestFirst(_ versions: [NoteVersion]) -> [NoteVersion] {
        versions.sorted { a, b in
            a.savedAt != b.savedAt ? a.savedAt > b.savedAt : a.id > b.id
        }
    }

    /// 最大数を超えたぶん（古いほう）。
    nonisolated static func overflow(_ versions: [NoteVersion], limit: Int = maxVersions) -> [NoteVersion] {
        let sorted = newestFirst(versions)
        let secretary = Set(sorted.filter { $0.label == NoteVersionLabel.beforeSecretary }.dropFirst(maxBeforeSecretary).map(\.id))
        let others = sorted.filter { $0.label != NoteVersionLabel.beforeSecretary }.dropFirst(limit)
        return newestFirst(sorted.filter { secretary.contains($0.id) } + others)
    }

    /// ノートが使っている画像のキー（ページの img・originalImageKey・貼った画像の imageKey）。今のアプリの `imageKeysOfNoteJson` と同じ。
    nonisolated static func imageKeys(of document: StudyDocument) -> [String] {
        var keys = Set<String>()
        for page in document.pages {
            if !page.imageKey.isEmpty { keys.insert(page.imageKey) }
            if case .string(let original)? = page.extra["originalImageKey"], !original.isEmpty {
                keys.insert(original)
            }
            for note in page.imageNotes where !note.imageKey.isEmpty {
                keys.insert(note.imageKey)
            }
        }
        return keys.sorted()
    }

    /// 軽い記録の JSON（今のアプリと同じキー。at はミリ秒）。
    nonisolated static func encodeMeta(_ version: NoteVersion) throws -> Data {
        let object: [String: Any] = [
            "id": version.id,
            "at": Int64((version.savedAt.timeIntervalSince1970 * 1000).rounded()),
            "label": version.label,
            "pages": version.pageCount,
            "imgs": version.imageKeys,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// 軽い記録を読む。at が無い・数でないものは nil（今のアプリの `NoteVersion.fromMap` と同じ）。
    nonisolated static func decodeMeta(_ data: Data, noteID: String) -> NoteVersion? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let at = (object["at"] as? NSNumber)?.int64Value
        else { return nil }
        let id = (object["id"] as? String) ?? String(at)
        return NoteVersion(
            id: id,
            noteID: noteID,
            savedAt: Date(timeIntervalSince1970: Double(at) / 1000),
            label: (object["label"] as? String) ?? "",
            pageCount: (object["pages"] as? NSNumber)?.intValue ?? 0,
            imageKeys: (object["imgs"] as? [String]) ?? []
        )
    }
}
