import Foundation

// 「今日の復習」に出すカードの選び方（1日の上限と、教科・束ごとの出す量）。
// 前は期限の来たカードを全部、束の順に出していたので、たまると1000枚を超え、大事な教科も後ろに埋もれた。
//
// - 1日に出すのは上限まで。上限に入らないカードは消えず、期限も書き換えない。次の日からまた候補になる。
// - 「最優先」の束（古文単語・間違えた問題）の、期限が来たカードを先に全部入れる。
// - 残りの枠は、教科ごと → その中の束ごとに、出す量（優先・ふつう・少なめ・休み）の割合で分ける。
//   カードが足りない教科の分は、ほかの教科に回る。
// - 束の中は、次のテストの範囲・間違えた問題 → 忘れかけのカードの順。3枚に1枚は、苦手・長く待っているカード。
//   まだ一度もめくっていないカード（日付だけが付いているもの）は、めくったことのあるカードの後。
// - 出す量は、次に出すまでの間隔にも使う（優先は短め、少なめは広め）。単語・文法の違い（ReviewPace）に重ねる。
// - 予定の「カード」（範囲の指定）とテストの範囲からめくる分は、ここを通らないので減らない。
//   今日の予定に範囲で入っているカードは、予定の方で出すので「今日の復習」には入れない（二重に出さない）。
// 画面から切り離した値なので単体テストする。

// MARK: 出す量

enum ReviewPriority: String, CaseIterable, Sendable {
    /// 期限が来たカードを、上限の中でいちばん先に全部出す。
    case top
    case high
    case normal
    case low
    /// 「今日の復習」には入れない（束を開けばいつでもめくれる）。
    case rest

    var label: String {
        switch self {
        case .top: "最優先"
        case .high: "優先"
        case .normal: "ふつう"
        case .low: "少なめ"
        case .rest: "休み"
        }
    }

    /// 1日の上限を分ける割合（最優先は分ける前に取るので、並べる順にだけ使う）。
    var weight: Int {
        switch self {
        case .top: 9
        case .high: 8
        case .normal: 2
        case .low: 1
        case .rest: 0
        }
    }

    /// 思い出せる見込みの目標に足す分（大きいほど間隔が短い）。
    var retentionOffset: Double {
        switch self {
        case .top, .high: 0.02
        case .normal: 0
        case .low, .rest: -0.05
        }
    }

    private static let highSubjects = ["古文", "漢文", "古典", "国語", "現代文"]
    private static let lowSubjects = ["日本史"]
    private static let lowTitles = ["英検", "漢検"]
    private static let topTitles = ["古文単語"]

    /// 束の題から決まるもの（教科の設定より先に見る）。無ければ nil。
    static func detect(title: String, deckId: String) -> ReviewPriority? {
        // 採点で×だった問題の束（GradingMistakes）。
        if deckId.hasPrefix("miss-") || topTitles.contains(where: { title.contains($0) }) { return .top }
        return lowTitles.contains(where: { title.contains($0) }) ? .low : nil
    }

    static func detect(subject: String) -> ReviewPriority {
        if highSubjects.contains(where: { subject.contains($0) }) { return .high }
        if lowSubjects.contains(where: { subject.contains($0) }) { return .low }
        return .normal
    }
}

/// 1日の上限と、教科・束ごとの出す量（この端末だけに覚える。自動のときは保存しない）。
enum ReviewLimitSettings {
    static let limitKey = "cards.reviewLimit.perDay"
    private static let subjectPrefix = "cards.reviewPriority.subject."
    private static let deckPrefix = "cards.reviewPriority.deck."

    static let defaultLimit = 100
    /// 画面で選べる枚数（0 は上限なし）。
    static let choices = [30, 60, 100, 150, 0]
    /// 「もっとやる」の1回分。
    static let extraBatch = 30

    /// 1日の上限。nil は上限なし。
    static func limit(defaults: UserDefaults = .standard) -> Int? {
        guard let n = defaults.object(forKey: limitKey) as? Int else { return defaultLimit }
        return n > 0 ? n : nil
    }

    static func setLimit(_ limit: Int?, defaults: UserDefaults = .standard) {
        defaults.set(max(limit ?? 0, 0), forKey: limitKey)
    }

