import Foundation

// 通知の予定の決め方（今のアプリの notification_service.dart と同じ決まり）。画面にも通知の仕組みにも触らない純粋な計算。
//
// - 毎日の「今日の復習」: 決めた時刻に毎日（既定 20:00、オフ）。
// - 学習マネージャーの予定: 今日・明日・あさっての予定の、これから始まる時間帯ごとに、始まる N 分前に1つ。
//   すべてチェック済みの時間帯は知らせない。時刻の無い「今日のタスク」の方式では、最優先（kind が must）が
//   残っていれば 20:00 に1度だけ知らせる。通知の番号は 100〜199（100件まで）。

/// 通知の設定。保存の形は今のアプリ（app_meta の notification_settings）と同じキー。
struct ReminderSettings: Codable, Equatable, Sendable {
    static let defaultsKey = "notification_settings"

    var enabled = false
    var hour = 20
    var minute = 0
    /// 予定の通知（JSON のキーは agenda）。
    var agenda = false
    /// 予定の通知を始まる何分前に出すか（0 なら時間ちょうど）。
    var agendaLead = 0
    /// 予定の通知をオンにするか、一度聞いたか。
    var agendaAsked = false

    init(enabled: Bool = false, hour: Int = 20, minute: Int = 0, agenda: Bool = false, agendaLead: Int = 0, agendaAsked: Bool = false) {
        self.enabled = enabled
        self.hour = hour
        self.minute = minute
        self.agenda = agenda
        self.agendaLead = agendaLead
        self.agendaAsked = agendaAsked
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, hour, minute, agenda, agendaLead, agendaAsked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        hour = (try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? 20
        minute = (try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? 0
        agenda = (try? c.decodeIfPresent(Bool.self, forKey: .agenda)) ?? false
        agendaLead = (try? c.decodeIfPresent(Int.self, forKey: .agendaLead)) ?? 0
        agendaAsked = (try? c.decodeIfPresent(Bool.self, forKey: .agendaAsked)) ?? false
    }

    static func load(_ defaults: UserDefaults = .standard) -> ReminderSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(ReminderSettings.self, from: data) else {
            return ReminderSettings()
        }
        return settings
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// 予定の1項目（学習マネージャーの AgendaItem のうち、通知に使う分）。
struct AgendaAlertItem: Equatable, Sendable {
    var id: String
    var subject: String
    var task: String
    var minutes: Int

    init(id: String, subject: String = "", task: String, minutes: Int = 0) {
        self.id = id
        self.subject = subject
        self.task = task
        self.minutes = minutes
    }
}

/// 予定の1つの時間帯（AgendaBlock のうち、通知に使う分）。
struct AgendaAlertBlock: Equatable, Sendable {
    var id: String
    /// 時間帯の名前（「朝」「放課後」など）。
    var slot: String
    /// 始まる時刻「06:30」。今日のタスクの方式では空。
    var start: String
    /// 「must」は最優先。
    var kind: String
    var items: [AgendaAlertItem]

    init(id: String, slot: String, start: String, kind: String = "", items: [AgendaAlertItem]) {
        self.id = id
        self.slot = slot
        self.start = start
        self.kind = kind
        self.items = items
    }
}

/// 予約する予定の通知1つ。
struct AgendaAlertPlan: Equatable, Sendable {
    /// 通知の番号（100〜199）。
    var number: Int
    var fireDate: Date
    var title: String
    var body: String
    /// 押したときの目印「agenda:日付:時間帯ID」。
    var payload: String

    var identifier: String { ReminderSchedule.agendaIdentifier(number) }
}

enum ReminderSchedule {
    static let reminderIdentifier = "daily-review-reminder"
    static let reminderTitle = "今日の復習の時間です"
    static let reminderBody = "プリントノートを開いて、間違えた問題を復習しましょう"
    /// 今日のタスクの方式で、最優先が残っているときに知らせる時刻。
    static let mustReminderTime = "20:00"
    static let agendaIdBase = 100
    static let agendaIdCount = 100
    /// 予定の通知の「何分前」の選択肢。
    static let leadChoices = [0, 5, 10, 15, 30]
    /// iOS が覚えておく、まだ出していない通知の数の上限（これを超えた分は黙って捨てられる）。
    static let pendingLimit = 64

    /// 予定の通知に使える数。毎日の復習の通知がオンならその1つを残し、上限を超えないようにする。
    static func agendaBudget(dailyReminder: Bool) -> Int {
        max(0, min(agendaIdCount, pendingLimit - (dailyReminder ? 1 : 0)))
    }

    static func agendaIdentifier(_ number: Int) -> String { "agenda-\(number)" }

    /// 予定の通知の識別子すべて（予約し直す前に消す）。
    static var allAgendaIdentifiers: [String] {
        (agendaIdBase..<(agendaIdBase + agendaIdCount)).map(agendaIdentifier)
    }

    /// 日本の暦（端末の時間帯）。
    static func localCalendar(timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// 次にその時刻になる時（今日のその時刻が過ぎていれば明日）。今日のその時刻ちょうどなら今日。
    static func nextInstance(hour: Int, minute: Int, after now: Date, calendar: Calendar) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        let today = calendar.date(from: parts) ?? now
        if today < now {
            return calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        }
        return today
    }

    /// 「YYYY-MM-DD」（学習マネージャーの dateKey と同じ）。
    static func dateKey(_ date: Date, calendar: Calendar) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    /// 「06:30」を `day` の日のその時刻にする（読めなければ nil）。先頭が「H:MM」か「HH:MM」なら後ろは無視する。
    static func parseTime(_ text: String, on day: Date, calendar: Calendar) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let hourText = trimmed[..<colon]
        let rest = trimmed[trimmed.index(after: colon)...]
        guard (1...2).contains(hourText.count), hourText.allSatisfy(\.isASCIIDigit),
              rest.count >= 2 else { return nil }
        let minuteText = rest.prefix(2)
        guard minuteText.allSatisfy(\.isASCIIDigit),
              let hour = Int(hourText), let minute = Int(minuteText),
              hour <= 23, minute <= 59 else { return nil }
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        return calendar.date(from: parts)
    }

    /// 予定の通知を決める。`agendaFor` は日付「YYYY-MM-DD」の予定（無ければ nil）、
    /// `isChecked` はその日のその項目が済んでいるか。結果は時刻の早い順。
    /// `maxCount` を超える分は、時刻の遅いものから捨てる（iOS の 64 件の上限に収めるため）。
    static func agendaPlans(
        now: Date,
        lead: Int,
        calendar: Calendar,
        maxCount: Int = agendaIdCount,
        agendaFor: (String) -> [AgendaAlertBlock]?,
        isChecked: (String, String) -> Bool
    ) -> [AgendaAlertPlan] {
        var plans: [AgendaAlertPlan] = []
        var index = 0
        let startOfToday = calendar.startOfDay(for: now)
        dayLoop: for offset in 0..<3 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
            let date = dateKey(day, calendar: calendar)
            guard let blocks = agendaFor(date) else { continue }
            for block in blocks {
                let remind = block.start.isEmpty && block.kind == "must"
                guard let start = parseTime(remind ? mustReminderTime : block.start, on: day, calendar: calendar) else { continue }
                let at = remind ? start : start.addingTimeInterval(-Double(lead) * 60)
                let left = block.items.filter { !isChecked(date, $0.id) }
                if at <= now || left.isEmpty { continue }
                if index >= agendaIdCount { break dayLoop }
                let body = left.map { item -> String in
                    var parts: [String] = []
                    if !item.subject.isEmpty { parts.append(item.subject) }
                    parts.append(item.task)
                    if item.minutes > 0 { parts.append("(\(item.minutes)分)") }
                    return parts.joined(separator: " ")
                }.joined(separator: "\n")
                let title: String
                if remind {
                    title = "今日の最優先のタスクがあと\(left.count)個"
                } else if lead > 0 {
                    title = "\(lead)分後 \(block.start) \(block.slot)"
                } else {
                    title = "\(block.start) \(block.slot)"
                }
                plans.append(AgendaAlertPlan(
                    number: agendaIdBase + index,
                    fireDate: at,
                    title: title,
                    body: body,
                    payload: "agenda:\(date):\(block.id)"
                ))
                index += 1
            }
        }
        // 同じ時刻どうしは元の順（安定な並べ替え）。
        let sorted = plans.enumerated()
            .sorted { $0.element.fireDate == $1.element.fireDate ? $0.offset < $1.offset : $0.element.fireDate < $1.element.fireDate }
            .map(\.element)
        return Array(sorted.prefix(max(0, maxCount)))
    }

    /// 予定の上に出す「次の通知 12/13 07:30 ・ 07:30 朝」（今日なら日付を付けない）。
    static func nextAlertText(date: Date, title: String, now: Date, calendar: Calendar) -> String {
        let p = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let day = calendar.isDate(date, inSameDayAs: now) ? "" : "\(p.month ?? 0)/\(p.day ?? 0) "
        return "次の通知 \(day)" + String(format: "%02d:%02d", p.hour ?? 0, p.minute ?? 0) + " ・ \(title)"
    }

    /// 予約し直すかを決める指紋（前と同じなら予約し直さない）。
    static func signature(_ plans: [AgendaAlertPlan]) -> String {
        plans.map { "\($0.number)|\($0.fireDate.timeIntervalSince1970)|\($0.title)|\($0.body)|\($0.payload)" }
            .joined(separator: ";")
    }
}

/// 予定の通知を押したときの行き先（目印「agenda:日付:時間帯ID」。今のアプリの _openAgendaFromPayload と同じ読み方）。
struct AgendaNotificationTarget: Equatable, Sendable {
    /// 日付（YYYY-MM-DD）。無ければ今日。
    var date: String?
    /// 時間帯の id。空ならいま・次の時間帯。
    var block: String

    init(date: String?, block: String) {
        self.date = date
        self.block = block
    }

    /// 予定の通知でなければ nil（毎日の復習の「review」など）。
    init?(payload: String) {
        guard payload.hasPrefix("agenda") else { return nil }
        let parts = payload.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        date = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        block = parts.count > 2 ? parts[2...].joined(separator: ":") : ""
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
