import Foundation

// 単語帳・クイズのカードと覚え具合を持つところ（画面から使う）。
//
// 家のサーバー（今のアプリ）と同じ kv の形で持つので、あとで同期をつなぐときは
// kv をそのまま受け渡せばよい:
// - 目次: kv `decks` = {束id: 目次}
// - カード: kv `deck:{束}:{部分}` = {"cards": [カード]}
// - 覚え具合: kv `cardProgress:{束}:{端末}` = {"cards": {カードid: 覚え具合}}
//
// 学びのたねの decks.js も読めて（importManabi）、書き出せる（manabiScript）。
// どちらから入れても同じ束・同じカード id になるので、覚え具合は1つにまとまる。

@MainActor
final class CardStore {
    /// この端末の名前（覚え具合を書くキーに使う）。
    let device: String
    private(set) var decks: [String: DeckInfo] = [:]
    private var cards: [String: [Flashcard]] = [:]
    /// 束 → 端末 → 覚え具合。
    private var progress: [String: [String: DeviceCardProgress]] = [:]
    /// まだ保存・送信していない覚え具合の束。
    private(set) var dirtyProgress: Set<String> = []
    /// 束（目次・カード）が変わり、まだファイルに書いていない。
    private(set) var decksChanged = false
    /// 次のテストの範囲（束 → 範囲）。
    private(set) var testRanges: [String: CardTestRange] = [:]
    /// テストの範囲を変えて、まだ送っていない。
    private(set) var testRangesDirty = false
    /// めくっている途中の続き（めくる画面の名前 → 続き）。kv `cardSession:{名前}`。
    private(set) var sessions: [String: JSONValue] = [:]
    private(set) var dirtySessions: Set<String> = []
    var onChange: (() -> Void)?
    /// 今日の予定に入っているカードの範囲（AppServices がつなぐ）。「今日の復習」と二重に出さないために使う。
    var plannedRanges: (@MainActor () -> [CardRange])?

    init(device: String) {
        self.device = device
    }

    // MARK: 束

    /// 本の順（目次の部分の順、部分の中は入れた順）のカード。
    func cardsOf(_ deck: String) -> [Flashcard] { cards[deck] ?? [] }

    var deckList: [DeckInfo] {
        decks.values.sorted { ($0.subject, $0.title, $0.id) < ($1.subject, $1.title, $1.id) }
    }

    /// 束を入れ替える（同じ id の束は置き換え）。覚え具合は消さない。
    /// 目次に部分があれば、目次に無い部分のカードは入れない（今のアプリの cardsOf と同じ）。
    func setDeck(_ info: DeckInfo, cards given: [Flashcard]) {
        var info = info
        let partNames = Set(info.parts.map(\.part))
        let newCards = partNames.isEmpty ? given : given.filter { partNames.contains($0.part) }
        info.count = newCards.count
        decks[info.id] = info
        decksChanged = true
        let order = Dictionary(info.parts.enumerated().map { ($0.element.part, $0.offset) }, uniquingKeysWith: { a, _ in a })
        // 部分の順に並べる（同じ部分の中は元の順）。
        cards[info.id] = newCards.enumerated().sorted { a, b in
            let pa = order[a.element.part] ?? Int.max
            let pb = order[b.element.part] ?? Int.max
            return pa == pb ? a.offset < b.offset : pa < pb
        }.map(\.element)
        onChange?()
    }

    /// そのカードの復習の間隔の種類（束ごとに決めた種類、無ければカードの中身・束の名前から推す）。
    func reviewPace(_ deck: String, cardId: String? = nil) -> ReviewPace {
        let card = cardId.flatMap { id in cards[deck]?.first(where: { $0.id == id }) }
        return ReviewPaceSettings.pace(for: deck, info: decks[deck], card: card)
    }

    func removeDeck(_ id: String) {
        decks[id] = nil
        cards[id] = nil
        decksChanged = true
        onChange?()
    }

