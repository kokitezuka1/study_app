import EventKit
import Foundation

/// 授業に合わせたノート（Library/HomeLayout.swift の HomeClassBoost）の設定と時間割（この端末だけ）。
///
/// 今のアプリにも、この Swift 版にも、授業の時間割のデータは無い（「受講予定表」はスタディサプリの講座の予定、
/// 家のサーバーの予定（/ai/agenda）は勉強の項目で、授業の時刻と教科は届かない）。
/// そこで、1週の時間割をここに入れてもらい、入れていればカレンダー（Google カレンダーを端末に入れていれば、
/// 時間割の予定）も読む。
enum HomeClassPreference {
    static let disabledKey = "library.home.class.disabled"
    static let leadKey = "library.home.class.lead"
    static let calendarKey = "library.home.class.calendar"
    static let timetableKey = "library.home.class.timetable"
    static let mappingKey = "library.home.class.mapping"

    /// 設定・時間割・教科ごとのノートが変わった（ホームを描き直す）。
    static let didChange = Notification.Name("HomeClassPreferenceDidChange")

    /// 授業に合わせてノートを前に出すか（決めていなければ出す）。
    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool { !defaults.bool(forKey: disabledKey) }
    static func setEnabled(_ value: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(!value, forKey: disabledKey)
        changed()
    }

    /// 次の授業を何分前から出すか（0 は「休み時間はいつも」。HomeClassClock.leadChoices）。
    static func leadMinutes(_ defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: leadKey)
        return HomeClassClock.leadChoices.contains(value) ? value : 0
    }
    static func setLeadMinutes(_ value: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: leadKey)
        changed()
    }

    /// カレンダーの授業の予定も読むか（決めていなければ読まない）。
    static func usesCalendar(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: calendarKey) }
    static func setUsesCalendar(_ value: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: calendarKey)
        changed()
    }

    static func timetable(_ defaults: UserDefaults = .standard) -> WeeklyTimetable {
        guard let data = defaults.data(forKey: timetableKey),
              let table = try? JSONDecoder().decode(WeeklyTimetable.self, from: data) else { return WeeklyTimetable() }
        return table
    }
    static func setTimetable(_ table: WeeklyTimetable, _ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(table) else { return }
        defaults.set(data, forKey: timetableKey)
        changed()
    }

    static func mapping(_ defaults: UserDefaults = .standard) -> ClassNoteMapping {
        guard let data = defaults.data(forKey: mappingKey),
              let mapping = try? JSONDecoder().decode(ClassNoteMapping.self, from: data) else { return ClassNoteMapping() }
        return mapping
    }
    static func setMapping(_ mapping: ClassNoteMapping, _ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(mapping) else { return }
        defaults.set(data, forKey: mappingKey)
        changed()
    }

    private static func changed() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// ノートを開いた1回ずつの記録（この端末だけ。授業の時間に開いたノートを覚えるのに使う）。
/// 値は `[{id, t}]`（t は 1970年からの秒）。新しい方から maxEntries 件だけ残す。
/// 同じノートを続けて開き直した時（minGap より短い間）は1回に数える。
enum NoteOpenLog {
    static let defaultsKey = "notes.openLog"
    static let maxEntries = 300
    static let minGap: TimeInterval = 30 * 60

    static func all(defaults: UserDefaults = .standard) -> [NoteOpenEvent] {
        guard let raw = defaults.array(forKey: defaultsKey) else { return [] }
        return raw.compactMap { value -> NoteOpenEvent? in
            guard let entry = value as? [String: Any], let id = entry["id"] as? String, !id.isEmpty,
                  let seconds = (entry["t"] as? NSNumber)?.doubleValue else { return nil }
            return NoteOpenEvent(noteID: id, at: Date(timeIntervalSince1970: seconds))
        }
    }

    static func record(noteID: String, at date: Date = Date(), defaults: UserDefaults = .standard) {
        guard !noteID.isEmpty else { return }
        var events = all(defaults: defaults)
        if let last = events.last(where: { $0.noteID == noteID }), abs(date.timeIntervalSince(last.at)) < minGap { return }
        events.append(NoteOpenEvent(noteID: noteID, at: date))
        if events.count > maxEntries { events = Array(events.suffix(maxEntries)) }
        let raw: [[String: Any]] = events.map { ["id": $0.noteID, "t": $0.at.timeIntervalSince1970] }
        defaults.set(raw, forKey: defaultsKey)
    }

    static func forget(noteID: String, defaults: UserDefaults = .standard) {
        let events = all(defaults: defaults)
        let kept = events.filter { $0.noteID != noteID }
        guard kept.count != events.count else { return }
        let raw: [[String: Any]] = kept.map { ["id": $0.noteID, "t": $0.at.timeIntervalSince1970] }
        defaults.set(raw, forKey: defaultsKey)
    }
}

/// カレンダー（EventKit）から、その日の予定を読む。許可は設定の画面で「カレンダーの授業も使う」を入れた時にだけ求める。
/// 読んだ予定は日ごとに覚え、カレンダーが変わった時・10分たった時に読み直す（ホームは1分ごとに見直すため）。
@MainActor
final class ClassCalendarSource {
    static let shared = ClassCalendarSource()

