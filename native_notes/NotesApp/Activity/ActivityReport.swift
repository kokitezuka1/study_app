import Foundation

/// 記録を、短い文字の一覧にする（命令 activity_log の答え）。裏で呼ぶ。
struct ActivityReport: Sendable {
    enum Form: String, CaseIterable, Sendable {
        /// ページごとに1行（新しい順）。
        case pages
        /// 起きた順の1行ずつ（新しい順）。
        case timeline
        /// 日ごとに1行（新しい順）。
        case days
    }

    /// ノートの今の題と、ページの今の番号。
    struct Place: Sendable {
        var title: String
        var numbers: [String: Int]
    }

    var from: Date
    var to: Date
    var form = Form.pages
    /// ノートの id か、題の一部。
    var note = ""
    var kinds: Set<ActivityKind>?
    var author: ActivityAuthor?
    var limit = 30
    var maxChars = 2000

    struct Result: Sendable, Equatable {
        var text: String
        var summary: String
        var rows: Int
        var shown: Int
        /// いちばん新しく書いたページ（書いていなければ、いちばん新しい行のページ）。
        var latest: ActivityEntry?
    }

    /// 記録（log）に、線の id から分かった分（ink）を足す。記録にあるページは記録を使う。
    static func combined(log: [ActivityEntry], ink: [ActivityEntry]) -> [ActivityEntry] {
        let written = Dictionary(grouping: log.filter { $0.author == .me && !ActivityKind.writing.isDisjoint(with: $0.counts.keys) },
                                 by: \.page)
        let extra = ink.filter { found in
            !(written[found.page] ?? []).contains {
                $0.start <= found.end.addingTimeInterval(ActivityLog.mergeGap) && $0.end >= found.start.addingTimeInterval(-ActivityLog.mergeGap)
            }
        }
        return (log + extra).sorted { $0.start < $1.start }
    }