    /// 学びのたねの decks.js を読み込む。読んだ束の数と、読めなかった数を返す。
    @discardableResult
    func importManabi(_ script: String) -> ManabiDeckFormat.ParseResult {
        let result = ManabiDeckFormat.parse(script)
        for deck in result.decks { setDeck(deck.info, cards: deck.cards) }
        return result
    }

    /// 学びのたねの decks.js の形で書き出す（ids に挙げた束だけ。nil なら全部）。
    func manabiScript(decks ids: [String]? = nil) -> String {
        let list = (ids ?? deckList.map(\.id)).compactMap { id -> ManabiDeck? in
            guard let info = decks[id] else { return nil }
            return ManabiDeck(info: info, cards: cardsOf(id))
        }
        return ManabiDeckFormat.script(for: list)
    }

    // MARK: 家のサーバーの kv

    /// kv の1つを取り込む（同期で届いたもの）。知らないキーは無視して false を返す。
    @discardableResult
    func applyKv(key: String, value: JSONValue?) -> Bool {
        if key == "decks" {
            var next: [String: DeckInfo] = [:]
            for (id, v) in value?.objectValue ?? [:] {
                if let o = v.objectValue { next[id] = DeckInfo(id: id, json: o) }
            }
            for id in decks.keys where next[id] == nil { cards[id] = nil }
            decks = next
            decksChanged = true
            for (id, info) in next {
                // 目次の部分の順に並べ直す。
                if let list = cards[id] { setDeck(info, cards: list) }
            }
            onChange?()
            return true
        }
        if key == "testRanges" {
            var next: [String: CardTestRange] = [:]
            for (deck, v) in value?.objectValue ?? [:] {
                if let r = CardTestRange(deck: deck, json: v) { next[deck] = r }
            }
            testRanges = next
            onChange?()
            return true
        }
        if key.hasPrefix("cardSession:") {
            let title = String(key.dropFirst("cardSession:".count))
            // 終わった（left が無い）なら消す。そうでなければ新しいほうを使う（今のアプリと同じ）。
            guard let value, value.objectValue?["left"] != nil else {
                sessions[title] = nil
                return true
            }
            let mine = sessions[title]?.objectValue?["at"]?.numberValue ?? 0
            if (value.objectValue?["at"]?.numberValue ?? 0) > mine { sessions[title] = value }
            return true
        }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.first == "deck", parts.count >= 3 {
            let deck = parts[1]
            let part = parts[2...].joined(separator: ":")
            var list = cardsOf(deck).filter { $0.part != part }
            for c in value?.objectValue?["cards"]?.arrayValue ?? [] {
                if let card = Flashcard(json: c, fallbackPart: part) { list.append(card) }
            }
            if let info = decks[deck] {
                setDeck(info, cards: list)
            } else {
                cards[deck] = list
                decksChanged = true
            }
            return true
        }
        if parts.first == "cardProgress", parts.count >= 3 {
            let deck = parts[1]
            let from = parts[2...].joined(separator: ":")
            guard let value else { return true }
            var current = progress[deck]?[from] ?? DeviceCardProgress()
            current.merge(DeviceCardProgress(json: value))
            progress[deck, default: [:]][from] = current
            onChange?()
            return true
        }
        return false
    }

    /// この端末の覚え具合を kv で送る形にする（送ったら dirty を消す）。
    func pendingProgressKv() -> [(key: String, value: JSONValue)] {
        dirtyProgress.sorted().compactMap { deck in
            guard let mine = progress[deck]?[device] else { return nil }
            return ("cardProgress:\(deck):\(device)", mine.json())
        }
    }

    func markProgressSent() { dirtyProgress.removeAll() }

    // MARK: めくっている途中の続き

    /// 続き（終わっていれば nil）。
    func session(_ title: String) -> JSONValue? {
        guard let v = sessions[title], v.objectValue?["left"] != nil else { return nil }
        return v
    }

    /// 続きを覚える。nil は終わった印（ほかの端末でも消えるよう、時刻だけを送る）。
    func setSession(_ title: String, _ value: JSONValue?, now: Date = Date()) {
        sessions[title] = value ?? .object(["at": .number(Double(now.millis))])
        dirtySessions.insert(title)
        onChange?()
    }

