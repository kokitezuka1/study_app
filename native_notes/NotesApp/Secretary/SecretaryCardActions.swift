import Foundation

private typealias Std = SecretaryStandardActions
private typealias Sup = SecretaryActionSupport

/// 単語カードの束とカードを変える命令（今のアプリの deck_* / card_* / test_range_set と同じ名前・引数）。
/// 束の目次・カード・覚え具合・テストの範囲は、どれも控え（deckIndex / card / deck / progress / testRange）で戻せる。
enum SecretaryCardActions {
    /// 秘書が足すカードを入れる部分（今のアプリと同じ）。
    static let mainPart = "main"
    static let maxCardsAtOnce = 200

    static var definitions: [SecretaryActionDefinition] {
        let cardFields: [String: SecretaryArgSpec] = [
            "front": .string("表（問い・単語）", required: true),
            "answer": .string("裏（答え・意味）", required: true),
            "point": .string("ひとことメモ"),
            "kind": .string("種類（既定 qa）", values: ["word", "qa", "choice"]),
            "choices": .array("選択肢（kind=choice のとき。2つ以上）"),
        ]
        var addArgs = cardFields
        addArgs["deck"] = .string("束の id（decks_list で調べる）", required: true)
        addArgs["note"] = .string("このカードのもとのノートの id（ノートへ戻れるように覚えておく）")
        addArgs["page"] = .any("もとのページ（id か 1 からの番号。note と一緒に）")
        return [
            SecretaryActionDefinition(
                name: "deck_create", description: "単語カードの束を新しく作る（カードは card_add で足す）",
                args: [
                    "title": .string("束の名前", required: true),
                    "subject": .string("教科"),
                ], confirmTitle: "束を作る"),
            SecretaryActionDefinition(
                name: "deck_rename", description: "束の名前（と教科）を変える（どの束でも）",
                args: [
                    "deck": .string("束の id", required: true),
                    "title": .string("新しい名前", required: true),
                    "subject": .string("新しい教科（省略は今のまま）"),
                ], confirmTitle: "束の名前を変える"),
            SecretaryActionDefinition(
                name: "deck_delete", description: "束をカードごと消す（覚え具合の記録は残る。控えがあるので戻せる）",
                args: ["deck": .string("束の id", required: true)],
                confirmTitle: "束を消す", destructive: true),
            SecretaryActionDefinition(
                name: "card_add", description: "束にカードを1枚足す（表=問い、裏=答え。もとのノートとページも覚えておける）",
                args: addArgs, confirmTitle: "カードを足す"),
            SecretaryActionDefinition(
                name: "cards_add_many", description: "束にカードをまとめて足す（\(maxCardsAtOnce)枚まで。1枚ずつ front・answer・point・kind・choices）",
                args: [
                    "deck": .string("束の id", required: true),
                    "cards": .array("カードの配列（[{front, answer, point?, kind?, choices?}]）", required: true),
                ], confirmTitle: "カードをまとめて足す"),
            SecretaryActionDefinition(
                name: "card_edit", description: "カードの表・裏・メモを直す（どの束のカードでも。指定した項目だけ）",
                args: [
                    "deck": .string("束の id", required: true),
                    "id": .string("カードの id（deck_read で調べる）", required: true),
                    "front": .string("新しい表"),
                    "answer": .string("新しい裏"),
                    "point": .string("新しいメモ"),
                    "ja": .string("日本語訳"),
                    "choices": .array("新しい選択肢"),
                ], confirmTitle: "カードを直す"),
            SecretaryActionDefinition(
                name: "card_delete", description: "カードを束から外す（どの束でも。控えがあるので戻せる）",
                args: [
                    "deck": .string("束の id", required: true),
                    "id": .string("カードの id", required: true),
                ], confirmTitle: "カードを外す", destructive: true),
            SecretaryActionDefinition(
                name: "card_move", description: "カードを別の束へ移す（覚え具合はもとの束に残る）",
                args: [
                    "deck": .string("今の束の id", required: true),
                    "id": .string("カードの id", required: true),
                    "to": .string("移す先の束の id", required: true),
                ], confirmTitle: "カードを移す"),
            SecretaryActionDefinition(
                name: "card_reset", description: "カードの進み具合を最初に戻す（idを省くと、その束のすべてのカード）",
                args: [
                    "deck": .string("束の id", required: true),
                    "id": .string("カードの id（省略で束ぜんぶ）"),
                ], confirmTitle: "カードの進み具合を戻す"),
            SecretaryActionDefinition(
                name: "test_range_set", description: "束の「次のテストの範囲」を決める（clear=trueで消す）",
                args: [
                    "deck": .string("束の id", required: true),
                    "by": .string("範囲の数え方", values: ["no", "page"]),
                    "from": .integer("始まり"),
                    "to": .integer("終わり"),
                    "date": .string("テストの日 YYYY-MM-DD（過ぎたら使わない）"),
                    "label": .string("ひとこと（「小テスト」など）"),
                    "clear": .boolean("trueなら範囲を消す"),
                ], confirmTitle: "テストの範囲を決める"),
        ]
    }