    static func places(_ documents: [StudyDocument]) -> [String: Place] {
        Dictionary(documents.map { doc in
            (doc.id, Place(title: doc.title.isEmpty ? "無題のノート" : doc.title,
                           numbers: Dictionary(doc.pages.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })))
        }, uniquingKeysWith: { a, _ in a })
    }

    func make(_ entries: [ActivityEntry], places: [String: Place], locked: Set<String> = []) -> Result {
        let picked: [ActivityEntry] = entries.compactMap { raw in
            var e = raw
            if let place = places[e.note] {
                e.title = place.title
                if let now = place.numbers[e.page] { e.number = now }
            } else if !e.note.isEmpty {
                e.title += "（今は無いノート）"
            }
            if !note.isEmpty, e.note != note, !e.title.localizedCaseInsensitiveContains(note) { return nil }
            if let author, e.author != author { return nil }
            if let kinds {
                e.counts = e.counts.filter { kinds.contains($0.key) }
                if e.counts.isEmpty { return nil }
            }
            if locked.contains(e.note) { e.title = "ロックしたノート" }
            return e
        }
        let lines: [String]
        switch form {
        case .pages: lines = pageLines(picked)
        case .timeline: lines = picked.sorted { $0.start > $1.start }.map { timelineLine($0) }
        case .days: lines = dayLines(picked)
        }
        var text = "", shown = 0
        for line in lines.prefix(max(1, limit)) {
            if shown > 0, text.count + line.count + 1 > maxChars { break }
            text += (shown > 0 ? "\n" : "") + line
            shown += 1
        }
        if shown < lines.count { text += "\n…ほか \(lines.count - shown) 行" }

        let written = picked.filter { $0.author == .me && !ActivityKind.writing.isDisjoint(with: $0.counts.keys) }
        let pages = Set(written.map { $0.note + "/" + $0.page })
        let latest = (written.isEmpty ? picked.filter { !$0.page.isEmpty } : written).max { $0.end < $1.end }
        var summary = "\(range)に"
        if let latest, !written.isEmpty {
            summary += "書いたページは \(pages.count) つ。いちばん新しいのは\(where_(latest))（\(stamp(latest.end))）"
        } else if let latest {
            summary += "書いたページはありません。いちばん新しいのは\(where_(latest))の\(latest.summary())（\(stamp(latest.end))）"
        } else {
            summary += picked.isEmpty ? "あった記録はありません" : "書いたページはありません（ほかの記録 \(picked.count) 行）"
        }
        return Result(text: text, summary: summary, rows: lines.count, shown: shown, latest: latest)
    }

    // MARK: 行

    private var oneDay: Bool { SecretaryTime.jstDate(from) == SecretaryTime.jstDate(to.addingTimeInterval(-1)) }

    private var range: String {
        let a = Self.day(from), b = Self.day(to.addingTimeInterval(-1))
        return a == b ? "\(a) " : "\(a)〜\(b) "
    }

    /// `12/28`。
    static func day(_ date: Date) -> String {
        let parts = SecretaryTime.jstDate(date).split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])/\(parts[2])" : ""
    }

    private func stamp(_ date: Date) -> String {
        (oneDay ? "" : Self.day(date) + " ") + SecretaryTime.jstHM(date)
    }

    private func where_(_ e: ActivityEntry) -> String {
        if e.note.isEmpty { return e.detail.isEmpty ? "" : "単語カード「\(e.detail)」" }
        return "「\(e.title)」" + (e.number > 0 ? "\(e.number)ページ目" : "")
    }

    private func done(_ e: ActivityEntry) -> String {
        let text = e.summary()
        return e.note.isEmpty || e.detail.isEmpty ? text : "\(e.detail)（\(text)）"
    }

    private func timelineLine(_ e: ActivityEntry) -> String {
        let end = SecretaryTime.jstHM(e.end), start = SecretaryTime.jstHM(e.start)
        let who = e.author == .me ? "" : "[\(e.author.name)] "
        return "\(stamp(e.start))\(start == end ? "" : "〜\(end)") \(who)\(where_(e)): \(done(e))"
    }

    private func pageLines(_ entries: [ActivityEntry]) -> [String] {
        let groups = Dictionary(grouping: entries) { $0.note.isEmpty ? "/" + $0.detail : $0.note + "/" + ($0.page.isEmpty ? "#\($0.number)" : $0.page) }
        return groups.values.map { group -> (Date, String) in
            let sorted = group.sorted { $0.start < $1.start }
            let last = sorted.map(\.end).max()!
            var parts: [String] = []
            for who in ActivityAuthor.allCases {
                let mine = sorted.filter { $0.author == who }
                guard var sum = mine.first else { continue }
                for e in mine.dropFirst() { sum.absorb(e) }
                var text = sum.summary()
                let names = Set(mine.map(\.detail)).subtracting([""]).sorted()
                if !sum.note.isEmpty, !names.isEmpty { text += "（\(names.prefix(3).joined(separator: "、"))）" }
                parts.append(who == .me ? text : "\(who.name): \(text)")
            }
            return (last, "\(stamp(last)) \(where_(sorted.last!)): \(parts.joined(separator: " / "))")
        }
        .sorted { $0.0 > $1.0 }.map(\.1)
    }

    private func dayLines(_ entries: [ActivityEntry]) -> [String] {
        Dictionary(grouping: entries) { SecretaryTime.jstDate($0.start) }.sorted { $0.key > $1.key }.map { _, group in
            let mine = group.filter { $0.author == .me }
            var sum = ActivityEntry(start: group[0].start)
            for e in mine { for (k, v) in e.counts { sum.counts[k, default: 0] += v } }
            let pages = Set(mine.filter { !ActivityKind.writing.isDisjoint(with: $0.counts.keys) }.map { $0.note + "/" + $0.page }).count
            var titles: [String] = []
            for e in mine.sorted(by: { $0.end > $1.end }) where !e.note.isEmpty && !titles.contains(e.title) { titles.append(e.title) }
            return "\(Self.day(group[0].start)) 書いたページ\(pages)・\(sum.summary())"
                + (titles.isEmpty ? "" : "（\(titles.prefix(4).joined(separator: "、"))\(titles.count > 4 ? " ほか" : "")）")
        }
    }
}
