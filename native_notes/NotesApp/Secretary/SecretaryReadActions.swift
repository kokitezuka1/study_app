import CoreGraphics
import Foundation

private typealias Std = SecretaryStandardActions
private typealias Sup = SecretaryActionSupport

/// 読むだけの命令（探す・ページ1枚・目次・書き出し・フォルダ・教科・単語カード・予定・目標・単語帳・録音）。
/// どれも確認なしですぐ動き、データを変えない。
enum SecretaryReadActions {
    static var definitions: [SecretaryActionDefinition] {
        [
            SecretaryActionDefinition(
                name: "notes_search", description: "ノートの中の文字を全部のノートから探す（題・テキストボックス・手書きの読み取り・抽出文字。ノートとページと前後の文を返す）",
                args: [
                    "query": .string("探す語", required: true),
                    "folder": .string("このフォルダ（とその下）のノートだけ"),
                    "subject": .string("この教科のノートだけ"),
                    "trashed": .boolean("trueならゴミ箱のノートだけ（既定はゴミ箱以外）"),
                    "limit": .integer("最大件数（ページの数。既定30、最大200）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "page_read", description: "ページ1枚の中身（テキストボックスの文字と書式・付箋・貼った画像・手書きの線の数・用紙・読み取った文字）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "maxChars": .integer("1つの文章の最大文字数（既定4000）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "note_outline_read", description: "ノートのしおり（アウトライン）と自動の目次を、ページ順にまとめて読む",
                args: ["note": .string(Std.noteArg, required: true)], readOnly: true),
            SecretaryActionDefinition(
                name: "toc_read", description: "ノートの自動の目次（章の題・水準・ページ・要約・範囲・作り方）",
                args: ["note": .string(Std.noteArg, required: true)], readOnly: true),
            SecretaryActionDefinition(
                name: "note_export_text", description: "ノート1冊の文字をまとめて書き出す（ふつうの文字かマークダウン。テキストボックス・手書きの読み取り・抽出文字）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "format": .string("書き出す形（既定 text）", values: ["text", "markdown"]),
                    "maxChars": .integer("全体の最大文字数（既定50000、最大200000）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "folders_list", description: "フォルダの一覧（道筋・色・お気に入り・中のノートの数）",
                args: [:], readOnly: true),
            SecretaryActionDefinition(
                name: "subjects_list", description: "教科の一覧（ノートと単語カードの束の教科、それぞれの数）",
                args: [:], readOnly: true),
            SecretaryActionDefinition(
                name: "decks_list", description: "単語カードの束の一覧（題・教科・枚数・期限が来た数=due・上限をかけた今日の復習=today・覚えた数）",
                args: [:], readOnly: true),
            SecretaryActionDefinition(
                name: "deck_read", description: "束のカードと進み具合の要約",
                args: [
                    "deck": .string("束の id（decks_list で調べる）", required: true),
                    "offset": .integer("何枚目から（既定0）"),
                    "limit": .integer("最大枚数（既定100、最大500）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "cards_list", description: "カードを探す（束を省くとすべての束。今日の復習・苦手・まだ・覚えたで絞る。語でも絞れる）",
                args: [
                    "deck": .string("束の id（省略ですべての束）"),
                    "filter": .string("絞り方（既定 all）", values: ["all", "due", "weak", "new", "learned"]),
                    "query": .string("表か裏にこの語を含むカードだけ"),
                    "limit": .integer("最大枚数（既定100、最大500）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "agenda_read", description: "1日の学習の予定（項目・チェック済みか・隠してあるか）",
                args: ["date": .string("日付 YYYY-MM-DD（既定は今日）")], readOnly: true),
            SecretaryActionDefinition(
                name: "goals_list", description: "目標の日（試験日など）の一覧",
                args: [:], readOnly: true),
            SecretaryActionDefinition(
                name: "vocab_list", description: "ノートの単語帳（ノートを指定しなければ、単語のあるノートすべて）",
                args: ["note": .string(Std.noteArg)], readOnly: true),
            SecretaryActionDefinition(
                name: "recordings_list", description: "ノートに付けた録音の一覧（ノート・名前・長さ・始めた時刻・ページ。音声そのものは含まない）",
                args: [
                    "note": .string("このノートの録音だけ（省略ですべて）"),
                    "limit": .integer("最大件数（既定100、最大500）"),
                ], readOnly: true),
        ]
    }

    // MARK: 道具

    static func textJSON(_ t: TextNote, page: StudyPage, maxChars: Int) -> SecretaryJSON {
        var o: SecretaryObject = [
            "id": .string(t.id), "text": .string(Std.clip(t.text, maxChars)), "rect": Std.rectJSON(t.rect),
            "ratio": Sup.ratioJSON(t.rect, page: page),
            "fontSize": .number(Std.r2(t.fontSize)),
            // text_add / text_edit の size（18がふつう）と同じ目盛り。
            "size": .number(Std.r2(page.imageWidth > 0 ? t.fontSize / (page.imageWidth * 0.028) * 18 : t.fontSize)),
            "color": .string(Sup.hex(t.color)),
        ]
        if t.bold { o["bold"] = .bool(true) }
        if t.italic { o["italic"] = .bool(true) }
        if t.underline { o["underline"] = .bool(true) }
        if t.strike { o["strike"] = .bool(true) }
        if t.align != 0 { o["align"] = .string(t.align == 1 ? "center" : "right") }
        if t.boxStyle != 0 {
            o["box"] = .string(t.boxStyle == 1 ? "fill" : "border")
            o["boxColor"] = .string(Sup.hex(t.boxColor))
        }
        if !t.fontFamily.isEmpty { o["font"] = .string(t.fontFamily) }
        if t.rotation != 0 { o["rotation"] = .number(Std.r2(t.rotation)) }
        return .object(o)
    }

    static func stickerJSON(_ s: MarkerSticker, page: StudyPage) -> SecretaryJSON {
        [
            "id": .string(s.id), "label": .string(Sup.stickerLabel(s)), "rect": Std.rectJSON(s.rect),
            "ratio": Sup.ratioJSON(s.rect, page: page), "color": .string(Sup.hex(s.color)),
            "kind": .string(s.isBand ? "band" : "box"),
        ]
    }

    static func imageJSON(_ i: ImageNote, page: StudyPage) -> SecretaryJSON {
        var o: SecretaryObject = [
            "id": .string(i.id), "rect": Std.rectJSON(i.rect), "ratio": Sup.ratioJSON(i.rect, page: page),
            "imageKey": .string(i.imageKey),
        ]
        if i.rotation != 0 { o["rotation"] = .number(Std.r2(i.rotation)) }
        return .object(o)
    }

    /// ページの文字（テキストボックス・手書きの読み取り・抽出文字の順）。
    static func pageTexts(_ p: StudyPage) -> [String] {
        var parts = p.textNotes.map(\.text)
        if let hw = p.handwrittenText { parts.append(hw) }
        if let ex = p.extractedText { parts.append(ex) }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// 今のアプリの TocNav の並び・範囲で、目次の行を作る。
    static func tocRows(_ doc: StudyDocument) -> [SecretaryJSON] {
        let entries = TocNav.sorted(doc.toc, pages: doc.pages)
        let order = TocNav.pageOrder(doc.pages)
        return entries.compactMap { e -> SecretaryJSON? in
            guard let at = order[e.pageID] else { return nil }
            let r = TocNav.range(of: e, toc: doc.toc, pages: doc.pages)
            var o: SecretaryObject = [
                "id": .string(e.id), "title": .string(e.title), "level": .number(Double(e.level)),
                "page": .number(Double(at + 1)), "pageId": .string(e.pageID), "to": .number(Double(r.end + 1)),
                "source": .string(e.source),
            ]
            if !e.summary.isEmpty { o["summary"] = .string(e.summary) }
            return .object(o)
        }
    }

    // MARK: 実行のしかた

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        table["notes_search"] = { c, a in
            let query = (a.secString("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let target = SearchText.normalize(query)
            if target.isEmpty { throw SecretaryActionError("探す語が空です") }
            let folder = Std.cleanFolder(a.secString("folder"))
            let subject = a.secString("subject")
            let trashed = a.secBool("trashed") ?? false
            let limit = min(max(a.secInt("limit") ?? 30, 1), 200)
            var notes: [(score: Int, updated: Date, rows: [SecretaryJSON], title: Bool, doc: StudyDocument)] = []
            for d in c.repo.allNotes() {
                if (d.secretaryTrashedAt != nil) != trashed { continue }
                if !folder.isEmpty && !Std.isWithin(d.group, folder) { continue }
                if let subject, d.subject != subject { continue }
                let titleHit = SearchText.normalize(d.title).contains(target)
                let hits = NoteSearch.search(query, pages: d.pages, layouts: [:])
                guard titleHit || !hits.isEmpty else { continue }
                let rows: [SecretaryJSON] = hits.map { h -> SecretaryJSON in
                    [
                        "note": .string(d.id), "title": .string(d.title), "page": .number(Double(h.pageIndex + 1)),
                        "pageId": .string(h.pageID), "snippet": .string(h.snippet), "count": .number(Double(h.count)),
                    ]
                }
                let score = hits.reduce(0) { $0 + $1.count } + (titleHit ? 1000 : 0)
                notes.append((score, d.updatedAt, rows, titleHit, d))
            }
            notes.sort { $0.score != $1.score ? $0.score > $1.score : $0.updated > $1.updated }
            var results: [SecretaryJSON] = []
            var titles: [SecretaryJSON] = []
            for n in notes {
                if n.title {
                    titles.append(["note": .string(n.doc.id), "title": .string(n.doc.title), "folder": .string(n.doc.group)])
                }
                for r in n.rows where results.count < limit { results.append(r) }
            }
            let total = notes.reduce(0) { $0 + $1.rows.count }
            return .read(SecretaryActionOutcome(
                "「\(query)」: ノート \(notes.count) 冊・\(total) ページ",
                data: ["query": .string(query), "results": .array(results), "titleMatches": .array(titles),
                       "notes": .number(Double(notes.count)), "total": .number(Double(total))]))
        }

        table["page_read"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            let p = target.page
            let maxChars = min(max(a.secInt("maxChars") ?? 4000, 100), 100_000)
            var bounds = CGRect.null
            for s in p.strokes { bounds = bounds.union(MarkerSticker.pointsBounds(s.points)) }
            let ink: SecretaryObject = [
                "strokes": .number(Double(p.strokes.count)),
                "markers": .number(Double(Sup.markerCount(p))),
                "ids": .array(p.strokes.prefix(500).map { SecretaryJSON.string($0.id) }),
                "bounds": bounds.isNull ? SecretaryJSON.null : Std.rectJSON(bounds),
            ]
            let background = p.imageKey.isEmpty ? "none" : (p.usesTemplate ? "template" : "image")
            let template: SecretaryJSON = p.templateStyle.map { .string($0.rawValue) } ?? .null
            var o: SecretaryObject = [
                "note": .string(doc.id), "index": .number(Double(target.index + 1)), "id": .string(p.id),
                "pages": .number(Double(doc.pages.count)),
                "size": .array([.number(p.imageWidth), .number(p.imageHeight)]),
            ]
            o["texts"] = .array(p.textNotes.map { textJSON($0, page: p, maxChars: maxChars) })
            o["stickers"] = .array(p.stickers.map { stickerJSON($0, page: p) })
            o["images"] = .array(p.imageNotes.map { imageJSON($0, page: p) })
            o["ink"] = .object(ink)
            o["background"] = .string(background)
            o["template"] = template
            o["bookmark"] = .bool(doc.isBookmarked(pageID: p.id))
            if let hw = p.handwrittenText, !hw.isEmpty { o["handwritten"] = .string(Std.clip(hw, maxChars)) }
            if let ex = p.extractedText, !ex.isEmpty { o["extracted"] = .string(Std.clip(ex, maxChars)) }
            return .read(SecretaryActionOutcome("「\(doc.title)」の \(target.index + 1) ページ目を読みました", data: o))
        }

        table["note_outline_read"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let order = TocNav.pageOrder(doc.pages)
            let bookmarks: [SecretaryJSON] = doc.outline.compactMap { o -> (Int, SecretaryJSON)? in
                guard let at = order[o.pageID] else { return nil }
                let row: SecretaryJSON = ["id": .string(o.id), "title": .string(o.title), "page": .number(Double(at + 1)),
                                          "pageId": .string(o.pageID)]
                return (at, row)
            }.sorted { $0.0 < $1.0 }.map { $0.1 }
            let toc = tocRows(doc)
            return .read(SecretaryActionOutcome(
                "「\(doc.title)」: しおり \(bookmarks.count) 件・目次 \(toc.count) 項目",
                data: ["note": .string(doc.id), "title": .string(doc.title), "pages": .number(Double(doc.pages.count)),
                       "bookmarks": .array(bookmarks), "toc": .array(toc)]))
        }

        table["toc_read"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let rows = tocRows(doc)
            var data: SecretaryObject = [
                "note": .string(doc.id), "title": .string(doc.title), "pages": .number(Double(doc.pages.count)),
                "analyzedPages": .number(Double(doc.tocBasedOn.count)), "toc": .array(rows),
            ]
            if let at = doc.tocMeta?["at"] { data["generatedAt"] = SecretaryJSONBridge.secretary(at) } else { data["generatedAt"] = .null }
            return .read(SecretaryActionOutcome("「\(doc.title)」の目次 \(rows.count) 項目", data: data))
        }

        table["note_export_text"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let markdown = a.secString("format") == "markdown"
            let maxChars = min(max(a.secInt("maxChars") ?? 50_000, 100), 200_000)
            var heads: [String: [String]] = [:]
            for o in doc.outline { heads[o.pageID, default: []].append(o.title) }
            for e in doc.toc { heads[e.pageID, default: []].append(e.title) }
            var lines: [String] = [markdown ? "# \(doc.title)" : doc.title]
            if !doc.subject.isEmpty || !doc.group.isEmpty {
                let info = [doc.subject, doc.group].filter { !$0.isEmpty }.joined(separator: " / ")
                lines.append(markdown ? "_\(info)_" : info)
            }
            for (i, p) in doc.pages.enumerated() {
                let texts = pageTexts(p)
                let titles = heads[p.id] ?? []
                if texts.isEmpty && titles.isEmpty { continue }
                lines.append("")
                let head = "ページ \(i + 1)" + (titles.isEmpty ? "" : "：" + titles.joined(separator: " / "))
                lines.append(markdown ? "## \(head)" : "【\(head)】")
                lines.append(contentsOf: texts)
            }
            let full = lines.joined(separator: "\n")
            let text = Std.clip(full, maxChars)
            return .read(SecretaryActionOutcome(
                "「\(doc.title)」の文字を書き出しました（\(full.count) 文字）",
                data: ["note": .string(doc.id), "title": .string(doc.title), "format": .string(markdown ? "markdown" : "text"),
                       "text": .string(text), "chars": .number(Double(full.count)), "truncated": .bool(full.count > maxChars)]))
        }

        table["folders_list"] = { c, _ in
            let tree = try c.resources.requireFolders().tree
            var counts: [String: Int] = [:]
            var groups: [String] = []
            for d in c.repo.allNotes() where d.secretaryTrashedAt == nil && !d.group.isEmpty {
                counts[d.group, default: 0] += 1
                groups.append(d.group)
            }
            let all = tree.allFolders(groups: groups).sorted { FolderTree.nameOrder($0, $1) }
            let rows: [SecretaryJSON] = all.map { path -> SecretaryJSON in
                var o: SecretaryObject = [
                    "path": .string(path), "name": .string(FolderTree.nameOf(path)),
                    "parent": .string(FolderTree.parentOf(path)),
                    "notes": .number(Double(counts[path] ?? 0)),
                    "notesWithin": .number(Double(counts.filter { FolderTree.isWithin($0.key, path) }.values.reduce(0, +))),
                ]
                let color = tree.colorOf(path)
                o["color"] = color == 0 ? .number(0) : .string(Sup.hex(color))
                if tree.isFavorite(path) { o["favorite"] = .bool(true) }
                return .object(o)
            }
            return .read(SecretaryActionOutcome("フォルダ \(rows.count) 件", data: ["folders": .array(rows)]))
        }

        table["subjects_list"] = { c, _ in
            var notes: [String: Int] = [:]
            for d in c.repo.allNotes() where d.secretaryTrashedAt == nil && !d.subject.isEmpty {
                notes[d.subject, default: 0] += 1
            }
            var decks: [String: Int] = [:]
            for info in c.resources.cards?.deckList ?? [] where !info.subject.isEmpty {
                decks[info.subject, default: 0] += 1
            }
            let names = Set(notes.keys).union(decks.keys).sorted { FolderTree.nameOrder($0, $1) }
            let rows: [SecretaryJSON] = names.map { (name: String) -> SecretaryJSON in
                ["subject": .string(name), "notes": .number(Double(notes[name] ?? 0)), "decks": .number(Double(decks[name] ?? 0))]
            }
            return .read(SecretaryActionOutcome("教科 \(rows.count) 件", data: ["subjects": .array(rows)]))
        }

        table["decks_list"] = { c, _ in
            let store = try c.resources.requireCards()
            let today = store.todayCounts(now: c.now)
            let rows: [SecretaryJSON] = store.deckList.map { d -> SecretaryJSON in
                let s = store.statsOf(d.id, now: c.now)
                return [
                    "id": .string(d.id), "title": .string(d.title), "subject": .string(d.subject), "style": .string(d.style),
                    "count": .number(Double(store.cardsOf(d.id).count)), "due": .number(Double(s.due)),
                    "today": .number(Double(today[d.id] ?? 0)),
                    "learned": .number(Double(s.learned)), "weak": .number(Double(s.weak)), "fresh": .number(Double(s.fresh)),
                ]
            }
            return .read(SecretaryActionOutcome("束 \(rows.count) 件", data: ["decks": .array(rows)]))
        }

        table["deck_read"] = { c, a in
            let store = try c.resources.requireCards()
            let id = a.secString("deck") ?? ""
            guard let info = store.decks[id] else { throw SecretaryActionError("束が見つかりません: \(id)") }
            let cards = store.cardsOf(id)
            let offset = min(max(a.secInt("offset") ?? 0, 0), cards.count)
            let limit = min(max(a.secInt("limit") ?? 100, 1), 500)
            let out: [SecretaryJSON] = cards.dropFirst(offset).prefix(limit).map { cardJSON($0, deck: id, store: store, now: c.now) }
            let s = store.statsOf(id, now: c.now)
            return .read(SecretaryActionOutcome("「\(info.title)」のカード \(out.count) 枚", data: [
                "deck": .string(id), "title": .string(info.title), "total": .number(Double(cards.count)), "cards": .array(out),
                "stats": ["learned": .number(Double(s.learned)), "due": .number(Double(s.due)),
                          "today": .number(Double(store.todayCounts(now: c.now)[id] ?? 0)),
                          "weak": .number(Double(s.weak)), "fresh": .number(Double(s.fresh))],
            ]))
        }

        table["cards_list"] = { c, a in
            let store = try c.resources.requireCards()
            let filter = a.secString("filter") ?? "all"
            let query = SearchText.normalize(a.secString("query") ?? "")
            let limit = min(max(a.secInt("limit") ?? 100, 1), 500)
            let decks: [String]
            if let deck = a.secString("deck") {
                guard store.decks[deck] != nil else { throw SecretaryActionError("束が見つかりません: \(deck)") }
                decks = [deck]
            } else {
                decks = store.deckList.map(\.id)
            }
            var out: [SecretaryJSON] = []
            var total = 0
            for deck in decks {
                for card in store.cardsOf(deck) {
                    let s = store.stateOf(deck, card.id)
                    let keep: Bool
                    switch filter {
                    case "due": keep = store.isDueCard(deck, card, now: c.now)
                    case "weak": keep = s.weak
                    case "new": keep = s.isNew
                    case "learned": keep = s.learned
                    default: keep = true
                    }
                    guard keep else { continue }
                    if !query.isEmpty,
                       !SearchText.normalize(card.front).contains(query), !SearchText.normalize(card.answer).contains(query) {
                        continue
                    }
                    total += 1
                    if out.count < limit { out.append(cardJSON(card, deck: deck, store: store, now: c.now)) }
                }
            }
            return .read(SecretaryActionOutcome("カード \(out.count) 枚（全 \(total) 枚）",
                                                data: ["cards": .array(out), "total": .number(Double(total))]))
        }

        table["agenda_read"] = { c, a in
            let svc = try c.resources.requireAgenda()
            let date = try a.secString("date").map(Sup.checkDate) ?? svc.today
            guard let agenda = svc.fullAgenda(for: date) else {
                return .read(SecretaryActionOutcome("\(date) の予定はまだありません", data: ["date": .string(date), "blocks": .array([])]))
            }
            let blocks: [SecretaryJSON] = agenda.blocks.map { b -> SecretaryJSON in
                [
                    "id": .string(b.id), "slot": .string(b.slot), "kind": .string(b.kind), "time": .string(b.timeText),
                    "items": .array(b.items.map { i -> SecretaryJSON in
                        var o: SecretaryObject = [
                            "id": .string(i.id), "subject": .string(i.subject), "task": .string(i.task),
                            "minutes": .number(Double(i.minutes)),
                            "checked": .bool(svc.isChecked(date, i.id)), "hidden": .bool(svc.isHidden(date, i.id)),
                        ]
                        if !i.noteId.isEmpty { o["note"] = .string(i.noteId) }
                        if !i.when.isEmpty { o["when"] = .string(i.when) }
                        return .object(o)
                    }),
                ]
            }
            return .read(SecretaryActionOutcome("\(date) の予定", data: [
                "date": .string(date), "summary": .string(agenda.summary), "blocks": .array(blocks),
            ]))
        }

        table["goals_list"] = { c, _ in
            let goals = try c.resources.requireGoals()
            let today = goals.today
            let rows: [SecretaryJSON] = goals.goals.map { g -> SecretaryJSON in
                var o = SecretaryJSONBridge.secretary(g.toJSON()).object ?? [:]
                o["daysLeft"] = .number(Double(g.daysLeft(from: today)))
                o["pinned"] = .bool(g.pinned)
                return .object(o)
            }
            return .read(SecretaryActionOutcome("目標 \(rows.count) 件", data: ["goals": .array(rows)]))
        }

        table["vocab_list"] = { c, a in
            var out: [SecretaryJSON] = []
            func add(_ d: StudyDocument) {
                for v in NoteVocabulary.entries(in: d) {
                    out.append([
                        "note": .string(d.id), "noteTitle": .string(d.title), "id": .string(v.id), "word": .string(v.word),
                        "meaning": .string(v.meaning), "reading": .string(v.reading), "example": .string(v.example),
                    ])
                }
            }
            if let id = a.secString("note") {
                add(try c.doc(id))
            } else {
                for d in c.repo.allNotes() where d.secretaryTrashedAt == nil { add(d) }
            }
            return .read(SecretaryActionOutcome("単語 \(out.count) 件", data: ["vocabulary": .array(out)]))
        }

        table["recordings_list"] = { c, a in
            guard let store = c.resources.recordings else { throw SecretaryActionError("録音はこの端末ではまだ使えません") }
            let limit = min(max(a.secInt("limit") ?? 100, 1), 500)
            let list: [NoteRecording]
            if let note = a.secString("note") {
                list = store.recordings(docID: note)
            } else {
                list = store.allRecordings().sorted { $0.startedAt > $1.startedAt }
            }
            let rows: [SecretaryJSON] = list.prefix(limit).map { r -> SecretaryJSON in
                var o: SecretaryObject = [
                    "id": .string(r.id), "note": .string(r.docID), "startedAt": .string(SecretaryTime.jstISO(r.startedAt)),
                    "seconds": .number((r.duration * 10).rounded() / 10), "page": .number(Double(r.pageIndex + 1)),
                ]
                if let t = r.title, !t.isEmpty { o["title"] = .string(t) }
                return .object(o)
            }
            return .read(SecretaryActionOutcome("録音 \(rows.count) 件（全 \(list.count) 件）",
                                                data: ["recordings": .array(rows), "total": .number(Double(list.count))]))
        }

        return table
    }

    @MainActor
    static func cardJSON(_ card: Flashcard, deck: String, store: CardStore, now: Date) -> SecretaryJSON {
        let s = store.stateOf(deck, card.id)
        var o: SecretaryObject = [
            "deck": .string(deck), "id": .string(card.id), "no": .string(card.no), "kind": .string(card.kind),
            "front": .string(Std.clip(card.front, 400)), "answer": .string(Std.clip(card.answer, 400)),
            "reps": .number(Double(s.reps)), "lapses": .number(Double(s.lapses)), "learned": .bool(s.learned),
            "weak": .bool(s.weak), "due": .bool(store.isDueCard(deck, card, now: now)),
        ]
        if !card.point.isEmpty { o["point"] = .string(Std.clip(card.point, 400)) }
        if !card.choices.isEmpty { o["choices"] = .array(card.choices.map { .string($0) }) }
        if !card.part.isEmpty { o["part"] = .string(card.part) }
        return .object(o)
    }
}
