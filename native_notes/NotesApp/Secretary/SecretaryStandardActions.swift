import CoreGraphics
import Foundation

/// このアプリで動く命令（今のアプリの命令のうち、ノート・ページ・テキスト・しおり・画面・戻す）。
/// 単語カード・予定・目標・設定などの命令は、それぞれの画面が Swift 版にそろってから足す。
enum SecretaryStandardActions {
    static let noteArg = "対象のノートの id（notes_list で調べる）"
    static let pageArg = "ページの id、または1から数えたページ番号"
    static let presencePrefix = "secretary:presence:"

    // MARK: 定義（宣言）

    static var definitions: [SecretaryActionDefinition] {
        [
            // ---- 読むだけ ----
            SecretaryActionDefinition(
                name: "notes_list", description: "ノートの一覧（題・フォルダ・教科・更新日・ページ数）。フォルダや語で絞れる",
                args: [
                    "folder": .string("このフォルダ（とその下）のノートだけ"),
                    "subject": .string("この教科のノートだけ"),
                    "query": .string("題にこの語を含むノートだけ"),
                    "trashed": .boolean("trueならゴミ箱のノート（既定はゴミ箱以外）"),
                    "limit": .integer("最大件数（既定100、最大500）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "note_read", description: "ノート1冊の中身（各ページの文字=テキストボックス・手書きの読み取り・抽出文字・付箋・アウトライン）",
                args: [
                    "note": .string(noteArg, required: true),
                    "maxChars": .integer("1つの文章の最大文字数（既定4000）"),
                ], readOnly: true),
            SecretaryActionDefinition(
                name: "devices_list", description: "端末の一覧（前面にあるか・最後に動いた時刻。画面を開く命令の宛先選びに使う）",
                args: [:], readOnly: true),
            SecretaryActionDefinition(
                name: "open", description: "指定した端末の画面を開く（ノートとページ・単語カード・秘書の画面など。前面にある端末を選ぶ）",
                args: [
                    "target": .string("開く画面", required: true,
                                      values: ["library", "note", "flashcards", "deck", "agenda", "goals", "assignments", "secretary", "search"]),
                    "note": .string("target=note のノートの id"),
                    "page": .any("target=note のとき、開くページ（番号か id）"),
                    "deck": .string("target=deck の束の id"),
                    "date": .string("target=agenda の日付 YYYY-MM-DD"),
                ], readOnly: true, needsDevice: true),

            // ---- ノート ----
            SecretaryActionDefinition(
                name: "note_create", description: "ノートを新しく作る（白紙1ページ。題・フォルダ・教科を指定）",
                args: [
                    "title": .string("ノートの題", required: true),
                    "folder": .string("フォルダの道筋（英語/単語 のように。省略なら未分類）"),
                    "subject": .string("教科"),
                ], confirmTitle: "ノートを作る"),
            SecretaryActionDefinition(
                name: "note_rename", description: "ノートの題を変える",
                args: ["note": .string(noteArg, required: true), "title": .string("新しい題", required: true)],
                confirmTitle: "ノートの題を変える"),
            SecretaryActionDefinition(
                name: "note_move", description: "ノートをフォルダへ移す（空なら未分類へ）",
                args: ["note": .string(noteArg, required: true), "folder": .string("移す先のフォルダの道筋（空文字で未分類）")],
                confirmTitle: "ノートを移す"),
            SecretaryActionDefinition(
                name: "note_set_subject", description: "ノートの教科を変える",
                args: ["note": .string(noteArg, required: true), "subject": .string("教科（空文字で教科なし）")],
                confirmTitle: "ノートの教科を変える"),
            SecretaryActionDefinition(
                name: "note_trash", description: "ノートをゴミ箱へ入れる（30日は戻せる。完全な削除はしない）",
                args: ["note": .string(noteArg, required: true)],
                confirmTitle: "ノートをゴミ箱へ入れる", destructive: true),
            SecretaryActionDefinition(
                name: "note_restore", description: "ゴミ箱のノートを元に戻す",
                args: ["note": .string(noteArg, required: true)],
                confirmTitle: "ノートをゴミ箱から戻す"),

            // ---- ページ ----
            SecretaryActionDefinition(
                name: "page_add", description: "ノートに白紙のページを足す（位置を指定。省略は最後）",
                args: ["note": .string(noteArg, required: true), "at": .integer("何ページ目に入れるか（1から。省略は最後）")],
                confirmTitle: "ページを足す"),
            SecretaryActionDefinition(
                name: "page_duplicate", description: "ページを複製して直後に入れる（書き込み・付箋ごと。控えがあるので戻せる）",
                args: ["note": .string(noteArg, required: true), "page": .any(pageArg, required: true)],
                confirmTitle: "ページを複製する"),
            SecretaryActionDefinition(
                name: "page_delete", description: "ページを消す（控えがあるので戻せる。最後の1ページは消せない）",
                args: ["note": .string(noteArg, required: true), "page": .any(pageArg, required: true)],
                confirmTitle: "ページを消す", destructive: true),
            SecretaryActionDefinition(
                name: "page_move", description: "ページを並べ替える（別の位置へ）",
                args: [
                    "note": .string(noteArg, required: true),
                    "page": .any(pageArg, required: true),
                    "to": .integer("何ページ目にするか（1から）", required: true),
                ], confirmTitle: "ページを並べ替える"),

            // ---- テキストボックス ----
            SecretaryActionDefinition(
                name: "text_add", description: "ページにテキストボックスを足す（位置は割合 0〜1。省略は既存の文字の下）",
                args: [
                    "note": .string(noteArg, required: true),
                    "page": .any(pageArg),
                    "text": .string("文字", required: true),
                    "x": .number("左端（ページ幅に対する割合、既定0.08）"),
                    "y": .number("上端（ページの高さに対する割合、省略は既存の文字の下）"),
                    "width": .number("幅（ページ幅に対する割合、既定0.84）"),
                    "size": .number("文字の大きさ（ポイント、18がふつう）"),
                    "color": .integer("文字の色 0xAARRGGBB"),
                ], confirmTitle: "テキストボックスを足す"),
            SecretaryActionDefinition(
                name: "text_edit", description: "テキストボックスの文字・位置・大きさ・色を直す（指定した項目だけ変える）",
                args: [
                    "note": .string(noteArg, required: true),
                    "id": .string("テキストボックスの id（note_read で調べる）", required: true),
                    "page": .any("\(pageArg)（省略なら id から探す）"),
                    "text": .string("新しい文字"),
                    "x": .number("左端（割合）"),
                    "y": .number("上端（割合）"),
                    "width": .number("幅（割合）"),
                    "size": .number("文字の大きさ（ポイント、18がふつう）"),
                    "color": .integer("文字の色 0xAARRGGBB"),
                    "bold": .boolean("太字"),
                ], confirmTitle: "テキストボックスを直す"),
            SecretaryActionDefinition(
                name: "text_delete", description: "テキストボックスを消す（控えがあるので戻せる）",
                args: [
                    "note": .string(noteArg, required: true),
                    "id": .string("テキストボックスの id", required: true),
                    "page": .any("\(pageArg)（省略なら id から探す）"),
                ], confirmTitle: "テキストボックスを消す", destructive: true),

            // ---- しおり ----
            SecretaryActionDefinition(
                name: "outline_add", description: "アウトライン（目次）に、ページへのしおりを足す",
                args: [
                    "note": .string(noteArg, required: true),
                    "page": .any(pageArg, required: true),
                    "title": .string("見出し", required: true),
                ], confirmTitle: "しおりを足す"),
            SecretaryActionDefinition(
                name: "outline_rename", description: "アウトラインの見出しを変える",
                args: [
                    "note": .string(noteArg, required: true),
                    "id": .string("アウトライン項目の id", required: true),
                    "title": .string("新しい見出し", required: true),
                ], confirmTitle: "しおりの見出しを変える"),
            SecretaryActionDefinition(
                name: "outline_delete", description: "アウトラインの項目を消す（控えがあるので戻せる）",
                args: ["note": .string(noteArg, required: true), "id": .string("アウトライン項目の id", required: true)],
                confirmTitle: "しおりを消す", destructive: true),

            // ---- 戻す ----
            SecretaryActionDefinition(
                name: "restore_snapshot", description: "控え（snapshot）の内容に戻す。書く命令の結果の inverse に付いている。戻したことも、さらに戻せる",
                args: ["token": .string("控えの token（命令の id）", required: true)],
                confirmTitle: "秘書がやる前に戻す"),
        ]
    }

    // MARK: 小さな道具

    /// ページの指定（id か 1 からの番号）。省略なら先頭のページ。
    static func resolvePage(_ doc: StudyDocument, _ ref: SecretaryJSON?) throws -> (index: Int, page: StudyPage) {
        guard !doc.pages.isEmpty else { throw SecretaryActionError("ページがありません") }
        guard let ref, !ref.isNull else { return (0, doc.pages[0]) }
        if let id = ref.string, let i = doc.pages.firstIndex(where: { $0.id == id }) { return (i, doc.pages[i]) }
        let n: Int? = ref.number.map { Int($0) } ?? ref.string.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if let n, n >= 1, n <= doc.pages.count { return (n - 1, doc.pages[n - 1]) }
        let shown: String = ref.string ?? ref.number.map { String(Int($0)) } ?? ref.typeName
        throw SecretaryActionError("ページが見つかりません: \(shown)（1〜\(doc.pages.count) の番号か、ページの id）")
    }

    /// フォルダの道筋をきれいにする（`/` で区切り、空の段を除く）。
    static func cleanFolder(_ raw: String?) -> String {
        guard let raw else { return "" }
        return raw.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "/", with: "・").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// path がフォルダ folder の中（そのもの・その下）か。
    static func isWithin(_ path: String, _ folder: String) -> Bool {
        folder.isEmpty || path == folder || path.hasPrefix(folder + "/")
    }

    static func clip(_ s: String, _ max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max)) + "…"
    }