    func pendingSessionKv() -> [(key: String, value: JSONValue)] {
        dirtySessions.sorted().compactMap { t in sessions[t].map { ("cardSession:\(t)", $0) } }
    }

    func markSessionsSent() {
        // 終わった印は送ったら要らない。
        for t in dirtySessions where session(t) == nil { sessions[t] = nil }
        dirtySessions.removeAll()
    }

    // MARK: 次のテストの範囲

    /// 束の次のテストの範囲（テストの日が過ぎたものは返さない）。
    func testRangeOf(_ deck: String, now: Date = Date(), calendar: Calendar = .current) -> CardTestRange? {
        guard let r = testRanges[deck], r.isActive(on: now, calendar: calendar) else { return nil }
        return r
    }

    /// 次のテストの範囲を決める（nil で消す）。ほかの端末と予定づくりにも送る。
    func setTestRange(_ deck: String, _ range: CardTestRange?, now: Date = Date()) {
        if var range {
            range.deck = deck
            range.updated = now.millis
            testRanges[deck] = range
        } else {
            testRanges[deck] = nil
        }
        testRangesDirty = true
        onChange?()
    }

    var testRangesJSON: JSONValue {
        .object(testRanges.mapValues { $0.json(updated: $0.updated) })
    }

    /// 送る分（変えたときだけ）。
    func pendingTestRangesKv() -> (key: String, value: JSONValue)? {
        testRangesDirty ? ("testRanges", testRangesJSON) : nil
    }

    func markTestRangesSent() { testRangesDirty = false }

    /// テスト範囲のカード（範囲が複数なら、まとめて重ならないように）。
    func testRangeCards(_ range: CardTestRange, now: Date = Date(), calendar: Calendar = .current) -> [Flashcard] {
        var seen: Set<String> = []
        var out: [Flashcard] = []
        for r in range.ranges {
            for c in select(r, now: now, calendar: calendar) where seen.insert(c.id).inserted { out.append(c) }
        }
        return out
    }

    /// まだ答えていない・学び直し中・復習の時期が来ているカードだけ（並びはそのまま）。
    /// 一度正解して次に出す日がまだ先のカードは、範囲をめくり直しても出さない。
    func unfinished(_ deck: String, _ list: [Flashcard], now: Date = Date(), calendar: Calendar = .current) -> [Flashcard] {
        list.filter { c in
            let s = stateOf(deck, c.id)
            return s.isNew || s.phase == .learning || s.phase == .relearning || isDueCard(deck, c, now: now, calendar: calendar)
        }
    }

    struct TestRangeStats: Equatable, Sendable {
        var learned = 0
        var total = 0
        var fresh = 0
        var left = 0
    }

    func testRangeStats(_ range: CardTestRange, now: Date = Date(), calendar: Calendar = .current) -> TestRangeStats {
        let list = testRangeCards(range, now: now, calendar: calendar)
        var stats = TestRangeStats(total: list.count)
        for c in list {
            let s = stateOf(range.deck, c.id)
            if s.learned { stats.learned += 1 }
            if s.isNew, !isDueCard(range.deck, c, now: now, calendar: calendar) { stats.fresh += 1 }
        }
        stats.left = unfinished(range.deck, list, now: now, calendar: calendar).count
        return stats
    }

    // MARK: 覚え具合

    /// どの端末で答えたものも見て、いちばん新しい覚え具合。
    func stateOf(_ deck: String, _ cardId: String) -> CardProgress {
        var best = CardProgress()
        for device in (progress[deck] ?? [:]).values {
            if let s = device.cards[cardId], s.touched >= best.touched { best = s }
        }
        return best
    }

    /// 束の覚え具合を、カード id ごとに1つにまとめたもの（学びのたねへ渡すときなど）。
    func mergedProgress(_ deck: String) -> DeviceCardProgress {
        var out = DeviceCardProgress()
        for device in (progress[deck] ?? [:]).values { out.merge(device) }
        return out
    }