    private var store: EKEventStore?
    private var cache: (day: String, at: Date, events: [ClassCalendarEvent])?
    private var observer: NSObjectProtocol?
    private static let cacheLifetime: TimeInterval = 10 * 60

    private init() {}

    /// 読む許可があるか。
    var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// まだ決めていないか（許可を求めるダイアログを出せるか）。
    var canAsk: Bool {
        EKEventStore.authorizationStatus(for: .event) == .notDetermined
    }

    private func eventStore() -> EKEventStore {
        if let store { return store }
        let made = EKEventStore()
        store = made
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: made, queue: .main) { _ in
            MainActor.assumeIsolated {
                ClassCalendarSource.shared.cache = nil
                // カレンダーが変わった（秘書が来週の時間割を入れた など）: 時間割を作り直す。
                TimetableCalendarFill.runIfNeeded(force: true)
                NotificationCenter.default.post(name: HomeClassPreference.didChange, object: nil)
            }
        }
        return made
    }

    /// 許可を求める（終わったら done。許可されたか）。
    func requestAccess(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        let store = eventStore()
        ClassCalendarBridge.requestAccess(store) { granted in
            Task { @MainActor in
                ClassCalendarSource.shared.cache = nil
                done(granted)
            }
        }
    }

    /// その日の予定（許可が無ければ空）。
    func events(on date: Date, calendar: Calendar = .current, now: Date = Date()) -> [ClassCalendarEvent] {
        guard isAuthorized else { return [] }
        let key = AgendaTime.dateKey(date, calendar: calendar)
        if let cache, cache.day == key, now.timeIntervalSince(cache.at) < Self.cacheLifetime { return cache.events }
        let found = uncachedEvents(on: date, calendar: calendar)
        cache = (day: key, at: now, events: found)
        return found
    }

    /// その日の予定を、覚えておいた分を使わずに読む（許可が無ければ空。時間割を作る時に使う）。
    func uncachedEvents(on date: Date, calendar: Calendar = .current) -> [ClassCalendarEvent] {
        guard isAuthorized else { return [] }
        let store = eventStore()
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        var found: [ClassCalendarEvent] = []
        for event in store.events(matching: predicate) {
            guard let from = event.startDate, let to = event.endDate else { continue }
            let startMinutes = Int(from.timeIntervalSince(start) / 60)
            let endMinutes = Int(to.timeIntervalSince(start) / 60)
            found.append(ClassCalendarEvent(title: event.title ?? "", start: startMinutes, end: endMinutes, isAllDay: event.isAllDay))
        }
        return found
    }
}

/// EventKit の完了の呼び出しは裏のスレッドから来るので、画面の側（MainActor）の決まりに縛られない所で受ける。
enum ClassCalendarBridge {
    static func requestAccess(_ store: EKEventStore, done: @escaping @Sendable (Bool) -> Void) {
        store.requestFullAccessToEvents { granted, _ in
            done(granted)
        }
    }
}

/// 今の授業・次の授業と、前に出すノートを集める（ホームと設定の画面から使う）。
@MainActor
enum HomeClassCollector {
    /// 今日の授業（カレンダーに授業があればそれ、無ければ1週の時間割）。
    static func todayPeriods(documents: [StudyDocument], now: Date = Date(), calendar: Calendar = .current) -> [ClassPeriod] {
        let weekly = HomeClassPreference.timetable()
        let weekday = calendar.component(.weekday, from: now)
        var events: [ClassCalendarEvent] = []
        if HomeClassPreference.usesCalendar() {
            events = ClassCalendarSource.shared.events(on: now, calendar: calendar, now: now)
        }
        var known = Set(weekly.subjects.map { SubjectName.canonical($0) })
        for note in documents where !note.subject.isEmpty {
            known.insert(SubjectName.canonical(note.subject))
        }
        known.remove("")
        return ClassTimetableResolver.periods(weekly: weekly, weekday: weekday, calendarEvents: events, knownSubjects: known)
    }

    /// 授業に合わせて選ぶ（切っている時・授業の時間でない時・合うノートが無い時は nil）。
    static func pick(documents: [StudyDocument], openedAt: [String: Date], now: Date = Date(),
                     calendar: Calendar = .current) -> HomeClassPick? {
        guard HomeClassPreference.isEnabled() else { return nil }
        let periods = todayPeriods(documents: documents, now: now, calendar: calendar)
        guard !periods.isEmpty else { return nil }
        let events = HomeClassBoost.mergedEvents(log: NoteOpenLog.all(), openedAt: openedAt)
        let history = HomeClassBoost.historyCounts(events: events, timetable: HomeClassPreference.timetable(), calendar: calendar)
        return HomeClassPick.make(
            periods: periods,
            nowMinutes: HomeNow.minutes(of: now, calendar: calendar),
            leadMinutes: HomeClassPreference.leadMinutes(),
            documents: documents,
            mapping: HomeClassPreference.mapping(),
            history: history,
            openedAt: openedAt
        )
    }
}
