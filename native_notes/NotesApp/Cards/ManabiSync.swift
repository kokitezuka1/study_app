import Foundation

// 学びのたねとノートアプリの束を合わせる道具（画面・同期から切り離して単体テストする）。
// 考え方は docs/MANABI-SYNC.md。
//
// - 親はノートアプリ。ノートアプリの束（chat-・vocab-・grading-、または source が chat / note / grading / manabi）は
//   カード id ごとに合わせる: 同じ id は1枚（重ならない）、両方で変わっていたら edited の新しいほう、
//   同じならノートアプリのほう。中身が同じで id だけ違うカードは入れない（覚え具合は手元の id へ寄せる）。
// - 本の束（家のサーバーが作る教材）は、届いた形をそのまま使う（今までどおり）。覚え具合はカード id ごと
//   なので、どちらにしても消えない。
// - 暗号化されたファイルは読まない。形を見て暗号らしければ飛ばすだけで、決して解かない。

/// 暗号化されたファイルかどうかを、形だけで見分ける（中身は解かない）。
enum ManabiEncryptionCheck {
    static func looksEncrypted(_ data: Data) -> Bool {
        // gzip のままのもの（学びのたねは、まとめて縮めてから暗号にする）。
        if data.count >= 2, data[data.startIndex] == 0x1F, data[data.startIndex + 1] == 0x8B { return true }
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return looksEncrypted(text)
    }

