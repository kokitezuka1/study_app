import Foundation

/// 目標の日（試験日など）。今のアプリの StudyGoal と同じキー（id・title・date・pinned）。
struct StudyGoal: Equatable, Sendable {
    var id: String
    var title: String
    /// その日（YYYY-MM-DD）。
    var date: String
    var pinned = false

    init(id: String, title: String, date: String, pinned: Bool = false) {
        self.id = id
        self.title = title
        self.date = date
        self.pinned = pinned
    }

    init(json: JSONValue, today: String) {
        id = json["id"]?.str ?? ""
        title = json["title"]?.str ?? ""
        // 読めない日付は今日（今のアプリと同じ）。日時が入っていても日付だけを使う。
        let raw = json["date"]?.str ?? ""
        date = AgendaTime.day(raw) != nil ? String(raw.prefix(10)) : today
        pinned = json["pinned"]?.boolValue == true
    }

    func toJSON() -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(id), "title": .string(title), "date": .string(date)]
        if pinned { o["pinned"] = .bool(true) }
        return .object(o)
    }

    /// 今日から数えて、あと何日か（当日は 0、過ぎていれば負）。
    func daysLeft(from today: String) -> Int {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let a = AgendaTime.day(today, calendar: utc), let b = AgendaTime.day(date, calendar: utc) else { return 0 }
        return utc.dateComponents([.day], from: a, to: b).day ?? 0
    }
}

/// 家庭教師（サーバーの goal_coach.py）の、目標ごとの分析（kv `goalCoach` の goals[id]）。
struct GoalCoach: Equatable, Sendable {
    var exam = ""
    var summary = ""
    var level = ""
    var sections = ""
    var weak: [String] = []
    var dailyMinutes: String?
    var dailyMenu: [String] = []
    var weekFocus = ""

    init(json: JSONValue?) {
        guard let json else { return }
        exam = json["exam"]?.str ?? ""
        summary = json["summary"]?.str ?? ""
        level = json["level"]?.str ?? ""
        if let s = json["sections"]?.objectValue {
            sections = s.keys.sorted().map { "\($0) \(s[$0]?.plainText ?? "")" }.joined(separator: "　")
        }
        weak = (json["weak"]?.arrayValue ?? []).map(\.plainText)
        if let m = json["daily_minutes"], m != .null { dailyMinutes = m.plainText }
        dailyMenu = (json["daily_menu"]?.arrayValue ?? []).map(\.plainText)
        weekFocus = json["week_focus"]?.str ?? ""
    }
}

/// 目標の日の一覧。端末に置き、kv `studyGoals`（{goals, updated}）で家のサーバー経由ですべての端末にそろえる。
@MainActor
final class StudyGoals {
    static let key = "studyGoals"
    static let coachKey = "goalCoach"

    let store: AgendaKVStore
    var remote: AgendaRemote
    var now: () -> Date
    var calendar: Calendar

    init(store: AgendaKVStore, remote: AgendaRemote = OfflineAgendaRemote(),
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.remote = remote
        self.now = now
        self.calendar = calendar
    }

    private func changed() { NotificationCenter.default.post(name: .agendaDataChanged, object: nil) }

    var today: String { AgendaTime.dateKey(now(), calendar: calendar) }

    /// 日付の近い順（同じ日は元の順）。
    var goals: [StudyGoal] {
        let list = store.value(Self.key)?["goals"]?.arrayValue ?? []
        let day = self.today
        return list.filter { $0.objectValue != nil }
            .map { StudyGoal(json: $0, today: day) }
            .enumerated()
            .sorted { $0.element.date != $1.element.date ? $0.element.date < $1.element.date : $0.offset < $1.offset }
            .map(\.element)
    }

    var upcoming: [StudyGoal] { goals.filter { $0.daysLeft(from: today) >= 0 } }
    /// 終わった目標（新しい順）。
    var past: [StudyGoal] { Array(goals.filter { $0.daysLeft(from: today) < 0 }.reversed()) }

    /// 出す目標: 印を付けたもの（まだ過ぎていなければ）、なければいちばん近い目標。
    var main: StudyGoal? {
        let up = upcoming
        return up.first(where: \.pinned) ?? up.first
    }

    func coach(for goalId: String) -> GoalCoach? {
        guard let entry = store.value(Self.coachKey)?["goals"]?[goalId], entry.objectValue != nil else { return nil }
        return GoalCoach(json: entry)
    }

    private func save(_ list: [StudyGoal]) {
        let value: JSONValue = .object([
            "goals": .array(list.map { $0.toJSON() }),
            "updated": .string(AgendaTime.utcISO(now())),
        ])
        store.set(value, for: Self.key)
        let remote = self.remote
        if remote.isConnected { Task { try? await remote.putKV(Self.key, value) } }
        changed()
    }

    @discardableResult
    func add(title: String, date: Date) -> StudyGoal {
        let micros = Int64(now().timeIntervalSince1970 * 1_000_000)
        let goal = StudyGoal(id: String(micros, radix: 36), title: title, date: AgendaTime.dateKey(date, calendar: calendar))
        save(goals + [goal])
        return goal
    }

    func update(_ goal: StudyGoal) { save(goals.map { $0.id == goal.id ? goal : $0 }) }
    func remove(_ id: String) { save(goals.filter { $0.id != id }) }
    /// 消した目標を、同じ id のまま戻す（元に戻す）。
    func restore(_ goal: StudyGoal) { save(goals.filter { $0.id != goal.id } + [goal]) }

    /// その目標をウィジェットに出す（もう一度押すと外す）。ほかの印は外れる。
    func pin(_ id: String) {
        guard let current = goals.first(where: { $0.id == id })?.pinned else { return }
        save(goals.map { var g = $0; g.pinned = $0.id == id && !current; return g })
    }

    /// kv `studyGoals` が届いた。手元より新しい（updated が大きい）ときだけ入れる。
    func receive(_ value: JSONValue?) {
        let mine = store.value(Self.key)?["updated"]?.str ?? ""
        let theirs = value?["updated"]?.str ?? ""
        if value != nil, theirs <= mine { return }
        store.set(value ?? .object(["goals": .array([]), "updated": .string(theirs)]), for: Self.key)
        changed()
    }

    func receiveCoach(_ value: JSONValue?) {
        store.set(value ?? .object([:]), for: Self.coachKey)
        changed()
    }
}