    /// 答えを記録する。
    @discardableResult
    func answer(_ deck: String, _ cardId: String, grade: ReviewGrade, now: Date = Date()) -> CardProgress {
        let next = CardScheduling.schedule(stateOf(deck, cardId), grade: grade, now: now,
                                           pace: reviewPace(deck, cardId: cardId), priority: reviewPriority(deck),
                                           cardId: cardId)
        progress[deck, default: [:]][device, default: DeviceCardProgress()].cards[cardId] = next
        dirtyProgress.insert(deck)
        onChange?()
        return next
    }

    /// ほかのアプリ（学びのたねの書き出しなど）の覚え具合を、この端末の覚え具合に入れる。
    /// どの端末の記録よりも新しい（touched が大きい）カードだけ入れ、送る分にする。入れた数を返す。
    @discardableResult
    func mergeImportedProgress(_ deck: String, _ given: DeviceCardProgress) -> Int {
        var mine = progress[deck]?[device] ?? DeviceCardProgress()
        var changed = 0
        for id in given.cards.keys.sorted() {
            guard let next = given.cards[id], next.touched > stateOf(deck, id).touched else { continue }
            mine.cards[id] = next
            changed += 1
        }
        guard changed > 0 else { return 0 }
        progress[deck, default: [:]][device] = mine
        dirtyProgress.insert(deck)
        onChange?()
        return changed
    }

    /// 答えを取り消したとき、覚え具合を答える前に戻す。ほかの端末でも戻るように、
    /// 時刻（touched）は今にする（今のアプリの restoreProgressBulk と同じ）。
    func restore(_ deck: String, _ cardId: String, to before: CardProgress, now: Date = Date()) {
        var p = before
        p.touched = now.millis
        progress[deck, default: [:]][device, default: DeviceCardProgress()].cards[cardId] = p
        dirtyProgress.insert(deck)
        onChange?()
    }

    /// 今日の復習に入るか（採点で×だったカードは、めくる前から入る）。
    func isDueCard(_ deck: String, _ card: Flashcard, now: Date, calendar: Calendar = .current) -> Bool {
        let s = stateOf(deck, card.id)
        if s.isDue(now, calendar: calendar) { return true }
        return s.isNew && !card.dueFrom.isEmpty && card.dueFrom <= CardDates.dateKey(now, calendar: calendar)
    }

    struct Stats: Equatable, Sendable {
        var learned = 0
        var due = 0
        var weak = 0
        var fresh = 0
    }

    /// 束ごとの数（覚えた・今日の復習・苦手・まだ）。
    func statsOf(_ deck: String, now: Date = Date(), calendar: Calendar = .current) -> Stats {
        var stats = Stats()
        let list = cardsOf(deck)
        for c in list {
            let s = stateOf(deck, c.id)
            if s.isNew {
                if isDueCard(deck, c, now: now, calendar: calendar) { stats.due += 1 } else { stats.fresh += 1 }
                continue
            }
            if s.learned { stats.learned += 1 }
            if s.isDue(now, calendar: calendar) { stats.due += 1 }
            if s.weak { stats.weak += 1 }
        }
        if list.isEmpty { stats.fresh = decks[deck]?.count ?? 0 }
        return stats
    }

