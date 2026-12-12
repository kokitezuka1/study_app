import Foundation

/// 今日のブリーフ（家のサーバーが毎朝 kv `brief:{日付}` に書く）のうち、画面に出す部分。
struct DailyBrief: Equatable, Sendable {
    var date: String
    var headline = ""
    var praise: [String] = []
    var warnings: [String] = []

    var isEmpty: Bool { headline.isEmpty && praise.isEmpty && warnings.isEmpty }

    init(date: String, headline: String = "", praise: [String] = [], warnings: [String] = []) {
        self.date = date
        self.headline = headline
        self.praise = praise
        self.warnings = warnings
    }

    /// date の無いものは nil（今のアプリと同じ）。
    init?(json: JSONValue?) {
        guard let json, let date = json["date"]?.stringValue, !date.isEmpty else { return nil }
        self.date = date
        headline = json["headline"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        praise = json["praise"]?.trimmedStrings ?? []
        warnings = json["warnings"]?.trimmedStrings ?? []
    }
}

/// 日中に学校の重要な変更が見つかったときの知らせ（kv `briefChange:{日付}` {reason, at}）。
struct BriefChange: Equatable, Sendable {
    var reason: String
    var at: Date

    init(reason: String, at: Date) {
        self.reason = reason
        self.at = at
    }

    init?(json: JSONValue?) {
        guard let json, let reason = json["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty, let at = Self.parseAt(json["at"]) else { return nil }
        self.reason = reason
        self.at = at
    }

    /// ISO の文字列、またはエポックのミリ秒・秒。
    static func parseAt(_ v: JSONValue?) -> Date? {
        if let s = v?.stringValue { return AgendaTime.parse(s) }
        if let n = v?.numberValue {
            let i = Int64(n)
            return Date(millis: i < 100_000_000_000 ? i * 1000 : i)
        }
        return nil
    }
}

/// 今日のブリーフと、予定への影響の知らせ。
@MainActor
final class BriefService {
    let store: AgendaKVStore
    var now: () -> Date
    var calendar: Calendar

    init(store: AgendaKVStore, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.now = now
        self.calendar = calendar
    }

    private func changed() { NotificationCenter.default.post(name: .agendaDataChanged, object: nil) }

    var today: String { AgendaTime.dateKey(now(), calendar: calendar) }

    /// 今のアプリの箱は JSON の文字列で持っていた。どちらでも読む。
    private func json(_ key: String) -> JSONValue? {
        guard let raw = store.value(key) else { return nil }
        if let s = raw.stringValue { return try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }
        return raw
    }

    func receiveBrief(date: String, value: JSONValue?) {
        store.set(DailyBrief(json: value) == nil ? nil : value, for: "brief:\(date)")
        prune()
        changed()
    }

    func receiveChange(date: String, value: JSONValue?) {
        store.set(BriefChange(json: value) == nil ? nil : value, for: "briefChange:\(date)")
        changed()
    }

    /// 8日より古いものを端末から消す。
    func prune() {
        let limit = AgendaTime.addDays(today, -8, calendar: calendar)
        for key in store.allKeys {
            for prefix in ["brief:", "briefChange:", "briefChangeDismissed:"] where key.hasPrefix(prefix) {
                let rest = String(key.dropFirst(prefix.count))
                // 「brief:」は「briefChange:…」にも当たるので、日付の形のものだけ見る。
                if AgendaTime.day(rest) != nil, rest < limit { store.set(nil, for: key) }
            }
        }
    }

    func brief(for date: String) -> DailyBrief? { DailyBrief(json: json("brief:\(date)")) }

    /// 今日のブリーフ（無い・空なら nil）。
    var todayBrief: DailyBrief? {
        guard let b = brief(for: today), !b.isEmpty else { return nil }
        return b
    }

    func change(for date: String) -> BriefChange? { BriefChange(json: json("briefChange:\(date)")) }

    private func dismissed(_ date: String, _ change: BriefChange) -> Bool {
        guard let v = BriefChange.parseAt(store.value("briefChangeDismissed:\(date)")) else { return false }
        return change.at <= v
    }

    /// 予定への影響の知らせを出すか。今日の知らせがあり、いまの予定を作った後のもので、閉じていないとき。
    func pendingChange(date: String? = nil, agendaGeneratedAt: Date?) -> BriefChange? {
        let d = date ?? today
        guard let change = change(for: d), !dismissed(d, change) else { return nil }
        if let generated = agendaGeneratedAt, change.at <= generated { return nil }
        return change
    }

