import Foundation

// 苦手の記録（今のアプリの weak_points.dart・weak_point_dashboard_screen.dart・srs.dart を移したもの）。
//
// 苦手は3つの所から集める:
// - 単語帳のカード: 覚え具合（CardProgress）の weak（「もう一度」2回以上で、まだ定着していない）。
// - ノートの暗記マーカーの付箋: 付箋の記録の ng（まちがえた回数）が1回以上（今のアプリと同じ）。
// - ノートの AI 問題（aiQuizzes）: ng が1回以上（今のアプリと同じ）。
//
// どれも今のアプリと同じキーで読み書きする（付箋は ok・ng・lw・at・ss・due・fs・fd・cs・reps・lapses、
// AI 問題は q・ok・ng・lw・at、暗記の記録 reviews は sid・pid・label・at・ok・g）。
// 画面から切り離した値なので単体テストする。

// MARK: - JSON の箱どうしの付け替え

/// ノートの extra（FlutterJSON）と、付箋・カードの extra（JSONValue）は中身が同じ形の別の型なので、付け替える。
enum NoteJSONBridge {
    nonisolated static func value(_ f: FlutterJSON) -> JSONValue {
        switch f {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map { value($0) })
        case .object(let o): .object(o.mapValues { value($0) })
        }
    }

    nonisolated static func flutter(_ v: JSONValue) -> FlutterJSON {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .string(s)
        case .array(let a): .array(a.map { flutter($0) })
        case .object(let o): .object(o.mapValues { flutter($0) })
        }
    }

    /// 日付の文字（Dart の toIso8601String）を読む。null・空・読めなければ nil。
    nonisolated static func date(_ v: JSONValue?) -> Date? {
        guard let s = v?.stringValue, !s.isEmpty else { return nil }
        return NoteJSON.parseDate(s)
    }

    nonisolated static func dateJSON(_ d: Date?) -> JSONValue {
        guard let d else { return .null }
        return .string(NoteJSON.formatUTC(d))
    }
}

extension CardState {
    /// 今のアプリの CardState.name（付箋の cs に入る）。
    var dartName: String {
        switch self {
        case .newCard: "newCard"
        case .learning: "learning"
        case .review: "review"
        case .relearning: "relearning"
        }
    }

    init(dartName: String?) {
        switch dartName {
        case "learning": self = .learning
        case "review": self = .review
        case "relearning": self = .relearning
        default: self = .newCard
        }
    }
}

// MARK: - 付箋の復習の記録

/// 暗記マーカーの付箋1枚の復習の記録（MarkerSticker.extra に入っている項目）。
struct StickerRecord: Equatable, Sendable {
    var label = ""
    var correct = 0
    var wrong = 0
    var lastWrong = false
    var lastReviewed: Date?
    /// 古い間隔反復の段階（今は使わないが、読んだまま書き戻す）。
    var srsStage = 0
    var nextReview: Date?
    var memory: FsrsMemory?
    var state: CardState = .newCard
    var reps = 0
    var lapses = 0

    init() {}

    init(extra o: [String: JSONValue]) {
        label = o["label"]?.stringValue ?? ""
        correct = o["ok"]?.intValue ?? 0
        wrong = o["ng"]?.intValue ?? 0
        lastWrong = o["lw"]?.boolValue ?? false
        lastReviewed = NoteJSONBridge.date(o["at"])
        srsStage = o["ss"]?.intValue ?? 0
        nextReview = NoteJSONBridge.date(o["due"])
        if let s = o["fs"]?.numberValue, let d = o["fd"]?.numberValue {
            memory = FsrsMemory(stability: s, difficulty: d)
        }
        state = CardState(dartName: o["cs"]?.stringValue)
        reps = o["reps"]?.intValue ?? 0
        lapses = o["lapses"]?.intValue ?? 0
    }

    init(sticker: MarkerSticker) {
        self.init(extra: sticker.extra)
    }

