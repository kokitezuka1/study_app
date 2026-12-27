import Foundation

/// 戻すための控えの、ノートの欄・ページ・部品・しおり（`SecretarySnapshots`）のほかの種類。
/// 名前と形は、今のアプリの secretary_snapshots.dart にあるものはそれに合わせた（同じ控えをどちらでも戻せるように）。
///
/// - `pageFields` ページの背景（img・テンプレートの印・元の画像・間隔）
/// - `pageList` ページの部品の一覧まるごと（`list` が textNotes / stickers / imageNotes / strokes）。手書きを消すときなど
/// - `vocabItem` ノートの単語帳の1項目 / `toc` 自動の目次（toc と tocMeta）
/// - `folderTree` フォルダ（path とその下）の色・お気に入り（path が空ならすべて）
/// - `deckIndex` 束の目次の1行 / `deckPart` 束の1部分のカード / `deck` 束まるごと（目次とカード）
/// - `card` カード1枚 / `progress` カードの覚え具合（id が無ければ束のすべて）/ `testRange` 次のテストの範囲
/// - `goal` 目標1つ / `agendaItem` 予定の項目の印（できた・隠した）
/// - `pagesAdded` 命令（prefix）が足したページ（id が `<prefix>-p<番号>`）。PDF のページを足す命令で使う（今のアプリと同じ形）
enum SecretaryMoreSnapshots {
    private static func page(_ doc: StudyDocument?, _ id: String?) -> (index: Int, page: StudyPage)? {
        guard let doc, let id, let i = doc.pages.firstIndex(where: { $0.id == id }) else { return nil }
        return (i, doc.pages[i])
    }

    private static func extraString(_ page: StudyPage, _ key: String) -> SecretaryJSON {
        if case .string(let s)? = page.extra[key] { return .string(s) }
        return .null
    }

    /// 控えの一覧（saved）から、ids の部品だけを今の一覧へ戻す。控えに無い ids は外す。ids のほかの部品には触らない。
    /// ids が nil なら、控えの一覧をまるごと使う（前の形の控え）。
    static func restoreList<T>(_ current: [T], saved: [T], ids: Set<String>?, idOf: (T) -> String) -> [T] {
        guard let ids else { return saved }
        let savedIDs = Set(saved.map(idOf))
        var out = current.filter { !ids.contains(idOf($0)) || savedIDs.contains(idOf($0)) }
        var present = Set(out.map(idOf))
        var previous: String?
        for item in saved {
            let id = idOf(item)
            if ids.contains(id), !present.contains(id) {
                // もとの前の部品の、すぐ後ろへ（重なりの順を保つ）。
                let at = previous.flatMap { p in out.firstIndex { idOf($0) == p } }.map { $0 + 1 } ?? 0
                out.insert(item, at: at)
                present.insert(id)
            }
            if present.contains(id) { previous = id }
        }
        return out
    }

    // MARK: 今の中身を取る（知らない種類なら nil）

