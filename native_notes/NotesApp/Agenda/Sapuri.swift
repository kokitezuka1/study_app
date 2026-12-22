import Foundation

/// 講座の1講の、スタサプで確認できた状態。
enum SapuriStatus: String, CaseIterable, Sendable {
    case done, part, todo, unknown

    static func parse(_ v: JSONValue?) -> SapuriStatus {
        switch v?.stringValue {
        case "done": .done
        case "part": .part
        case "todo": .todo
        default: .unknown
        }
    }

    var short: String {
        switch self {
        case .done: "完了"
        case .part: "途中"
        case .todo: "未"
        case .unknown: "不明"
        }
    }

    var symbolName: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .part: "circle.lefthalf.filled"
        case .todo: "circle"
        case .unknown: "questionmark.circle"
        }
    }
}

struct SapuriLecture: Equatable, Sendable {
    var n: Int
    var name = ""
    /// スタサプ以外の教材で、その回にやる範囲（「p9〜24」など）。
    var range = ""
    var status = SapuriStatus.unknown
}

struct SapuriCourse: Equatable, Sendable {
    var key: String
    var label = ""
    var title = ""
    /// 非公開。ブラウザで開くとき以外には使わない（ログ・ほかの保存先に出さない）。
    var url = ""
    var missing = false
    /// スタサプ以外の教材（本・単語帳など）。範囲で出す。
    var selfOnly = false
    var lectures: [SapuriLecture] = []

    var displayLabel: String { !label.isEmpty ? label : (!title.isEmpty ? title : key) }
    var canOpen: Bool { !url.isEmpty }

    func lecture(_ n: Int) -> SapuriLecture? { lectures.first { $0.n == n } }

    /// その回の呼び名。スタサプは「第3講」、ほかの教材はやる範囲。
    func lectureTitle(_ n: Int) -> String {
        if !selfOnly { return "第\(n)講" }
        let range = lecture(n)?.range ?? ""
        return range.isEmpty ? "第\(n)回" : range
    }

    /// 呼び名に足す説明（スタサプの講義名）。範囲で出す教材は空。
    func lectureDetail(_ n: Int) -> String { selfOnly ? "" : (lecture(n)?.name ?? "") }
}

/// 週×講座の1マス。
struct SapuriCell: Equatable, Sendable {
    var lectures: [Int] = []
    var status: [SapuriStatus] = []
    var done = 0
    var part = 0
    var total = 0
    var ratio = 0.0

    static let empty = SapuriCell()

    func statusOf(_ n: Int) -> SapuriStatus {
        guard let i = lectures.firstIndex(of: n), i < status.count else { return .unknown }
        return status[i]
    }

    /// 過ぎた週の色分け用のまとめ。
    var overall: SapuriStatus {
        if total == 0 { return .unknown }
        if done >= total { return .done }
        if done > 0 || part > 0 { return .part }
        if !status.isEmpty, status.allSatisfy({ $0 == .unknown }) { return .unknown }
        return .todo
    }
}

struct SapuriWeek: Equatable, Sendable {
    /// 月曜の日付 YYYY-MM-DD。
    var start: String
    var label = ""
    var note = ""
    var cells: [String: SapuriCell] = [:]

    func cell(_ course: String) -> SapuriCell { cells[course] ?? .empty }

    /// 週の最終日（日曜）の日付キー。
    var end: String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .current
        return AgendaTime.day(start, calendar: c) == nil ? start : AgendaTime.addDays(start, 6, calendar: c)
    }
}

/// 受講予定表（kv `sapuri:schedule`。サーバーが作る）。
struct SapuriSchedule: Equatable, Sendable {
    var updated = ""
    var source = ""
    var legend: [String: String] = [:]
    var courses: [SapuriCourse] = []
    var weeks: [SapuriWeek] = []

    static let defaultLegend: [SapuriStatus: String] = [
        .done: "完了(スタサプで確認済み)", .part: "途中", .todo: "未", .unknown: "不明",
    ]

    func legendOf(_ s: SapuriStatus) -> String { legend[s.rawValue] ?? Self.defaultLegend[s] ?? s.short }
    func course(_ key: String) -> SapuriCourse? { courses.first { $0.key == key } }