    /// 付箋の extra にこの記録を書く（ほかの項目＝ヒントなどは残す）。
    func write(into o: inout [String: JSONValue]) {
        o["label"] = .string(label)
        o["ok"] = .number(Double(correct))
        o["ng"] = .number(Double(wrong))
        o["lw"] = .bool(lastWrong)
        o["at"] = NoteJSONBridge.dateJSON(lastReviewed)
        o["ss"] = .number(Double(srsStage))
        o["due"] = NoteJSONBridge.dateJSON(nextReview)
        if let memory {
            o["fs"] = .number(Self.rounded4(memory.stability))
            o["fd"] = .number(Self.rounded4(memory.difficulty))
        } else {
            o["fs"] = nil
            o["fd"] = nil
        }
        o["cs"] = .string(state.dartName)
        o["reps"] = .number(Double(reps))
        o["lapses"] = .number(Double(lapses))
    }

    /// Dart の _r4（小数4桁）。
    static func rounded4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
}

/// 付箋の復習（今のアプリの srs.dart と同じ）。
enum StickerSRS {
    static let scheduler = FsrsScheduler()

    static func elapsed(_ r: StickerRecord, now: Date) -> TimeInterval {
        guard let last = r.lastReviewed, now >= last else { return 0 }
        return now.timeIntervalSince(last)
    }

    /// 4段階の自己判定を反映し、次の復習日を決める。正誤の回数・最後の復習日時もここで変える。
    static func apply(_ r: inout StickerRecord, grade: ReviewGrade, now: Date) {
        let result = scheduler.review(memory: r.memory, state: r.state, elapsed: elapsed(r, now: now), grade: grade)
        if grade == .again, r.state == .review { r.lapses += 1 }
        r.memory = result.memory
        r.state = result.state
        r.reps += 1
        r.nextReview = now.addingTimeInterval(result.interval)
        r.lastReviewed = now
        if grade.recalled { r.correct += 1 } else { r.wrong += 1 }
        r.lastWrong = !grade.recalled
    }

    /// 各評価を選んだときの、次の復習までの間隔（ボタン用）。
    static func preview(_ r: StickerRecord, now: Date) -> [ReviewGrade: TimeInterval] {
        scheduler.preview(memory: r.memory, state: r.state, elapsed: elapsed(r, now: now))
    }

    /// 今思い出せる確率の見込み（0〜1）。一度も復習していなければ nil。
    static func retention(_ r: StickerRecord, now: Date) -> Double? {
        guard let memory = r.memory else { return nil }
        return scheduler.retrievability(memory, elapsedDays: elapsed(r, now: now) / FsrsScheduler.day)
    }

    /// 期限が来ているか。まだ一度も出していない付箋は期限が来ている扱い。
    static func isDue(_ r: StickerRecord, now: Date) -> Bool {
        guard let due = r.nextReview else { return true }
        return due <= now
    }
}

// MARK: - ノートの AI 問題・暗記の記録

/// AI 問題1問の正誤の記録（ノートの aiQuizzes の items の1つ）。
struct AiQuizRecord: Equatable, Sendable {
    var id: String
    var question: String
    var correct: Int
    var wrong: Int
    var lastWrong: Bool
    var lastReviewed: Date?

    init(id: String, question: String, correct: Int = 0, wrong: Int = 0, lastWrong: Bool = false, lastReviewed: Date? = nil) {
        self.id = id
        self.question = question
        self.correct = correct
        self.wrong = wrong
        self.lastWrong = lastWrong
        self.lastReviewed = lastReviewed
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.textValue else { return nil }
        self.id = id
        question = o["q"]?.stringValue ?? ""
        correct = o["ok"]?.intValue ?? 0
        wrong = o["ng"]?.intValue ?? 0
        lastWrong = o["lw"]?.boolValue ?? false
        lastReviewed = NoteJSONBridge.date(o["at"])
    }

    /// ノートの extra の aiQuizzes（バッチの配列）から、全部の問題を読む。
    static func all(in extra: [String: FlutterJSON]) -> [AiQuizRecord] {
        guard let batches = extra["aiQuizzes"].map(NoteJSONBridge.value)?.arrayValue else { return [] }
        return batches.flatMap { batch in
            (batch.objectValue?["items"]?.arrayValue ?? []).compactMap { AiQuizRecord(json: $0) }
        }
    }
}

