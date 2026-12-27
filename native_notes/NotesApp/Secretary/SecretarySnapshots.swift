import Foundation

/// 戻すための控え。触るものの記述（`["t": "doc", "id": ...]` など）から今の中身を取り（capture）、
/// その中身に戻す（apply）。`restore_snapshot` は戻す前の中身を新しい控えに取るので、戻したことも戻せる。
/// 形は今のアプリの secretary_snapshots.dart と同じ（同じ控えを、どちらのアプリでも戻せる）。
///
/// 記述の種類（`t`）:
/// - `doc` ノートの欄（題名・教科・フォルダ・ゴミ箱など）。まだ無かったノートは、戻すとゴミ箱へ入れる（消さない）。
/// - `page` ページ1枚（無かったページは戻すと外す。あったページは、無ければ元の位置に入れ直す）
/// - `pageOrder` ページの並び
/// - `item` ページの中の部品1つ（`list` が textNotes / stickers / imageNotes / strokes）
/// - `outline` アウトライン（しおり）全体
/// - そのほか（ページの背景・部品の一覧・単語帳・目次・フォルダ・単語カード・予定・目標）は `SecretaryMoreSnapshots`。
enum SecretarySnapshots {
    /// `item` で扱える部品の一覧（ページの JSON のキー）。
    static let itemLists: Set<String> = ["textNotes", "stickers", "imageNotes", "strokes"]

    static let docFieldNames = ["title", "subject", "group", "trashed", "pageTurn", "favorite", "rtl"]

    // MARK: 今の中身を取る

    @MainActor
    static func capture(_ d: SecretaryObject, repo: SecretaryNoteRepository,
                        resources: SecretaryResources? = nil) throws -> SecretaryObject {
        let t = d["t"]?.string ?? ""
        var out = d
        func doc(_ key: String) -> StudyDocument? {
            guard let id = d[key]?.string else { return nil }
            return repo.note(id: id)
        }
        switch t {
        case "doc":
            guard let document = doc("id"), let all = SecretaryJSON.from(document)?.object else {
                out["exists"] = .bool(false)
                return out
            }
            let fields = d["fields"]?.array?.compactMap(\.string) ?? docFieldNames
            var values: SecretaryObject = [:]
            for f in fields { values[f] = all[f] ?? .null }
            out["exists"] = .bool(true)
            out["values"] = .object(values)
        case "page":
            guard let document = doc("note"), let id = d["id"]?.string,
                  let i = document.pages.firstIndex(where: { $0.id == id }),
                  let json = SecretaryJSON.from(document.pages[i]) else {
                out["exists"] = .bool(false)
                return out
            }
            out["exists"] = .bool(true)
            out["index"] = .number(Double(i))
            out["json"] = json
        case "pageOrder":
            out["ids"] = .array((doc("note")?.pages ?? []).map { .string($0.id) })
        case "item":
            let list = d["list"]?.string ?? ""
            guard itemLists.contains(list) else { throw SecretaryActionError("知らない部品の種類: \(list)") }
            guard let document = doc("note"), let pageID = d["page"]?.string, let id = d["id"]?.string,
                  let page = document.pages.first(where: { $0.id == pageID }) else {
                out["exists"] = .bool(false)
                return out
            }
            let found: (Int, SecretaryJSON?)?
            switch list {
            case "textNotes":
                found = page.textNotes.firstIndex { $0.id == id }.map { ($0, SecretaryJSON.from(page.textNotes[$0])) }
            case "stickers":
                found = page.stickers.firstIndex { $0.id == id }.map { ($0, SecretaryJSON.from(page.stickers[$0])) }
            case "imageNotes":
                found = page.imageNotes.firstIndex { $0.id == id }.map { ($0, SecretaryJSON.from(page.imageNotes[$0])) }
            default:
                found = page.strokes.firstIndex { $0.id == id }.map { ($0, SecretaryJSON.from(page.strokes[$0])) }
            }
            guard let found, let json = found.1 else {
                out["exists"] = .bool(false)
                return out
            }
            out["exists"] = .bool(true)
            out["index"] = .number(Double(found.0))
            out["json"] = json
        case "outline":
            let document = doc("note")
            out["exists"] = .bool(document != nil)
            out["list"] = .array((document?.outline ?? []).map { o -> SecretaryJSON in
                ["id": .string(o.id), "page": .string(o.pageID), "title": .string(o.title)]
            })
        default:
            if let more = try SecretaryMoreSnapshots.capture(d, repo: repo, resources: resources ?? SecretaryResources.current) {
                return more
            }
            throw SecretaryActionError("知らない控えの種類: \(t)")
        }
        return out
    }

