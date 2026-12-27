import Foundation

// 教科横断の「今日の復習」（今のアプリのホームの「暗記マーカー」「カード」と同じ選び方）。
// - 暗記マーカー: 全部のノートの付箋から、復習の期限が来たもの（一度も出していない付箋も入る）。
//   期限の古い（＝いちばん放置されている）順、期限の無いものが先、30問まで（library_screen.dart の _dueTargets）。
// - カード: 全部の単語帳の「今日の復習」から、1日の上限まで（選び方は ReviewLimit.swift）。
// ノートの AI のカードの束（chat-<ノートid>）は、元のノートがゴミ箱にある・もう無い時は入れない（苦手の記録と同じ）。
// 画面から切り離した値なので単体テストする。

enum TodayReview {
    /// 1回の暗記マーカーの復習で出す数（今のアプリと同じ）。
    static let stickerLimit = 30

    /// 教科ごとの数（「教科未設定」はノート・単語帳に教科が無いもの）。
    struct SubjectCount: Equatable, Sendable, Identifiable {
        var subject: String
        var stickers = 0
        var cards = 0

        var id: String { subject }
        var total: Int { stickers + cards }
    }

    /// 次の暗記マーカーの復習（今日の分が無い時に出す。今のアプリの _nextReviewInfo）。
    struct NextReview: Equatable, Sendable {
        var date: Date
        /// その日に期限が来る付箋の数。
        var count: Int
    }

    /// 今日の復習の中身。
    struct Plan: Equatable, Sendable {
        var stickers: [StickerQuizTarget] = []
        var cards: [StudySession.Item] = []
        /// 「もっとやる」で出すカード（今日の分の次の1回分）。
        var moreCards: [StudySession.Item] = []
        /// 上限に入らず、後の日に回るカードの数。
        var cardsLater = 0
        /// 今日もう復習したカードの数。
        var cardsDone = 0
        var subjects: [SubjectCount] = []
        var next: NextReview?

        var isEmpty: Bool { stickers.isEmpty && cards.isEmpty }
    }

    // MARK: 暗記マーカー

    /// 期限の来た付箋（ゴミ箱のノートは入れない）。
    static func dueStickers(in documents: [StudyDocument], now: Date, limit: Int = stickerLimit) -> [StickerQuizTarget] {
        var found: [(order: Int, target: StickerQuizTarget)] = []
        for document in documents where !NoteWeakData.isTrashed(document) {
            for target in StickerQuizTarget.targets(in: document, weakOnly: false)
            where StickerSRS.isDue(target.record, now: now) {
                found.append((order: found.count, target: target))
            }
        }
        found.sort { a, b in
            switch (a.target.record.nextReview, b.target.record.nextReview) {
            case (nil, nil):
                // どちらも期限が無ければ、まちがえた数の多い方を先に（同じなら元の順）。
                if a.target.record.wrong != b.target.record.wrong { return a.target.record.wrong > b.target.record.wrong }
                return a.order < b.order
            case (nil, _?):
                return true
            case (_?, nil):
                return false
            case let (x?, y?):
                if x != y { return x < y }
                return a.order < b.order
            }
        }
        return Array(found.prefix(max(limit, 0)).map { $0.target })
    }

    /// 今日の分が無い時の、いちばん近い復習の日とその日の数。期限の付いた付箋が無ければ nil。
    static func nextStickerReview(in documents: [StudyDocument], calendar: Calendar = .current) -> NextReview? {
        let dues = documents.filter { !NoteWeakData.isTrashed($0) }.flatMap { document in
            document.pages.flatMap { page in page.stickers.compactMap { StickerRecord(sticker: $0).nextReview } }
        }
        guard let earliest = dues.min() else { return nil }
        let day = calendar.startOfDay(for: earliest)
        let count = dues.filter { calendar.startOfDay(for: $0) == day }.count
        return NextReview(date: earliest, count: count)
    }

    // MARK: カード

