import Foundation

// 勉強の小さな記録（今のアプリの flashcards.dart の cardTime・lookupWord と同じキー・同じ形）。
// - カードをやった時間: 端末の中に「その日・束ごとのミリ秒」を足し、家のサーバーの kv
//   `cardTime:{yyyyMMdd}:{端末}`（{date, decks, titles, totalMs, updated}）に送る。サーバーが端末をまたいで足す
//   （秘書が Studyplus に入れる分）。1枚にかけた時間は 60 秒で頭打ち（今のアプリと同じ）。
// - 調べた英単語: 1〜6語の英語だけを「わからない単語」として、kv `lookupWord:{語}`（{word, context, at, date, count}）
//   に送る。家のサーバーが文脈の意味を付けて束「調べた英単語」のカードにする。
// どちらも送るだけ（受け取らない）。送り待ちはアプリを閉じても残る。

/// 調べた語の取り出し（今のアプリの lookupWordOf と同じ決まり）。
enum StudyLookupWord {
    /// 選んだ文字から、登録する英単語（小文字、前後の記号を除く）。英語でなければ nil。
    static func word(of text: String) -> String? {
        var t = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: #"^[^A-Za-z]+|[^A-Za-z]+$"#, with: "", options: .regularExpression)
        let pattern = #"^[A-Za-z][A-Za-z'\-]*( [A-Za-z][A-Za-z'\-]*){0,5}$"#
        guard t.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return t.lowercased()
    }

    /// 送る文脈（空白をまとめ、300文字まで）。
    static func context(_ text: String) -> String {
        let t = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return String(t.prefix(300))
    }
}

/// 勉強の小さな記録の置き場（UserDefaults）。
@MainActor
final class StudyLogStore {
    static let shared = StudyLogStore()

    /// 1枚にかけた時間の上限（ミリ秒）。
    static let maxCardMillis = 60_000

    private let defaults: UserDefaults
    private static let timePrefix = "studyLog.cardTime."
    private static let lookupCountsKey = "studyLog.lookupWords"
    private static let pendingDaysKey = "studyLog.pendingDays"
    private static let pendingLookupsKey = "studyLog.pendingLookups"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// yyyyMMdd（その端末の日付。今のアプリの dayKey）。
    nonisolated static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: カードをやった時間

    /// その日に、この端末で束ごとにやった時間（ミリ秒）。
    func studyTime(day key: String) -> [String: Int] {
        guard let data = defaults.data(forKey: Self.timePrefix + key),
              let map = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return map
    }

    func studyTime(on day: Date) -> [String: Int] { studyTime(day: Self.dayKey(day)) }

    /// カードを1枚答えるのにかかった時間を足す（その日・その束に）。
    func addStudyTime(deck: String, millis: Int, at day: Date = Date()) {
        let ms = min(millis, Self.maxCardMillis)
        guard ms > 0, !deck.isEmpty else { return }
        let key = Self.dayKey(day)
        var decks = studyTime(day: key)
        decks[deck, default: 0] += ms
        if let data = try? JSONEncoder().encode(decks) { defaults.set(data, forKey: Self.timePrefix + key) }
        var days = pendingDays
        days.insert(key)
        pendingDays = days
    }

    private var pendingDays: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.pendingDaysKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.pendingDaysKey) }
    }

    // MARK: 調べた英単語

    /// 調べた回数（語 → 回数）。
    func lookupCounts() -> [String: Int] {
        guard let data = defaults.data(forKey: Self.lookupCountsKey),
              let map = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return map
    }

    /// 調べた英単語を記録する。英語でなければ何もせず nil、記録したら語を返す。
    @discardableResult
    func recordLookup(_ text: String, context: String = "", now: Date = Date()) -> String? {
        guard let word = StudyLookupWord.word(of: text) else { return nil }
        var counts = lookupCounts()
        let count = (counts[word] ?? 0) + 1
        counts[word] = count
        if let data = try? JSONEncoder().encode(counts) { defaults.set(data, forKey: Self.lookupCountsKey) }
        var pending = pendingLookups
        pending[word] = .object([
            "word": .string(word),
            "context": .string(StudyLookupWord.context(context)),
            "at": .number(Double(now.millis)),
            "date": .string(CardDates.dateKey(now)),
            "count": .number(Double(count)),
        ])
        pendingLookups = pending
        return word
    }

    private var pendingLookups: [String: JSONValue] {
        get {
            guard let data = defaults.data(forKey: Self.pendingLookupsKey),
                  let map = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return [:] }
            return map
        }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.pendingLookupsKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.pendingLookupsKey)
            }
        }
    }

    // MARK: 送る分

    var hasPending: Bool { !pendingDays.isEmpty || !pendingLookups.isEmpty }

    /// 送る kv（キーの順）。titles は束の id から題（無ければ id のまま）。
    func pendingKv(device: String, titles: @MainActor (String) -> String?, now: Date = Date()) -> [(key: String, value: JSONValue)] {
        var out: [(key: String, value: JSONValue)] = []
        for day in pendingDays.sorted() {
            let decks = studyTime(day: day)
            var titleMap: [String: JSONValue] = [:]
            for id in decks.keys { titleMap[id] = .string(titles(id) ?? id) }
            out.append((key: "cardTime:\(day):\(device)", value: .object([
                "date": .string(day),
                "decks": .object(decks.mapValues { .number(Double($0)) }),
                "titles": .object(titleMap),
                "totalMs": .number(Double(decks.values.reduce(0, +))),
                "updated": .string(NoteJSON.formatUTC(now)),
            ])))
        }
        let lookups = pendingLookups
        for word in lookups.keys.sorted() {
            if let value = lookups[word] { out.append((key: "lookupWord:\(word)", value: value)) }
        }
        return out
    }

    func markSent() {
        pendingDays = []
        pendingLookups = [:]
    }
}