    static func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    static func rectJSON(_ r: CGRect) -> SecretaryJSON {
        .array([.number(r2(r.minX)), .number(r2(r.minY)), .number(r2(r.width)), .number(r2(r.height))])
    }

    /// 文字の量から、テキストボックスの高さのめやす（全角の1文字の幅を文字の大きさとする）。
    static func textHeight(_ text: String, width: Double, fontSize: Double) -> Double {
        let perLine = max(1, Int((width / fontSize).rounded(.down)))
        var lines = 0
        for line in text.components(separatedBy: "\n") {
            lines += max(1, Int((Double(line.count) / Double(perLine)).rounded(.up)))
        }
        return Double(lines) * fontSize * 1.45 + fontSize * 0.8
    }

    static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

    /// テキストボックスを探す（page があればそのページの中から）。
    static func findText(_ doc: StudyDocument, id: String, page ref: SecretaryJSON?) throws -> (page: StudyPage, note: TextNote) {
        let pages: [StudyPage]
        if let ref, !ref.isNull { pages = [try resolvePage(doc, ref).page] } else { pages = doc.pages }
        for p in pages {
            if let t = p.textNotes.first(where: { $0.id == id }) { return (p, t) }
        }
        throw SecretaryActionError("テキストボックスが見つかりません: \(id)")
    }