    /// 範囲に入るカードを、出す順に並べる。
    func select(_ range: CardRange, now: Date = Date(), newLimit: Int = 30, calendar: Calendar = .current) -> [Flashcard] {
        let all = cardsOf(range.deck)
        func inRange(_ c: Flashcard) -> Bool {
            switch range.by {
            case .no:
                guard let n = c.number else { return false }
                return n >= range.from && n <= range.to
            case .page:
                return c.page >= range.from && c.page <= range.to
            case .part:
                let p = Int(c.part) ?? -1
                return p >= range.from && p <= range.to
            default:
                return true
            }
        }
        var picked = all.filter(inRange)
        if range.by == .no, !picked.isEmpty {
            // 問題番号の範囲なら、同じページの熟語などのカードも一緒に出す。
            let pages = Set(picked.map(\.page))
            picked = all.filter { inRange($0) || ($0.number == nil && pages.contains($0.page)) }
        }
        switch range.by {
        case .due:
            return picked.filter { isDueCard(range.deck, $0, now: now, calendar: calendar) }
        case .weak:
            return picked.filter { stateOf(range.deck, $0.id).weak }
        case .new:
            return Array(picked.filter {
                stateOf(range.deck, $0.id).isNew && !isDueCard(range.deck, $0, now: now, calendar: calendar)
            }.prefix(newLimit))
        default:
            // 範囲の指定なら、よく覚えていて期限の来ていないものは後ろに回す。
            var first: [Flashcard] = []
            var rest: [Flashcard] = []
            for c in picked {
                let s = stateOf(range.deck, c.id)
                if s.stability >= 21, !s.isDue(now, calendar: calendar) { rest.append(c) } else { first.append(c) }
            }
            return first + rest
        }
    }

    // MARK: 端末の中への保存（家のサーバーの kv と同じ形のファイル）

    /// folder に kv の形で書く。decks.json、deck_{束}_{部分}.json、cardProgress_{束}_{端末}.json。
    func save(to folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [String: JSONValue] = [:]
        var keep: Set<String> = []
        // 束のファイルは変わったときだけ書く（答えるたびに何千枚も書き直さない）。
        let writeDecks = decksChanged || !fm.fileExists(atPath: folder.appendingPathComponent(Self.fileName(forKey: "decks")).path)
        var deckKeys = ["decks"]
        for (id, info) in decks {
            for part in info.parts { deckKeys.append("deck:\(id):\(part.part)") }
        }
        if writeDecks {
            files["decks"] = .object(decks.mapValues(\.serverJSON))
            for (id, info) in decks {
                for part in info.parts {
                    let list = cardsOf(id).filter { $0.part == part.part }
                    files["deck:\(id):\(part.part)"] = .object(["cards": .array(list.map { $0.json(includePart: false) })])
                }
            }
        } else {
            keep.formUnion(deckKeys.map(Self.fileName(forKey:)))
        }
        for (deck, devices) in progress {
            for (dev, value) in devices { files["cardProgress:\(deck):\(dev)"] = value.json() }
        }
        if !testRanges.isEmpty { files["testRanges"] = testRangesJSON }
        for (title, value) in sessions where value.objectValue?["left"] != nil {
            files["cardSession:\(title)"] = value
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (key, value) in files {
            let name = Self.fileName(forKey: key)
            keep.insert(name)
            let data = try encoder.encode(["key": JSONValue.string(key), "value": value])
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
        // 消えた束のファイルを片付ける。
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasSuffix(".json") && !keep.contains(name) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        decksChanged = false
    }

    /// save で書いたものを読む（目次を先に読む）。
    func load(from folder: URL) throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var records: [(String, JSONValue)] = []
        for name in names where name.hasSuffix(".json") {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            guard let o = try JSONDecoder().decode(JSONValue.self, from: data).objectValue,
                  let key = o["key"]?.stringValue else { continue }
            records.append((key, o["value"] ?? .null))
        }
        records.sort { a, b in
            func rank(_ k: String) -> Int { k == "decks" ? 0 : (k.hasPrefix("deck:") ? 1 : 2) }
            return (rank(a.0), a.0) < (rank(b.0), b.0)
        }
        for (key, value) in records { applyKv(key: key, value: value) }
        dirtyProgress.removeAll()
        testRangesDirty = false
        dirtySessions.removeAll()
        decksChanged = false
    }

    /// kv のキーを、ファイル名に使えない文字を避けた名前にする。
    static func fileName(forKey key: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let escaped = key.unicodeScalars.map { s -> String in
            if s == ":" { return "~" }
            return allowed.contains(s) ? String(s) : String(format: "%%%04X", s.value)
        }.joined()
        return escaped + ".json"
    }
}
