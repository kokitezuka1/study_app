import Foundation

/// エージェントが実行した、データを変える命令1つの記録（元に戻すための控えつき）。
struct AgentHistoryEntry: Codable, Identifiable, Equatable, Sendable {
    var id: String
    /// 依頼1回の id（同じ依頼の命令をまとめる）。
    var runID: String
    /// 依頼の文（履歴の見出しに出す）。
    var request: String
    var action: String
    /// 命令の題（「ノートの題を変える」）。
    var title: String
    /// 何が変わるか（計画の説明）。
    var detail: String
    /// 結果の1行。
    var summary: String
    var at: Date
    /// 実行前の控え（SecretarySnapshots.capture の結果に、記述 `_d` を足したもの）。古い順。
    var snapshots: [SecretaryJSON]
    /// 戻す直前の控え（やり直す用）。戻していなければ空。
    var redoSnapshots: [SecretaryJSON] = []
    var undone = false
    /// 触ったノートの id（同じノートのあとの変更を見分ける）。
    var noteIDs: [String] = []
    /// 実行が途中で失敗した（控えはあるので戻せる）。
    var failed = false

    var canUndo: Bool { !undone && !snapshots.isEmpty }
    var canRedo: Bool { undone && !redoSnapshots.isEmpty }

    /// 控えの記述から、触るノートの id を集める。
    nonisolated static func noteIDs(in capture: [SecretaryObject]) -> [String] {
        var ids: [String] = []
        for d in capture {
            let t = d["t"]?.string ?? ""
            let id = t == "doc" ? d["id"]?.string : d["note"]?.string
            if let id, !id.isEmpty, !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}

/// 依頼1回分のまとまり（履歴の画面の1区切り）。
struct AgentHistoryRun: Equatable, Sendable {
    var runID: String
    var request: String
    var at: Date
    /// 古い順。
    var entries: [AgentHistoryEntry]

    var canUndoAll: Bool { entries.contains { $0.canUndo } }
}

/// 履歴を書き出す係（裏の順番待ちで JSON を書く）。
final class AgentHistoryWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "PrintNoteNotes.agent.history", qos: .utility)

    func write(_ entries: [AgentHistoryEntry], to url: URL) {
        queue.async {
            Self.writeNow(entries, to: url)
        }
    }

    /// 書き終わるのを待つ。
    func waitUntilDone() {
        queue.sync {}
    }

    nonisolated static func writeNow(_ entries: [AgentHistoryEntry], to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970
            let data = try encoder.encode(entries)
            try data.write(to: url, options: [.atomic])
        } catch {
            // 書けなくても、手元の履歴はそのまま使える。
        }
    }

    nonisolated static func read(from url: URL) -> [AgentHistoryEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? decoder.decode([AgentHistoryEntry].self, from: data)) ?? []
    }
}

/// エージェントの変更の履歴（Application Support の JSON。最大300件）。戻す・まとめて戻す・やり直す。
@MainActor
final class AgentHistoryStore {
    nonisolated static let didChange = Notification.Name("AgentHistoryStoreDidChange")
    nonisolated static let maxEntries = 300
    /// 控えの合計の大きさの上限（超えたら古い記録から外す）。
    nonisolated static let maxTotalBytes = 40 * 1024 * 1024
    /// 命令1つの控えの上限（超える操作は、戻せないので実行しない）。
    nonisolated static let maxEntryBytes = 4 * 1024 * 1024

    private static var sharedStore: AgentHistoryStore?

    /// アプリで使う履歴（Application Support/Agent/history.json）。
    static var shared: AgentHistoryStore {
        if let sharedStore { return sharedStore }
        let store = AgentHistoryStore(fileURL: defaultURL())
        sharedStore = store
        return store
    }

