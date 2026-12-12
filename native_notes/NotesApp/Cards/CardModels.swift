import Foundation

// 単語帳・クイズのカードの形。今のアプリ（lib/data/flashcards.dart）と、学びのたねの
// decks.js（window.CARD_DECKS）が使っている形に合わせる。
//
// - 束（デッキ）の目次: id, title, subject, style, book, mistakes, count, parts
// - カード: id, no, page, part, section, kind, front, choices, answer, point, ja, etym, dueFrom
// - カードの id は「束:部分:番号」で、覚え具合はこの id ごとに持つ。
//   id を変えないかぎり、ノートアプリと学びのたねで同じカードの覚え具合を共有できる。
//
// 知らない項目は extra に入れて、読んだまま書き戻す（相手のアプリで増えた項目を消さない）。

extension JSONValue {
    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var numberValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    var intValue: Int? {
        guard let n = numberValue, n.isFinite, abs(n) < 9e15 else { return nil }
        return Int(n)
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    /// 文字か数を文字にしたもの（部分の番号が数で入っていることがあるため）。
    var textValue: String? {
        switch self {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        default: nil
        }
    }
}

/// 英単語の語源。`{"parts": "re-(再び) + ject(投げる)", "note": "…", "related": [{"word": "inject", "ja": "注入する"}]}`
struct CardEtymology: Equatable, Sendable {
    struct Related: Equatable, Sendable {
        var word: String
        var ja: String
    }

    var parts = ""
    var note = ""
    var related: [Related] = []

