import Foundation

// 秘書（家のサーバーのコネクタ。Duet もここを通る）から来た「データを変える命令」を、カードで聞かずに動かしてよいかの決まり。
// 12/28 本人「許可なしで実行できるように。その代わり、前の版を保存して、戻せるように」。
//
// - 設定「確認なしで実行」（この端末だけ。はじめは入）。切ると、前と同じく毎回カードで聞く。
// - 動かす前に、触るものの控えを取る。控えの無い命令・控えを取れない命令は動かさない（カードで聞くか、理由を返す）。
// - ショートカット・リンクなど、アプリの外からの操作の確認（Intents/）と、ログインの承認のカードはここを通らない（前のまま）。

/// 設定「確認なしで実行」。
@MainActor
final class SecretaryAutoRunSettings {
    static let shared = SecretaryAutoRunSettings()
    nonisolated static let didChange = Notification.Name("SecretaryAutoRunSettingsDidChange")
    nonisolated static let enabledKey = "secretary.autoRun.enabled"
    nonisolated static let sinceKey = "secretary.autoRun.since"

    private let defaults: UserDefaults
    private let clock: () -> Date

    init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.clock = clock
        // この版を初めて開いた時刻。これより前に出ていた命令（カード待ちのままの古い依頼）は、勝手に動かさない。
        if defaults.object(forKey: Self.sinceKey) == nil { defaults.set(clock().timeIntervalSince1970, forKey: Self.sinceKey) }
    }

    var enabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            guard newValue != enabled else { return }
            defaults.set(newValue, forKey: Self.enabledKey)
            // 入れ直した時も、それより前の依頼はカードのまま。
            if newValue { defaults.set(clock().timeIntervalSince1970, forKey: Self.sinceKey) }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// 確認なしにした時刻。
    var since: Date { Date(timeIntervalSince1970: defaults.double(forKey: Self.sinceKey)) }
}

enum SecretaryAutoRunPolicy {
    /// カードで聞く理由（nil なら聞かずに動かす）。
    /// - capturesNothing: 触るものの控えを1つも言っていない命令（戻せない）。まとめて実行は、手順ごとに自分で控えを取る。
    /// - issuedAt: 命令が出された時刻。
    nonisolated static func reasonToAsk(enabled: Bool, since: Date, issuedAt: Date?, capturesNothing: Bool,
                                        touchesLockedNote: Bool) -> String? {
        if !enabled { return "" }
        if capturesNothing { return "控えを取れない命令なので、確かめます" }
        if touchesLockedNote { return "ロックしたノートなので、確かめます" }
        // 時計は秘書のサーバーのもの。秒に丸めて届くので、1秒の差は見ない。
        guard let issuedAt, issuedAt.timeIntervalSince(since) > -1 else { return "確認なしにする前に出た依頼なので、確かめます" }
        return nil
    }

    /// 引数が指すノートの id（まとめて実行は、中の手順のものも）。
    nonisolated static func noteIDs(_ args: SecretaryObject) -> Set<String> {
        var out = Set(["note", "source"].compactMap { args[$0]?.string }.filter { !$0.isEmpty })
        for step in args["steps"]?.array ?? [] {
            if let inner = step["args"]?.object { out.formUnion(noteIDs(inner)) }
        }
        return out
    }
}