    static func subjectOverride(_ subject: String, defaults: UserDefaults = .standard) -> ReviewPriority? {
        defaults.string(forKey: subjectPrefix + subject).flatMap(ReviewPriority.init(rawValue:))
    }

    static func setSubjectOverride(_ p: ReviewPriority?, for subject: String, defaults: UserDefaults = .standard) {
        defaults.set(p?.rawValue, forKey: subjectPrefix + subject)
    }

    static func deckOverride(_ deck: String, defaults: UserDefaults = .standard) -> ReviewPriority? {
        defaults.string(forKey: deckPrefix + deck).flatMap(ReviewPriority.init(rawValue:))
    }

    static func setDeckOverride(_ p: ReviewPriority?, for deck: String, defaults: UserDefaults = .standard) {
        defaults.set(p?.rawValue, forKey: deckPrefix + deck)
    }

    /// 束の出す量（束ごとに決めた → 題から → 教科ごとに決めた → 教科から）。
    static func priority(for deck: String, info: DeckInfo?, defaults: UserDefaults = .standard) -> ReviewPriority {
        if let chosen = deckOverride(deck, defaults: defaults) { return chosen }
        return automatic(for: deck, info: info, defaults: defaults)
    }

    /// 束ごとに決めていないときの出す量。
    static func automatic(for deck: String, info: DeckInfo?, defaults: UserDefaults = .standard) -> ReviewPriority {
        if let byTitle = ReviewPriority.detect(title: info?.title ?? "", deckId: deck) { return byTitle }
        let subject = info?.subject ?? ""
        return subjectOverride(subject, defaults: defaults) ?? ReviewPriority.detect(subject: subject)
    }
}

// MARK: 分け方

enum ReviewAllocation {
    /// 1つの組（教科か束）。given はもう今日出した分、left はまだ出せる分。
    struct Group: Equatable, Sendable {
        var weight: Int
        var given: Int
        var left: Int
    }

    /// あと total 枚を、割合にいちばん届いていない組から1枚ずつ配る。組ごとの、これから出す枚数を返す。
    /// 1枚ずつ配るので、total を増やしても前に配った分は減らない（「もっとやる」が今日の分と重ならない）。
    static func share(_ total: Int, among groups: [Group]) -> [Int] {
        var out = [Int](repeating: 0, count: groups.count)
        for _ in 0..<max(total, 0) {
            var best: Int?
            var bestScore = Double.infinity
            for (i, g) in groups.enumerated() where g.weight > 0 && out[i] < g.left {
                let score = (Double(g.given + out[i]) + 0.5) / Double(g.weight)
                if score < bestScore {
                    best = i
                    bestScore = score
                }
            }
            guard let best else { break }
            out[best] += 1
        }
        return out
    }
}

/// 期限の来たカード1枚の、順番を決める材料。
struct ReviewCandidate: Equatable, Sendable {
    /// 次のテストの範囲・間違えた問題・今日「もう一度」にしたカード。
    var urgent: Bool
    var weak: Bool
    /// 思い出せる見込み − その種類の目標。0 に近いほど忘れかけ、小さいほど忘れている。
    var margin: Double
    /// 期限（ミリ秒）。
    var due: Int64

    /// 出す順（番号の並び）。急ぐもの → 忘れかけの順。3枚に1枚は、苦手・いちばん長く待っているカード。
    /// 忘れかけだけを選ぶと、ずっと前に期限が来たカードがいつまでも出ないため。
    static func order(_ list: [ReviewCandidate]) -> [Int] {
        let urgent = list.indices.filter { list[$0].urgent }
        let rest = list.indices.filter { !list[$0].urgent }
        let fading = rest.sorted { a, b in
            list[a].margin != list[b].margin ? list[a].margin > list[b].margin : a < b
        }
        let waiting = rest.sorted { a, b in
            if list[a].weak != list[b].weak { return list[a].weak }
            return list[a].due != list[b].due ? list[a].due < list[b].due : a < b
        }
        var out = urgent
        var used = Set<Int>()
        var f = 0
        var w = 0
        while used.count < rest.count {
            if out.count % 3 == 2 {
                while used.contains(waiting[w]) { w += 1 }
                used.insert(waiting[w])
                out.append(waiting[w])
            } else {
                while used.contains(fading[f]) { f += 1 }
                used.insert(fading[f])
                out.append(fading[f])
            }
        }
        return out
    }
}