    /// 欠けた項目があっても読めるところだけ読む。形が違えば nil。
    /// 講座の順は、サーバーの JSON の順（今のアプリと同じ）。JSON の文字列から読むときは `parse(text:)` を使う。
    static func parse(_ raw: JSONValue?, courseOrder: [String]? = nil) -> SapuriSchedule? {
        guard let raw, raw.objectValue != nil else { return nil }
        var s = SapuriSchedule()
        if let rc = raw["courses"]?.objectValue {
            let keys = (courseOrder?.filter { rc[$0] != nil } ?? []) + rc.keys.sorted().filter { !(courseOrder ?? []).contains($0) }
            for key in keys {
                guard let c = rc[key], c.objectValue != nil else { continue }
                var lectures: [SapuriLecture] = []
                for l in c["lectures"]?.arrayValue ?? [] {
                    guard l.objectValue != nil, let n = l["n"]?.numberValue else { continue }
                    let name = l["name"]?.str ?? ""
                    let given = l["range"]?.str ?? ""
                    lectures.append(SapuriLecture(
                        n: Int(n), name: name,
                        // 範囲が別に無ければ、名前の「11/30週: 」を除いた残りを範囲とみなす。
                        range: given.isEmpty ? Self.stripWeekPrefix(name) : given,
                        status: SapuriStatus.parse(l["status"])
                    ))
                }
                s.courses.append(SapuriCourse(
                    key: key, label: c["label"]?.str ?? "", title: c["title"]?.str ?? "",
                    url: c["url"]?.str ?? "", missing: c["missing"]?.boolValue == true,
                    selfOnly: c["self_only"]?.boolValue == true, lectures: lectures
                ))
            }
        }
        for w in raw["weeks"]?.arrayValue ?? [] {
            guard w.objectValue != nil else { continue }
            let start = w["start"]?.str ?? ""
            guard AgendaTime.day(start) != nil else { continue }
            var cells: [String: SapuriCell] = [:]
            for (key, c) in w["cells"]?.objectValue ?? [:] {
                guard c.objectValue != nil else { continue }
                let lectures = (c["lectures"]?.arrayValue ?? []).compactMap { $0.numberValue.map { Int($0) } }
                let status = (c["status"]?.arrayValue ?? []).map { SapuriStatus.parse($0) }
                let total = c["total"]?.numberValue.map { Int($0) } ?? lectures.count
                let done = c["done"]?.numberValue.map { Int($0) } ?? status.filter { $0 == .done }.count
                let part = c["part"]?.numberValue.map { Int($0) } ?? status.filter { $0 == .part }.count
                let ratio = c["ratio"]?.numberValue ?? (total == 0 ? 0 : Double(done) / Double(total))
                cells[key] = SapuriCell(lectures: lectures, status: status, done: done, part: part,
                                        total: total, ratio: min(max(ratio, 0), 1))
            }
            s.weeks.append(SapuriWeek(start: start, label: w["label"]?.str ?? "", note: w["note"]?.str ?? "", cells: cells))
        }
        s.updated = raw["updated"]?.str ?? ""
        s.source = raw["source"]?.str ?? ""
        for (k, v) in raw["legend"]?.objectValue ?? [:] {
            if let t = v.stringValue { s.legend[k] = t }
        }
        return s
    }

    /// JSON の文字列から読む。講座はサーバーが書いた順に並べる。
    static func parse(text: String) -> SapuriSchedule? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return nil }
        return parse(value, courseOrder: courseKeysInOrder(text))
    }

    /// `"courses": {"a": …, "b": …}` のキーを、書いてある順に拾う（辞書は順を持たないため）。
    static func courseKeysInOrder(_ text: String) -> [String] {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let courses = obj["courses"] as? [String: Any] else { return [] }
        // JSONSerialization も順を持たないので、本文の中の位置で並べる。
        guard let range = text.range(of: "\"courses\"") else { return courses.keys.sorted() }
        let tail = text[range.upperBound...]
        return courses.keys.sorted { a, b in
            let ia = tail.range(of: "\"\(a)\"")?.lowerBound ?? tail.endIndex
            let ib = tail.range(of: "\"\(b)\"")?.lowerBound ?? tail.endIndex
            return ia < ib
        }
    }

    static func stripWeekPrefix(_ name: String) -> String {
        guard let r = name.range(of: #"^\d{1,2}/\d{1,2}週[:：]\s*"#, options: .regularExpression) else { return name }
        return String(name[r.upperBound...])
    }

    /// 日本時間で今日を含む週（月曜はじまり）の月曜の日付キー。
    static func mondayKey(_ now: Date) -> String {
        var jst = Calendar(identifier: .gregorian)
        jst.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? TimeZone(secondsFromGMT: 9 * 3600)!
        let weekday = jst.component(.weekday, from: now) // 1=日 … 7=土
        let back = (weekday + 5) % 7 // 月=0, 火=1, … 日=6
        let monday = jst.date(byAdding: .day, value: -back, to: now) ?? now
        return AgendaTime.dateKey(monday, calendar: jst)
    }

    /// 今週の列の番号（予定表に今週が無ければ nil）。
    func currentWeekIndex(_ now: Date) -> Int? {
        let key = Self.mondayKey(now)
        return weeks.firstIndex { $0.start == key }
    }

    /// その日（YYYY-MM-DD）を含む週。
    func weekOf(date: String) -> SapuriWeek? {
        weeks.first { date >= $0.start && date <= $0.end }
    }
}

