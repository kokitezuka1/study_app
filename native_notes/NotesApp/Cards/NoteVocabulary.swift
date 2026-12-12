import CoreGraphics
import Foundation

// ノートの単語帳（今のアプリの VocabularyEntry と、ノートの vocabulary）。
// キーは id・word・meaning・reading・example・pageId・sourceRect・created（今のアプリと同じ）。
// 知らない項目は extra に入れて書き戻す。

struct NoteVocabularyEntry: Equatable, Sendable, Identifiable {
    var id: String
    var word: String
    var meaning = ""
    var reading = ""
    var example = ""
    /// 追加したときのページ（無ければ nil）。
    var pageID: String?
    /// ページの上の単語の場所（画像座標）。単語を変えたら消す（今のアプリと同じ）。
    var sourceRect: CGRect?
    var createdAt: Date
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "word", "meaning", "reading", "example", "pageId", "sourceRect", "created"]

    init(id: String = NoteID.make(), word: String, meaning: String = "", reading: String = "", example: String = "",
         pageID: String? = nil, sourceRect: CGRect? = nil, createdAt: Date = Date()) {
        self.id = id
        self.word = word
        self.meaning = meaning
        self.reading = reading
        self.example = example
        self.pageID = pageID
        self.sourceRect = sourceRect
        self.createdAt = createdAt
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.stringValue else { return nil }
        self.id = id
        word = o["word"]?.stringValue ?? ""
        meaning = o["meaning"]?.stringValue ?? ""
        reading = o["reading"]?.stringValue ?? ""
        example = o["example"]?.stringValue ?? ""
        pageID = o["pageId"]?.stringValue
        if let r = o["sourceRect"]?.arrayValue?.compactMap({ $0.numberValue }), r.count >= 4 {
            sourceRect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        }
        createdAt = NoteJSONBridge.date(o["created"]) ?? Date()
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        o["word"] = .string(word)
        o["meaning"] = .string(meaning)
        o["reading"] = .string(reading)
        o["example"] = .string(example)
        o["pageId"] = pageID.map { .string($0) } ?? .null
        if let r = sourceRect {
            o["sourceRect"] = .array([r.minX, r.minY, r.width, r.height].map { .number(roundedTwoDecimals(Double($0))) })
        }
        o["created"] = .string(NoteJSON.formatUTC(createdAt))
        return .object(o)
    }
}

enum NoteVocabulary {
    /// ノートの単語帳を読む（壊れた項目は飛ばす）。
    static func entries(in document: StudyDocument) -> [NoteVocabularyEntry] {
        guard let list = document.extra["vocabulary"].map(NoteJSONBridge.value)?.arrayValue else { return [] }
        return list.compactMap { NoteVocabularyEntry(json: $0) }
    }

    /// ノートの単語帳を書き換える。
    static func write(_ entries: [NoteVocabularyEntry], into document: inout StudyDocument) {
        document.extra["vocabulary"] = NoteJSONBridge.flutter(.array(entries.map(\.json)))
    }

    /// 入力を整えて反映する（今のアプリの _editVocabulary と同じ: 前後の空白を取り、単語を変えたら場所を消す）。
    /// 単語が空なら nil（保存しない）。
    static func edited(_ entry: NoteVocabularyEntry?, word: String, reading: String, meaning: String, example: String,
                       pageID: String?, now: Date = Date()) -> NoteVocabularyEntry? {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        var e = entry ?? NoteVocabularyEntry(word: w, pageID: pageID, createdAt: now)
        if e.word != w { e.sourceRect = nil }
        e.word = w
        e.reading = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        e.meaning = meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        e.example = example.trimmingCharacters(in: .whitespacesAndNewlines)
        return e
    }

    /// 単語帳をカードの束にする（単語帳の画面・学びのたねでめくれるように）。
    /// 束の id は `vocab-<ノートid>`、カードの id は `束:0:<単語id>`（覚え具合はこの id ごと）。
    static func deck(for document: StudyDocument, entries: [NoteVocabularyEntry]) -> (info: DeckInfo, cards: [Flashcard]) {
        let deckID = "vocab-\(document.id)"
        let pageIndex = Dictionary(document.pages.enumerated().map { ($0.element.id, $0.offset + 1) },
                                   uniquingKeysWith: { a, _ in a })
        let cards = entries.compactMap { e -> Flashcard? in
            guard !e.word.isEmpty else { return nil }
            let point = [e.reading, e.example].filter { !$0.isEmpty }.joined(separator: "\n")
            return Flashcard(id: "\(deckID):0:\(e.id)", front: e.word, answer: e.meaning.isEmpty ? e.reading : e.meaning,
                             page: e.pageID.flatMap { pageIndex[$0] } ?? 0, part: "0", kind: "word",
                             point: e.meaning.isEmpty ? e.example : point)
        }
        let info = DeckInfo(id: deckID, title: "\(document.title)の単語", subject: document.subject, style: "words",
                            count: cards.count, parts: [DeckPart(part: "0", from: 0, to: 0, count: cards.count, title: "単語")])
        return (info, cards)
    }
}
