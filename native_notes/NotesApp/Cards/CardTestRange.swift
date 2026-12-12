import Foundation

/// 次のテストの範囲（今のアプリの TestRange と同じ）。
/// 家のサーバーの kv `testRanges` に `{束: {label, date, by, from, to, ranges, source, updated}}` で置く。
/// 予定づくり（秘書）もこの範囲を読んで、テストの前に復習を入れる。
struct CardTestRange: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        var from: Int
        var to: Int
    }

    var deck: String
    /// no（本の問題番号・見出し語番号） / page（ページ）
    var by: CardRange.By = .no
    var from: Int
    var to: Int
    var label = ""
    /// テストの日（YYYY-MM-DD）。空ならずっと使う。
    var date = ""
    /// 2つ目以降の範囲。
    var more: [Span] = []
    /// app（自分で入れた） / calendar（カレンダーから自動）
    var source = "app"
    var updated: Int64 = 0

    init(deck: String, by: CardRange.By = .no, from: Int, to: Int, label: String = "", date: String = "",
         more: [Span] = [], source: String = "app") {
        self.deck = deck
        self.by = by
        self.from = min(from, to)
        self.to = max(from, to)
        self.label = label
        self.date = date
        self.more = more
        self.source = source
    }

    init?(deck: String, json: JSONValue) {
        guard let o = json.objectValue, let from = o["from"]?.intValue, let to = o["to"]?.intValue else { return nil }
        self.deck = deck
        self.from = from
        self.to = to
        by = o["by"]?.stringValue == "page" ? .page : .no
        label = o["label"]?.stringValue ?? ""
        // 今のアプリは日付として読める文字だけ使う。YYYY-MM-DD の先頭10文字を取る。
        if let d = o["date"]?.stringValue, d.count >= 10, Self.isDateKey(String(d.prefix(10))) {
            date = String(d.prefix(10))
        }
        let spans: [Span] = (o["ranges"]?.arrayValue ?? []).compactMap { r in
            guard let pair = r.arrayValue, pair.count == 2,
                  let a = pair[0].intValue, let b = pair[1].intValue else { return nil }
            return Span(from: a, to: b)
        }
        more = spans.count > 1 ? Array(spans.dropFirst()) : []
        source = o["source"]?.stringValue ?? "app"
        updated = o["updated"].flatMap { $0.numberValue }.map { Int64($0) } ?? 0
    }

    func json(updated: Int64) -> JSONValue {
        var o: [String: JSONValue] = [
            "by": .string(by == .page ? "page" : "no"),
            "from": .number(Double(from)),
            "to": .number(Double(to)),
            "ranges": .array(([Span(from: from, to: to)] + more).map {
                .array([.number(Double($0.from)), .number(Double($0.to))])
            }),
            "source": .string(source),
            "updated": .number(Double(updated)),
        ]
        if !label.isEmpty { o["label"] = .string(label) }
        if !date.isEmpty { o["date"] = .string(date) }
        return .object(o)
    }

    /// 範囲（1つ目と、2つ目以降）。
    var ranges: [CardRange] {
        ([Span(from: from, to: to)] + more).map { CardRange(deck: deck, by: by, from: $0.from, to: $0.to) }
    }

    /// テストの日がまだ来ていない（当日を含む）。日付がなければずっと有効。
    func isActive(on day: Date, calendar: Calendar = .current) -> Bool {
        date.isEmpty || date >= CardDates.dateKey(day, calendar: calendar)
    }

    var rangeLabel: String {
        let spans = ([Span(from: from, to: to)] + more).map { "\($0.from)–\($0.to)" }.joined(separator: ", ")
        return by == .page ? "p.\(spans)" : "No.\(spans)"
    }

    /// 「494-509, 520-530」のような書き方から、2つ目以降の範囲を読む。
    static func parseSpans(_ text: String) -> [Span] {
        let re = try? NSRegularExpression(pattern: #"(\d+)\s*[-–〜~]\s*(\d+)"#)
        let ns = text as NSString
        return (re?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).compactMap { m in
            guard let a = Int(ns.substring(with: m.range(at: 1))), let b = Int(ns.substring(with: m.range(at: 2))) else {
                return nil
            }
            return Span(from: min(a, b), to: max(a, b))
        }
    }

    static func isDateKey(_ s: String) -> Bool {
        let parts = s.split(separator: "-")
        return parts.count == 3 && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
            && parts.allSatisfy { Int($0) != nil }
    }

    /// 画面に出す日付（12/18（金））。
    func dateLabel(calendar: Calendar = .current) -> String? {
        let p = date.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3,
              let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        let weekday = calendar.component(.weekday, from: d) // 1 = 日曜
        let names = ["日", "月", "火", "水", "木", "金", "土"]
        return "\(p[1])/\(p[2])（\(names[(weekday - 1) % 7])）"
    }
}