/// 1つの束の、今日の復習の候補。
struct ReviewDeckPool: Equatable, Sendable {
    var deck: String
    var subject: String
    var priority: ReviewPriority
    /// 期限の来たカード（出す順）。
    var cards: [Flashcard]
    /// 今日もう復習したカードの数。
    var done: Int
}

/// 今日の復習に選んだカード。
struct ReviewPicks: Equatable, Sendable {
    /// 今日の分（まだめくっていないもの）。
    var today: [StudySession.Item] = []
    /// 「もっとやる」の1回分。
    var more: [StudySession.Item] = []
    /// 今日の分に入らず、後の日に回るカードの数（more もここに入る）。
    var later = 0
    /// 今日もう復習した数。
    var done = 0

    static func choose(_ pools: [ReviewDeckPool], limit: Int?, extra: Int = ReviewLimitSettings.extraBatch) -> ReviewPicks {
        // 優先の束から出す（同じなら元の順）。
        let pools = pools.enumerated()
            .filter { $0.element.priority != .rest }
            .sorted { a, b in
                let (x, y) = (a.element.priority.weight, b.element.priority.weight)
                return x != y ? x > y : a.offset < b.offset
            }
            .map(\.element)
        var out = ReviewPicks()
        out.done = pools.reduce(0) { $0 + $1.done }
        let due = pools.reduce(0) { $0 + $1.cards.count }
        let first = min(limit.map { max($0 - out.done, 0) } ?? due, due)
        let now = counts(pools, total: first)
        let next = counts(pools, total: min(first + extra, due))
        for (i, pool) in pools.enumerated() {
            func items(_ range: Range<Int>) -> [StudySession.Item] {
                pool.cards[range].map { StudySession.Item(deck: pool.deck, card: $0) }
            }
            out.today += items(0..<now[i])
            out.more += items(now[i]..<max(next[i], now[i]))
        }
        out.later = due - first
        return out
    }

    /// 最優先の束に先に配り、残りを教科に分けてから、その中の束に分ける（束の多い教科ばかりにならないように）。
    private static func counts(_ pools: [ReviewDeckPool], total: Int) -> [Int] {
        var out = [Int](repeating: 0, count: pools.count)
        let top = pools.indices.filter { pools[$0].priority == .top }
        let firsts = ReviewAllocation.share(total, among: top.map {
            ReviewAllocation.Group(weight: 1, given: pools[$0].done, left: pools[$0].cards.count)
        })
        for (k, i) in top.enumerated() { out[i] = firsts[k] }
        let total = total - firsts.reduce(0, +)
        var subjects: [String] = []
        for p in pools where p.priority != .top && !subjects.contains(p.subject) { subjects.append(p.subject) }
        let members = subjects.map { s in pools.indices.filter { pools[$0].subject == s && pools[$0].priority != .top } }
        let bySubject = ReviewAllocation.share(total, among: members.map { list in
            ReviewAllocation.Group(
                // カードの残っていない束の重みで、教科の割合を決めない。
                weight: list.filter { !pools[$0].cards.isEmpty }.map { pools[$0].priority.weight }.max() ?? 0,
                given: list.reduce(0) { $0 + pools[$1].done },
                left: list.reduce(0) { $0 + pools[$1].cards.count }
            )
        })
        for (s, list) in members.enumerated() {
            let shares = ReviewAllocation.share(bySubject[s], among: list.map {
                ReviewAllocation.Group(weight: pools[$0].priority.weight, given: pools[$0].done, left: pools[$0].cards.count)
            })
            for (k, i) in list.enumerated() { out[i] = shares[k] }
        }
        return out
    }
}

// MARK: 単語帳から集める

extension CardStore {
    func reviewPriority(_ deck: String) -> ReviewPriority {
        ReviewLimitSettings.priority(for: deck, info: decks[deck])
    }