    /// 壊れた形・空なら nil（そのカードは語源なしとして扱う）。
    init?(json: JSONValue?) {
        guard let o = json?.objectValue else { return nil }
        parts = o["parts"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        note = o["note"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for r in o["related"]?.arrayValue ?? [] {
            guard let ro = r.objectValue,
                  let w = ro["word"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !w.isEmpty else { continue }
            let ja = ro["ja"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            related.append(Related(word: w, ja: ja))
        }
        if parts.isEmpty, note.isEmpty, related.isEmpty { return nil }
    }

    init(parts: String = "", note: String = "", related: [Related] = []) {
        self.parts = parts
        self.note = note
        self.related = related
    }

    var json: JSONValue {
        var o: [String: JSONValue] = [:]
        if !parts.isEmpty { o["parts"] = .string(parts) }
        if !note.isEmpty { o["note"] = .string(note) }
        if !related.isEmpty {
            o["related"] = .array(related.map { .object(["word": .string($0.word), "ja": .string($0.ja)]) })
        }
        return .object(o)
    }
}

/// カード1枚。
struct Flashcard: Equatable, Identifiable, Sendable {
    var id: String
    var no = ""
    var page = 0
    /// 束の中の、どの部分か（本は始まりのページ）。
    var part = ""
    var section = ""
    var kind = ""
    var front: String
    var choices: [String] = []
    var answer: String
    var point = ""
    var ja = ""
    var etym: CardEtymology?
    /// まだめくっていなくても、この日（YYYY-MM-DD）から今日の復習に入れる（採点で×だった問題）。
    var dueFrom = ""
    var extra: [String: JSONValue] = [:]

    /// 本の問題番号（数字のときだけ）。
    var number: Int? { Int(no) }

    static let knownKeys: Set<String> = [
        "id", "no", "page", "part", "section", "kind", "front", "choices", "answer", "point", "ja", "etym", "dueFrom",
    ]

    init(id: String, front: String, answer: String, no: String = "", page: Int = 0, part: String = "",
         section: String = "", kind: String = "", choices: [String] = [], point: String = "", ja: String = "",
         etym: CardEtymology? = nil, dueFrom: String = "", extra: [String: JSONValue] = [:]) {
        self.id = id
        self.front = front
        self.answer = answer
        self.no = no
        self.page = page
        self.part = part
        self.section = section
        self.kind = kind
        self.choices = choices
        self.point = point
        self.ja = ja
        self.etym = etym
        self.dueFrom = dueFrom
        self.extra = extra
    }

    /// JSON の1枚を読む。id か front が無ければ nil（今のアプリと同じ）。
    /// part はカードに書いてあればそれを、無ければ fallbackPart（家のサーバーの部分の名前）を使う。
    init?(json: JSONValue, fallbackPart: String = "") {
        guard let o = json.objectValue else { return nil }
        func str(_ k: String) -> String { o[k]?.textValue ?? "" }
        guard !str("id").isEmpty, !str("front").isEmpty else { return nil }
        id = str("id")
        front = str("front")
        answer = str("answer")
        no = str("no")
        page = o["page"]?.intValue ?? Int(str("page")) ?? 0
        let p = str("part")
        part = p.isEmpty ? fallbackPart : p
        section = str("section")
        kind = str("kind")
        choices = (o["choices"]?.arrayValue ?? []).compactMap { $0.textValue }
        point = str("point")
        ja = str("ja")
        etym = CardEtymology(json: o["etym"])
        dueFrom = str("dueFrom")
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    /// JSON にする。空の項目は書かない（今のアプリが書く形と同じ）。includePart は学びのたねの
    /// decks.js 向け（家のサーバーの形では部分の名前はキーの側にある）。
    func json(includePart: Bool) -> JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        if !no.isEmpty { o["no"] = .string(no) }
        if page != 0 { o["page"] = .number(Double(page)) }
        if includePart, !part.isEmpty { o["part"] = .string(part) }
        if !section.isEmpty { o["section"] = .string(section) }
        if !kind.isEmpty { o["kind"] = .string(kind) }
        o["front"] = .string(front)
        if !choices.isEmpty { o["choices"] = .array(choices.map { .string($0) }) }
        o["answer"] = .string(answer)
        if !point.isEmpty { o["point"] = .string(point) }
        if !ja.isEmpty { o["ja"] = .string(ja) }
        if let etym { o["etym"] = etym.json }
        if !dueFrom.isEmpty { o["dueFrom"] = .string(dueFrom) }
        return .object(o)
    }
}

/// 束の中の1つの部分（本のページの範囲、月ごとのまとまりなど）。
struct DeckPart: Equatable, Sendable {
    var part: String
    var from = 0
    var to = 0
    /// part（番号で分けた） / page（ページで分けた）
    var by = "part"
    var count = 0
    var noFrom: Int?
    var noTo: Int?
    var sections: [String] = []
    /// サーバーが付けた名前（「2026年10月」など）。
    var title = ""
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["key", "from", "to", "by", "count", "noFrom", "noTo", "sections", "label"]

    init(part: String, from: Int = 0, to: Int = 0, by: String = "part", count: Int = 0,
         noFrom: Int? = nil, noTo: Int? = nil, sections: [String] = [], title: String = "") {
        self.part = part
        self.from = from
        self.to = to
        self.by = by
        self.count = count
        self.noFrom = noFrom
        self.noTo = noTo
        self.sections = sections
        self.title = title
    }

    init(part: String, json o: [String: JSONValue]) {
        self.part = part
        from = o["from"]?.intValue ?? 0
        to = o["to"]?.intValue ?? 0
        by = o["by"]?.stringValue ?? "part"
        count = o["count"]?.intValue ?? 0
        noFrom = o["noFrom"]?.intValue
        noTo = o["noTo"]?.intValue
        sections = (o["sections"]?.arrayValue ?? []).compactMap { $0.textValue }
        title = o["label"]?.stringValue ?? ""
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    /// includeKey は学びのたねの形（parts が配列で、1つずつに key がある）。
    func json(includeKey: Bool) -> JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        if includeKey { o["key"] = .string(part) }
        if !title.isEmpty { o["label"] = .string(title) }
        o["by"] = .string(by)
        o["from"] = .number(Double(from))
        o["to"] = .number(Double(to))
        if count != 0 { o["count"] = .number(Double(count)) }
        if let noFrom { o["noFrom"] = .number(Double(noFrom)) }
        if let noTo { o["noTo"] = .number(Double(noTo)) }
        if !sections.isEmpty { o["sections"] = .array(sections.map { .string($0) }) }
        return .object(o)
    }

    var label: String {
        if !title.isEmpty { return title }
        if by == "page" {
            let nos = noFrom.map { "  No.\($0)–\(noTo ?? $0)" } ?? ""
            return "p.\(from)–\(to)\(nos)"
        }
        return "\(from + 1)"
    }
}

/// 束（デッキ）の目次。
struct DeckInfo: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var subject = ""
    var style = ""
    var book = false
    /// 採点で×だった問題の束。
    var mistakes = false
    var count = 0
    var parts: [DeckPart] = []
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "title", "subject", "style", "book", "mistakes", "count", "parts", "cards"]

    init(id: String, title: String, subject: String = "", style: String = "", book: Bool = false,
         mistakes: Bool = false, count: Int = 0, parts: [DeckPart] = []) {
        self.id = id
        self.title = title
        self.subject = subject
        self.style = style
        self.book = book
        self.mistakes = mistakes
        self.count = count
        self.parts = parts
    }

    /// 家のサーバーの目次（kv `decks` の1つ。parts は {部分: {...}}）と、学びのたねの
    /// decks.js（parts は [{key, ...}]）のどちらでも読む。
    init(id: String, json o: [String: JSONValue]) {
        self.id = id
        title = o["title"]?.stringValue ?? id
        subject = o["subject"]?.stringValue ?? ""
        style = o["style"]?.stringValue ?? ""
        book = o["book"]?.boolValue ?? false
        mistakes = o["mistakes"]?.boolValue ?? false
        count = o["count"]?.intValue ?? 0
        var parts: [DeckPart] = []
        switch o["parts"] ?? .null {
        case .object(let map):
            for (key, value) in map {
                if let po = value.objectValue { parts.append(DeckPart(part: key, json: po)) }
            }
        case .array(let list):
            for (i, value) in list.enumerated() {
                guard let po = value.objectValue else { continue }
                parts.append(DeckPart(part: po["key"]?.textValue ?? String(i), json: po))
            }
        default:
            break
        }
        self.parts = parts.sorted { ($0.from, $0.part) < ($1.from, $1.part) }
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    /// 家のサーバーの目次の形（parts は {部分: {...}}、id はキーの側）。
    var serverJSON: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["title"] = .string(title)
        if !subject.isEmpty { o["subject"] = .string(subject) }
        if !style.isEmpty { o["style"] = .string(style) }
        if book { o["book"] = .bool(true) }
        if mistakes { o["mistakes"] = .bool(true) }
        o["count"] = .number(Double(count))
        var map: [String: JSONValue] = [:]
        for p in parts { map[p.part] = p.json(includeKey: false) }
        o["parts"] = .object(map)
        return .object(o)
    }

    var styleLabel: String {
        if mistakes { return "採点で×だった問題" }
        switch style {
        case "grammar": return "文法・語法"
        case "words": return "単語"
        case "term": return "一問一答"
        case "cloze": return "穴埋め"
        case "kanji": return "漢字"
        case "kobun": return "古文・漢文"
        case "pronunciation": return "発音"
        default: return "問いと答え"
        }
    }
}

/// カードをどこから出すか（学習マネージャーの予定の指定と同じ形）。
struct CardRange: Equatable, Sendable {
    enum By: String, Sendable {
        case no, page, part, due, weak, new, all
    }

    var deck: String
    var by: By = .all
    var from = 0
    var to = 0

    init(deck: String, by: By = .all, from: Int = 0, to: Int = 0) {
        self.deck = deck
        self.by = by
        self.from = from
        self.to = to
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let deck = o["deck"]?.stringValue else { return nil }
        self.deck = deck
        by = By(rawValue: o["by"]?.stringValue ?? "all") ?? .all
        from = o["from"]?.intValue ?? 0
        to = o["to"]?.intValue ?? 0
    }

    /// 部分の番号の見せ方。ふつうは0から数えた番号（1つ足して出す）。日付で分けた束
    /// （例 古文の毎日の確認 20261124）は日付として出す。
    static func partLabel(_ part: Int) -> String {
        if part >= 19_000_101, part <= 29_991_231 { return "\(part / 100 % 100)/\(part % 100)" }
        return "\(part + 1)"
    }

    func describe(_ info: DeckInfo?) -> String {
        let name = info?.title ?? deck
        switch by {
        case .no: return "\(name) No.\(from)–\(to)"
        case .page: return "\(name) p.\(from)–\(to)"
        case .part:
            return from == to
                ? "\(name) \(Self.partLabel(from))"
                : "\(name) \(Self.partLabel(from))–\(Self.partLabel(to))"
        case .due: return "\(name) 今日の復習"
        case .weak: return "\(name) 苦手"
        case .new: return "\(name) 新しいカード"
        case .all: return name
        }
    }
}