    /// ノートの欄だけを変える命令の下ごしらえ。
    @MainActor
    static func docFieldPlan(_ c: SecretaryActionContext, _ doc: StudyDocument, fields: [String], detail: String,
                             summary: String, edit: @escaping (inout StudyDocument) -> Void) -> SecretaryActionPlan {
        SecretaryActionPlan(
            capture: [["t": "doc", "id": .string(doc.id), "fields": .array(fields.map { .string($0) })]],
            detail: detail
        ) {
            try c.edit(doc.id, edit)
            return SecretaryActionOutcome(summary)
        }
    }

    // MARK: 実行のしかた

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        // ================= 読むだけ =================
        table["notes_list"] = { c, a in
            let folder = cleanFolder(a.secString("folder"))
            let subject = a.secString("subject")
            let query = (a.secString("query") ?? "").lowercased()
            let trashed = a.secBool("trashed") ?? false
            let limit = min(max(a.secInt("limit") ?? 100, 1), 500)
            var rows: [(updated: Date, json: SecretaryJSON)] = []
            for d in c.repo.allNotes() {
                if (d.secretaryTrashedAt != nil) != trashed { continue }
                if !folder.isEmpty && !isWithin(d.group, folder) { continue }
                if let subject, d.subject != subject { continue }
                if !query.isEmpty && !d.title.lowercased().contains(query) { continue }
                var row: SecretaryObject = [
                    "id": .string(d.id), "title": .string(d.title), "folder": .string(d.group),
                    "subject": .string(d.subject), "updated": .string(NoteJSON.formatUTC(d.updatedAt)),
                    "created": .string(NoteJSON.formatUTC(d.createdAt)), "pages": .number(Double(d.pages.count)),
                ]
                if trashed, let t = d.secretaryTrashedAt { row["trashed"] = .string(t) }
                rows.append((d.updatedAt, .object(row)))
            }
            rows.sort { $0.updated > $1.updated }
            let out = rows.prefix(limit).map(\.json)
            return .read(SecretaryActionOutcome("ノート \(out.count) 件（全 \(rows.count) 件）",
                                                data: ["notes": .array(Array(out)), "total": .number(Double(rows.count))]))
        }