    @MainActor
    static func capture(_ d: SecretaryObject, repo: SecretaryNoteRepository,
                        resources: SecretaryResources) throws -> SecretaryObject? {
        let t = d["t"]?.string ?? ""
        var out = d
        func doc(_ key: String) -> StudyDocument? {
            guard let id = d[key]?.string else { return nil }
            return repo.note(id: id)
        }
        switch t {
        case "pageFields":
            guard let found = page(doc("note"), d["page"]?.string) else {
                out["exists"] = .bool(false)
                return out
            }
            let p = found.page
            out["exists"] = .bool(true)
            out["img"] = .string(p.imageKey)
            out["original"] = extraString(p, "originalImageKey")
            out["template"] = extraString(p, "backgroundTemplate")
            if case .number(let mm)? = p.extra["backgroundSpacingMm"] { out["spacing"] = .number(mm) } else { out["spacing"] = .null }
        case "pageList":
            let list = d["list"]?.string ?? ""
            guard SecretarySnapshots.itemLists.contains(list) else { throw SecretaryActionError("知らない部品の種類: \(list)") }
            guard let found = page(doc("note"), d["page"]?.string) else {
                out["exists"] = .bool(false)
                return out
            }
            let p = found.page
            let json: SecretaryJSON?
            switch list {
            case "textNotes": json = SecretaryJSON.from(p.textNotes)
            case "stickers": json = SecretaryJSON.from(p.stickers)
            case "imageNotes": json = SecretaryJSON.from(p.imageNotes)
            default: json = SecretaryJSON.from(p.strokes)
            }
            out["exists"] = .bool(true)
            out["json"] = json ?? .array([])
        case "vocabItem":
            guard let document = doc("note"), let id = d["id"]?.string else {
                out["exists"] = .bool(false)
                return out
            }
            let entries = NoteVocabulary.entries(in: document)
            guard let i = entries.firstIndex(where: { $0.id == id }) else {
                out["exists"] = .bool(false)
                return out
            }
            out["exists"] = .bool(true)
            out["index"] = .number(Double(i))
            out["json"] = SecretaryJSONBridge.secretary(entries[i].json)
        case "toc":
            guard let document = doc("note") else {
                out["exists"] = .bool(false)
                return out
            }
            out["exists"] = .bool(true)
            out["toc"] = document.extra["toc"].map { SecretaryJSONBridge.secretary($0) } ?? .null
            out["tocMeta"] = document.extra["tocMeta"].map { SecretaryJSONBridge.secretary($0) } ?? .null
        case "folderTree":
            let path = d["path"]?.string ?? ""
            let tree = try resources.requireFolders().tree
            var colors: SecretaryObject = [:]
            for (key, color) in tree.folders where FolderTree.isWithin(key, path) { colors[key] = .number(Double(color)) }
            out["tree"] = .object(colors)
            out["favs"] = .array(tree.favorites.filter { FolderTree.isWithin($0, path) }.sorted().map { .string($0) })
        case "deckIndex":
            let cards = try resources.requireCards()
            let id = d["id"]?.string ?? ""
            if let info = cards.decks[id] {
                out["exists"] = .bool(true)
                out["entry"] = SecretaryJSONBridge.secretary(info.serverJSON)
            } else {
                out["exists"] = .bool(false)
            }
        case "deckPart":
            let cards = try resources.requireCards()
            let deck = d["deck"]?.string ?? "", part = d["part"]?.string ?? ""
            let list = cards.cardsOf(deck).filter { $0.part == part }
            let known = cards.decks[deck]?.parts.contains { $0.part == part } ?? false
            out["exists"] = .bool(known || !list.isEmpty)
            out["json"] = .object(["cards": .array(list.map { SecretaryJSONBridge.secretary($0.json(includePart: false)) })])
        case "deck":
            let cards = try resources.requireCards()
            let id = d["id"]?.string ?? ""
            guard let info = cards.decks[id] else {
                out["exists"] = .bool(false)
                return out
            }
            out["exists"] = .bool(true)
            out["entry"] = SecretaryJSONBridge.secretary(info.serverJSON)
            out["cards"] = .array(cards.cardsOf(id).map { SecretaryJSONBridge.secretary($0.json(includePart: true)) })
        case "card":
            let cards = try resources.requireCards()
            let deck = d["deck"]?.string ?? "", id = d["id"]?.string ?? ""
            let list = cards.cardsOf(deck)
            guard let i = list.firstIndex(where: { $0.id == id }) else {
                out["exists"] = .bool(false)
                return out
            }
            out["exists"] = .bool(true)
            out["part"] = .string(list[i].part)
            out["index"] = .number(Double(i))
            out["json"] = SecretaryJSONBridge.secretary(list[i].json(includePart: true))
        case "progress":
            let cards = try resources.requireCards()
            let deck = d["deck"]?.string ?? ""
            let ids = d["id"]?.string.map { [$0] } ?? cards.cardsOf(deck).map(\.id)
            var all: SecretaryObject = [:]
            for id in ids {
                let s = cards.stateOf(deck, id)
                all[id] = s.isNew ? .null : SecretaryJSONBridge.secretary(s.json())
            }
            out["all"] = .object(all)
        case "testRange":
            let cards = try resources.requireCards()
            let deck = d["deck"]?.string ?? ""
            if let r = cards.testRanges[deck] {
                out["exists"] = .bool(true)
                out["json"] = SecretaryJSONBridge.secretary(r.json(updated: r.updated))
            } else {
                out["exists"] = .bool(false)
            }
        case "goal":
            let goals = try resources.requireGoals()
            let id = d["id"]?.string ?? ""
            if let g = goals.goals.first(where: { $0.id == id }) {
                out["exists"] = .bool(true)
                out["json"] = SecretaryJSONBridge.secretary(g.toJSON())
            } else {
                out["exists"] = .bool(false)
            }
        case "agendaItem":
            let agenda = try resources.requireAgenda()
            let date = d["date"]?.string ?? "", item = d["item"]?.string ?? ""
            out["checked"] = .bool(agenda.isChecked(date, item))
            out["hidden"] = .bool(agenda.isHidden(date, item))
        case "pagesAdded":
            // 今ある「足したページ」とその位置（戻したことを戻すとき、元の位置に入れ直すため）。
            let prefix = d["prefix"]?.string ?? ""
            var pages: [SecretaryJSON] = []
            if let document = doc("note"), !prefix.isEmpty {
                for (i, p) in document.pages.enumerated() where SecretaryPDFTocActions.isAddedPage(p.id, prefix: prefix) {
                    guard let json = SecretaryJSON.from(p) else { continue }
                    pages.append(.object(["index": .number(Double(i)), "json": json]))
                }
            }
            out["pages"] = .array(pages)
        default:
            return nil
        }
        return out
    }

