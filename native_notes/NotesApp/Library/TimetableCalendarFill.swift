import EventKit
import Foundation

// 1週の時間割を、カレンダーの授業の予定から自動で作る。
// 授業の予定は、Google カレンダー（iPad の「カレンダー」に Google のアカウントを入れたもの）など、
// この端末のカレンダーから読む（秘書・Duet が Classroom の時間割 PDF から入れている「総数」「古探」などの予定）。
// 学校の時間割は週ごとに変わるので、曜日ごとに「これから7日のうちいちばん近い日」、無ければ「過ぎた3週のうちいちばん新しい日」の
// 予定を使う。コマの時刻も予定の時刻から決める。設定の「カレンダーから時間割を入れる」がオンの時だけ動く。

/// 予定から時間割を組み立てる決まり（画面・カレンダーから切り離してテストする）。
enum TimetableCalendarBuilder {
    /// 授業とみなす予定の長さ（分）。部活・行事（2時間を超える）や面談（短い）を除く。
    static let classMinutes = 30...120
    /// 授業とみなす開始の時刻（分）。
    static let classStart = (7 * 60 + 30)...(17 * 60)
    /// その日を「授業の日」とみなす、授業らしい予定の数。
    static let minimumClassesPerDay = 2

    /// 授業らしい予定か（終日でなく、長さと時刻が授業の範囲で、【課題】などの札で始まらない）。
    static func isClassLike(_ event: ClassCalendarEvent) -> Bool {
        guard !event.isAllDay, classMinutes.contains(event.end - event.start), classStart.contains(event.start) else { return false }
        let title = event.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return false }
        return !["【", "[", "［", "‼", "🎷"].contains { title.hasPrefix($0) }
    }

    /// 予定の題名から、時間割に書く教科名（「GE GR📝Vintage助動詞」→「GE GR」、「数学（3限）」→「数学」）。
    static func subjectName(_ title: String) -> String {
        var out = ""
        for ch in title {
            if ch.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x2000 }) { break }
            if "(（【[［:：/／".contains(ch) { break }
            out.append(ch)
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = out.range(of: #"^第?[0-9０-９]+\s*(限目?|時間目|時限)\s*"#, options: .regularExpression) {
            out.removeSubrange(range)
        }
        return String(out.prefix(16)).trimmingCharacters(in: .whitespaces)
    }

    /// 曜日（0 = 月 … 5 = 土）ごとの、その日の予定から時間割を作る。授業らしい予定が1つも無ければ nil。
    static func build(days: [Int: [ClassCalendarEvent]]) -> WeeklyTimetable? {
        var classes: [Int: [ClassCalendarEvent]] = [:]
        for (day, events) in days {
            let list = events.filter(isClassLike).sorted { $0.start < $1.start }
            if list.count >= minimumClassesPerDay { classes[day] = list }
        }
        guard !classes.isEmpty else { return nil }
        // コマの時刻: 全部の曜日の開始時刻を、5分以内のものはまとめて並べる。
        var bells: [WeeklyTimetable.Bell] = []
        for event in classes.values.flatMap({ $0 }).sorted(by: { $0.start < $1.start }) {
            if let last = bells.last, abs(last.start - event.start) <= 5 {
                bells[bells.count - 1].end = max(last.end, event.end)
                continue
            }
            bells.append(WeeklyTimetable.Bell(start: event.start, end: event.end))
        }
        bells = Array(bells.prefix(WeeklyTimetable.maxPeriods))
        var table = WeeklyTimetable(bells: bells)
        for (day, list) in classes where WeeklyTimetable.weekdayNames.indices.contains(day) {
            for event in list {
                guard let period = bells.firstIndex(where: { abs($0.start - event.start) <= 5 }) else { continue }
                let name = subjectName(event.title)
                guard !name.isEmpty, table.subject(day: day, period: period).isEmpty else { continue }
                table.setSubject(name, day: day, period: period)
            }
        }
        return table.isEmpty ? nil : table
    }

    /// 曜日ごとに使う日を選ぶ: これから7日のいちばん近い日、無ければ過ぎた21日のいちばん新しい日（授業らしい予定がある日）。
    static func pickDays(eventsByDate: [(date: Date, weekdayIndex: Int, events: [ClassCalendarEvent])],
                         today: Date) -> [Int: [ClassCalendarEvent]] {
        var out: [Int: [ClassCalendarEvent]] = [:]
        let withClasses = eventsByDate.filter { $0.events.filter(isClassLike).count >= minimumClassesPerDay }
        for day in WeeklyTimetable.weekdayNames.indices {
            let candidates = withClasses.filter { $0.weekdayIndex == day }
            let upcoming = candidates.filter { $0.date >= today }.min { $0.date < $1.date }
            let past = candidates.filter { $0.date < today }.max { $0.date < $1.date }
            if let chosen = upcoming ?? past { out[day] = chosen.events }
        }
        return out
    }
}

extension HomeClassPreference {
    /// 最後にカレンダーから時間割を作った時刻。
    static let lastCalendarFillKey = "library.home.class.calendarFillAt"
}

/// カレンダーから時間割を作って入れる係。
@MainActor
enum TimetableCalendarFill {
    /// 自動で作り直す間隔（カレンダーが変わった時は、すぐ作り直す）。
    static let interval: TimeInterval = 3 * 60 * 60

    /// オンで、許可があり、前に作ってから時間がたっていれば作り直す。
    static func runIfNeeded(force: Bool = false, defaults: UserDefaults = .standard) {
        guard HomeClassPreference.usesCalendar(defaults), ClassCalendarSource.shared.isAuthorized else { return }
        let last = defaults.double(forKey: HomeClassPreference.lastCalendarFillKey)
        if !force, last > 0, Date().timeIntervalSince1970 - last < interval { return }
        _ = run(defaults: defaults)
    }

    /// 今すぐ作って入れる。入れたら true（授業の予定が見つからなければ、今の時間割はそのまま）。
    @discardableResult
    static func run(defaults: UserDefaults = .standard, calendar: Calendar = .current) -> Bool {
        defaults.set(Date().timeIntervalSince1970, forKey: HomeClassPreference.lastCalendarFillKey)
        let today = calendar.startOfDay(for: Date())
        guard let from = calendar.date(byAdding: .day, value: -21, to: today),
              let to = calendar.date(byAdding: .day, value: 8, to: today) else { return false }
        let byDate = ClassCalendarSource.shared.eventsByDay(from: from, to: to, calendar: calendar)
        let entries = byDate.compactMap { item -> (date: Date, weekdayIndex: Int, events: [ClassCalendarEvent])? in
            guard let index = WeeklyTimetable.dayIndex(weekday: calendar.component(.weekday, from: item.date)) else { return nil }
            return (item.date, index, item.events)
        }
        let picked = TimetableCalendarBuilder.pickDays(eventsByDate: entries, today: today)
        guard let table = TimetableCalendarBuilder.build(days: picked) else { return false }
        if table != HomeClassPreference.timetable(defaults) {
            HomeClassPreference.setTimetable(table, defaults)
        }
        return true
    }
}

extension ClassCalendarSource {
    /// from から to まで（to は含まない）の、日ごとの予定（許可が無ければ空）。
    func eventsByDay(from: Date, to: Date, calendar: Calendar = .current) -> [(date: Date, events: [ClassCalendarEvent])] {
        guard isAuthorized else { return [] }
        var out: [(date: Date, events: [ClassCalendarEvent])] = []
        var day = calendar.startOfDay(for: from)
        while day < to {
            out.append((day, uncachedEvents(on: day, calendar: calendar)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }
}