    nonisolated static func defaultURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("Agent", isDirectory: true).appendingPathComponent("history.json")
    }

    let fileURL: URL?
    /// 古い順。
    private(set) var entries: [AgentHistoryEntry]
    private let writer = AgentHistoryWriter()

    init(fileURL: URL?) {
        self.fileURL = fileURL
        entries = fileURL.map(AgentHistoryWriter.read(from:)) ?? []
    }

    // MARK: 読む

    /// 依頼ごとのまとまり（新しい依頼が先）。
    var runs: [AgentHistoryRun] { Self.group(entries) }

    nonisolated static func group(_ entries: [AgentHistoryEntry]) -> [AgentHistoryRun] {
        var order: [String] = []
        var byRun: [String: AgentHistoryRun] = [:]
        for e in entries {
            if byRun[e.runID] == nil {
                order.append(e.runID)
                byRun[e.runID] = AgentHistoryRun(runID: e.runID, request: e.request, at: e.at, entries: [])
            }
            byRun[e.runID]?.entries.append(e)
        }
        return order.reversed().compactMap { byRun[$0] }
    }

    func entry(_ id: String) -> AgentHistoryEntry? {
        entries.first { $0.id == id }
    }

    /// まだ戻していない、いちばん新しい依頼。
    var lastUndoableRun: AgentHistoryRun? {
        runs.first { $0.canUndoAll }
    }

    /// この記録より後に、同じノートを触った（戻していない）記録があるか。
    func hasLaterChanges(after id: String) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return false }
        let notes = Set(entries[i].noteIDs)
        guard !notes.isEmpty else { return false }
        return entries[(i + 1)...].contains { !$0.undone && !notes.isDisjoint(with: $0.noteIDs) }
    }

    // MARK: 書く

    func append(_ entry: AgentHistoryEntry) {
        entries.append(entry)
        trim()
        persist()
    }

    func clear() {
        entries.removeAll()
        persist()
    }

    /// 書き終わるまで待つ（テスト・裏へ回る前）。
    func flush() {
        writer.waitUntilDone()
    }

    private func trim() {
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        var total = entries.reduce(0) { $0 + Self.bytes(of: $1) }
        while total > Self.maxTotalBytes && entries.count > 1 {
            total -= Self.bytes(of: entries.removeFirst())
        }
    }

    nonisolated static func bytes(of entry: AgentHistoryEntry) -> Int {
        (entry.snapshots + entry.redoSnapshots).reduce(0) { $0 + $1.byteCount }
    }

    private func persist() {
        if let fileURL { writer.write(entries, to: fileURL) }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: 控え

    /// 触るものの、今の中身の控えを取る（`_d` に記述を残す）。大きすぎれば例外。
    static func capture(_ descriptors: [SecretaryObject], repo: SecretaryNoteRepository) throws -> [SecretaryJSON] {
        var parts: [SecretaryJSON] = []
        for d in descriptors {
            var part = try SecretarySnapshots.capture(d, repo: repo)
            part["_d"] = .object(d)
            parts.append(.object(part))
        }
        let size = parts.reduce(0) { $0 + $1.byteCount }
        if size > maxEntryBytes {
            throw SecretaryActionError("触るものが大きすぎて、戻すための控えを取れないので実行しません")
        }
        return parts
    }

    /// 控えを新しい順に当てる（同じものを何度か触った命令でも、いちばん前の状態に戻る）。
    static func apply(_ parts: [SecretaryJSON], repo: SecretaryNoteRepository, now: Date) throws {
        for part in parts.reversed() {
            guard let p = part.object else { continue }
            try SecretarySnapshots.apply(p, repo: repo, now: now)
        }
    }

    nonisolated static func descriptors(of parts: [SecretaryJSON]) -> [SecretaryObject] {
        parts.compactMap { $0["_d"]?.object }
    }

    // MARK: 戻す・やり直す

    /// 命令1つを元に戻す。戻す直前の中身は「やり直す」用に取っておく。
    @discardableResult
    func undo(_ id: String, repo: SecretaryNoteRepository, now: Date) throws -> AgentHistoryEntry {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { throw SecretaryActionError("履歴が見つかりません") }
        let entry = entries[i]
        guard entry.canUndo else { throw SecretaryActionError("この変更はもう戻してあります") }
        // やり直す用の控え（取れなくても、戻すことはできる）。
        let redo = (try? Self.capture(Self.descriptors(of: entry.snapshots), repo: repo)) ?? []
        try Self.apply(entry.snapshots, repo: repo, now: now)
        entries[i].undone = true
        entries[i].redoSnapshots = redo
        persist()
        return entries[i]
    }

    /// 戻した命令を、戻す前の状態にやり直す。
    @discardableResult
    func redo(_ id: String, repo: SecretaryNoteRepository, now: Date) throws -> AgentHistoryEntry {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { throw SecretaryActionError("履歴が見つかりません") }
        let entry = entries[i]
        guard entry.canRedo else { throw SecretaryActionError("やり直せる変更ではありません") }
        try Self.apply(entry.redoSnapshots, repo: repo, now: now)
        entries[i].undone = false
        entries[i].redoSnapshots = []
        persist()
        return entries[i]
    }

    /// 依頼1回の変更を、新しい順にまとめて戻す。戻した数を返す。
    @discardableResult
    func undoRun(_ runID: String, repo: SecretaryNoteRepository, now: Date) throws -> Int {
        let ids = Self.undoOrder(entries.filter { $0.runID == runID })
        var count = 0
        for id in ids {
            try undo(id, repo: repo, now: now)
            count += 1
        }
        return count
    }

    /// まとめて戻す順番（まだ戻していないものを、新しい順に）。
    nonisolated static func undoOrder(_ entries: [AgentHistoryEntry]) -> [String] {
        entries.filter(\.canUndo).sorted { a, b in
            if a.at != b.at { return a.at > b.at }
            return (entries.firstIndex(of: a) ?? 0) > (entries.firstIndex(of: b) ?? 0)
        }.map(\.id)
    }

    /// いちばん新しい依頼を、まとめて戻す（編集画面の「エージェントの変更を戻す」）。戻した依頼を返す。
    @discardableResult
    func undoLastRun(repo: SecretaryNoteRepository, now: Date) throws -> AgentHistoryRun? {
        guard let run = lastUndoableRun else { return nil }
        try undoRun(run.runID, repo: repo, now: now)
        return run
    }
}
