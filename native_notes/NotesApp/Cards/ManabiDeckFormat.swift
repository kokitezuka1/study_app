import Foundation

// 学びのたねの decks.js の読み書き。
//
// 学びのたねは静的なサイトで、カードを次の形で持っている（ノートアプリの束から Mac で作っている）:
//
//   window.CARD_DECKS = window.CARD_DECKS || [];
//   window.CARD_DECKS.push({"id": "…", "title": "…", "subject": "…", "style": "term",
//     "parts": [{"key": "0", "label": "…", "by": "part", "from": 0, "to": 0}],
//     "cards": [{"id": "<束>:<部分>:<番号>", "no": "…", "page": 12, "part": "0", "section": "…", …}]});
//
// ここで読んだ束とカードは、家のサーバーの束と同じ DeckInfo・Flashcard になる。
// カードの id はそのまま使うので、覚え具合（カード id ごと）を学びのたねと共有できる。

struct ManabiDeck: Equatable, Sendable {
    var info: DeckInfo
    var cards: [Flashcard]
}

enum ManabiDeckFormat {
    struct ParseResult: Equatable, Sendable {
        var decks: [ManabiDeck] = []
        /// 読めなかった push(...) の数（JSON でない書き方など）。
        var skipped = 0
    }

    /// decks.js の文字から、push された束を全部読む。
    static func parse(_ script: String) -> ParseResult {
        var result = ParseResult()
        for body in pushedObjects(in: script) {
            guard let data = body.data(using: .utf8),
                  let value = try? JSONDecoder().decode(JSONValue.self, from: data),
                  let deck = deck(from: value) else {
                result.skipped += 1
                continue
            }
            result.decks.append(deck)
        }
        return result
    }

    /// JSON の1つの束を読む。id が無ければ nil。
    static func deck(from value: JSONValue) -> ManabiDeck? {
        guard let o = value.objectValue, let id = o["id"]?.textValue, !id.isEmpty else { return nil }
        var info = DeckInfo(id: id, json: o)
        let cards = (o["cards"]?.arrayValue ?? []).compactMap { Flashcard(json: $0) }
        if info.count == 0 { info.count = cards.count }
        // 部分ごとの枚数が書いていなければ数える。
        var counts: [String: Int] = [:]
        for c in cards { counts[c.part, default: 0] += 1 }
        for i in info.parts.indices where info.parts[i].count == 0 {
            info.parts[i].count = counts[info.parts[i].part] ?? 0
        }
        return ManabiDeck(info: info, cards: cards)
    }

    /// 束を decks.js の形にする（学びのたねの publish の形）。キーの並びは毎回同じにする。
    static func script(for decks: [ManabiDeck]) -> String {
        var out = "window.CARD_DECKS = window.CARD_DECKS || [];\n"
        for deck in decks {
            out += "window.CARD_DECKS.push(\(jsonText(object(for: deck))));\n"
        }
        return out
    }

    static func object(for deck: ManabiDeck) -> JSONValue {
        let info = deck.info
        var o = info.extra.filter { !DeckInfo.knownKeys.contains($0.key) }
        o["id"] = .string(info.id)
        o["title"] = .string(info.title)
        if !info.subject.isEmpty { o["subject"] = .string(info.subject) }
        if !info.style.isEmpty { o["style"] = .string(info.style) }
        if info.book { o["book"] = .bool(true) }
        if info.mistakes { o["mistakes"] = .bool(true) }
        o["count"] = .number(Double(deck.cards.count))
        o["parts"] = .array(info.parts.map { $0.json(includeKey: true) })
        o["cards"] = .array(deck.cards.map { $0.json(includePart: true) })
        return .object(o)
    }

    static func jsonText(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let s = String(data: data, encoding: .utf8) else { return "null" }
        return s
    }

    /// `CARD_DECKS.push(` のあとの { … } を、文字列の中の括弧を数えないようにして切り出す。
    static func pushedObjects(in script: String) -> [String] {
        let marker = Array("CARD_DECKS.push(")
        let chars = Array(script)
        var out: [String] = []
        var i = 0
        while i + marker.count <= chars.count {
            guard chars[i] == marker[0], Array(chars[i..<(i + marker.count)]) == marker else {
                i += 1
                continue
            }
            var j = i + marker.count
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            guard j < chars.count, chars[j] == "{" else {
                i = j
                continue
            }
            var depth = 0
            var inString: Character?
            var escaped = false
            var end: Int?
            var k = j
            while k < chars.count {
                let c = chars[k]
                if let q = inString {
                    if escaped {
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == q {
                        inString = nil
                    }
                } else if c == "\"" || c == "'" {
                    inString = c
                } else if c == "{" {
                    depth += 1
                } else if c == "}" {
                    depth -= 1
                    if depth == 0 {
                        end = k
                        break
                    }
                }
                k += 1
            }
            guard let end else { break }
            out.append(String(chars[j...end]))
            i = end + 1
        }
        return out
    }
}