    /// 全部の単語帳の、期限が来たカード（上限をかける前。束は教科・題の順、束の中は本の順）。
    /// liveNoteIDs があれば、ノートの AI の束は元のノートがそこにある時だけ入れる。
    @MainActor
    static func dueCards(store: CardStore, liveNoteIDs: Set<String>?, now: Date,
                         calendar: Calendar = .current) -> [StudySession.Item] {
        store.deckList.flatMap { info -> [StudySession.Item] in
            if let liveNoteIDs, let note = WeakSourceFilter.sourceNoteID(deckID: info.id), !liveNoteIDs.contains(note) {
                return []
            }
            return store.select(CardRange(deck: info.id, by: .due), now: now, calendar: calendar)
                .map { StudySession.Item(deck: info.id, card: $0) }
        }
    }

    // MARK: まとめ

    /// 教科ごとに数える（多い順。同じなら教科名の順、教科未設定は最後）。
    static func subjects(stickers: [StickerQuizTarget], noteSubjects: [String: String],
                         cards: [StudySession.Item], deckSubjects: [String: String]) -> [SubjectCount] {
        var map: [String: SubjectCount] = [:]
        func name(_ raw: String?) -> String {
            let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? WeakPointReport.noSubject : s
        }
        for t in stickers {
            let s = name(noteSubjects[t.noteID])
            map[s, default: SubjectCount(subject: s)].stickers += 1
        }
        for c in cards {
            let s = name(deckSubjects[c.deck])
            map[s, default: SubjectCount(subject: s)].cards += 1
        }
        return map.values.sorted { a, b in
            let aNone = a.subject == WeakPointReport.noSubject
            let bNone = b.subject == WeakPointReport.noSubject
            if aNone != bNone { return bNone }
            if a.total != b.total { return a.total > b.total }
            return a.subject < b.subject
        }
    }

    /// ノートと単語帳から、今日の復習を組み立てる。store が nil なら付箋だけ。
    @MainActor
    static func plan(documents: [StudyDocument], store: CardStore?, cardLimit: Int? = ReviewLimitSettings.limit(),
                     now: Date = Date(), calendar: Calendar = .current) -> Plan {
        let live = documents.filter { !NoteWeakData.isTrashed($0) }
        let stickers = dueStickers(in: live, now: now)
        let picks = store?.reviewPicks(liveNoteIDs: Set(live.map(\.id)), limit: cardLimit, now: now, calendar: calendar)
            ?? ReviewPicks()
        let cards = picks.today
        let noteSubjects = Dictionary(live.map { ($0.id, $0.subject) }, uniquingKeysWith: { a, _ in a })
        let deckSubjects = Dictionary((store?.deckList ?? []).map { ($0.id, $0.subject) }, uniquingKeysWith: { a, _ in a })
        return Plan(
            stickers: stickers,
            cards: cards,
            moreCards: picks.more,
            cardsLater: picks.later,
            cardsDone: picks.done,
            subjects: subjects(stickers: stickers, noteSubjects: noteSubjects, cards: cards, deckSubjects: deckSubjects),
            next: stickers.isEmpty ? nextStickerReview(in: live, calendar: calendar) : nil
        )
    }

    /// 1つの教科だけに絞る（教科別の行から始める時）。
    static func filter(_ plan: Plan, subject: String, noteSubjects: [String: String],
                       deckSubjects: [String: String]) -> (stickers: [StickerQuizTarget], cards: [StudySession.Item]) {
        func matches(_ raw: String?) -> Bool {
            let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (s.isEmpty ? WeakPointReport.noSubject : s) == subject
        }
        return (plan.stickers.filter { matches(noteSubjects[$0.noteID]) },
                plan.cards.filter { matches(deckSubjects[$0.deck]) })
    }
}

/// 今日の暗記マーカーを最後まで済ませたか（今のアプリの ReviewDoneService。この端末だけ、日付が変わると戻る）。
struct TodayReviewDoneStore {
    static let key = "todayReview.stickersDoneDate"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isDone(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        defaults.string(forKey: Self.key) == CardDates.dateKey(now, calendar: calendar)
    }

    func markDone(now: Date = Date(), calendar: Calendar = .current) {
        defaults.set(CardDates.dateKey(now, calendar: calendar), forKey: Self.key)
    }
}