    /// 束ごとの、今日の復習の候補。liveNoteIDs は TodayReview.dueCards と同じ。
    func reviewPools(liveNoteIDs: Set<String>? = nil, now: Date = Date(), calendar: Calendar = .current) -> [ReviewDeckPool] {
        let start = calendar.startOfDay(for: now)
        let planned = Dictionary(grouping: plannedRanges?() ?? [], by: \.deck)
        return deckList.compactMap { info -> ReviewDeckPool? in
            if let liveNoteIDs, let note = WeakSourceFilter.sourceNoteID(deckID: info.id), !liveNoteIDs.contains(note) {
                return nil
            }
            var priority = reviewPriority(info.id)
            guard priority != .rest else { return nil }
            var skip: Set<String> = []
            for range in planned[info.id] ?? [] where [.no, .page, .part].contains(range.by) {
                skip.formUnion(select(range, now: now, calendar: calendar).map(\.id))
            }
            var test: Set<String> = []
            if let range = testRangeOf(info.id, now: now, calendar: calendar) {
                test = Set(testRangeCards(range, now: now, calendar: calendar).map(\.id))
                if range.isSoon(on: now, calendar: calendar), priority != .top { priority = .high }
            }
            var due: [Flashcard] = []
            var candidates: [ReviewCandidate] = []
            var done = 0
            for card in cardsOf(info.id) where !skip.contains(card.id) {
                let s = stateOf(info.id, card.id)
                guard isDueCard(info.id, card, now: now, calendar: calendar) else {
                    // 今日はじめて覚えたカード（1回目）は、復習に数えない。
                    if s.reps >= 2, s.last >= start.millis { done += 1 }
                    continue
                }
                due.append(card)
                candidates.append(ReviewCandidate(
                    urgent: test.contains(card.id) || s.phase == .learning || s.phase == .relearning,
                    weak: s.weak,
                    margin: reviewMargin(s, pace: ReviewPaceSettings.pace(for: info.id, info: info, card: card), at: start),
                    due: s.isNew ? .max : s.due
                ))
            }
            guard !due.isEmpty || done > 0 else { return nil }
            return ReviewDeckPool(deck: info.id, subject: info.subject, priority: priority,
                                  cards: ReviewCandidate.order(candidates).map { due[$0] }, done: done)
        }
    }

    /// 今日の復習に出すカード。
    func reviewPicks(liveNoteIDs: Set<String>? = nil, limit: Int? = ReviewLimitSettings.limit(),
                     now: Date = Date(), calendar: Calendar = .current) -> ReviewPicks {
        ReviewPicks.choose(reviewPools(liveNoteIDs: liveNoteIDs, now: now, calendar: calendar), limit: limit)
    }

    /// 束ごとの、今日の分の枚数。
    func todayCounts(now: Date = Date(), calendar: Calendar = .current) -> [String: Int] {
        reviewPicks(now: now, calendar: calendar).today.reduce(into: [:]) { $0[$1.deck, default: 0] += 1 }
    }
}

/// その日の始まりで比べる（同じ日のうちに順番が変わらないように）。
private func reviewMargin(_ s: CardProgress, pace: ReviewPace, at start: Date) -> Double {
    // まだ一度もめくっていないカードは最後。
    guard let memory = s.memory, memory.stability > 0 else { return -1 }
    let scheduler = pace.scheduler
    let days = start.timeIntervalSince(Date(millis: s.last)) / FsrsScheduler.day
    return scheduler.retrievability(memory, elapsedDays: days) - scheduler.desiredRetention
}

extension CardTestRange {
    /// テストの日が決まっていて、7日以内か（当日を含む）。
    func isSoon(on day: Date, calendar: Calendar = .current) -> Bool {
        guard !date.isEmpty, isActive(on: day, calendar: calendar),
              let limit = calendar.date(byAdding: .day, value: 7, to: day) else { return false }
        return date <= CardDates.dateKey(limit, calendar: calendar)
    }
}

// MARK: 見通し

/// 今の上限を続けたら、たまっている分が何日でなくなるか。
/// 思い出せる見込みのとおりに答えたとして、本物の間隔の決まりで1日ずつ進めてみる。
/// 新しく覚えるカードは数えない（増えれば、その分だけ延びる）。覚え具合の記録は変えない。
struct ReviewForecast: Sendable {
    struct Card: Sendable {
        var deck: String
        var subject: String
        var priority: ReviewPriority
        var id: String
        var pace: ReviewPace
        var state: CardProgress
    }