/// [3,4,5,8] → 「第3〜5・8講」。
enum SapuriText {
    static func lectures(_ list: [Int]) -> String {
        guard !list.isEmpty else { return "" }
        let sorted = list.sorted()
        var parts: [String] = []
        var start = sorted[0]
        var prev = start
        func flush() {
            parts.append(start == prev ? "\(start)" : (prev == start + 1 ? "\(start)・\(prev)" : "\(start)〜\(prev)"))
        }
        for n in sorted.dropFirst() {
            if n == prev + 1 {
                prev = n
            } else {
                flush()
                start = n
                prev = n
            }
        }
        flush()
        return "第\(parts.joined(separator: "・"))講"
    }

    /// マスの中の文字。スタサプは「第3〜5講」、ほかの教材はやる範囲。
    static func cell(_ course: SapuriCourse, _ cell: SapuriCell) -> String {
        course.selfOnly ? cell.lectures.map { course.lectureTitle($0) }.joined(separator: "・") : lectures(cell.lectures)
    }
}

/// 日々の予定に出す、今週の講義1つ。
struct SapuriPending: Equatable, Sendable {
    var course: SapuriCourse
    var n: Int
    var name: String
    var status: SapuriStatus
    var selfReported: Bool
    /// 前の週から持ち越した講なら、その週の月曜（YYYY-MM-DD）。今週の分は空。
    var carriedFrom = ""
    var verified: Bool { status == .done }
    var isCarried: Bool { !carriedFrom.isEmpty }
}

/// 受講予定表。kv `sapuri:schedule`（確認済みの状態）を読み、自己申告だけを kv `sapuri:selfReport` に書く。
/// 自己申告は表の色には影響しない。端末の中では `sapuri:selfReport:checked` / `:unchecked` に持つ（今のアプリと同じ）。
@MainActor
final class SapuriService {
    static let scheduleKey = "sapuri:schedule"
    static let selfReportKey = "sapuri:selfReport"

    let store: AgendaKVStore
    var remote: AgendaRemote
    var now: () -> Date
    var calendar: Calendar
    private var cached: SapuriSchedule??

    init(store: AgendaKVStore, remote: AgendaRemote = OfflineAgendaRemote(),
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.remote = remote
        self.now = now
        self.calendar = calendar
    }

    private func changed() { NotificationCenter.default.post(name: .agendaDataChanged, object: nil) }

    var schedule: SapuriSchedule? {
        if let cached { return cached }
        let raw = store.value(Self.scheduleKey)
        // 今のアプリの箱は JSON の文字列で持つ（講座の順もその文字列の順）。
        let s: SapuriSchedule?
        if let text = raw?.stringValue {
            s = SapuriSchedule.parse(text: text)
        } else {
            s = SapuriSchedule.parse(raw)
        }
        cached = .some(s)
        return s
    }

    /// サーバーの表を受け取る（新しいものだけ。nil は消えたとき）。
    /// 講座の順を保つため、JSON の文字列のまま持てるときは文字列で渡す。
    func receiveSchedule(_ value: JSONValue?, text: String? = nil) {
        if let value {
            let mine = schedule?.updated ?? ""
            let theirs = value["updated"]?.str ?? ""
            if theirs < mine { return }
            if let text {
                store.set(.string(text), for: Self.scheduleKey)
            } else if let data = try? JSONEncoder().encode(value) {
                store.set(.string(String(decoding: data, as: UTF8.self)), for: Self.scheduleKey)
            }
        } else {
            store.set(nil, for: Self.scheduleKey)
        }
        cached = nil
        changed()
    }

    var checked: [String: String] { store.value("\(Self.selfReportKey):checked")?.stringMap ?? [:] }
    var unchecked: [String: String] { store.value("\(Self.selfReportKey):unchecked")?.stringMap ?? [:] }

    func payload() -> JSONValue {
        var o: [String: JSONValue] = ["checked": .from(checked)]
        if !unchecked.isEmpty { o["unchecked"] = .from(unchecked) }
        return .object(o)
    }