    // MARK: 道具

    struct Draft: Equatable {
        var front: String
        var answer: String
        var point: String
        var kind: String
        var choices: [String]
    }

    /// カード1枚の引数を確かめる（だめなら理由。何枚目かは呼び出し側が添える）。
    static func draft(_ o: SecretaryObject) throws -> Draft {
        let front = (o["front"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 今のアプリのチャットのカードと同じく back も受ける。
        let answer = (o["answer"]?.string ?? o["back"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if front.isEmpty || answer.isEmpty { throw SecretaryActionError("表と裏（答え）が必要です") }
        if front.count > 2000 || answer.count > 4000 { throw SecretaryActionError("カードの文字が長すぎます") }
        let kind = o["kind"]?.string ?? "qa"
        guard ["word", "qa", "choice"].contains(kind) else { throw SecretaryActionError("kind は word / qa / choice のどれかにしてください") }
        let choices = Sup.strings(o["choices"])
        if kind == "choice" && choices.count < 2 { throw SecretaryActionError("kind=choice には選択肢が2つ以上要ります") }
        return Draft(front: front, answer: answer, point: (o["point"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                     kind: kind, choices: kind == "choice" ? choices : [])
    }

    @MainActor
    static func deck(_ c: SecretaryActionContext, _ id: String?) throws -> (CardStore, DeckInfo) {
        let store = try c.resources.requireCards()
        let id = id ?? ""
        guard let info = store.decks[id] else { throw SecretaryActionError("束が見つかりません: \(id)") }
        return (store, info)
    }

    /// 秘書が足すカードの部分を目次に入れておく（目次に部分があると、目次に無い部分のカードは読まれないため）。
    static func withPart(_ info: DeckInfo, _ part: String) -> DeckInfo {
        var info = info
        if !info.parts.isEmpty, !info.parts.contains(where: { $0.part == part }) { info.parts.append(DeckPart(part: part)) }
        return info
    }

    /// 束の中の次の番号（番号のあるカードの最大 + 1）。
    static func nextNumber(_ cards: [Flashcard]) -> Int {
        (cards.compactMap(\.number).max() ?? 0) + 1
    }

    static func cardCapture(_ deck: String, _ id: String) -> SecretaryObject {
        ["t": "card", "deck": .string(deck), "id": .string(id)]
    }

    static func indexCapture(_ deck: String) -> SecretaryObject {
        ["t": "deckIndex", "id": .string(deck)]
    }

    // MARK: 実行のしかた

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        table["deck_create"] = { c, a in
            let title = Sup.trimmed(a, "title") ?? ""
            if title.isEmpty { throw SecretaryActionError("名前が空です") }
            let subject = Sup.trimmed(a, "subject") ?? ""
            _ = try c.resources.requireCards()
            let id = c.newID()
            return SecretaryActionPlan(
                capture: [indexCapture(id), ["t": "deckPart", "deck": .string(id), "part": .string(mainPart)]],
                detail: "束「\(title)」を作ります" + (subject.isEmpty ? "" : "（教科「\(subject)」）")
            ) {
                let store = try c.resources.requireCards()
                if store.decks[id] != nil { return SecretaryActionOutcome("すでに作ってあります", data: ["id": .string(id)]) }
                var info = DeckInfo(id: id, title: title, subject: subject, style: "qa", parts: [DeckPart(part: mainPart)])
                info.extra["source"] = .string("secretary")
                info.extra["updated"] = .string(NoteJSON.formatUTC(c.now))
                store.setDeck(info, cards: [])
                return SecretaryActionOutcome("束「\(title)」を作りました", data: ["id": .string(id)])
            }
        }

        table["deck_rename"] = { c, a in
            let (_, info) = try deck(c, a.secString("deck"))
            let title = Sup.trimmed(a, "title") ?? ""
            if title.isEmpty { throw SecretaryActionError("名前が空です") }
            let subject = Sup.trimmed(a, "subject")
            return SecretaryActionPlan(capture: [indexCapture(info.id)], detail: "束「\(info.title)」→「\(title)」") {
                let (store, now) = try deck(c, info.id)
                var changed = now
                changed.title = title
                if let subject { changed.subject = subject }
                store.setDeck(changed, cards: store.cardsOf(info.id))
                return SecretaryActionOutcome("束の名前を「\(title)」にしました")
            }
        }

        table["deck_delete"] = { c, a in
            let (store, info) = try deck(c, a.secString("deck"))
            let count = store.cardsOf(info.id).count
            return SecretaryActionPlan(capture: [["t": "deck", "id": .string(info.id)]],
                                       detail: "束「\(info.title)」をカード \(count) 枚ごと消します（覚え具合の記録は残ります。戻せます）") {
                let store = try c.resources.requireCards()
                if store.decks[info.id] != nil { store.removeDeck(info.id) }
                return SecretaryActionOutcome("束「\(info.title)」を消しました")
            }
        }

        table["card_add"] = { c, a in
            let (_, info) = try deck(c, a.secString("deck"))
            let d = try draft(a)
            var link: [String: JSONValue] = [:]
            if let noteID = a.secString("note") {
                let doc = try c.doc(noteID)
                link["note_id"] = .string(doc.id)
                if let ref = a["page"], !ref.isNull { link["page_id"] = .string(try Std.resolvePage(doc, ref).page.id) }
            }
            let extra = link
            let cardID = "\(info.id):\(c.newID())"
            return SecretaryActionPlan(capture: [cardCapture(info.id, cardID), indexCapture(info.id)],
                                       detail: "束「\(info.title)」に「\(Std.clip(d.front, 40))」→「\(Std.clip(d.answer, 40))」") {
                let (store, now) = try deck(c, info.id)
                var list = store.cardsOf(info.id)
                if list.contains(where: { $0.id == cardID }) {
                    return SecretaryActionOutcome("すでに足してあります", data: ["id": .string(cardID)])
                }
                list.append(Flashcard(id: cardID, front: d.front, answer: d.answer, no: String(nextNumber(list)), part: mainPart,
                                      kind: d.kind, choices: d.choices, point: d.point, dueFrom: CardDates.dateKey(c.now), extra: extra))
                store.setDeck(withPart(now, mainPart), cards: list)
                return SecretaryActionOutcome("カードを足しました", data: ["id": .string(cardID)])
            }
        }

        table["cards_add_many"] = { c, a in
            let (_, info) = try deck(c, a.secString("deck"))
            let raw = a["cards"]?.array ?? []
            if raw.isEmpty { throw SecretaryActionError("カードがありません") }
            if raw.count > maxCardsAtOnce { throw SecretaryActionError("一度に足せるのは \(maxCardsAtOnce) 枚までです（\(raw.count) 枚）") }
            var drafts: [Draft] = []
            for (i, item) in raw.enumerated() {
                guard let o = item.object else { throw SecretaryActionError("\(i + 1) 枚目: カードは {front, answer} の形にしてください") }
                do {
                    drafts.append(try draft(o))
                } catch let e as SecretaryActionError {
                    throw SecretaryActionError("\(i + 1) 枚目: \(e.message)")
                }
            }
            let ids = drafts.map { _ in "\(info.id):\(c.newID())" }
            let all = drafts
            var capture = ids.map { cardCapture(info.id, $0) }
            capture.append(indexCapture(info.id))
            return SecretaryActionPlan(capture: capture,
                                       detail: "束「\(info.title)」にカード \(all.count) 枚（「\(Std.clip(all[0].front, 30))」など）") {
                let (store, now) = try deck(c, info.id)
                var list = store.cardsOf(info.id)
                let have = Set(list.map(\.id))
                var number = nextNumber(list)
                var added = 0
                for (id, d) in zip(ids, all) where !have.contains(id) {
                    list.append(Flashcard(id: id, front: d.front, answer: d.answer, no: String(number), part: mainPart,
                                          kind: d.kind, choices: d.choices, point: d.point, dueFrom: CardDates.dateKey(c.now)))
                    number += 1
                    added += 1
                }
                store.setDeck(withPart(now, mainPart), cards: list)
                return SecretaryActionOutcome("カードを \(added) 枚足しました",
                                              data: ["ids": .array(ids.map { .string($0) }), "added": .number(Double(added))])
            }
        }

        table["card_edit"] = { c, a in
            let (store, info) = try deck(c, a.secString("deck"))
            let id = a.secString("id") ?? ""
            guard let card = store.cardsOf(info.id).first(where: { $0.id == id }) else { throw SecretaryActionError("カードが見つかりません: \(id)") }
            for k in ["front", "answer"] {
                if let s = a.secString(k), s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw SecretaryActionError("\(k) が空です") }
            }
            let keys = ["front", "answer", "point", "ja", "choices"]
            if !keys.contains(where: { k in a[k].map { !$0.isNull } ?? false }) {
                throw SecretaryActionError("直す項目（\(keys.joined(separator: "・"))）がありません")
            }
            return SecretaryActionPlan(capture: [cardCapture(info.id, id), indexCapture(info.id)],
                                       detail: "カード「\(Std.clip(card.front, 40))」を直します") {
                let (store, now) = try deck(c, info.id)
                var list = store.cardsOf(info.id)
                guard let i = list.firstIndex(where: { $0.id == id }) else { throw SecretaryActionError("カードが見つかりません: \(id)") }
                if let s = Sup.trimmed(a, "front") { list[i].front = s }
                if let s = Sup.trimmed(a, "answer") { list[i].answer = s }
                if let s = Sup.trimmed(a, "point") { list[i].point = s }
                if let s = Sup.trimmed(a, "ja") { list[i].ja = s }
                if a["choices"]?.array != nil { list[i].choices = Sup.strings(a["choices"]) }
                store.setDeck(now, cards: list)
                return SecretaryActionOutcome("カードを直しました")
            }
        }

        table["card_delete"] = { c, a in
            let (store, info) = try deck(c, a.secString("deck"))
            let id = a.secString("id") ?? ""
            guard let card = store.cardsOf(info.id).first(where: { $0.id == id }) else { throw SecretaryActionError("カードが見つかりません: \(id)") }
            return SecretaryActionPlan(
                capture: [cardCapture(info.id, id), ["t": "progress", "deck": .string(info.id), "id": .string(id)], indexCapture(info.id)],
                detail: "束「\(info.title)」からカード「\(Std.clip(card.front, 40))」を外します（戻せます）"
            ) {
                let (store, now) = try deck(c, info.id)
                store.setDeck(now, cards: store.cardsOf(info.id).filter { $0.id != id })
                return SecretaryActionOutcome("カードを外しました")
            }
        }

        table["card_move"] = { c, a in
            let (store, from) = try deck(c, a.secString("deck"))
            let (_, to) = try deck(c, a.secString("to"))
            if from.id == to.id { throw SecretaryActionError("同じ束へは移せません") }
            let id = a.secString("id") ?? ""
            guard let card = store.cardsOf(from.id).first(where: { $0.id == id }) else { throw SecretaryActionError("カードが見つかりません: \(id)") }
            if store.cardsOf(to.id).contains(where: { $0.id == id }) { throw SecretaryActionError("移す先に同じ id のカードがあります: \(id)") }
            return SecretaryActionPlan(
                capture: [cardCapture(from.id, id), cardCapture(to.id, id), indexCapture(from.id), indexCapture(to.id)],
                detail: "カード「\(Std.clip(card.front, 40))」を束「\(from.title)」から「\(to.title)」へ移します"
            ) {
                let (store, fromNow) = try deck(c, from.id)
                let (_, toNow) = try deck(c, to.id)
                guard var moving = store.cardsOf(from.id).first(where: { $0.id == id }) else {
                    throw SecretaryActionError("カードが見つかりません: \(id)")
                }
                var target = store.cardsOf(to.id)
                if !target.contains(where: { $0.id == id }) {
                    moving.part = mainPart
                    moving.no = String(nextNumber(target))
                    target.append(moving)
                    store.setDeck(withPart(toNow, mainPart), cards: target)
                }
                store.setDeck(fromNow, cards: store.cardsOf(from.id).filter { $0.id != id })
                return SecretaryActionOutcome("カードを束「\(to.title)」へ移しました")
            }
        }

        table["card_reset"] = { c, a in
            let (store, info) = try deck(c, a.secString("deck"))
            let id = a.secString("id")
            if let id, !store.cardsOf(info.id).contains(where: { $0.id == id }) { throw SecretaryActionError("カードが見つかりません: \(id)") }
            var capture: SecretaryObject = ["t": "progress", "deck": .string(info.id)]
            if let id { capture["id"] = .string(id) }
            let count = id == nil ? store.cardsOf(info.id).count : 1
            return SecretaryActionPlan(capture: [capture],
                                       detail: "束「\(info.title)」のカード \(count) 枚の進み具合を最初に戻します（戻せます）") {
                let store = try c.resources.requireCards()
                let ids = id.map { [$0] } ?? store.cardsOf(info.id).map(\.id)
                for x in ids { store.restore(info.id, x, to: CardProgress(), now: c.now) }
                return SecretaryActionOutcome("進み具合を戻しました（\(ids.count) 枚）")
            }
        }

        table["test_range_set"] = { c, a in
            let (_, info) = try deck(c, a.secString("deck"))
            let clear = a.secBool("clear") ?? false
            var range: CardTestRange?
            if !clear {
                guard let from = a.secInt("from"), let to = a.secInt("to") else { throw SecretaryActionError("from と to が必要です") }
                if from > to { throw SecretaryActionError("from は to 以下にしてください") }
                if from < 0 { throw SecretaryActionError("from は 0 以上にしてください") }
                let date = try a.secString("date").map(Sup.checkDate) ?? ""
                range = CardTestRange(deck: info.id, by: a.secString("by") == "page" ? .page : .no, from: from, to: to,
                                      label: Sup.trimmed(a, "label") ?? "", date: date, source: "secretary")
            }
            let chosen = range
            let text = chosen.map { "\($0.by == .page ? "p." : "No.")\($0.from)〜\($0.to)" + ($0.date.isEmpty ? "" : "（\($0.date)）") }
            return SecretaryActionPlan(capture: [["t": "testRange", "deck": .string(info.id)]],
                                       detail: text.map { "束「\(info.title)」の次のテストの範囲を \($0) に" } ?? "束「\(info.title)」のテストの範囲を消します") {
                let store = try c.resources.requireCards()
                store.setTestRange(info.id, chosen, now: c.now)
                return SecretaryActionOutcome(text.map { "テスト範囲を \($0) にしました" } ?? "テスト範囲を消しました")
            }
        }

        return table
    }
}