/// 暗記の記録1つ（ノートの reviews の1つ。今のアプリの ReviewRecord）。
struct NoteReviewRecord: Equatable, Sendable {
    var stickerID: String
    var pageID: String
    var label: String
    var at: Date
    var correct: Bool
    var grade: ReviewGrade?

    init(stickerID: String, pageID: String, label: String = "", at: Date, correct: Bool, grade: ReviewGrade? = nil) {
        self.stickerID = stickerID
        self.pageID = pageID
        self.label = label
        self.at = at
        self.correct = correct
        self.grade = grade
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue,
              let sid = o["sid"]?.stringValue,
              let at = NoteJSONBridge.date(o["at"]),
              let ok = o["ok"]?.boolValue else { return nil }
        stickerID = sid
        pageID = o["pid"]?.stringValue ?? ""
        label = o["label"]?.stringValue ?? ""
        self.at = at
        correct = ok
        grade = o["g"]?.intValue.flatMap { ReviewGrade(rawValue: $0) }
    }

    var json: JSONValue {
        var o: [String: JSONValue] = [
            "sid": .string(stickerID),
            "pid": .string(pageID),
            "label": .string(label),
            "at": .string(NoteJSON.formatUTC(at)),
            "ok": .bool(correct),
        ]
        if let grade { o["g"] = .number(Double(grade.rawValue)) }
        return .object(o)
    }

    static func all(in extra: [String: FlutterJSON]) -> [NoteReviewRecord] {
        guard let list = extra["reviews"].map(NoteJSONBridge.value)?.arrayValue else { return [] }
        return list.compactMap { NoteReviewRecord(json: $0) }
    }
}

/// ノートの付箋に答えを記録する（付箋の記録を変え、暗記の記録 reviews に1つ足す。今のアプリと同じ）。
enum NoteStickerReview {
    /// 記録できたら新しい付箋の記録を返す。付箋が見つからなければ nil（ノートは変えない）。
    @discardableResult
    static func record(_ document: inout StudyDocument, pageID: String, stickerID: String,
                       grade: ReviewGrade, now: Date = Date()) -> StickerRecord? {
        guard let p = document.pages.firstIndex(where: { $0.id == pageID }),
              let s = document.pages[p].stickers.firstIndex(where: { $0.id == stickerID }) else { return nil }
        var sticker = document.pages[p].stickers[s]
        var record = StickerRecord(sticker: sticker)
        StickerSRS.apply(&record, grade: grade, now: now)
        record.write(into: &sticker.extra)
        document.pages[p].stickers[s] = sticker
        let entry = NoteReviewRecord(stickerID: stickerID, pageID: pageID, label: record.label,
                                     at: now, correct: grade.recalled, grade: grade)
        var list = document.extra["reviews"].map(NoteJSONBridge.value)?.arrayValue ?? []
        list.append(entry.json)
        document.extra["reviews"] = NoteJSONBridge.flutter(.array(list))
        document.updatedAt = now
        return record
    }
}

// MARK: - 集めるための形

/// 1冊のノートから苦手に関係する所だけを抜き出したもの。
struct NoteWeakData: Equatable, Sendable {
    struct StickerEntry: Equatable, Sendable {
        var pageID: String
        /// 0から数えたページの位置。
        var pageIndex: Int
        var sticker: MarkerSticker
        var record: StickerRecord
    }

    var id: String
    var title: String
    var subject: String
    var group: String
    var stickers: [StickerEntry] = []
    var aiItems: [AiQuizRecord] = []
    var reviews: [NoteReviewRecord] = []

    init(id: String, title: String, subject: String = "", group: String = "",
         stickers: [StickerEntry] = [], aiItems: [AiQuizRecord] = [], reviews: [NoteReviewRecord] = []) {
        self.id = id
        self.title = title
        self.subject = subject
        self.group = group
        self.stickers = stickers
        self.aiItems = aiItems
        self.reviews = reviews
    }