    // MARK: 控えの中身に戻す

    @MainActor
    static func apply(_ p: SecretaryObject, repo: SecretaryNoteRepository, now: Date,
                      resources: SecretaryResources? = nil) throws {
        let t = p["t"]?.string ?? ""
        let exists = p["exists"]?.bool == true
        func edit(_ key: String, _ change: (inout StudyDocument) throws -> Void) throws {
            guard let id = p[key]?.string, var document = repo.note(id: id) else { return }
            try change(&document)
            document.updatedAt = now
            try repo.save(document)
        }
        switch t {
        case "doc":
            try edit("id") { d in
                if !exists {
                    // 秘書が作ったノート: 消さずに、ゴミ箱へ入れる。
                    if d.secretaryTrashedAt == nil { d.secretaryTrashedAt = NoteJSON.formatUTC(now) }
                    return
                }
                guard var json = SecretaryJSON.from(d)?.object else { return }
                for (key, value) in p["values"]?.object ?? [:] {
                    if key == "title" && value.string == nil { continue }
                    if key == "subject" || key == "group" {
                        json[key] = .string(value.string ?? "")
                    } else if value.isNull {
                        json[key] = nil
                    } else {
                        json[key] = value
                    }
                }
                if let restored = SecretaryJSON.object(json).decoded(StudyDocument.self) { d = restored }
            }
        case "page":
            try edit("note") { d in
                guard let id = p["id"]?.string else { return }
                let i = d.pages.firstIndex { $0.id == id }
                if !exists {
                    // 命令が足したページ。本人があとから書き込んでいたら、外さずに残す。
                    if let i, d.pages.count > 1, addedLater(elementIDs(d.pages[i]), p["after"]).isEmpty { d.pages.remove(at: i) }
                } else if i == nil, let page = p["json"]?.decoded(StudyPage.self) {
                    let at = min(max(p["index"]?.number.map { Int($0) } ?? d.pages.count, 0), d.pages.count)
                    d.pages.insert(page, at: at)
                }
            }
        case "pageOrder":
            try edit("note") { d in
                let ids = (p["ids"]?.array ?? []).compactMap(\.string)
                d.pages = reorder(d.pages, by: ids)
            }
        case "item":
            let list = p["list"]?.string ?? ""
            try edit("note") { d in
                guard let pageID = p["page"]?.string, let id = p["id"]?.string,
                      let pi = d.pages.firstIndex(where: { $0.id == pageID }) else { return }
                let index = p["index"]?.number.map { Int($0) }
                switch list {
                case "textNotes":
                    d.pages[pi].textNotes = restoreItem(d.pages[pi].textNotes, id: id, exists: exists, index: index,
                                                        json: p["json"], idOf: \.id)
                case "stickers":
                    d.pages[pi].stickers = restoreItem(d.pages[pi].stickers, id: id, exists: exists, index: index,
                                                       json: p["json"], idOf: \.id)
                case "imageNotes":
                    d.pages[pi].imageNotes = restoreItem(d.pages[pi].imageNotes, id: id, exists: exists, index: index,
                                                         json: p["json"], idOf: \.id)
                case "strokes":
                    d.pages[pi].strokes = restoreItem(d.pages[pi].strokes, id: id, exists: exists, index: index,
                                                      json: p["json"], idOf: \.id)
                default:
                    throw SecretaryActionError("知らない部品の種類: \(list)")
                }
            }
        case "outline":
            try edit("note") { d in
                let now = d.outline
                let saved = (p["list"]?.array ?? []).compactMap { (o: SecretaryJSON) -> OutlineEntry? in
                    guard let page = o["page"]?.string else { return nil }
                    return OutlineEntry(id: o["id"]?.string ?? "", pageID: page, title: o["title"]?.string ?? "")
                }
                // 命令のあとで本人が足したしおりは残す。
                let later = addedLater(now.map(\.id), p["after"], restored: Set(saved.map(\.id)))
                d.outline = saved + now.filter { later.contains($0.id) }
            }
        default:
            if try SecretaryMoreSnapshots.apply(p, repo: repo, now: now, resources: resources ?? SecretaryResources.current) {
                return
            }
            throw SecretaryActionError("知らない控えの種類: \(t)")
        }
    }