    static func looksEncrypted(_ text: String) -> Bool {
        // ふつうの decks.js（暗号になっていれば、この印は読めない）。
        if text.contains("CARD_DECKS.push(") { return false }
        // サイトのページ（パスワードの画面と、暗号の箱を開ける仕組み）。
        if text.contains("crypto.subtle.decrypt") || text.contains("manabi:key") { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 1行目が {salt, iv, …} の JSON（ソース一式の暗号の頭）か、{s, v, c}（ページの暗号の箱）。
        let firstLine = String(trimmed.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" })
        if let head = (try? JSONDecoder().decode(JSONValue.self, from: Data(firstLine.utf8)))?.objectValue {
            let keys = Set(head.keys)
            if keys.isSuperset(of: ["salt", "iv"]) || keys.isSuperset(of: ["s", "v", "c"]) { return true }
        }
        // 全体が1つの長い base64 のかたまり。
        if trimmed.count >= 256, !trimmed.contains("{"), trimmed.allSatisfy(isBase64Like) { return true }
        return false
    }

    private static func isBase64Like(_ c: Character) -> Bool {
        if c.isWhitespace { return true }
        guard c.isASCII else { return false }
        return c.isLetter || c.isNumber || c == "+" || c == "/" || c == "=" || c == "-" || c == "_"
    }
}

/// カード id ごとに合わせる。
enum ManabiCardMerge {
    /// カードを変えた時刻（ミリ秒）を入れる項目。知らない項目なので、どのアプリも読んだまま書き戻す。
    static let editedKey = "edited"

    enum Policy: Sendable {
        /// ノートアプリの束: 両方のカードを合わせる（消したものは基準から分かるときだけ外す）。
        case union
        /// 本の束: 届いた形をそのまま使う。
        case snapshot
    }

    struct Outcome: Equatable, Sendable {
        var cards: [Flashcard] = []
        /// 手元で変えた・作ったので手元のものを使ったカード（送るときに edited を付ける）。
        var keptLocal: Set<String> = []
        /// 届いた側から新しく入ったカードの数。
        var added = 0
        /// 両方で変わっていたカードの数。
        var conflicts = 0
        /// 中身が同じで id だけ違ったので入れなかったカード（届いた id → 手元の id）。
        var aliases: [String: String] = [:]
        /// 外したカードの id。
        var removed: [String] = []
    }

    /// カードの中身の指紋（edited は除く）。同じ中身なら同じ値。
    static func fingerprint(_ card: Flashcard) -> String {
        var c = card
        c.extra[editedKey] = nil
        return fnv1a(ManabiDeckFormat.jsonText(c.json(includePart: true)))
    }

    static func fingerprints(_ cards: [Flashcard]) -> [String: String] {
        var out: [String: String] = [:]
        for c in cards where out[c.id] == nil { out[c.id] = fingerprint(c) }
        return out
    }

    /// カードを変えた時刻（無ければ 0）。
    static func edited(_ card: Flashcard) -> Int64 {
        guard let n = card.extra[editedKey]?.numberValue, n.isFinite, n > 0, n < 9e15 else { return 0 }
        return Int64(n)
    }

    /// ids のカードに、変えた時刻を付ける。
    static func stamped(_ cards: [Flashcard], ids: Set<String>, at millis: Int64) -> [Flashcard] {
        guard !ids.isEmpty else { return cards }
        return cards.map { card in
            guard ids.contains(card.id) else { return card }
            var c = card
            c.extra[editedKey] = .number(Double(millis))
            return c
        }
    }

    /// 手元（local）と届いたもの（incoming）を合わせる。base は前にそろえたときの指紋（カード id → 指紋）。
    /// base が無ければ（ファイルの読み込みなど）、消したかどうかは分からないので何も外さない。
    static func merge(local: [Flashcard], incoming: [Flashcard], base: [String: String]?,
                      policy: Policy = .union) -> Outcome {
        var out = Outcome()
        if policy == .snapshot {
            var ids: Set<String> = []
            out.cards = incoming.filter { ids.insert($0.id).inserted }
            let localIDs = Set(local.map(\.id))
            out.added = out.cards.filter { !localIDs.contains($0.id) }.count
            out.removed = local.map(\.id).filter { !ids.contains($0) }
            return out
        }
        let remote = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        for card in local where seen.insert(card.id).inserted {
            let localPrint = fingerprint(card)
            let basePrint = base?[card.id]
            guard let other = remote[card.id] else {
                if let basePrint, basePrint == localPrint {
                    // 相手で消された（手元では変えていない）。
                    out.removed.append(card.id)
                } else {
                    // 手元で作った・変えたカード。
                    out.cards.append(card)
                    out.keptLocal.insert(card.id)
                }
                continue
            }
            let remotePrint = fingerprint(other)
            if localPrint == remotePrint {
                out.cards.append(card)
                continue
            }
            let localChanged = basePrint != localPrint
            let remoteChanged = basePrint != remotePrint
            if remoteChanged && !localChanged {
                out.cards.append(other)
            } else if localChanged && !remoteChanged {
                out.cards.append(card)
                out.keptLocal.insert(card.id)
            } else {
                // 両方で変わっていた: edited の新しいほう。同じ（どちらも無い）ならノートアプリのほう。
                out.conflicts += 1
                if edited(other) > edited(card) {
                    out.cards.append(other)
                } else {
                    out.cards.append(card)
                    out.keptLocal.insert(card.id)
                }
            }
        }
        var byContent: [String: String] = [:]
        for card in out.cards where byContent[contentKey(card)] == nil { byContent[contentKey(card)] = card.id }
        for card in incoming where seen.insert(card.id).inserted {
            if let basePrint = base?[card.id] {
                // 手元で消したカード。相手で変えていなければ外したまま。
                if basePrint == fingerprint(card) {
                    out.removed.append(card.id)
                    continue
                }
            } else if let same = byContent[contentKey(card)] {
                // 同じ中身のカードが手元に別の id である（両方のアプリで同じものを作った）。
                out.aliases[card.id] = same
                continue
            }
            out.cards.append(card)
            out.added += 1
            if byContent[contentKey(card)] == nil { byContent[contentKey(card)] = card.id }
        }
        return out
    }

    /// 束の目次を合わせる。local があればそれを元に、無い項目・部分を incoming から足す。
    /// カードのある部分は必ず目次に入れる（目次に無い部分のカードは CardStore が入れないため）。
    static func mergeInfo(local: DeckInfo?, incoming: DeckInfo, cards: [Flashcard]) -> DeckInfo {
        var info = local ?? incoming
        if let local {
            if local.title.isEmpty || local.title == local.id { info.title = incoming.title }
            if info.subject.isEmpty { info.subject = incoming.subject }
            if info.style.isEmpty { info.style = incoming.style }
            for (key, value) in incoming.extra where info.extra[key] == nil { info.extra[key] = value }
            let have = Set(info.parts.map(\.part))
            for p in incoming.parts where !have.contains(p.part) { info.parts.append(p) }
        }
        var counts: [String: Int] = [:]
        for c in cards { counts[c.part, default: 0] += 1 }
        let have = Set(info.parts.map(\.part))
        var missing: [String] = []
        for c in cards where !have.contains(c.part) && !missing.contains(c.part) { missing.append(c.part) }
        for p in missing { info.parts.append(DeckPart(part: p)) }
        for i in info.parts.indices { info.parts[i].count = counts[info.parts[i].part] ?? 0 }
        info.count = cards.count
        return info
    }

    private static func contentKey(_ card: Flashcard) -> String {
        let front = card.front.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = card.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(card.part)\u{1F}\(front)\u{1F}\(answer)"
    }

    /// 64ビットの FNV-1a（毎回・どの端末でも同じ値。Swift の hashValue は起動ごとに変わるので使わない）。
    static func fnv1a(_ text: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        return String(h, radix: 16)
    }
}

/// 学びのたねから書き出した（暗号化していない）ファイルを、ノートアプリへ合わせて入れる。
///
/// 読める形:
/// - decks.js（`window.CARD_DECKS.push({...})` が並んだもの）
/// - 束の JSON（1冊 `{id, title, cards}` か、その配列）
/// - まとめの JSON `{"decks": [束…], "progress": {束id: {"cards": {カードid: 覚え具合}}}}`
///   （覚え具合はノートアプリ・家のサーバーと同じ短いキー st, df, ph, due, last, t, n, w）
enum ManabiImport {
    struct Result: Equatable, Sendable {
        var decks = 0
        var skipped = 0
        /// 暗号化されていて読まなかった数（解かない）。
        var encrypted = 0
        /// 新しく入ったカードの数。
        var newCards = 0
        /// 覚え具合を新しくしたカードの数。
        var progressCards = 0
    }

    /// 学びのたねから来て、まだノートアプリに無かった束に付ける印（ノートアプリの束として扱う）。
    static let manabiSource = "manabi"

    /// ノートアプリが親になる束か（カード id ごとに合わせ、同期がオンなら家のサーバーへも送る）。
    static func isNoteOwned(_ info: DeckInfo) -> Bool {
        if info.id.hasPrefix("chat-") || info.id.hasPrefix("vocab-") || info.id.hasPrefix("grading-") { return true }
        let source = info.extra["source"]?.stringValue ?? ""
        return ["chat", "note", "grading", manabiSource].contains(source)
    }

    @MainActor
    static func importText(_ text: String, into store: CardStore) -> Result {
        if ManabiEncryptionCheck.looksEncrypted(text) { return Result(encrypted: 1) }
        var result = Result()
        var decks: [ManabiDeck] = []
        var progress: [String: DeviceCardProgress] = [:]
        if text.contains("CARD_DECKS") {
            let parsed = ManabiDeckFormat.parse(text)
            decks = parsed.decks
            result.skipped = parsed.skipped
        } else {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
                return Result(skipped: 1)
            }
            let items: [JSONValue]
            if let bundle = value.objectValue, let list = bundle["decks"]?.arrayValue {
                items = list
                for (deck, p) in bundle["progress"]?.objectValue ?? [:] { progress[deck] = DeviceCardProgress(json: p) }
            } else {
                items = value.arrayValue ?? [value]
            }
            for item in items {
                if let deck = ManabiDeckFormat.deck(from: item) {
                    decks.append(deck)
                } else {
                    result.skipped += 1
                }
            }
        }
        var aliases: [String: [String: String]] = [:]
        for deck in decks {
            let applied = apply(deck, to: store)
            result.decks += 1
            result.newCards += applied.added
            aliases[deck.info.id] = applied.aliases
        }
        for deck in progress.keys.sorted() {
            guard let given = progress[deck] else { continue }
            let map = aliases[deck] ?? [:]
            var remapped = DeviceCardProgress()
            for (id, state) in given.cards {
                let target = map[id] ?? id
                if let old = remapped.cards[target], old.touched >= state.touched { continue }
                remapped.cards[target] = state
            }
            result.progressCards += store.mergeImportedProgress(deck, remapped)
        }
        return result
    }

    /// 1冊を入れる。入ったカードの数と、入れなかった同じ中身のカード（届いた id → 手元の id）を返す。
    @MainActor
    static func apply(_ deck: ManabiDeck, to store: CardStore) -> (added: Int, aliases: [String: String]) {
        let id = deck.info.id
        guard let local = store.decks[id] else {
            var info = deck.info
            if (info.extra["source"]?.stringValue ?? "").isEmpty { info.extra["source"] = .string(manabiSource) }
            let merged = ManabiCardMerge.merge(local: [], incoming: deck.cards, base: nil)
            store.setDeck(ManabiCardMerge.mergeInfo(local: nil, incoming: info, cards: merged.cards), cards: merged.cards)
            return (merged.cards.count, merged.aliases)
        }
        guard isNoteOwned(local) else {
            // 本の束: 届いた形をそのまま（今までどおり）。覚え具合はカード id ごとなので残る。
            let merged = ManabiCardMerge.merge(local: store.cardsOf(id), incoming: deck.cards, base: nil, policy: .snapshot)
            store.setDeck(deck.info, cards: merged.cards)
            return (merged.added, [:])
        }
        let merged = ManabiCardMerge.merge(local: store.cardsOf(id), incoming: deck.cards, base: nil)
        store.setDeck(ManabiCardMerge.mergeInfo(local: local, incoming: deck.info, cards: merged.cards), cards: merged.cards)
        return (merged.added, merged.aliases)
    }
}