    init(document: StudyDocument) {
        id = document.id
        title = document.title
        subject = document.subject
        group = document.group
        for (i, page) in document.pages.enumerated() {
            for s in page.stickers {
                stickers.append(StickerEntry(pageID: page.id, pageIndex: i, sticker: s, record: StickerRecord(sticker: s)))
            }
        }
        aiItems = AiQuizRecord.all(in: document.extra)
        reviews = NoteReviewRecord.all(in: document.extra)
    }

    /// ゴミ箱に入れたノート（今のアプリの trashed）。集計に入れない。
    /// 本棚と同じ決め方にする（読める時刻が入っていればゴミ箱。読めない値は Dart と同じく入っていない）。
    static func isTrashed(_ document: StudyDocument) -> Bool {
        document.isTrashed
    }
}

/// 苦手の記録に入れるものの選び分け。ゴミ箱のノート・消したノートから来たものは、一覧にも数にも入れない。
/// - ノート（付箋・AI 問題・暗記の記録）: ゴミ箱のノートは外す。消したノートはファイルが無いので、もともと入らない。
/// - 単語帳: ノートの AI で作った束（`chat-ノートid`）は、そのノートがゴミ箱にある・もう無い時は外す。
///   ほかの単語帳はノートと関係が無いので、そのまま。
enum WeakSourceFilter {
    /// ノートの AI のカードの束なら、元のノートの id（`AICardDeck.deckID(noteID:)` の逆）。
    static func sourceNoteID(deckID: String) -> String? {
        let prefix = AICardDeck.deckID(noteID: "")
        guard deckID.hasPrefix(prefix) else { return nil }
        let id = String(deckID.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    /// 集計に入れるノートと単語帳。`knowsNotes` が false（ノートの置き場が無い）の時は、
    /// 元のノートを確かめられないので、ノートの束も外さない。
    static func sources(documents: [StudyDocument], decks: [DeckWeakData], knowsNotes: Bool = true)
        -> (documents: [StudyDocument], decks: [DeckWeakData]) {
        let live = documents.filter { !NoteWeakData.isTrashed($0) }
        guard knowsNotes else { return (live, decks) }
        let liveIDs = Set(live.map(\.id))
        let keptDecks = decks.filter { deck in
            guard let note = sourceNoteID(deckID: deck.info.id) else { return true }
            return liveIDs.contains(note)
        }
        return (live, keptDecks)
    }

    /// 苦手の1つから、ノートを開いて（付箋を記録して）よいか。ノートの物は、そのノートが集計に入っている時だけ。
    static func canOpenNote(of item: WeakItem, liveNoteIDs: Set<String>) -> Bool {
        guard let note = item.noteID else { return false }
        return liveNoteIDs.contains(note)
    }
}

/// 1冊の単語帳と、カードごとの覚え具合。
struct DeckWeakData: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var card: Flashcard
        var progress: CardProgress
    }

    var info: DeckInfo
    var entries: [Entry]

    @MainActor
    static func all(from store: CardStore) -> [DeckWeakData] {
        store.deckList.map { info in
            DeckWeakData(info: info, entries: store.cardsOf(info.id).map {
                Entry(card: $0, progress: store.stateOf(info.id, $0.id))
            })
        }
    }
}

// MARK: - 苦手の度合い

enum WeakPointScore {
    /// 付箋・AI 問題が苦手か（今のアプリと同じく、1回でもまちがえたら）。
    static func isWeak(wrong: Int) -> Bool { wrong > 0 }

    /// 苦手の度合い（並べる順）。まちがえた割合（答えが少ないうちは 1/2 に寄せる）に、
    /// 最後にまちがえたなら 0.25 を足す。0.0〜1.25。
    static func score(wrong: Int, correct: Int, lastWrong: Bool) -> Double {
        let w = Double(max(wrong, 0))
        let c = Double(max(correct, 0))
        return (w + 1) / (w + c + 2) + (lastWrong ? 0.25 : 0)
    }

    /// カードの苦手の度合い。「もう一度」の回数をまちがえた数、それ以外を正解の数として数え、
    /// 学び直し中（最後に「もう一度」）なら最後にまちがえた扱い。
    static func score(card p: CardProgress) -> Double {
        score(wrong: p.lapses, correct: max(p.reps - p.lapses, 0), lastWrong: p.phase == .relearning)
    }
}

