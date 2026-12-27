import Foundation

/// 記録の置き場所。1日1ファイルの文字（タブ区切り）で、端末の中（Application Support/ActivityLog）だけに置く。
///
/// メインでは渡すだけで、数える・まとめる・書くのは全部、低い優先度の裏のキューで行う。
/// ファイルに書くのは、変わってから `saveDelay` 秒後と、アプリが裏へ回る時だけ（線を書くたびには書かない）。
final class ActivityLog: @unchecked Sendable {
    static let shared = ActivityLog(directory: defaultDirectory())

    /// 同じページのことを1行にまとめてよい間隔（秒）。
    static let mergeGap: TimeInterval = 10 * 60
    /// 1日の行がこれより多くなったら、間が空いていても同じページの行にまとめる。
    static let softLimit = 1000
    /// 1日の行の上限。
    static let hardLimit = 2000
    static let saveDelay: TimeInterval = 20

    private let directory: URL
    /// 全部のファイルの大きさの上限。超えたら古い日から消す。
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "notes.activity", qos: .utility)
    // ここから下は queue の中だけで触る。
    private var day = ""
    private var entries: [ActivityEntry] = []
    private var dirty = false
    private var saveScheduled = false

    init(directory: URL, maxBytes: Int = 5 * 1024 * 1024) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    static func defaultDirectory() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ActivityLog", isDirectory: true)
    }

    // MARK: 残す

    func add(_ entry: ActivityEntry) {
        queue.async { self.insert(entry) }
    }

    /// 線の変わり方を数えて残す（数えるのも裏で）。
    func addInk(_ entry: ActivityEntry, from before: [Stroke], to after: [Stroke]) {
        queue.async {
            var counted = entry
            counted.counts = ActivityInk.changes(from: before, to: after)
            if !counted.counts.isEmpty { self.insert(counted) }
        }
    }

    /// 今すぐ書く（アプリが裏へ回る時）。書き終わるまで待つ（1日分は数十KB）。
    func flush() {
        queue.sync { save() }
    }

    private func insert(_ entry: ActivityEntry) {
        open(SecretaryTime.jstDate(entry.start))
        let gap = entries.count >= Self.softLimit ? 24 * 3600 : Self.mergeGap
        // 2ページを行き来している間も、それぞれの行にまとめる。
        if let i = entries.lastIndex(where: { $0.sameSpot(as: entry) }), entry.start.timeIntervalSince(entries[i].end) <= gap {
            entries[i].absorb(entry)
        } else if entries.count < Self.hardLimit {
            entries.append(entry)
        } else {
            return
        }
        dirty = true
        guard !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + Self.saveDelay) {
            self.saveScheduled = false
            self.save()
        }
    }

    /// その日の行を手元に置く（日が変わったら、前の日を書いてから）。
    private func open(_ key: String) {
        guard key != day else { return }
        save()
        day = key
        entries = Self.read(file(key))
        prune()
    }

    private func save() {
        guard dirty, !day.isEmpty else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = entries.map { $0.line + "\n" }.joined()
        // 書けなければ（空きが無いなど）、次の時にもう一度書く。
        if (try? Data(text.utf8).write(to: file(day), options: .atomic)) != nil { dirty = false }
    }

    private func file(_ day: String) -> URL { directory.appendingPathComponent("\(day).log") }

    /// ある日の一覧（古い順）。
    private func days() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".log") }.map { String($0.dropLast(4)) }.sorted()
    }

    /// 全部で `maxBytes` を超えていたら、古い日から消す（手元の日は残す）。
    private func prune() {
        let sized = days().map { key in
            (key, ((try? FileManager.default.attributesOfItem(atPath: file(key).path))?[.size] as? NSNumber)?.intValue ?? 0)
        }
        var total = sized.reduce(0) { $0 + $1.1 }
        for (key, size) in sized where total > maxBytes && key != day {
            try? FileManager.default.removeItem(at: file(key))
            total -= size
        }
    }

    private static func read(_ url: URL) -> [ActivityEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { ActivityEntry(line: $0) }
    }

    // MARK: 読む

    struct Slice: Sendable {
        /// その間の行（古い順）。
        var entries: [ActivityEntry]
        /// 記録を始めた時刻（まだ1行も無ければ nil）。これより前のことは、記録には無い。
        var since: Date?
    }

    /// from から to までの記録（まだファイルに書いていない分も入る）。
    func read(from: Date, to: Date) async -> Slice {
        await withCheckedContinuation { continuation in
            queue.async {
                func load(_ key: String) -> [ActivityEntry] { key == self.day ? self.entries : Self.read(self.file(key)) }
                var keys = Set(self.days())
                if !self.day.isEmpty, !self.entries.isEmpty { keys.insert(self.day) }
                let sorted = keys.sorted()
                // 行は始まった日のファイルに入るので、日をまたいだ分のために前の日から見る。
                let first = SecretaryTime.jstDate(from.addingTimeInterval(-24 * 3600)), last = SecretaryTime.jstDate(to)
                let found = sorted.filter { $0 >= first && $0 <= last }.flatMap(load)
                    .filter { $0.end >= from && $0.start < to }.sorted { $0.start < $1.start }
                let since = sorted.first.flatMap { load($0).map(\.start).min() }
                continuation.resume(returning: Slice(entries: found, since: since))
            }
        }
    }
}
