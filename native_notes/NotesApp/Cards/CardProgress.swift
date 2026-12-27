import Foundation

// カード1枚の覚え具合。今のアプリの CardProgress と同じ短いキー（st, df, ph, due, d, last, t, n, w）で
// 読み書きする。家のサーバーには kv `cardProgress:{束}:{端末}` に {"cards": {カードid: 覚え具合}} で置く。
// 端末ごとに書き、読むときにカードごとに新しいほう（t）を使う（書き込みがぶつからないように）。

struct CardProgress: Equatable, Sendable {
    var stability = 0.0
    var difficulty = 0.0
    var phase: CardState = .newCard
    /// 次に出す時刻・最後に答えた時刻（ミリ秒）。
    var due: Int64 = 0
    var last: Int64 = 0
    /// 端末どうしで新しいほうを使うための時刻（ミリ秒）。
    var touched: Int64 = 0
    var reps = 0
    /// 「もう一度」を押した回数。
    var lapses = 0
    /// この形に無い項目。読んだまま書き戻す。
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["st", "df", "ph", "due", "d", "last", "t", "n", "w"]

    var isNew: Bool { reps == 0 }
    /// 1週間以上たっても思い出せる見込み。
    var learned: Bool { stability >= 7 }
    var weak: Bool { lapses >= 2 && stability < 21 }

    var memory: FsrsMemory? { isNew ? nil : FsrsMemory(stability: stability, difficulty: difficulty) }

    /// 出す時期が来ているか。ふだんはその日の終わりまでに来るものを含めるが、
    /// 「もう一度」のあとの学び直し（10分後など）は、その時刻が来るまで出さない。
    func isDue(_ now: Date, calendar: Calendar = .current) -> Bool {
        if isNew { return false }
        if phase == .learning || phase == .relearning { return due <= now.millis }
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        return due < end.millis
    }

    init(stability: Double = 0, difficulty: Double = 0, phase: CardState = .newCard, due: Int64 = 0,
         last: Int64 = 0, touched: Int64 = 0, reps: Int = 0, lapses: Int = 0) {
        self.stability = stability
        self.difficulty = difficulty
        self.phase = phase
        self.due = due
        self.last = last
        self.touched = touched
        self.reps = reps
        self.lapses = lapses
    }

    init(json: JSONValue) {
        let o = json.objectValue ?? [:]
        stability = o["st"]?.numberValue ?? 0
        difficulty = o["df"]?.numberValue ?? 0
        let ph = o["ph"]?.intValue ?? 0
        phase = CardState(rawValue: min(max(ph, 0), CardState.allCases.count - 1)) ?? .newCard
        due = Int64(o["due"]?.numberValue ?? 0)
        last = Int64(o["last"]?.numberValue ?? 0)
        touched = Int64(o["t"]?.numberValue ?? 0)
        reps = o["n"]?.intValue ?? 0
        lapses = o["w"]?.intValue ?? 0
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    func json(calendar: Calendar = .current) -> JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["st"] = .number(Self.rounded3(stability))
        o["df"] = .number(Self.rounded3(difficulty))
        o["ph"] = .number(Double(phase.rawValue))
        o["due"] = .number(Double(due))
        // 家のサーバー（学習マネージャー）が読みやすいように、日付も入れる。
        o["d"] = .string(due == 0 ? "" : CardDates.dateKey(Date(millis: due), calendar: calendar))
        o["last"] = .number(Double(last))
        o["t"] = .number(Double(touched))
        o["n"] = .number(Double(reps))
        o["w"] = .number(Double(lapses))
        return .object(o)
    }

    private static func rounded3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}

enum CardDates {
    /// YYYY-MM-DD（その端末の日付）。今のアプリの AgendaService.dateKey と同じ。
    static func dateKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

extension Date {
    var millis: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
    init(millis: Int64) { self.init(timeIntervalSince1970: TimeInterval(millis) / 1000) }
}

enum CardScheduling {
    private static func elapsed(_ p: CardProgress, _ now: Date) -> TimeInterval {
        p.last == 0 ? 0 : now.timeIntervalSince(Date(millis: p.last))
    }

    /// 束の種類（pace）と出す量（priority）に合わせた間隔。cardId があれば、同じ日に固まらないよう少しずらす。
    private static func interval(_ p: CardProgress, grade: ReviewGrade, now: Date,
                                 pace: ReviewPace, priority: ReviewPriority, cardId: String?) -> FsrsResult {
        let s = pace.scheduler(priority)
        var result = s.review(memory: p.memory, state: p.phase, elapsed: elapsed(p, now), grade: grade)
        guard grade != .again else { return result }
        var days = Int((result.interval / FsrsScheduler.day).rounded())
        if p.isNew, let cap = pace.firstIntervalCapDays(grade) { days = min(days, cap) }
        // 苦手なカード（何度も忘れた・難しい）は、次に出すまでを短くする。
        days = ReviewPace.weaknessAdjustedDays(days, lapses: p.lapses, difficulty: result.memory.difficulty, grade: grade)
        if let cardId {
            days = ReviewPace.fuzzedDays(days, cardId: cardId, reps: p.reps + 1, maximum: s.maximumIntervalDays)
        }
        result.interval = TimeInterval(max(days, 1)) * FsrsScheduler.day
        return result
    }

    /// 答えを反映した、次の覚え具合。
    static func schedule(_ p: CardProgress, grade: ReviewGrade, now: Date,
                         pace: ReviewPace = .standard, priority: ReviewPriority = .normal,
                         cardId: String? = nil) -> CardProgress {
        let result = interval(p, grade: grade, now: now, pace: pace, priority: priority, cardId: cardId)
        let t = now.millis
        var next = CardProgress(
            stability: result.memory.stability,
            difficulty: result.memory.difficulty,
            phase: result.state,
            due: now.addingTimeInterval(result.interval).millis,
            last: t,
            touched: t,
            reps: p.reps + 1,
            lapses: p.lapses + (grade == .again ? 1 : 0)
        )
        next.extra = p.extra
        return next
    }

    /// ボタンに出す、次に出すまでの間隔。
    static func preview(_ p: CardProgress, now: Date,
                        pace: ReviewPace = .standard, priority: ReviewPriority = .normal,
                        cardId: String? = nil) -> [ReviewGrade: TimeInterval] {
        var out: [ReviewGrade: TimeInterval] = [:]
        for grade in ReviewGrade.allCases {
            out[grade] = interval(p, grade: grade, now: now, pace: pace, priority: priority, cardId: cardId).interval
        }
        return out
    }
}

/// 1つの束の、1つの端末の覚え具合（kv `cardProgress:{束}:{端末}` の値）。
struct DeviceCardProgress: Equatable, Sendable {
    var cards: [String: CardProgress] = [:]
    var extra: [String: JSONValue] = [:]

    init(cards: [String: CardProgress] = [:]) { self.cards = cards }

    init(json: JSONValue) {
        let o = json.objectValue ?? [:]
        for (id, value) in o["cards"]?.objectValue ?? [:] where value.objectValue != nil {
            cards[id] = CardProgress(json: value)
        }
        extra = o.filter { $0.key != "cards" }
    }

    func json(calendar: Calendar = .current) -> JSONValue {
        var o = extra
        o["cards"] = .object(cards.mapValues { $0.json(calendar: calendar) })
        return .object(o)
    }

    /// カードごとに新しいほう（touched、同じなら届いたほう）を残して合わせる。
    mutating func merge(_ other: DeviceCardProgress) {
        for (id, next) in other.cards {
            if let old = cards[id], next.touched < old.touched { continue }
            cards[id] = next
        }
    }
}
