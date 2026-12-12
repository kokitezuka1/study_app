import Foundation

/// 外から変えたこと1回分（「外からの変更」の1行）。`parts` は変える前の控え（SecretarySnapshots の形、`_d` に記述）。
struct ExternalActionLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var at: Date
    var source: ExternalSource
    /// 命令の名前（note_create など。元に戻したものは "undo"）。
    var action: String
    /// 何をしたか（「ノートを作る」など）。
    var title: String
    /// 結果の1行。
    var summary: String
    /// 変える前の控え。空なら戻せない。
    var parts: [SecretaryJSON]
    /// 元に戻した。
    var undone: Bool
    /// これが「元に戻す」なら、戻した記録の id。
    var undoOf: String?

    init(id: String, at: Date, source: ExternalSource, action: String, title: String, summary: String,
         parts: [SecretaryJSON], undone: Bool = false, undoOf: String? = nil) {
        self.id = id
        self.at = at
        self.source = source
        self.action = action
        self.title = title
        self.summary = summary
        self.parts = parts
        self.undone = undone
        self.undoOf = undoOf
    }

    /// 戻せるか。
    var canUndo: Bool { !undone && !parts.isEmpty }

    /// 控えの記述（capture に渡したもの）。
    var descriptors: [SecretaryObject] {
        parts.compactMap { $0["_d"]?.object ?? $0.object }
    }

    /// 触ったもの（ノートの id など）。順番の決まりに使う。
    var targets: Set<String> {
        var out: Set<String> = []
        for d in descriptors {
            let t = d["t"]?.string ?? ""
            if t == "doc", let id = d["id"]?.string {
                out.insert("note:" + id)
            } else if let note = d["note"]?.string {
                out.insert("note:" + note)
            } else if let id = d["id"]?.string {
                out.insert(t + ":" + id)
            }
        }
        return out
    }

    /// 控えの大きさ（バイト）。
    var partsByteCount: Int { SecretaryJSON.array(parts).byteCount }
}

/// 外から変えたことの記録（新しい順）。Application Support の JSON に残す。
@MainActor
final class ExternalActionLog {
    nonisolated static let didChange = Notification.Name("ExternalActionLogDidChange")
    /// 残す件数の上限。
    nonisolated static let maxEntries = 300
    /// 控えの合計の上限（超えたら古い記録の控えから捨てる。その記録は戻せなくなる）。
    nonisolated static let maxTotalPartBytes = 24 * 1024 * 1024

    private(set) var entries: [ExternalActionLogEntry] = []
    let url: URL?

    init(url: URL?) {
        self.url = url
        load()
    }

    /// 既定の置き場所（Application Support/External/actions.json）。
    static func defaultURL() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("External", isDirectory: true).appendingPathComponent("actions.json")
    }

    func entry(_ id: String) -> ExternalActionLogEntry? {
        entries.first { $0.id == id }
    }

    func append(_ entry: ExternalActionLogEntry) {
        entries.insert(entry, at: 0)
        entries = Self.trimmed(entries)
        save()
    }

    func setUndone(_ id: String, _ undone: Bool) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].undone = undone
        save()
    }

    func removeAll() {
        entries = []
        save()
    }

    // MARK: 読み書き

    private func load() {
        guard let url, let data = try? Data(contentsOf: url) else { return }
        guard let list = try? JSONDecoder().decode([ExternalActionLogEntry].self, from: data) else { return }
        entries = Self.trimmed(list)
    }

    private func save() {
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(entries)
                try data.write(to: url, options: .atomic)
            } catch {
                // 書けなくても、メモリの記録はそのまま使う。
            }
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: 決まり（純粋な関数）

    /// 件数と控えの合計を上限に収める（新しい順の配列）。
    nonisolated static func trimmed(_ list: [ExternalActionLogEntry], maxCount: Int = maxEntries,
                                    maxBytes: Int = maxTotalPartBytes) -> [ExternalActionLogEntry] {
        var out = Array(list.prefix(maxCount))
        var total = out.reduce(0) { $0 + $1.partsByteCount }
        var i = out.count - 1
        while total > maxBytes && i >= 0 {
            if !out[i].parts.isEmpty {
                total -= out[i].partsByteCount
                out[i].parts = []
            }
            i -= 1
        }
        return out
    }

    /// その記録を戻す前に、先に戻すべき（あとから同じものを変えた）記録。無ければ nil。
    /// - 普通の変更を戻すとき: あとの変更のうち、まだ戻していないもの（「元に戻す」の記録は数えない）。
    /// - 「元に戻す」を戻すとき: あとの記録すべて（まだ戻していないもの）。
    nonisolated static func blocker(for id: String, in list: [ExternalActionLogEntry]) -> ExternalActionLogEntry? {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        let target = list[index]
        let touched = target.targets
        guard !touched.isEmpty else { return nil }
        for newer in list[..<index] where !newer.undone {
            if target.undoOf == nil && newer.undoOf != nil { continue }
            if !newer.targets.isDisjoint(with: touched) { return newer }
        }
        return nil
    }
}