    /// kv `sapuri:selfReport` が届いた。手元にしか無い変更があれば true（送り返す）。
    @discardableResult
    func receiveSelfReport(_ value: JSONValue?) -> Bool {
        let rc = value?["checked"]?.stringMap ?? [:]
        let ru = value?["unchecked"]?.stringMap ?? [:]
        let merged = CheckMerge.merge(localChecked: checked, localUnchecked: unchecked, remoteChecked: rc, remoteUnchecked: ru)
        store.set(.from(merged.checked), for: "\(Self.selfReportKey):checked")
        store.set(.from(merged.unchecked), for: "\(Self.selfReportKey):unchecked")
        changed()
        return CheckMerge.differs(merged.checked, rc) || merged.unchecked.count != ru.count
    }

    static func lectureId(_ course: String, _ n: Int) -> String { "\(course)#\(n)" }

    func isSelfReported(_ course: String, _ n: Int) -> Bool { checked[Self.lectureId(course, n)] != nil }

    /// 自己申告の印を付ける / 外す（2回実行しても同じ）。表の色は変えない。
    func setSelfReported(_ course: String, _ n: Int, _ done: Bool) {
        if isSelfReported(course, n) == done { return }
        let id = Self.lectureId(course, n)
        let stamp = AgendaTime.localISO(now(), calendar: calendar)
        var c = checked
        var u = unchecked
        if done {
            c[id] = stamp
            u.removeValue(forKey: id)
        } else {
            c.removeValue(forKey: id)
            u[id] = stamp
        }
        store.set(.from(c), for: "\(Self.selfReportKey):checked")
        store.set(.from(u), for: "\(Self.selfReportKey):unchecked")
        let body = payload()
        let remote = self.remote
        if remote.isConnected { Task { try? await remote.putKV(Self.selfReportKey, body) } }
        changed()
    }

    /// 1マスで、自分で完了にした講（スタサプではまだ完了でないもの）の数。
    func selfDone(_ cell: SapuriCell, course: String) -> Int {
        cell.lectures.filter { cell.statusOf($0) != .done && isSelfReported(course, $0) }.count
    }

    /// 講座のページの URL（開くときだけに使う）。
    func courseURL(_ key: String) -> URL? {
        guard let c = schedule?.course(key), c.canOpen else { return nil }
        return URL(string: c.url)
    }

    /// その日を含む週の講義（スタサプでの状態つき）。
    /// 前の週までに終わらなかった講（スタサプで完了でも自己申告でもないもの）は、今週の分の前に持ち越して出す
    /// （12/22 本人「未達の部分は来週に持ち越して進めるようにして」）。表（サーバーの受講予定表）は変えない。
    func pending(for date: String) -> [SapuriPending] {
        guard let s = schedule, let week = s.weekOf(date: date) else { return [] }
        var out: [SapuriPending] = []
        for c in s.courses {
            let cell = week.cell(c.key)
            let thisWeek = Set(cell.lectures)
            var seen = Set<Int>()
            // 古い週から順に、終わっていない講を持ち越す（同じ講が2つの週にあれば古い方の1回だけ）。
            for past in s.weeks where past.start < week.start {
                let old = past.cell(c.key)
                for n in old.lectures where !thisWeek.contains(n) && !seen.contains(n) {
                    let status = old.statusOf(n)
                    let doneOnServer = status == .done || c.lecture(n)?.status == .done
                    guard !doneOnServer, !isSelfReported(c.key, n) else { continue }
                    seen.insert(n)
                    out.append(SapuriPending(course: c, n: n, name: c.lecture(n)?.name ?? "",
                                             status: status, selfReported: false, carriedFrom: past.start))
                }
            }
            for n in cell.lectures {
                out.append(SapuriPending(course: c, n: n, name: c.lecture(n)?.name ?? "",
                                         status: cell.statusOf(n), selfReported: isSelfReported(c.key, n)))
            }
        }
        return out
    }

    /// 持ち越しの印（「12/7の週から」）。
    nonisolated static func carriedLabel(_ start: String) -> String {
        let parts = start.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return "前の週から" }
        return "\(m)/\(d)の週から持ち越し"
    }

    /// 予定の画面に出す今週の受講: 過ぎた週なら空。まだ確認されていないものを先に。
    func agendaSection(for date: String) -> (remaining: [SapuriPending], verified: [SapuriPending])? {
        guard let s = schedule, let week = s.weekOf(date: date) else { return nil }
        if week.end < SapuriSchedule.mondayKey(now()) { return nil }
        let all = pending(for: date)
        if all.isEmpty { return nil }
        return (all.filter { !$0.verified }, all.filter(\.verified))
    }
}