        table["note_read"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let maxChars = min(max(a.secInt("maxChars") ?? 4000, 100), 100_000)
            var pages: [SecretaryJSON] = []
            for (i, p) in doc.pages.enumerated() {
                var o: SecretaryObject = [
                    "index": .number(Double(i + 1)), "id": .string(p.id),
                    "size": .array([.number(p.imageWidth), .number(p.imageHeight)]),
                    "texts": .array(p.textNotes.map { t -> SecretaryJSON in
                        ["id": .string(t.id), "text": .string(clip(t.text, maxChars)), "rect": rectJSON(t.rect),
                         "fontSize": .number(r2(t.fontSize))]
                    }),
                    "stickers": .array(p.stickers.map { s -> SecretaryJSON in
                        var label = ""
                        if case .string(let l)? = s.extra["label"] { label = l }
                        return ["id": .string(s.id), "label": .string(label), "rect": rectJSON(s.rect)]
                    }),
                    "strokes": .number(Double(p.strokes.count)),
                    "images": .number(Double(p.imageNotes.count)),
                ]
                if case .string(let template)? = p.extra["backgroundTemplate"] { o["template"] = .string(template) } else { o["template"] = .null }
                if let hw = p.handwrittenText, !hw.isEmpty { o["handwritten"] = .string(clip(hw, maxChars)) }
                if let ex = p.extractedText, !ex.isEmpty { o["extracted"] = .string(clip(ex, maxChars)) }
                pages.append(.object(o))
            }
            let data: SecretaryObject = [
                "id": .string(doc.id), "title": .string(doc.title), "subject": .string(doc.subject),
                "folder": .string(doc.group), "trashed": doc.secretaryTrashedAt.map { SecretaryJSON.string($0) } ?? SecretaryJSON.null,
                "updated": .string(NoteJSON.formatUTC(doc.updatedAt)), "pages": .array(pages),
                "outline": .array(doc.outline.map { o -> SecretaryJSON in
                    ["id": .string(o.id), "page": .string(o.pageID), "title": .string(o.title)]
                }),
            ]
            return .read(SecretaryActionOutcome("「\(doc.title)」（\(doc.pages.count) ページ）を読みました", data: data))
        }

        table["devices_list"] = { c, _ in
            let rows = (try? await c.center?.transport.listKv(prefix: presencePrefix, limit: 50)) ?? []
            let devices: [SecretaryJSON] = rows.map { r -> SecretaryJSON in
                var o = r.data.object ?? [:]
                o["device"] = .string(String(r.key.dropFirst(presencePrefix.count)))
                o["locked"] = nil // ロックしたノートの一覧は、答えに出さない
                return .object(o)
            }
            return .read(SecretaryActionOutcome("端末 \(devices.count) 台", data: ["devices": .array(devices)]))
        }