// MARK: - 集計

/// 教科・フォルダ・単語帳ごとの数。
struct WeakBucket: Equatable, Sendable, Identifiable {
    var key: String
    var name: String
    var weakCards = 0
    var totalCards = 0
    var weakStickers = 0
    var totalStickers = 0
    var weakAi = 0
    var totalAi = 0

    var id: String { key }
    var weakTotal: Int { weakCards + weakStickers + weakAi }
    var total: Int { totalCards + totalStickers + totalAi }

    init(key: String, name: String) {
        self.key = key
        self.name = name
    }

    /// 「カード 3/120 · 付箋 2/40 · AI問題 0/5」（無い種類は書かない）。
    var detail: String {
        var parts: [String] = []
        if totalCards > 0 { parts.append("カード \(weakCards)/\(totalCards)") }
        if totalStickers > 0 { parts.append("付箋 \(weakStickers)/\(totalStickers)") }
        if totalAi > 0 { parts.append("AI問題 \(weakAi)/\(totalAi)") }
        return parts.isEmpty ? "まだありません" : parts.joined(separator: " · ")
    }
}

enum WeakItemKind: String, Equatable, Sendable, CaseIterable {
    case card, sticker, ai

    var label: String {
        switch self {
        case .card: "カード"
        case .sticker: "付箋"
        case .ai: "AI問題"
        }
    }

    var symbol: String {
        switch self {
        case .card: "rectangle.on.rectangle.angled"
        case .sticker: "highlighter"
        case .ai: "checklist"
        }
    }
}

/// 苦手の1つ（カード・付箋・AI 問題）。
struct WeakItem: Equatable, Sendable, Identifiable {
    var id: String
    var kind: WeakItemKind
    var title: String
    /// どこにあるか（ノートの名前とページ、単語帳の名前）。
    var place: String
    var subject: String
    var wrong: Int
    var correct: Int
    var score: Double
    var noteID: String?
    var pageID: String?
    var stickerID: String?
    var deckID: String?
    var cardID: String?
    /// カードの答え（書き出しのプロンプト用）。
    var answer = ""

    var countLabel: String { "まちがえた \(wrong)回 · 正解 \(correct)回" }
}

/// 1日の暗記の数（グラフ用）。
struct WeakDayCount: Equatable, Sendable, Identifiable {
    var day: Date
    var correct = 0
    var wrong = 0
    var id: Date { day }
}

struct WeakPointReport: Equatable, Sendable {
    static let noSubject = "教科未設定"
    static let noGroup = "未分類"

    var weakCards = 0
    var weakStickers = 0
    var weakAi = 0
    var bySubject: [WeakBucket] = []
    var byGroup: [WeakBucket] = []
    var byDeck: [WeakBucket] = []
    /// 苦手の度合いの高い順。
    var items: [WeakItem] = []
    /// 古い日から今日まで（historyDays 日）。
    var history: [WeakDayCount] = []

    var weakTotal: Int { weakCards + weakStickers + weakAi }
    var isEmpty: Bool { bySubject.allSatisfy { $0.total == 0 } }
    var hasHistory: Bool { history.contains { $0.correct + $0.wrong > 0 } }