    /// 知らせを閉じる（その日の、その知らせまで。あとから新しい知らせが来れば、また出す）。
    func dismiss(date: String? = nil) {
        let d = date ?? today
        guard let change = change(for: d) else { return }
        store.set(.string(AgendaTime.utcISO(change.at)), for: "briefChangeDismissed:\(d)")
        changed()
    }
}

/// 「今日の復習」（暗記マーカー）を済ませたか。日付が変わると戻る。端末の中だけ（今のアプリの app_meta の reviewDone）。
@MainActor
final class ReviewDoneService {
    static let key = "reviewDone"
    static let legacyKey = "streak"

    let store: AgendaKVStore
    var now: () -> Date
    var calendar: Calendar

    init(store: AgendaKVStore, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.now = now
        self.calendar = calendar
    }

    private var raw: JSONValue? { store.value(Self.key) ?? store.value(Self.legacyKey) }

    /// 今日の復習を済ませたか（印が前の日のものなら false）。
    var todayReviewDone: Bool {
        guard let raw, raw["todayDate"]?.stringValue == AgendaTime.dateKey(now(), calendar: calendar) else { return false }
        return raw["todayReviewDone"]?.boolValue ?? false
    }

    /// 日付が変わっていたら印を戻す。
    func rolloverIfNeeded() {
        let today = AgendaTime.dateKey(now(), calendar: calendar)
        if raw?["todayDate"]?.stringValue == today { return }
        persist(done: false, date: today)
    }

    /// 「今日の復習」を終えたときに呼ぶ。
    func markReviewDone() {
        persist(done: true, date: AgendaTime.dateKey(now(), calendar: calendar))
        NotificationCenter.default.post(name: .agendaDataChanged, object: nil)
    }

    private func persist(done: Bool, date: String) {
        store.set(.object(["todayReviewDone": .bool(done), "todayDate": .string(date)]), for: Self.key)
    }
}

/// 朝のまとめ: ブリーフ（今日の一言・ほめること・気をつけること）・予定への影響の知らせ・今日の予定の進み・
/// やる問題・目標まであと何日・今週の受講を、1枚にまとめる。
struct MorningSummary: Equatable {
    enum Tone: Equatable { case normal, good, warning, alert }

    struct Line: Equatable {
        var symbol: String
        var text: String
        var tone: Tone
    }

    var headline = ""
    var change: BriefChange?
    var lines: [Line] = []

    var isEmpty: Bool { headline.isEmpty && change == nil && lines.isEmpty }

    /// ほめること・気をつけることは3つまで（今のアプリの BriefCard と同じ）。
    static let maxBriefLines = 3

    static func compose(
        brief: DailyBrief?,
        change: BriefChange?,
        agenda: Agenda?,
        isChecked: (String) -> Bool,
        assignmentsTodo: Int,
        goal: StudyGoal?,
        today: String,
        sapuriRemaining: Int,
        reviewDone: Bool?
    ) -> MorningSummary {
        var s = MorningSummary()
        s.change = change
        if let brief, !brief.isEmpty {
            s.headline = brief.headline
            s.lines += brief.praise.prefix(maxBriefLines).map { Line(symbol: "checkmark", text: $0, tone: .good) }
            s.lines += brief.warnings.prefix(maxBriefLines).map {
                Line(symbol: "exclamationmark.triangle.fill", text: $0, tone: .alert)
            }
        }
        if let agenda, !agenda.items.isEmpty {
            let p = agenda.progress(isChecked: isChecked)
            if p.allDone {
                s.lines.append(Line(symbol: "checkmark.seal.fill", text: "今日の予定はすべて終わりました", tone: .good))
            } else {
                var text = "今日の予定 \(p.done)/\(p.total) 完了"
                if let next = agenda.nextItem(isChecked: isChecked) { text += "・次は「\(next.item.task)」" }
                s.lines.append(Line(symbol: "list.bullet.circle", text: text, tone: .normal))
            }
        }
        if assignmentsTodo > 0 {
            s.lines.append(Line(symbol: "pencil.and.list.clipboard", text: "やる問題が\(assignmentsTodo)件あります", tone: .normal))
        }
        if let goal {
            let days = goal.daysLeft(from: today)
            let text = days == 0 ? "今日は「\(goal.title)」の日です" : "「\(goal.title)」まであと\(days)日"
            s.lines.append(Line(symbol: "flag.fill", text: text, tone: days <= 7 ? .warning : .normal))
        }
        if sapuriRemaining > 0 {
            s.lines.append(Line(symbol: "play.rectangle", text: "今週の受講が残り\(sapuriRemaining)講", tone: .normal))
        }
        if reviewDone == false {
            s.lines.append(Line(symbol: "highlighter", text: "今日の復習（暗記マーカー）はまだです", tone: .normal))
        }
        return s
    }
}