    var cards: [Card]
    static let maxDays = 180

    /// 1枚にかかる時間の見積もり（秒）。
    static func seconds(_ pace: ReviewPace) -> Double {
        switch pace {
        case .words: 10
        case .grammar: 20
        case .standard: 15
        }
    }

    struct Result: Equatable, Sendable {
        /// たまりがなくなる日（1 = 今日のうち）。maxDays のうちになくならなければ nil。
        var days: Int?
        /// はじめの1週間の、1日あたりの枚数と分（見積もり）。
        var perDay: Int
        var minutes: Int
    }

    func run(limit: Int?, from start: Date) -> Result {
        var cards = cards
        var reviewed: [(count: Int, seconds: Double)] = []
        var cleared: Int?
        for day in 0..<Self.maxDays {
            let now = start.addingTimeInterval(Double(day) * FsrsScheduler.day)
            let end = now.addingTimeInterval(FsrsScheduler.day).millis
            var byDeck: [String: [Int]] = [:]
            for i in cards.indices where cards[i].state.due < end { byDeck[cards[i].deck, default: []].append(i) }
            // choose に渡すために、カードの位置を id に入れた仮のカードを使う。
            let pools = byDeck.keys.sorted().map { deck -> ReviewDeckPool in
                let list = byDeck[deck] ?? []
                let order = ReviewCandidate.order(list.map { i in
                    ReviewCandidate(urgent: false, weak: cards[i].state.weak,
                                    margin: reviewMargin(cards[i].state, pace: cards[i].pace, at: now),
                                    due: cards[i].state.due)
                })
                return ReviewDeckPool(deck: deck, subject: cards[list[0]].subject, priority: cards[list[0]].priority,
                                      cards: order.map { Flashcard(id: String(list[$0]), front: "", answer: "") }, done: 0)
            }
            let picks = ReviewPicks.choose(pools, limit: limit, extra: 0)
            var seconds = 0.0
            for item in picks.today {
                guard let i = Int(item.card.id) else { continue }
                let c = cards[i]
                seconds += Self.seconds(c.pace)
                let elapsed = now.timeIntervalSince(Date(millis: c.state.last)) / FsrsScheduler.day
                let recall = c.state.memory.map { FsrsScheduler().retrievability($0, elapsedDays: elapsed) } ?? 0
                let roll = Double(ReviewPace.stableHash("\(c.id)@\(c.state.reps)") % 10_000) / 10_000
                func answer(_ grade: ReviewGrade, at time: Date) {
                    cards[i].state = CardScheduling.schedule(cards[i].state, grade: grade, now: time,
                                                             pace: c.pace, priority: c.priority, cardId: c.id)
                }
                if roll < recall {
                    answer(.good, at: now)
                } else {
                    // 忘れていたら、その日のうちにもう一度めくって思い出す。
                    answer(.again, at: now)
                    answer(.good, at: now.addingTimeInterval(600))
                    seconds += Self.seconds(c.pace)
                }
            }
            reviewed.append((picks.today.count, seconds))
            if picks.later == 0, cleared == nil { cleared = day + 1 }
            if cleared != nil, day >= 6 { break }
        }
        let week = reviewed.prefix(7)
        let n = Double(max(week.count, 1))
        return Result(days: cleared, perDay: Int((Double(week.reduce(0) { $0 + $1.count }) / n).rounded()),
                      minutes: Int((week.reduce(0) { $0 + $1.seconds } / n / 60).rounded(.up)))
    }
}

extension CardStore {
    /// 見通しの計算に渡す、一度でもめくったカード（休みの束は入れない）。
    func forecast() -> ReviewForecast {
        var out: [ReviewForecast.Card] = []
        for info in deckList {
            let priority = reviewPriority(info.id)
            guard priority != .rest else { continue }
            for card in cardsOf(info.id) {
                let s = stateOf(info.id, card.id)
                guard !s.isNew else { continue }
                out.append(.init(deck: info.id, subject: info.subject, priority: priority, id: card.id,
                                 pace: ReviewPaceSettings.pace(for: info.id, info: info, card: card), state: s))
            }
        }
        return ReviewForecast(cards: out)
    }
}