        table["open"] = { c, a in
            let target = a.secString("target") ?? ""
            var args: SecretaryObject = ["target": .string(target)]
            if target == "note" {
                let doc = try c.doc(a.secString("note"))
                if doc.secretaryTrashedAt != nil { throw SecretaryActionError("ゴミ箱のノートは開けません") }
                args["note"] = .string(doc.id)
                if let page = a["page"], !page.isNull {
                    args["pageIndex"] = .number(Double(try resolvePage(doc, page).index))
                }
            } else if target == "deck", let deck = a.secString("deck") {
                args["deck"] = .string(deck)
            } else if target == "agenda", let date = a.secString("date") {
                args["date"] = .string(date)
            }
            return SecretaryActionPlan {
                guard let open = c.center?.openHandler else {
                    throw SecretaryActionError("この端末は画面を開ける状態ではありません")
                }
                try open(args)
                return SecretaryActionOutcome("画面を開きました（\(target)）")
            }
        }

        // ================= ノート =================
        table["note_create"] = { c, a in
            let title = (a.secString("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { throw SecretaryActionError("題が空です") }
            let id = c.newID()
            let pageID = c.newID()
            let folder = cleanFolder(a.secString("folder"))
            let subject = (a.secString("subject") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var detail = "「\(title)」"
            if !folder.isEmpty { detail += "（フォルダ「\(folder)」）" }
            if !subject.isEmpty { detail += "・教科「\(subject)」" }
            return SecretaryActionPlan(capture: [["t": "doc", "id": .string(id)]], detail: "\(detail)を白紙1ページで作ります") {
                let result: SecretaryObject = ["id": .string(id), "page": .string(pageID)]
                if c.repo.note(id: id) != nil {
                    return SecretaryActionOutcome("「\(title)」はすでに作ってあります", data: result)
                }
                var doc = StudyDocument.blank(title: title, now: c.now, id: id)
                doc.pages = [StudyPage.blank(id: pageID)]
                doc.subject = subject
                doc.group = folder
                try c.repo.save(doc)
                return SecretaryActionOutcome("ノート「\(title)」を作りました", data: result)
            }
        }

        table["note_rename"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let title = (a.secString("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { throw SecretaryActionError("題が空です") }
            return docFieldPlan(c, doc, fields: ["title"], detail: "「\(doc.title)」→「\(title)」",
                                summary: "「\(doc.title)」を「\(title)」に改名しました") { $0.title = title }
        }

        table["note_move"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let folder = cleanFolder(a.secString("folder"))
            let to = folder.isEmpty ? "未分類" : "「\(folder)」"
            return docFieldPlan(c, doc, fields: ["group"], detail: "「\(doc.title)」を\(to)へ",
                                summary: "「\(doc.title)」を\(to)へ移しました") { $0.group = folder }
        }

        table["note_set_subject"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let subject = (a.secString("subject") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return docFieldPlan(c, doc, fields: ["subject"], detail: "「\(doc.title)」の教科を「\(subject)」に",
                                summary: "「\(doc.title)」の教科を「\(subject)」にしました") { $0.subject = subject }
        }

        table["note_trash"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let at = NoteJSON.formatUTC(c.now)
            return docFieldPlan(c, doc, fields: ["trashed"], detail: "「\(doc.title)」をゴミ箱へ（30日は戻せます）",
                                summary: "「\(doc.title)」をゴミ箱へ入れました") { d in
                if d.secretaryTrashedAt == nil { d.secretaryTrashedAt = at }
            }
        }

        table["note_restore"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            return docFieldPlan(c, doc, fields: ["trashed"], detail: "「\(doc.title)」をゴミ箱から戻します",
                                summary: "「\(doc.title)」をゴミ箱から戻しました") { $0.secretaryTrashedAt = nil }
        }

        // ================= ページ =================
        table["page_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let pageID = c.newID()
            let at = min(max((a.secInt("at") ?? doc.pages.count + 1) - 1, 0), doc.pages.count)
            return SecretaryActionPlan(capture: [["t": "page", "note": .string(doc.id), "id": .string(pageID)]],
                                       detail: "「\(doc.title)」の \(at + 1) ページ目に白紙を入れます") {
                let result: SecretaryObject = ["page": .string(pageID), "index": .number(Double(at + 1))]
                if c.repo.note(id: doc.id)?.pages.contains(where: { $0.id == pageID }) == true {
                    return SecretaryActionOutcome("すでに追加してあります", data: result)
                }
                try c.edit(doc.id) { d in
                    let i = min(at, d.pages.count)
                    let page = d.insertBlankPage(at: i)
                    if let j = d.pages.firstIndex(where: { $0.id == page.id }) { d.pages[j].id = pageID }
                }
                return SecretaryActionOutcome("「\(doc.title)」に \(at + 1) ページ目を足しました", data: result)
            }
        }

        table["page_duplicate"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let source = try resolvePage(doc, a["page"])
            let copyID = c.newID()
            return SecretaryActionPlan(capture: [["t": "page", "note": .string(doc.id), "id": .string(copyID)]],
                                       detail: "「\(doc.title)」の \(source.index + 1) ページ目を複製して直後に入れます") {
                let result: SecretaryObject = ["page": .string(copyID)]
                if c.repo.note(id: doc.id)?.pages.contains(where: { $0.id == copyID }) == true {
                    return SecretaryActionOutcome("すでに複製してあります", data: result)
                }
                guard var copy = StudyDocument.copyWithNewIDs(source.page) else {
                    throw SecretaryActionError("ページを複製できませんでした")
                }
                copy.id = copyID
                try c.edit(doc.id) { d in
                    let i = d.pages.firstIndex(where: { $0.id == source.page.id }).map { $0 + 1 } ?? d.pages.count
                    d.pages.insert(copy, at: i)
                }
                return SecretaryActionOutcome("「\(doc.title)」の \(source.index + 1) ページ目を複製しました", data: result)
            }
        }

        table["page_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try resolvePage(doc, a["page"])
            if doc.pages.count <= 1 { throw SecretaryActionError("最後の1ページは消せません") }
            return SecretaryActionPlan(capture: [["t": "page", "note": .string(doc.id), "id": .string(target.page.id)]],
                                       detail: "「\(doc.title)」の \(target.index + 1) ページ目を消します（戻せます）") {
                try c.edit(doc.id) { d in
                    if let i = d.pages.firstIndex(where: { $0.id == target.page.id }), d.pages.count > 1 { d.pages.remove(at: i) }
                }
                return SecretaryActionOutcome("「\(doc.title)」の \(target.index + 1) ページ目を消しました")
            }
        }

        table["page_move"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try resolvePage(doc, a["page"])
            let to = a.secInt("to") ?? 0
            if to < 1 || to > doc.pages.count { throw SecretaryActionError("to は 1〜\(doc.pages.count) にしてください") }
            return SecretaryActionPlan(capture: [["t": "pageOrder", "note": .string(doc.id)]],
                                       detail: "「\(doc.title)」の \(target.index + 1) ページ目を \(to) ページ目へ") {
                try c.edit(doc.id) { d in
                    guard let i = d.pages.firstIndex(where: { $0.id == target.page.id }) else { return }
                    let p = d.pages.remove(at: i)
                    d.pages.insert(p, at: min(max(to - 1, 0), d.pages.count))
                }
                return SecretaryActionOutcome("ページを \(to) ページ目へ動かしました")
            }
        }

        // ================= テキストボックス =================
        table["text_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try resolvePage(doc, a["page"])
            let page = target.page
            let text = a.secString("text") ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw SecretaryActionError("文字が空です") }
            let size = a.secNumber("size") ?? 18
            if size < 6 || size > 200 { throw SecretaryActionError("size は 6〜200 にしてください") }
            let color = a.secInt("color") ?? TextNote.defaultColor
            let id = c.newID()
            let w = page.imageWidth, h = page.imageHeight
            let fs = w * 0.028 * size / 18
            let width = clamp(a.secNumber("width") ?? 0.84, 0.05, 1.0) * w
            let left = clamp(a.secNumber("x") ?? 0.08, 0.0, 0.95) * w
            var top: Double
            if let y = a.secNumber("y") {
                top = clamp(y, 0, 0.98) * h
            } else if let bottom = page.textNotes.map({ Double($0.rect.maxY) }).max() {
                top = bottom + 0.02 * h
            } else {
                top = 0.08 * h
            }
            let height = textHeight(text, width: width, fontSize: fs)
            if top + height > h { top = clamp(h - height, 0, h) }
            let rect = CGRect(x: left, y: top, width: width, height: height)
            return SecretaryActionPlan(
                capture: [["t": "item", "note": .string(doc.id), "page": .string(page.id), "list": "textNotes", "id": .string(id)]],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目に「\(clip(text, 60))」"
            ) {
                try c.edit(doc.id) { d in
                    guard let i = d.pages.firstIndex(where: { $0.id == page.id }) else {
                        throw SecretaryActionError("ページが見つかりません: \(page.id)")
                    }
                    if d.pages[i].textNotes.contains(where: { $0.id == id }) { return }
                    d.pages[i].textNotes.append(TextNote(
                        id: id, rect: rect, text: text, color: color, fontSize: fs,
                        editedAt: Int(c.now.timeIntervalSince1970 * 1000)
                    ))
                }
                return SecretaryActionOutcome("テキストボックスを足しました", data: ["id": .string(id), "page": .string(page.id)])
            }
        }

        table["text_edit"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let found = try findText(doc, id: a.secString("id") ?? "", page: a["page"])
            let text = a.secString("text")
            if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw SecretaryActionError("文字が空です") }
            let size = a.secNumber("size")
            if let size, size < 6 || size > 200 { throw SecretaryActionError("size は 6〜200 にしてください") }
            let pageID = found.page.id, noteID = found.note.id
            var detail = "「\(clip(found.note.text, 40))」"
            if let text { detail += "→「\(clip(text, 40))」" }
            return SecretaryActionPlan(
                capture: [["t": "item", "note": .string(doc.id), "page": .string(pageID), "list": "textNotes", "id": .string(noteID)]],
                detail: detail
            ) {
                try c.edit(doc.id) { d in
                    guard let pi = d.pages.firstIndex(where: { $0.id == pageID }),
                          let ti = d.pages[pi].textNotes.firstIndex(where: { $0.id == noteID }) else {
                        throw SecretaryActionError("テキストボックスが見つかりません: \(noteID)")
                    }
                    let w = d.pages[pi].imageWidth, h = d.pages[pi].imageHeight
                    var t = d.pages[pi].textNotes[ti]
                    if let size { t.fontSize = w * 0.028 * size / 18 }
                    if let text { t.text = text }
                    if let color = a.secInt("color") { t.color = color }
                    if let bold = a.secBool("bold") { t.bold = bold }
                    var r = t.rect
                    if let x = a.secNumber("x") { r.origin.x = clamp(x, 0, 0.95) * w }
                    if let width = a.secNumber("width") { r.size.width = clamp(width, 0.05, 1.0) * w }
                    if let y = a.secNumber("y") { r.origin.y = clamp(y, 0, 0.98) * h }
                    if text != nil || size != nil || a.secNumber("width") != nil {
                        r.size.height = textHeight(t.text, width: Double(r.width), fontSize: t.fontSize)
                    }
                    t.rect = r
                    t.editedAt = Int(c.now.timeIntervalSince1970 * 1000)
                    d.pages[pi].textNotes[ti] = t
                }
                return SecretaryActionOutcome("テキストボックスを直しました")
            }
        }

        table["text_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let found = try findText(doc, id: a.secString("id") ?? "", page: a["page"])
            let pageID = found.page.id, noteID = found.note.id
            return SecretaryActionPlan(
                capture: [["t": "item", "note": .string(doc.id), "page": .string(pageID), "list": "textNotes", "id": .string(noteID)]],
                detail: "「\(clip(found.note.text, 60))」を消します（戻せます）"
            ) {
                try c.edit(doc.id) { d in
                    if let pi = d.pages.firstIndex(where: { $0.id == pageID }) {
                        d.pages[pi].textNotes.removeAll { $0.id == noteID }
                    }
                }
                return SecretaryActionOutcome("テキストボックスを消しました")
            }
        }

        // ================= しおり =================
        table["outline_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try resolvePage(doc, a["page"])
            let title = (a.secString("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { throw SecretaryActionError("見出しが空です") }
            let id = c.newID()
            return SecretaryActionPlan(capture: [["t": "outline", "note": .string(doc.id)]],
                                       detail: "\(target.index + 1) ページ目に「\(title)」") {
                try c.edit(doc.id) { d in
                    var entries = d.outline
                    if entries.contains(where: { $0.id == id }) { return }
                    entries.append(OutlineEntry(id: id, pageID: target.page.id, title: title))
                    d.outline = entries
                }
                return SecretaryActionOutcome("アウトラインに「\(title)」を足しました", data: ["id": .string(id)])
            }
        }

        table["outline_rename"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let id = a.secString("id") ?? ""
            guard let old = doc.outline.first(where: { $0.id == id }) else {
                throw SecretaryActionError("アウトラインの項目が見つかりません: \(id)")
            }
            let title = (a.secString("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { throw SecretaryActionError("見出しが空です") }
            return SecretaryActionPlan(capture: [["t": "outline", "note": .string(doc.id)]], detail: "「\(old.title)」→「\(title)」") {
                try c.edit(doc.id) { d in
                    var entries = d.outline
                    for i in entries.indices where entries[i].id == id { entries[i].title = title }
                    d.outline = entries
                }
                return SecretaryActionOutcome("見出しを「\(title)」にしました")
            }
        }

        table["outline_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let id = a.secString("id") ?? ""
            guard let old = doc.outline.first(where: { $0.id == id }) else {
                throw SecretaryActionError("アウトラインの項目が見つかりません: \(id)")
            }
            return SecretaryActionPlan(capture: [["t": "outline", "note": .string(doc.id)]], detail: "「\(old.title)」を消します（戻せます）") {
                try c.edit(doc.id) { d in
                    d.outline = d.outline.filter { $0.id != id }
                }
                return SecretaryActionOutcome("アウトラインの項目を消しました")
            }
        }

        // ================= 戻す =================
        table["restore_snapshot"] = { c, a in
            let token = a.secString("token") ?? ""
            guard let center = c.center, let snap = await center.readSnapshot(token) else {
                throw SecretaryActionError("控えが見つかりません: \(token)")
            }
            let parts = (snap["parts"]?.array ?? []).compactMap(\.object)
            let what = snap["action"]?.string ?? ""
            // まとめて実行の控えは、手順を後ろから戻す（order = reverse）。戻したことの控えは、前から当て直す。
            let order = snap["order"]?.string
            let applying = order == "reverse" ? Array(parts.reversed()) : parts
            let redoOrder: String? = order.map { $0 == "reverse" ? "forward" : "reverse" }
            return SecretaryActionPlan(
                capture: parts.compactMap { $0["_d"]?.object },
                detail: what.isEmpty ? "控え（\(parts.count) 件）の内容に戻します" : "「\(what)」をやる前の内容に戻します（\(parts.count) 件）",
                snapshotOrder: redoOrder
            ) {
                for p in applying { try SecretarySnapshots.apply(p, repo: c.repo, now: c.now, resources: c.resources) }
                // 本人があとから書き込んだので残したページ。
                let kept = applying.filter { p in
                    guard p["t"] == "page", p["exists"]?.bool == false, let id = p["id"]?.string,
                          let doc = p["note"]?.string.flatMap({ c.repo.note(id: $0) }) else { return false }
                    return doc.pages.count > 1 && doc.pages.contains { $0.id == id }
                }.count
                return SecretaryActionOutcome("控え（\(token)）の内容に戻しました（\(parts.count) 件）"
                    + (kept > 0 ? "。あとから書き込みのある \(kept) ページは残しました" : ""))
            }
        }

        return table
    }
}