    /// 集計する（今のアプリの _aggregate に、単語帳のカードと最近の記録を足したもの）。
    static func build(notes: [NoteWeakData], decks: [DeckWeakData], now: Date = Date(),
                      calendar: Calendar = .current, historyDays: Int = 14) -> WeakPointReport {
        var report = WeakPointReport()
        var subjects: [String: WeakBucket] = [:]
        var groups: [String: WeakBucket] = [:]

        func bucket(_ map: inout [String: WeakBucket], _ name: String, _ empty: String, _ change: (inout WeakBucket) -> Void) {
            let key = name.isEmpty ? empty : name
            var b = map[key] ?? WeakBucket(key: key, name: key)
            change(&b)
            map[key] = b
        }

        for note in notes {
            let weakStickers = note.stickers.filter { WeakPointScore.isWeak(wrong: $0.record.wrong) }
            let weakAi = note.aiItems.filter { WeakPointScore.isWeak(wrong: $0.wrong) }
            let change: (inout WeakBucket) -> Void = { b in
                b.totalStickers += note.stickers.count
                b.weakStickers += weakStickers.count
                b.totalAi += note.aiItems.count
                b.weakAi += weakAi.count
            }
            bucket(&subjects, note.subject, noSubject, change)
            bucket(&groups, note.group, noGroup, change)
            report.weakStickers += weakStickers.count
            report.weakAi += weakAi.count
            for s in weakStickers {
                let label = s.record.label.isEmpty ? "\(s.pageIndex + 1)ページの付箋" : s.record.label
                report.items.append(WeakItem(
                    id: "sticker:\(note.id):\(s.pageID):\(s.sticker.id)", kind: .sticker, title: label,
                    place: "\(note.title) · \(s.pageIndex + 1)ページ", subject: note.subject,
                    wrong: s.record.wrong, correct: s.record.correct,
                    score: WeakPointScore.score(wrong: s.record.wrong, correct: s.record.correct, lastWrong: s.record.lastWrong),
                    noteID: note.id, pageID: s.pageID, stickerID: s.sticker.id
                ))
            }
            for a in weakAi {
                report.items.append(WeakItem(
                    id: "ai:\(note.id):\(a.id)", kind: .ai, title: a.question.isEmpty ? "AI問題" : a.question,
                    place: note.title, subject: note.subject, wrong: a.wrong, correct: a.correct,
                    score: WeakPointScore.score(wrong: a.wrong, correct: a.correct, lastWrong: a.lastWrong),
                    noteID: note.id
                ))
            }
        }

        for deck in decks {
            let weak = deck.entries.filter { $0.progress.weak }
            bucket(&subjects, deck.info.subject, noSubject) { b in
                b.totalCards += deck.entries.count
                b.weakCards += weak.count
            }
            var d = WeakBucket(key: deck.info.id, name: deck.info.title)
            d.totalCards = deck.entries.count
            d.weakCards = weak.count
            report.byDeck.append(d)
            report.weakCards += weak.count
            for e in weak {
                report.items.append(WeakItem(
                    id: "card:\(deck.info.id):\(e.card.id)", kind: .card, title: e.card.front,
                    place: deck.info.title, subject: deck.info.subject,
                    wrong: e.progress.lapses, correct: max(e.progress.reps - e.progress.lapses, 0),
                    score: WeakPointScore.score(card: e.progress), deckID: deck.info.id, cardID: e.card.id,
                    answer: e.card.answer
                ))
            }
        }

        report.bySubject = sorted(Array(subjects.values))
        report.byGroup = sorted(Array(groups.values))
        report.byDeck = sorted(report.byDeck)
        report.items.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.wrong != b.wrong { return a.wrong > b.wrong }
            return a.id < b.id
        }
        report.history = history(notes: notes, now: now, calendar: calendar, days: historyDays)
        return report
    }

    /// 苦手の多い順（同じなら名前の順）。
    static func sorted(_ list: [WeakBucket]) -> [WeakBucket] {
        list.sorted { a, b in
            if a.weakTotal != b.weakTotal { return a.weakTotal > b.weakTotal }
            return a.name < b.name
        }
    }

    /// ノートの暗記の記録を、日ごとの正解・まちがいの数にする（今日を含めて days 日）。
    static func history(notes: [NoteWeakData], now: Date, calendar: Calendar, days: Int) -> [WeakDayCount] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        var out: [WeakDayCount] = (0..<days).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: today).map { WeakDayCount(day: $0) }
        }
        guard let first = out.first?.day else { return out }
        let index = Dictionary(out.enumerated().map { ($0.element.day, $0.offset) }, uniquingKeysWith: { a, _ in a })
        for note in notes {
            for r in note.reviews where r.at >= first && r.at <= now {
                guard let i = index[calendar.startOfDay(for: r.at)] else { continue }
                if r.correct { out[i].correct += 1 } else { out[i].wrong += 1 }
            }
        }
        return out
    }
}
