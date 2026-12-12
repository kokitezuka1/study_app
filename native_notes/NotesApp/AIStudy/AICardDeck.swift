import Foundation

// AI が作ったカードを、そのノートの束「(ノート名)のカード」に入れる。
// 今のアプリの FlashcardStore.addChatCards と同じ形にする（学びのたね・家のサーバーと同じ束・同じカード id）:
// - 束の id は `chat-ノートid`、部分は `main`（ラベル「ノートのAIで追加」）
// - カードの id は `束:番号`、no は番号、page 0、kind・front・choices・answer・point、dueFrom は今日
// - 目次は title「(ノート名)のカード」・style qa・source chat・fingerprint ""・updated
// 同じ表のカードは入れない。

/// カードを入れた結果（取り消すときに使う。今のアプリの ChatCardsResult）。
struct AICardsResult: Equatable, Sendable {
    var deckID: String
    var deckTitle: String
    /// 今回入れたカードの id。
    var ids: [String]
    /// 同じ表のカードがあって入れなかった数。
    var skipped = 0
}

enum AICardDeck {
    static let part = "main"
    static let partLabel = "ノートのAIで追加"

    /// ノートごとの束の名前（覚え具合のキーが「:」で区切られるので、束の名前に「:」は入れない）。
    static func deckID(noteID: String) -> String { "chat-\(noteID)" }

    static func deckTitle(noteTitle: String) -> String { "\(noteTitle)のカード" }

    /// YYYY-MM-DD（端末の時刻。今のアプリの AgendaService.dateKey）。
    static func dateKey(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// 4択問題をカード（choice）にする。裏は正解、ポイントは解説。
    static func draft(from item: AIQuizItem) -> AICardDraft {
        AICardDraft(front: item.question, back: item.correctAnswer, point: item.explanation,
                    kind: "choice", choices: item.choices)
    }

    /// 記述問題をカード（qa）にする。裏は模範解答、ポイントは採点の要点。
    static func draft(from item: AIWrittenItem) -> AICardDraft {
        AICardDraft(front: item.question, back: item.modelAnswer, point: item.rubric.joined(separator: " / "), kind: "qa")
    }

    /// 今あるカードに足したカードの並び（純粋な関数）。番号は今ある一番大きい番号の続き。
    static func merge(existing: [Flashcard], drafts: [AICardDraft], deckID: String, today: String)
        -> (cards: [Flashcard], added: [String], skipped: Int) {
        var seen = Set(existing.map { $0.front.trimmingCharacters(in: .whitespacesAndNewlines) })
        var serial = existing.map { Int($0.no) ?? 0 }.max() ?? 0
        var added: [Flashcard] = []
        var skipped = 0
        for draft in drafts {
            guard seen.insert(draft.front).inserted else {
                skipped += 1
                continue
            }
            serial += 1
            added.append(Flashcard(
                id: "\(deckID):\(serial)", front: draft.front, answer: draft.back, no: String(serial), page: 0,
                part: part, kind: draft.kind, choices: draft.choices, point: draft.point, dueFrom: today
            ))
        }
        return (existing + added, added.map(\.id), skipped)
    }

    /// 束の目次（今のアプリが書く形）。
    static func deckInfo(deckID: String, noteTitle: String, subject: String, count: Int, now: Date) -> DeckInfo {
        var info = DeckInfo(
            id: deckID, title: deckTitle(noteTitle: noteTitle), subject: subject, style: "qa", count: count,
            parts: [DeckPart(part: part, from: 0, to: max(0, count - 1), by: "part", count: count, title: partLabel)]
        )
        info.extra = [
            "source": .string("chat"),
            "fingerprint": .string(""),
            "updated": .string(NoteJSON.formatUTC(now)),
        ]
        return info
    }

    /// カードをノートの束に入れる。
    @MainActor
    @discardableResult
    static func add(_ drafts: [AICardDraft], noteID: String, noteTitle: String, subject: String,
                    to store: CardStore, now: Date = Date()) -> AICardsResult {
        let id = deckID(noteID: noteID)
        let existing = store.cardsOf(id).filter { $0.part == part }
        let merged = merge(existing: existing, drafts: drafts, deckID: id, today: dateKey(now))
        if !merged.added.isEmpty {
            let info = deckInfo(deckID: id, noteTitle: noteTitle, subject: subject, count: merged.cards.count, now: now)
            store.setDeck(info, cards: merged.cards)
        }
        return AICardsResult(deckID: id, deckTitle: deckTitle(noteTitle: noteTitle), ids: merged.added, skipped: merged.skipped)
    }

    /// add で入れたカードを取り消す（束が空になれば束ごと外す）。
    @MainActor
    static func remove(_ result: AICardsResult, from store: CardStore, now: Date = Date()) {
        let existing = store.cardsOf(result.deckID)
        let left = existing.filter { !result.ids.contains($0.id) }
        guard left.count != existing.count else { return }
        if left.isEmpty {
            store.removeDeck(result.deckID)
            return
        }
        guard var info = store.decks[result.deckID] else { return }
        info.count = left.count
        info.parts = [DeckPart(part: part, from: 0, to: left.count - 1, by: "part", count: left.count, title: partLabel)]
        store.setDeck(info, cards: left)
    }
}