    // MARK: 控えの中身に戻す（知らない種類なら false）

    @MainActor
    static func apply(_ p: SecretaryObject, repo: SecretaryNoteRepository, now: Date,
                      resources: SecretaryResources) throws -> Bool {
        let t = p["t"]?.string ?? ""
        let exists = p["exists"]?.bool == true
        func edit(_ key: String, _ change: (inout StudyDocument) throws -> Void) throws {
            guard let id = p[key]?.string, var document = repo.note(id: id) else { return }
            try change(&document)
            document.updatedAt = now
            try repo.save(document)
        }
        switch t {
        case "pageFields":
            guard exists else { return true }
            try edit("note") { d in
                guard let pageID = p["page"]?.string, let i = d.pages.firstIndex(where: { $0.id == pageID }) else { return }
                d.pages[i].imageKey = p["img"]?.string ?? ""
                if let s = p["original"]?.string { d.pages[i].extra["originalImageKey"] = .string(s) } else {
                    d.pages[i].extra.removeValue(forKey: "originalImageKey")
                }
                if let s = p["template"]?.string { d.pages[i].extra["backgroundTemplate"] = .string(s) } else {
                    d.pages[i].extra.removeValue(forKey: "backgroundTemplate")
                }
                if let mm = p["spacing"]?.number { d.pages[i].extra["backgroundSpacingMm"] = .number(mm) } else {
                    d.pages[i].extra.removeValue(forKey: "backgroundSpacingMm")
                }
            }
        case "pageList":
            guard exists else { return true }
            let list = p["list"]?.string ?? ""
            try edit("note") { d in
                guard let pageID = p["page"]?.string, let i = d.pages.firstIndex(where: { $0.id == pageID }),
                      let json = p["json"] else { return }
                // ids があれば、その部品だけを出し入れする（無い古い控えは、一覧をまるごと戻す）。
                let ids = p["ids"]?.array.map { Set($0.compactMap(\.string)) }
                switch list {
                case "textNotes":
                    if let v = json.decoded([TextNote].self) { d.pages[i].textNotes = restoreList(d.pages[i].textNotes, saved: v, ids: ids, idOf: \.id) }
                case "stickers":
                    if let v = json.decoded([MarkerSticker].self) { d.pages[i].stickers = restoreList(d.pages[i].stickers, saved: v, ids: ids, idOf: \.id) }
                case "imageNotes":
                    if let v = json.decoded([ImageNote].self) { d.pages[i].imageNotes = restoreList(d.pages[i].imageNotes, saved: v, ids: ids, idOf: \.id) }
                case "strokes":
                    if let v = json.decoded([Stroke].self) { d.pages[i].strokes = restoreList(d.pages[i].strokes, saved: v, ids: ids, idOf: \.id) }
                default:
                    throw SecretaryActionError("知らない部品の種類: \(list)")
                }
            }
        case "vocabItem":
            try edit("note") { d in
                guard let id = p["id"]?.string else { return }
                var entries = NoteVocabulary.entries(in: d)
                let i = entries.firstIndex { $0.id == id }
                if !exists {
                    if let i { entries.remove(at: i) }
                } else if let json = p["json"], let entry = NoteVocabularyEntry(json: SecretaryJSONBridge.value(json)) {
                    if let i {
                        entries[i] = entry
                    } else {
                        let at = min(max(p["index"]?.number.map { Int($0) } ?? entries.count, 0), entries.count)
                        entries.insert(entry, at: at)
                    }
                }
                NoteVocabulary.write(entries, into: &d)
            }
        case "toc":
            guard exists else { return true }
            try edit("note") { d in
                let now = d.toc
                for key in ["toc", "tocMeta"] {
                    if let v = p[key], !v.isNull { d.extra[key] = SecretaryJSONBridge.flutter(v) } else { d.extra.removeValue(forKey: key) }
                }
                // 命令のあとで本人が足した章は残す。
                let later = SecretarySnapshots.addedLater(now.map(\.id), p["after"], restored: Set(d.toc.map(\.id)))
                if !later.isEmpty { d.toc = d.toc + now.filter { later.contains($0.id) } }
            }
        case "folderTree":
            let path = p["path"]?.string ?? ""
            var tree = try resources.requireFolders().tree
            let current = tree
            tree.folders = tree.folders.filter { !FolderTree.isWithin($0.key, path) }
            tree.favorites = tree.favorites.filter { !FolderTree.isWithin($0, path) }
            for (key, color) in p["tree"]?.object ?? [:] where !key.isEmpty {
                tree.folders[key] = color.number.map { Int($0) } ?? 0
            }
            for fav in (p["favs"]?.array ?? []).compactMap(\.string) where !fav.isEmpty { tree.favorites.insert(fav) }
            // 命令のあとで本人が作ったフォルダは残す。
            let inside = current.folders.keys.filter { FolderTree.isWithin($0, path) }
            for key in SecretarySnapshots.addedLater(inside, p["after"], restored: Set(tree.folders.keys)) {
                tree.folders[key] = current.folders[key]
                if current.favorites.contains(key) { tree.favorites.insert(key) }
            }
            try resources.updateFolders(tree, now: now)
        case "deckIndex":
            let cards = try resources.requireCards()
            let id = p["id"]?.string ?? ""
            if exists, let entry = p["entry"].map(SecretaryJSONBridge.value)?.objectValue {
                cards.setDeck(DeckInfo(id: id, json: entry), cards: cards.cardsOf(id))
            } else if !exists, cards.decks[id] != nil {
                cards.removeDeck(id)
            }
        case "deckPart":
            let cards = try resources.requireCards()
            let deck = p["deck"]?.string ?? "", part = p["part"]?.string ?? ""
            var list = cards.cardsOf(deck).filter { $0.part != part }
            if exists {
                for c in p["json"]?["cards"]?.array ?? [] {
                    if let card = Flashcard(json: SecretaryJSONBridge.value(c), fallbackPart: part) { list.append(card) }
                }
            }
            if var info = cards.decks[deck] {
                if exists, !info.parts.isEmpty, !info.parts.contains(where: { $0.part == part }) {
                    info.parts.append(DeckPart(part: part))
                }
                cards.setDeck(info, cards: list)
            }
        case "deck":
            let cards = try resources.requireCards()
            let id = p["id"]?.string ?? ""
            if exists, let entry = p["entry"].map(SecretaryJSONBridge.value)?.objectValue {
                let list = (p["cards"]?.array ?? []).compactMap { Flashcard(json: SecretaryJSONBridge.value($0)) }
                cards.setDeck(DeckInfo(id: id, json: entry), cards: list)
            } else if !exists, cards.decks[id] != nil {
                cards.removeDeck(id)
            }
        case "card":
            let cards = try resources.requireCards()
            let deck = p["deck"]?.string ?? "", id = p["id"]?.string ?? ""
            guard var info = cards.decks[deck] else { return true }
            var list = cards.cardsOf(deck)
            let i = list.firstIndex { $0.id == id }
            if !exists {
                guard let i else { return true }
                list.remove(at: i)
            } else {
                let part = p["part"]?.string ?? ""
                guard let json = p["json"], let card = Flashcard(json: SecretaryJSONBridge.value(json), fallbackPart: part) else {
                    return true
                }
                if let i {
                    list[i] = card
                } else {
                    let at = min(max(p["index"]?.number.map { Int($0) } ?? list.count, 0), list.count)
                    list.insert(card, at: at)
                }
                if !info.parts.isEmpty, !info.parts.contains(where: { $0.part == card.part }) {
                    info.parts.append(DeckPart(part: card.part))
                }
            }
            cards.setDeck(info, cards: list)
        case "progress":
            let cards = try resources.requireCards()
            let deck = p["deck"]?.string ?? ""
            for (id, value) in (p["all"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
                // 命令のあとで本人が覚え直したカードは、その記録を残す。
                if let after = p["after"]?[id] {
                    let state = cards.stateOf(deck, id)
                    if after != (state.isNew ? .null : SecretaryJSONBridge.secretary(state.json())) { continue }
                }
                let before = value.object != nil ? CardProgress(json: SecretaryJSONBridge.value(value)) : CardProgress()
                cards.restore(deck, id, to: before, now: now)
            }
        case "testRange":
            let cards = try resources.requireCards()
            let deck = p["deck"]?.string ?? ""
            let range = exists ? p["json"].flatMap { CardTestRange(deck: deck, json: SecretaryJSONBridge.value($0)) } : nil
            cards.setTestRange(deck, range, now: now)
        case "goal":
            let goals = try resources.requireGoals()
            let id = p["id"]?.string ?? ""
            if exists, let json = p["json"] {
                goals.restore(StudyGoal(json: SecretaryJSONBridge.value(json), today: goals.today))
            } else if !exists, goals.goals.contains(where: { $0.id == id }) {
                goals.remove(id)
            }
        case "agendaItem":
            let agenda = try resources.requireAgenda()
            let date = p["date"]?.string ?? "", item = p["item"]?.string ?? ""
            agenda.setChecked(date, item, p["checked"]?.bool == true)
            let hidden = p["hidden"]?.bool == true
            if agenda.isHidden(date, item) != hidden {
                if hidden { agenda.hide(date, item) } else { agenda.unhide(date, item) }
            }
        case "pagesAdded":
            let prefix = p["prefix"]?.string ?? ""
            guard !prefix.isEmpty else { return true }
            var keep: [String: (index: Int, page: StudyPage)] = [:]
            for e in p["pages"]?.array ?? [] {
                guard let page = e["json"]?.decoded(StudyPage.self) else { continue }
                keep[page.id] = (e["index"]?.number.map { Int($0) } ?? Int.max, page)
            }
            try edit("note") { d in
                // 足したページのうち、控えに無いものだけを外す（ほかのページ・書き込みには触らない）。
                // 本人があとから書き込んだページも外さない（足した直後のページには何も書かれていない）。
                let remaining = d.pages.filter {
                    !SecretaryPDFTocActions.isAddedPage($0.id, prefix: prefix) || keep[$0.id] != nil
                        || !SecretarySnapshots.elementIDs($0).isEmpty
                }
                // ページが1枚も残らないときは外さない（ノートは1ページ以上）。
                if !remaining.isEmpty { d.pages = remaining }
                // 控えにあって今は無いページ（戻したことを戻す）は、元の位置に入れ直す。
                let present = Set(d.pages.map(\.id))
                let missing = keep.values.filter { !present.contains($0.page.id) }.sorted { $0.index < $1.index }
                for m in missing {
                    d.pages.insert(m.page, at: min(max(m.index, 0), d.pages.count))
                }
            }
        default:
            return false
        }
        return true
    }
}
