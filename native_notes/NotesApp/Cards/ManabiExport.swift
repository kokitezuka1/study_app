import Foundation

// 学びのたね用の書き出し（暗号化しない1つの JSON ファイル）。
//
// 学びのたねはクラウドの Claude Code のチャットで作っていて、家のサーバーには届かない。
// そこで、ノートアプリの束と覚え具合を1つのファイルにして、本人がそのチャットへ渡す（docs/MANABI-SYNC.md の 5b・6b）。
//
// 形（ManabiImport が読むまとめの形と同じ。書き出したものをそのまま読み込み直せる）:
//
//   {"format": "manabi-cards", "version": 1, "exportedAt": "2026-12-13T03:00:00Z", "scope": "notes",
//    "decks": [束（decks.js の push の中身と同じ形）…],
//    "progress": {束id: {"cards": {カードid: {"st","df","ph","due","d","last","t","n","w"}}}}}
//
// - 暗号にはしない・どこへも送らない。ファイルを作って、共有シート（Mac は書き出しの画面）へ渡すだけ。
// - 本の内容を含むことがあるので、公開の場所には置かない（画面で必ず一言出す）。

enum ManabiExport {
    /// ファイルの種類の印。
    static let format = "manabi-cards"
    /// 形の版。項目を足すだけなら上げない（読む側は知らない項目を飛ばす）。
    static let version = 1

    /// どの束を書き出すか。
    enum Scope: String, Sendable, CaseIterable {
        /// ノートで作ったカード（AI のカード chat-・ノートの単語帳 vocab-・採点で× grading-）だけ。既定。
        case notes
        /// 本の束も含めて、この端末の単語帳すべて。
        case all
    }

    struct Summary: Equatable, Sendable {
        var decks = 0
        var cards = 0
        /// 覚え具合を入れたカードの数。
        var progressCards = 0
    }

    /// ノートアプリで作った束か（chat-・vocab-・grading-、または source が chat / note / grading）。
    /// 学びのたねから入れた束（source が manabi）は、ノートで作ったものではないので入れない。
    static func isMadeInNotes(_ info: DeckInfo) -> Bool {
        let source = info.extra["source"]?.stringValue ?? ""
        if source == ManabiImport.manabiSource { return false }
        if info.id.hasPrefix("chat-") || info.id.hasPrefix("vocab-") || info.id.hasPrefix("grading-") { return true }
        return ["chat", "note", "grading"].contains(source)
    }

    /// 書き出す束の id（一覧と同じ順）。カードの無い束は入れない。
    @MainActor
    static func deckIDs(in store: CardStore, scope: Scope) -> [String] {
        store.deckList
            .filter { scope == .all || isMadeInNotes($0) }
            .map(\.id)
            .filter { !store.cardsOf($0).isEmpty }
    }

    /// まとめの JSON を作る。
    @MainActor
    static func bundle(from store: CardStore, scope: Scope, now: Date = Date(),
                       calendar: Calendar = .current) -> (value: JSONValue, summary: Summary) {
        var summary = Summary()
        var decks: [JSONValue] = []
        var progress: [String: JSONValue] = [:]
        for id in deckIDs(in: store, scope: scope) {
            guard let info = store.decks[id] else { continue }
            let cards = store.cardsOf(id)
            decks.append(ManabiDeckFormat.object(for: ManabiDeck(info: info, cards: cards)))
            summary.decks += 1
            summary.cards += cards.count
            // 覚え具合は、どの端末で答えたものもカードごとに新しいほうを1つ。束にあるカードの分だけ。
            let ids = Set(cards.map(\.id))
            let merged = store.mergedProgress(id)
            var kept = DeviceCardProgress()
            for (cardID, state) in merged.cards where ids.contains(cardID) && state.touched > 0 {
                kept.cards[cardID] = state
            }
            if !kept.cards.isEmpty {
                progress[id] = kept.json(calendar: calendar)
                summary.progressCards += kept.cards.count
            }
        }
        let value: JSONValue = .object([
            "format": .string(format),
            "version": .number(Double(version)),
            "exportedAt": .string(exportedAtText(now)),
            "scope": .string(scope.rawValue),
            "decks": .array(decks),
            "progress": .object(progress),
        ])
        return (value, summary)
    }

    /// まとめの JSON の文字（キーの並びは毎回同じ）。
    @MainActor
    static func text(from store: CardStore, scope: Scope, now: Date = Date(), calendar: Calendar = .current) -> String {
        ManabiDeckFormat.jsonText(bundle(from: store, scope: scope, now: now, calendar: calendar).value)
    }

    /// ファイルの名前（manabi-cards-YYYYMMDD.json。日付はその端末の日付）。
    static func fileName(for date: Date, calendar: Calendar = .current) -> String {
        let key = CardDates.dateKey(date, calendar: calendar).replacingOccurrences(of: "-", with: "")
        return "manabi-cards-\(key).json"
    }

    /// 書き出したファイルを directory に作る（同じ名前があれば置き換える）。暗号にはしない。
    @MainActor
    static func writeFile(from store: CardStore, scope: Scope, now: Date = Date(),
                          directory: URL = FileManager.default.temporaryDirectory,
                          calendar: Calendar = .current) throws -> (url: URL, summary: Summary) {
        let made = bundle(from: store, scope: scope, now: now, calendar: calendar)
        let folder = directory.appendingPathComponent("manabi-export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(for: now, calendar: calendar))
        try Data(ManabiDeckFormat.jsonText(made.value).utf8).write(to: url, options: .atomic)
        return (url, made.summary)
    }

    /// 書き出した時刻（UTC の ISO 8601。例 2026-12-13T03:00:00Z）。
    static func exportedAtText(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