/// 「元に戻す」の順番の決まり（あとの変更が同じものを触っていたら、そちらを先に戻す）。
enum SecretaryUndoOrder {
    /// 2つの控えの記述が、同じものを指すか。
    nonisolated static func overlaps(_ a: SecretaryObject, _ b: SecretaryObject) -> Bool {
        let ta = a["t"]?.string ?? "", tb = b["t"]?.string ?? ""
        func note(_ d: SecretaryObject, _ t: String) -> String? { t == "doc" ? d["id"]?.string : d["note"]?.string }
        func strings(_ v: SecretaryJSON?) -> Set<String>? { v?.array.map { Set($0.compactMap(\.string)) } }
        if let na = note(a, ta), let nb = note(b, tb) {
            guard na == nb else { return false }
            if ta == "doc" && tb == "doc" {
                guard let fa = strings(a["fields"]), let fb = strings(b["fields"]) else { return true }
                return !fa.isDisjoint(with: fb)
            }
            // ノートを作った記録（fields なし）は、そのノートのあとの変更ぜんぶと重なる。
            if ta == "doc" { return a["fields"] == nil }
            if tb == "doc" { return b["fields"] == nil }
            func page(_ d: SecretaryObject, _ t: String) -> String? { t == "page" ? d["id"]?.string : d["page"]?.string }
            if let pa = page(a, ta), let pb = page(b, tb) {
                guard pa == pb else { return false }
                if ta == "page" || tb == "page" { return true }
                guard ta == "item" || ta == "pageList", tb == "item" || tb == "pageList" else { return ta == tb }
                guard a["list"] == b["list"] else { return false }
                let ia = a["id"]?.string.map { Set([$0]) } ?? strings(a["ids"])
                let ib = b["id"]?.string.map { Set([$0]) } ?? strings(b["ids"])
                guard let ia, let ib else { return true }
                return !ia.isDisjoint(with: ib)
            }
            return ta == tb && a["id"] == b["id"]
        }
        let decks: Set<String> = ["deck", "deckIndex", "deckPart", "card", "progress", "testRange"]
        if decks.contains(ta), decks.contains(tb) {
            func deck(_ d: SecretaryObject, _ t: String) -> String? { t == "deck" || t == "deckIndex" ? d["id"]?.string : d["deck"]?.string }
            guard deck(a, ta) == deck(b, tb) else { return false }
            if ta == "deck" || tb == "deck" { return true }
            return ta == tb && a["id"] == b["id"] && ta != "deckIndex"
        }
        guard ta == tb else { return false }
        if ta == "folderTree" {
            let pa = a["path"]?.string ?? "", pb = b["path"]?.string ?? ""
            return pa.isEmpty || pb.isEmpty || pa == pb || pa.hasPrefix(pb + "/") || pb.hasPrefix(pa + "/")
        }
        return a == b
    }

    /// その記録を戻す前に、先に戻すべき（あとから同じものを変えた）記録。無ければ nil。`history` は新しい順。
    nonisolated static func blocker(for id: String, in history: [SecretaryActionRecord]) -> SecretaryActionRecord? {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return nil }
        let target = history[index]
        for newer in history[..<index] where !newer.undone && newer.inverseToken != nil {
            if target.undoOf == nil && newer.undoOf != nil { continue }
            if newer.touched.contains(where: { n in target.touched.contains { overlaps(n, $0) } }) { return newer }
        }
        return nil
    }
}

/// 秘書がやったことの記録と、変える前の控えを、この端末にも残す（アプリを開き直しても、つながらなくても戻せるように）。
/// サーバーの控え（`secretary:appsnap:`）とは別の、もう1つの写し。
@MainActor
final class SecretaryUndoStore {
    nonisolated static let maxRecords = 50
    /// 控えの合計の上限（超えたら古いものから捨てる）。
    nonisolated static let maxTotalBytes = 60 * 1024 * 1024

    let directory: URL

    init?(directory: URL?) {
        guard let directory,
              (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else { return nil }
        self.directory = directory
    }

    /// 既定の置き場所（Application Support/Secretary/undo）。
    static func defaultDirectory() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("Secretary", isDirectory: true).appendingPathComponent("undo", isDirectory: true)
    }

    private var recordsURL: URL { directory.appendingPathComponent("records.json") }

    private func snapshotURL(_ token: String) -> URL {
        directory.appendingPathComponent("snap-" + SecretaryJSON.string(token).fingerprint + ".json")
    }

    func loadRecords() -> [SecretaryActionRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let list = try? JSONDecoder().decode([SecretaryActionRecord].self, from: data) else { return [] }
        return Array(list.prefix(Self.maxRecords))
    }

    func saveRecords(_ records: [SecretaryActionRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: recordsURL, options: .atomic)
        prune(keeping: Set(records.compactMap(\.inverseToken)))
    }

    func saveSnapshot(_ token: String, _ snap: SecretaryObject) {
        try? SecretaryJSON.object(snap).canonicalData.write(to: snapshotURL(token), options: .atomic)
    }

    func loadSnapshot(_ token: String) -> SecretaryObject? {
        guard let data = try? Data(contentsOf: snapshotURL(token)),
              let snap = SecretaryJSON.parse(data)?.object, snap["token"]?.string == token else { return nil }
        return snap
    }

    /// 記録に無い控えと、上限を超えた古い控えを捨てる。
    private func prune(keeping tokens: Set<String>) {
        let keep = Set(tokens.map { snapshotURL($0).lastPathComponent })
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        var files: [(url: URL, size: Int, at: Date)] = []
        for url in urls where url.lastPathComponent.hasPrefix("snap-") {
            if !keep.contains(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            let values = try? url.resourceValues(forKeys: keys)
            files.append((url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(0) { $0 + $1.size }
        for file in files.sorted(by: { $0.at < $1.at }) where total > Self.maxTotalBytes {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }
}