    // MARK: 命令のあとの様子（本人があとから足したものを、戻す時に消さないため）

    /// ページの中の部品（線・文字・付箋・画像）の id。
    static func elementIDs(_ page: StudyPage) -> [String] {
        page.strokes.map(\.id) + page.textNotes.map(\.id) + page.stickers.map(\.id) + page.imageNotes.map(\.id)
    }

    /// 今ある id のうち、命令のすぐ後（after。id の配列）にも、戻した中身にも無いもの ＝ 本人があとから足したもの。
    /// after の無い控え（前の形・ほかの端末で取った控え）では、見分けられないので空。
    static func addedLater(_ now: [String], _ after: SecretaryJSON?, restored: Set<String> = []) -> Set<String> {
        guard let known = after?.array else { return [] }
        return Set(now).subtracting(known.compactMap(\.string)).subtracting(restored)
    }

    /// 命令が済んだ直後に、控えの1つに添える印（要らない種類は nil）。
    @MainActor
    static func afterMark(_ part: SecretaryObject, repo: SecretaryNoteRepository, resources: SecretaryResources) -> SecretaryJSON? {
        func ids(_ list: [String]) -> SecretaryJSON { .array(list.map { .string($0) }) }
        let created = part["exists"]?.bool == false
        switch part["t"]?.string ?? "" {
        case "page" where created:
            guard let id = part["id"]?.string, let document = part["note"]?.string.flatMap({ repo.note(id: $0) }),
                  let page = document.pages.first(where: { $0.id == id }) else { return nil }
            return ids(elementIDs(page))
        case "outline":
            return part["note"]?.string.flatMap { repo.note(id: $0) }.map { ids($0.outline.map(\.id)) }
        case "toc":
            return part["note"]?.string.flatMap { repo.note(id: $0) }.map { ids($0.toc.map(\.id)) }
        case "folderTree":
            guard let tree = resources.folders?.tree else { return nil }
            let path = part["path"]?.string ?? ""
            return ids(tree.folders.keys.filter { FolderTree.isWithin($0, path) }.sorted())
        case "progress":
            guard let d = part["_d"]?.object else { return nil }
            return (try? capture(d, repo: repo, resources: resources))?["all"]
        default:
            return nil
        }
    }

    /// 控えの並び（ids）にページを並べ直す。控えに無いページは後ろに残す。
    static func reorder(_ pages: [StudyPage], by ids: [String]) -> [StudyPage] {
        var byID: [String: StudyPage] = [:]
        for p in pages { byID[p.id] = p }
        var ordered: [StudyPage] = []
        for id in ids {
            if let p = byID.removeValue(forKey: id) { ordered.append(p) }
        }
        ordered += pages.filter { byID[$0.id] != nil }
        return ordered
    }

    /// 部品1つを控えの状態に戻す（無かったものは外す、あったものは置き換えるか元の位置に入れ直す）。
    static func restoreItem<T: Decodable>(_ items: [T], id: String, exists: Bool, index: Int?, json: SecretaryJSON?,
                                          idOf: (T) -> String) -> [T] {
        var out = items
        let i = out.firstIndex { idOf($0) == id }
        if !exists {
            if let i { out.remove(at: i) }
            return out
        }
        guard let item = json?.decoded(T.self) else { return out }
        if let i {
            out[i] = item
        } else {
            out.insert(item, at: min(max(index ?? out.count, 0), out.count))
        }
        return out
    }
}
