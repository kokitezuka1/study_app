import CoreGraphics
import Foundation

private typealias Std = SecretaryStandardActions
private typealias Sup = SecretaryActionSupport

/// ノート・フォルダ・ページ・中身（手書き・画像・付箋・文字の書式）・目次・単語帳を変える命令。
/// どれも確認のカードで本人が「実行」を押してから動き、実行の前の中身を控え（capture）に取る。
enum SecretaryMoreActions {
    static let papers = PageTemplateStyle.allCases.map(\.rawValue)
    /// 貼る画像の大きさの上限（もとのファイルのバイト数）。
    static let maxImageBytes = 4 * 1024 * 1024

    static var definitions: [SecretaryActionDefinition] {
        [
            // ---- ノート ----
            SecretaryActionDefinition(
                name: "note_duplicate", description: "ノートを複製する（「◯◯のコピー」。画像も別に持つ）",
                args: ["note": .string(Std.noteArg, required: true)], confirmTitle: "ノートを複製する"),
            SecretaryActionDefinition(
                name: "note_merge", description: "別のノートのページを、このノートの後ろ（または指定の位置）へ写してまとめる（写したもとはそのまま。trashSource で元をゴミ箱へ）",
                args: [
                    "note": .string("まとめる先のノートの id", required: true),
                    "source": .string("写すもとのノートの id", required: true),
                    "at": .integer("何ページ目に入れるか（1から。省略は最後）"),
                    "trashSource": .boolean("trueなら写したあと、もとのノートをゴミ箱へ"),
                ], confirmTitle: "ノートをまとめる"),
            SecretaryActionDefinition(
                name: "note_favorite", description: "ノートをお気に入りに入れる/外す（ライブラリの「お気に入り」に出る）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "favorite": .boolean("trueで入れる・falseで外す", required: true),
                ], confirmTitle: "ノートのお気に入りを変える"),
            SecretaryActionDefinition(
                name: "note_set_binding", description: "ノートのとじ方を変える（右とじ=国語の教科書のように右から左へめくる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "rightToLeft": .boolean("trueで右とじ・falseで左とじ", required: true),
                ], confirmTitle: "ノートのとじ方を変える"),

            // ---- フォルダ ----
            SecretaryActionDefinition(
                name: "folder_create", description: "フォルダを作る",
                args: [
                    "name": .string("フォルダの名前", required: true),
                    "parent": .string("親のフォルダの道筋（省略は一番上）"),
                ], confirmTitle: "フォルダを作る"),
            SecretaryActionDefinition(
                name: "folder_rename", description: "フォルダの名前を変える・別の道筋へ移す（中のノートと下のフォルダも一緒に）",
                args: [
                    "path": .string("今のフォルダの道筋", required: true),
                    "to": .string("新しい道筋（英語/単語 のように。名前だけ変えるなら name でもよい）"),
                    "name": .string("新しい名前（同じ親の中で）"),
                ], confirmTitle: "フォルダの名前を変える"),
            SecretaryActionDefinition(
                name: "folder_move", description: "フォルダを別のフォルダの中へ移す（空なら一番上へ。中のノートも一緒に）",
                args: [
                    "path": .string("動かすフォルダの道筋", required: true),
                    "into": .string("入れる先のフォルダの道筋（空なら一番上）"),
                ], confirmTitle: "フォルダを移す"),
            SecretaryActionDefinition(
                name: "folder_color", description: "フォルダの色を変える（0なら色なし）",
                args: [
                    "path": .string("フォルダの道筋", required: true),
                    "color": .integer("色 0xAARRGGBB（候補: \(FolderTree.colors.map { Sup.hex($0) }.joined(separator: ", "))）", required: true),
                ], confirmTitle: "フォルダの色を変える"),
            SecretaryActionDefinition(
                name: "folder_favorite", description: "フォルダをお気に入りに入れる/外す",
                args: [
                    "path": .string("フォルダの道筋", required: true),
                    "favorite": .boolean("trueで入れる・falseで外す", required: true),
                ], confirmTitle: "フォルダのお気に入りを変える"),
            SecretaryActionDefinition(
                name: "folder_delete", description: "フォルダを消す（中のノートと下のフォルダは親のフォルダへ出る。ノートは消えない。控えがあるので戻せる）",
                args: ["path": .string("フォルダの道筋", required: true)],
                confirmTitle: "フォルダを消す", destructive: true),

            // ---- ページ ----
            SecretaryActionDefinition(
                name: "page_set_template", description: "ページの用紙（白紙・横罫・縦罫・方眼・ドット方眼）と紙の色を変える。もとの背景は残る",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "paper": .string("用紙", required: true, values: papers),
                    "spacingMm": .number("罫線・方眼の間隔（mm、4〜20。既定8）"),
                    "paperColor": .string("紙の色（既定 white）", values: PagePaper.allCases.map(\.rawValue)),
                ], confirmTitle: "ページの用紙を変える"),
            SecretaryActionDefinition(
                name: "page_reset_background", description: "用紙を変えたページを、もとの背景（プリントの画像・PDF）に戻す",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                ], confirmTitle: "ページの背景を戻す"),
            SecretaryActionDefinition(
                name: "page_clear_ink", description: "ページの手書きの線をまとめて消す（ペンだけ・蛍光ペンだけも選べる。控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "kind": .string("消す線（既定 all）", values: ["all", "pen", "marker"]),
                ], confirmTitle: "手書きを消す", destructive: true),

            // ---- 中身 ----
            SecretaryActionDefinition(
                name: "ink_delete", description: "手書きの線を id を指定して消す（id は page_read で調べる。控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "ids": .array("消す線の id の配列", required: true),
                ], confirmTitle: "手書きの線を消す", destructive: true),
            SecretaryActionDefinition(
                name: "image_add", description: "ページに画像（PNG か JPEG、base64、4MBまで）を貼る。位置・幅は割合 0〜1（省略はページの半分に収める）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "data": .string("画像の base64（data:image/png;base64, を付けてもよい）", required: true),
                    "x": .number("左端（割合、既定0.1）"),
                    "y": .number("上端（割合、既定0.1）"),
                    "width": .number("幅（割合。省略は縦横比を保ってページの半分まで）"),
                    "height": .number("高さ（割合。省略は縦横比から）"),
                ], confirmTitle: "画像を貼る"),
            SecretaryActionDefinition(
                name: "image_move", description: "貼った画像の位置・大きさ・回転を変える（幅だけなら縦横比を保つ）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "id": .string("画像の id（page_read で調べる）", required: true),
                    "x": .number("左端（割合）"),
                    "y": .number("上端（割合）"),
                    "width": .number("幅（割合）"),
                    "height": .number("高さ（割合）"),
                    "rotation": .number("回転（度・時計回り）"),
                ], confirmTitle: "画像を動かす"),
            SecretaryActionDefinition(
                name: "image_delete", description: "貼った画像を外す（控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "id": .string("画像の id", required: true),
                ], confirmTitle: "画像を外す", destructive: true),
            SecretaryActionDefinition(
                name: "sticker_add", description: "ページに暗記付箋（隠して覚える四角）を足す。位置は割合 0〜1",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "x": .number("左端（割合、既定0.1）"),
                    "y": .number("上端（割合、既定0.1）"),
                    "width": .number("幅（割合、既定0.3）"),
                    "height": .number("高さ（割合、既定0.04）"),
                    "label": .string("付箋の名前（覚える語など）"),
                    "color": .integer("色 0xAARRGGBB（省略は付箋の色の順番）"),
                ], confirmTitle: "暗記付箋を足す"),
            SecretaryActionDefinition(
                name: "sticker_set", description: "暗記付箋の名前・色・位置・大きさを変える（指定した項目だけ）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "id": .string("付箋の id（page_read で調べる）", required: true),
                    "label": .string("新しい名前"),
                    "color": .integer("色 0xAARRGGBB"),
                    "x": .number("左端（割合）"),
                    "y": .number("上端（割合）"),
                    "width": .number("幅（割合）"),
                    "height": .number("高さ（割合）"),
                ], confirmTitle: "暗記付箋を直す"),
            SecretaryActionDefinition(
                name: "sticker_delete", description: "暗記付箋を外す（覚え具合の記録ごと。控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "id": .string("付箋の id", required: true),
                ], confirmTitle: "暗記付箋を外す", destructive: true),
            SecretaryActionDefinition(
                name: "text_style", description: "テキストボックスの書式（太字・斜体・下線・取り消し線・寄せ・枠・枠の色・書体・回転）を変える（指定した項目だけ）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any(Std.pageArg),
                    "id": .string("テキストボックスの id", required: true),
                    "bold": .boolean("太字"),
                    "italic": .boolean("斜体"),
                    "underline": .boolean("下線"),
                    "strike": .boolean("取り消し線"),
                    "align": .string("寄せ", values: ["left", "center", "right"]),
                    "box": .string("枠（none=なし・fill=塗り・border=線）", values: ["none", "fill", "border"]),
                    "boxColor": .integer("枠の色 0xAARRGGBB"),
                    "font": .string("書体の名前（空で標準）"),
                    "rotation": .number("回転（度・時計回り）"),
                ], confirmTitle: "文字の書式を変える"),

            // ---- 目次・単語帳 ----
            SecretaryActionDefinition(
                name: "toc_rename", description: "目次の章の題を変える（本人が直した章になり、作り直しでも残る）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "id": .string("目次の項目の id（toc_read で調べる）", required: true),
                    "title": .string("新しい題", required: true),
                ], confirmTitle: "目次の章の題を変える"),
            SecretaryActionDefinition(
                name: "vocab_add", description: "ノートの単語帳に単語を足す",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "word": .string("単語", required: true),
                    "meaning": .string("意味"),
                    "reading": .string("読み"),
                    "example": .string("例文"),
                    "page": .any("\(Std.pageArg)（出てきたページ）"),
                ], confirmTitle: "単語帳に足す"),
            SecretaryActionDefinition(
                name: "vocab_delete", description: "ノートの単語帳から単語を外す（控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "id": .string("単語の id（vocab_list で調べる）", required: true),
                ], confirmTitle: "単語帳から外す", destructive: true),
        ]
    }

    // MARK: 道具

    static func itemCapture(_ note: String, _ page: String, _ list: String, _ id: String) -> SecretaryObject {
        ["t": "item", "note": .string(note), "page": .string(page), "list": .string(list), "id": .string(id)]
    }

    /// ids は、この命令が触る部品。戻す時は ids の部品だけを出し入れする（そのあと本人が書いた線に触らないため）。
    static func pageListCapture(_ note: String, _ page: String, _ list: String, ids: Set<String>) -> SecretaryObject {
        ["t": "pageList", "note": .string(note), "page": .string(page), "list": .string(list),
         "ids": .array(ids.sorted().map { .string($0) })]
    }

    static func docFields(_ id: String, _ fields: [String]) -> SecretaryObject {
        ["t": "doc", "id": .string(id), "fields": .array(fields.map { .string($0) })]
    }

    /// ページの中の部品を書き換える（ページが無くなっていたら断る）。
    @MainActor
    static func editPage(_ c: SecretaryActionContext, _ note: String, _ pageID: String,
                         _ change: (inout StudyPage) throws -> Void) throws {
        try c.edit(note) { d in
            guard let i = d.pages.firstIndex(where: { $0.id == pageID }) else {
                throw SecretaryActionError("ページが見つかりません: \(pageID)")
            }
            try change(&d.pages[i])
        }
    }

    /// base64 の画像（data: の前置きも受ける）。PNG か JPEG で、上限より小さいもの。
    static func decodeImage(_ raw: String) throws -> Data {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") {
            text = String(text[text.index(after: comma)...])
        }
        if text.count > maxImageBytes / 3 * 4 + 1024 { throw SecretaryActionError("画像が大きすぎます（4MBまで）") }
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), !data.isEmpty else {
            throw SecretaryActionError("画像の base64 が読めません")
        }
        if data.count > maxImageBytes { throw SecretaryActionError("画像が大きすぎます（4MBまで）") }
        let bytes = [UInt8](data.prefix(8))
        let png = bytes.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let jpeg = bytes.starts(with: [0xFF, 0xD8, 0xFF])
        if !png && !jpeg { throw SecretaryActionError("画像は PNG か JPEG にしてください") }
        return data
    }

    /// 割合の引数で、枠の位置・大きさを変える。幅だけ変えたときは縦横比を保つ。
    static func movedRect(_ r: CGRect, _ a: SecretaryObject, page: StudyPage, keepAspect: Bool) -> CGRect {
        var out = Sup.rect(a, page: page, fallback: r)
        if keepAspect, a.secNumber("width") != nil, a.secNumber("height") == nil, r.width > 0 {
            out.size.height = out.width * r.height / r.width
        }
        return out
    }

    /// ノートの JSON の中の画像キーを、新しいキーに写し替える（画像のファイルも写す）。
    /// 置き場所が無いとき（テストなど）はキーをそのまま使う。
    static func copyImages(_ keys: [String], prefix: String, directory: URL?) -> [String: String] {
        guard let directory else { return [:] }
        let manager = FileManager.default
        var map: [String: String] = [:]
        for (n, key) in keys.enumerated() {
            let source = directory.appendingPathComponent(key)
            guard key == source.lastPathComponent, manager.fileExists(atPath: source.path) else { continue }
            let ext = source.pathExtension
            let newKey = "\(prefix)-i\(n + 1)" + (ext.isEmpty ? "" : "." + ext)
            let target = directory.appendingPathComponent(newKey)
            if !manager.fileExists(atPath: target.path) {
                guard (try? manager.copyItem(at: source, to: target)) != nil else { continue }
            }
            map[key] = newKey
        }
        return map
    }

    @MainActor
    static func hasPDF(_ noteID: String, _ resources: SecretaryResources) -> Bool {
        guard let dir = resources.pdfDirectory else { return false }
        return FileManager.default.fileExists(atPath: DocumentStore.pdfFile(in: dir, noteID: noteID).path)
    }

    // MARK: 実行のしかた

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]
        noteHandlers(&table)
        folderHandlers(&table)
        pageHandlers(&table)
        contentHandlers(&table)
        return table
    }

    // ================= ノート =================

    @MainActor
    private static func noteHandlers(_ table: inout [String: SecretaryActionHandler]) {
        table["note_duplicate"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let newID = c.newID()
            return SecretaryActionPlan(capture: [["t": "doc", "id": .string(newID)]],
                                       detail: "「\(doc.title)」を複製して「\(doc.title)のコピー」を作ります") {
                let result: SecretaryObject = ["id": .string(newID)]
                if c.repo.note(id: newID) != nil {
                    return SecretaryActionOutcome("すでに複製してあります", data: result)
                }
                let source = try c.doc(doc.id)
                guard var text = (try? NoteJSON.encoder().encode(source)).flatMap({ String(data: $0, encoding: .utf8) }) else {
                    throw SecretaryActionError("ノートを複製できませんでした")
                }
                let keys = LibraryFileEditor.referencedImageKeys(source)
                for (old, new) in copyImages(keys, prefix: newID, directory: c.resources.imageDirectory) {
                    text = text.replacingOccurrences(of: "\"\(old)\"", with: "\"\(new)\"")
                }
                guard var copy = try? NoteJSON.decoder().decode(StudyDocument.self, from: Data(text.utf8)) else {
                    throw SecretaryActionError("ノートを複製できませんでした")
                }
                copy.id = newID
                copy.title = source.title + "のコピー"
                copy.extra.removeValue(forKey: StudyDocument.trashedKey)
                copy.createdAt = c.now
                copy.updatedAt = c.now
                // PDF の背景と対応表も（ページの id は同じなので、対応表はそのまま使える）。
                if let dir = c.resources.pdfDirectory {
                    let manager = FileManager.default
                    let pairs = [
                        (DocumentStore.pdfFile(in: dir, noteID: source.id), DocumentStore.pdfFile(in: dir, noteID: newID)),
                        (DocumentStore.pageMapFile(in: dir, noteID: source.id), DocumentStore.pageMapFile(in: dir, noteID: newID)),
                    ]
                    for (from, to) in pairs where manager.fileExists(atPath: from.path) && !manager.fileExists(atPath: to.path) {
                        try? manager.copyItem(at: from, to: to)
                    }
                }
                try c.repo.save(copy)
                return SecretaryActionOutcome("「\(source.title)」を複製しました", data: result)
            }
        }

        table["note_merge"] = { c, a in
            let target = try c.doc(a.secString("note"))
            let source = try c.doc(a.secString("source"))
            if target.id == source.id { throw SecretaryActionError("同じノートどうしはまとめられません") }
            if source.pages.isEmpty { throw SecretaryActionError("写すもとのノートにページがありません") }
            if hasPDF(source.id, c.resources) {
                throw SecretaryActionError("PDF から作ったノートは写せません（背景の PDF がノートごとのため）")
            }
            if target.pages.count + source.pages.count > 2000 { throw SecretaryActionError("ページが多すぎます（2000ページまで）") }
            let at = min(max((a.secInt("at") ?? target.pages.count + 1) - 1, 0), target.pages.count)
            let trash = a.secBool("trashSource") ?? false
            let newIDs = source.pages.map { _ in c.newID() }
            var capture: [SecretaryObject] = newIDs.map { ["t": "page", "note": .string(target.id), "id": .string($0)] }
            capture.append(["t": "outline", "note": .string(target.id)])
            if trash { capture.append(docFields(source.id, ["trashed"])) }
            var detail = "「\(source.title)」の \(source.pages.count) ページを「\(target.title)」の \(at + 1) ページ目から写します"
            if trash { detail += "。写したあと「\(source.title)」をゴミ箱へ入れます" }
            return SecretaryActionPlan(capture: capture, detail: detail) {
                let result: SecretaryObject = ["pages": .array(newIDs.map { .string($0) }), "index": .number(Double(at + 1))]
                let current = try c.doc(target.id)
                if current.pages.contains(where: { $0.id == newIDs[0] }) {
                    return SecretaryActionOutcome("すでにまとめてあります", data: result)
                }
                let from = try c.doc(source.id)
                var copies: [StudyPage] = []
                var idMap: [String: String] = [:]
                for (i, page) in from.pages.enumerated() where i < newIDs.count {
                    guard var copy = StudyDocument.copyWithNewIDs(page) else {
                        throw SecretaryActionError("ページを写せませんでした（\(i + 1) ページ目）")
                    }
                    copy.id = newIDs[i]
                    idMap[page.id] = copy.id
                    let keys = [page.imageKey] + page.imageNotes.map(\.imageKey)
                    let map = copyImages(keys.filter { !$0.isEmpty }, prefix: copy.id, directory: c.resources.imageDirectory)
                    if let k = map[copy.imageKey] { copy.imageKey = k }
                    if case .string(let o)? = copy.extra["originalImageKey"], let k = map[o] {
                        copy.extra["originalImageKey"] = .string(k)
                    }
                    for j in copy.imageNotes.indices {
                        if let k = map[copy.imageNotes[j].imageKey] { copy.imageNotes[j].imageKey = k }
                    }
                    copies.append(copy)
                }
                try c.edit(target.id) { d in
                    let i = min(at, d.pages.count)
                    d.pages.insert(contentsOf: copies, at: i)
                    var outline = d.outline
                    for o in from.outline {
                        if let pid = idMap[o.pageID] { outline.append(OutlineEntry(id: "\(pid)-o", pageID: pid, title: o.title)) }
                    }
                    d.outline = outline
                }
                if trash {
                    let stamp = NoteJSON.formatUTC(c.now)
                    try c.edit(source.id) { d in if d.secretaryTrashedAt == nil { d.secretaryTrashedAt = stamp } }
                }
                return SecretaryActionOutcome("「\(from.title)」の \(copies.count) ページを「\(current.title)」へ写しました", data: result)
            }
        }

        table["note_favorite"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            guard let favorite = a.secBool("favorite") else { throw SecretaryActionError("favorite は true / false にしてください") }
            return Std.docFieldPlan(c, doc, fields: ["favorite"],
                                    detail: favorite ? "「\(doc.title)」をお気に入りに入れます" : "「\(doc.title)」をお気に入りから外します",
                                    summary: favorite ? "「\(doc.title)」をお気に入りに入れました" : "「\(doc.title)」をお気に入りから外しました") { d in
                if favorite { d.extra[StudyDocument.favoriteKey] = .bool(true) } else { d.extra.removeValue(forKey: StudyDocument.favoriteKey) }
            }
        }

        table["note_set_binding"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            guard let rtl = a.secBool("rightToLeft") else { throw SecretaryActionError("rightToLeft は true / false にしてください") }
            return Std.docFieldPlan(c, doc, fields: ["rtl"],
                                    detail: "「\(doc.title)」を\(rtl ? "右とじ" : "左とじ")にします",
                                    summary: "「\(doc.title)」を\(rtl ? "右とじ" : "左とじ")にしました") { d in
                if rtl { d.extra["rtl"] = .bool(true) } else { d.extra.removeValue(forKey: "rtl") }
            }
        }

        table["toc_rename"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let id = a.secString("id") ?? ""
            guard doc.toc.contains(where: { $0.id == id }) else { throw SecretaryActionError("目次の項目が見つかりません: \(id)") }
            let title = Sup.trimmed(a, "title") ?? ""
            if title.isEmpty { throw SecretaryActionError("題が空です") }
            return SecretaryActionPlan(capture: [["t": "toc", "note": .string(doc.id)]], detail: "目次の章の題を「\(title)」に") {
                try c.edit(doc.id) { d in
                    var toc = d.toc
                    for i in toc.indices where toc[i].id == id {
                        toc[i].title = title
                        toc[i].source = TocEntry.sourceUser
                    }
                    d.toc = toc
                }
                return SecretaryActionOutcome("章の題を「\(title)」にしました")
            }
        }

        table["vocab_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let word = Sup.trimmed(a, "word") ?? ""
            if word.isEmpty { throw SecretaryActionError("単語が空です") }
            var foundPage: String?
            if let ref = a["page"], !ref.isNull { foundPage = try Std.resolvePage(doc, ref).page.id }
            let pageID = foundPage
            let id = c.newID()
            return SecretaryActionPlan(capture: [["t": "vocabItem", "note": .string(doc.id), "id": .string(id)]],
                                       detail: "「\(doc.title)」の単語帳に「\(word)」") {
                try c.edit(doc.id) { d in
                    var entries = NoteVocabulary.entries(in: d)
                    if entries.contains(where: { $0.id == id }) { return }
                    entries.append(NoteVocabularyEntry(
                        id: id, word: word, meaning: Sup.trimmed(a, "meaning") ?? "", reading: Sup.trimmed(a, "reading") ?? "",
                        example: Sup.trimmed(a, "example") ?? "", pageID: pageID, createdAt: c.now))
                    NoteVocabulary.write(entries, into: &d)
                }
                return SecretaryActionOutcome("単語「\(word)」を足しました", data: ["id": .string(id)])
            }
        }

        table["vocab_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let id = a.secString("id") ?? ""
            guard let entry = NoteVocabulary.entries(in: doc).first(where: { $0.id == id }) else {
                throw SecretaryActionError("単語が見つかりません: \(id)")
            }
            return SecretaryActionPlan(capture: [["t": "vocabItem", "note": .string(doc.id), "id": .string(id)]],
                                       detail: "「\(doc.title)」の単語帳から「\(entry.word)」を外します（戻せます）") {
                try c.edit(doc.id) { d in
                    NoteVocabulary.write(NoteVocabulary.entries(in: d).filter { $0.id != id }, into: &d)
                }
                return SecretaryActionOutcome("単語「\(entry.word)」を外しました")
            }
        }
    }

    // ================= フォルダ =================

    @MainActor
    private static func folderHandlers(_ table: inout [String: SecretaryActionHandler]) {
        /// フォルダの動き（名前変更・移動）を、控えとカードにする。
        @MainActor
        func movePlan(_ c: SecretaryActionContext, _ from: String, _ change: FolderChange, verb: String) -> SecretaryActionPlan {
            let affected = change.groups.keys.sorted()
            var capture: [SecretaryObject] = [["t": "folderTree", "path": .string(from)],
                                              ["t": "folderTree", "path": .string(change.path)]]
            capture += affected.map { docFields($0, ["group"]) }
            return SecretaryActionPlan(capture: capture,
                                       detail: "フォルダ「\(from)」を「\(change.path)」に\(verb)（ノート \(affected.count) 冊も一緒に）") {
                let folders = try c.resources.requireFolders()
                // 実行の時の中身で計算し直す（確認のあいだに増えたノートも一緒に動かす）。
                let docs = c.repo.allNotes()
                guard let fresh = LibraryOperations.moveFolder(from, to: change.path, tree: folders.tree, documents: docs),
                      fresh.path == change.path else {
                    throw SecretaryActionError("フォルダを動かせませんでした（行き先が変わりました。もう一度お願いします）")
                }
                try c.resources.updateFolders(fresh.tree, now: c.now)
                for (id, group) in fresh.groups.sorted(by: { $0.key < $1.key }) {
                    try c.edit(id) { $0.group = group }
                }
                return SecretaryActionOutcome("フォルダ「\(from)」を「\(fresh.path)」に\(verb)（ノート \(fresh.groups.count) 冊）",
                                              data: ["path": .string(fresh.path)])
            }
        }

        @MainActor
        func existing(_ c: SecretaryActionContext, _ raw: String?) throws -> String {
            let path = Std.cleanFolder(raw)
            if path.isEmpty { throw SecretaryActionError("フォルダの道筋が空です") }
            guard try Sup.allFolders(c).contains(path) else { throw SecretaryActionError("フォルダが見つかりません: \(path)") }
            return path
        }

        table["folder_create"] = { c, a in
            let name = FolderTree.cleanName(a.secString("name") ?? "")
            if name.isEmpty { throw SecretaryActionError("名前が空です") }
            let parent = Std.cleanFolder(a.secString("parent"))
            _ = try c.resources.requireFolders()
            let path = FolderTree.join(parent, name)
            return SecretaryActionPlan(capture: [["t": "folderTree", "path": .string(path)]], detail: "フォルダ「\(path)」を作ります") {
                var tree = try c.resources.requireFolders().tree
                if try Sup.allFolders(c).contains(path) {
                    return SecretaryActionOutcome("フォルダ「\(path)」はもうあります", data: ["path": .string(path)])
                }
                tree.create(parent: parent, name: name)
                try c.resources.updateFolders(tree, now: c.now)
                return SecretaryActionOutcome("フォルダ「\(path)」を作りました", data: ["path": .string(path)])
            }
        }

        table["folder_rename"] = { c, a in
            let from = try existing(c, a.secString("path"))
            let to: String
            if let raw = a.secString("to") {
                to = Std.cleanFolder(raw)
            } else if let name = a.secString("name") {
                let clean = FolderTree.cleanName(name)
                to = clean.isEmpty ? "" : FolderTree.join(FolderTree.parentOf(from), clean)
            } else {
                throw SecretaryActionError("to か name を指定してください")
            }
            if to.isEmpty { throw SecretaryActionError("新しい名前が空です") }
            if to == from { throw SecretaryActionError("名前が変わっていません") }
            if FolderTree.isWithin(to, from) { throw SecretaryActionError("自分の中へは移せません") }
            let folders = try c.resources.requireFolders()
            guard let change = LibraryOperations.moveFolder(from, to: to, tree: folders.tree, documents: c.repo.allNotes()) else {
                throw SecretaryActionError("フォルダを動かせません: \(from) → \(to)")
            }
            return movePlan(c, from, change, verb: "しました")
        }

        table["folder_move"] = { c, a in
            let from = try existing(c, a.secString("path"))
            let into = Std.cleanFolder(a.secString("into"))
            let known = try Sup.allFolders(c)
            if !into.isEmpty, !known.contains(into) { throw SecretaryActionError("入れる先のフォルダが見つかりません: \(into)") }
            if FolderTree.parentOf(from) == into { throw SecretaryActionError("もうそのフォルダの中にあります") }
            let folders = try c.resources.requireFolders()
            guard let change = LibraryOperations.moveFolder(from, into: into, tree: folders.tree, documents: c.repo.allNotes()) else {
                throw SecretaryActionError("フォルダを自分の中へは移せません")
            }
            return movePlan(c, from, change, verb: "移しました")
        }

        table["folder_color"] = { c, a in
            let path = try existing(c, a.secString("path"))
            guard let color = try Sup.color(a) else { throw SecretaryActionError("色が必要です") }
            return SecretaryActionPlan(capture: [["t": "folderTree", "path": .string(path)]],
                                       detail: color == 0 ? "フォルダ「\(path)」の色をなしに" : "フォルダ「\(path)」の色を \(Sup.hex(color)) に") {
                var tree = try c.resources.requireFolders().tree
                tree.setColor(path, color)
                try c.resources.updateFolders(tree, now: c.now)
                return SecretaryActionOutcome("フォルダ「\(path)」の色を変えました")
            }
        }

        table["folder_favorite"] = { c, a in
            let path = try existing(c, a.secString("path"))
            guard let favorite = a.secBool("favorite") else { throw SecretaryActionError("favorite は true / false にしてください") }
            return SecretaryActionPlan(capture: [["t": "folderTree", "path": .string(path)]],
                                       detail: favorite ? "フォルダ「\(path)」をお気に入りに" : "フォルダ「\(path)」をお気に入りから外す") {
                var tree = try c.resources.requireFolders().tree
                tree.setFavorite(path, favorite)
                try c.resources.updateFolders(tree, now: c.now)
                return SecretaryActionOutcome(favorite ? "フォルダ「\(path)」をお気に入りに入れました" : "フォルダ「\(path)」をお気に入りから外しました")
            }
        }

        table["folder_delete"] = { c, a in
            let path = try existing(c, a.secString("path"))
            let folders = try c.resources.requireFolders()
            let parent = FolderTree.parentOf(path)
            let change = LibraryOperations.deleteFolder(path, tree: folders.tree, documents: c.repo.allNotes())
            let affected = change.groups.keys.sorted()
            // 下のフォルダは親の中へ出るので、親より下をまるごと控える（親が一番上なら全部）。
            var capture: [SecretaryObject] = [["t": "folderTree", "path": .string(parent)]]
            capture += affected.map { docFields($0, ["group"]) }
            let to = parent.isEmpty ? "未分類（一番上）" : "「\(parent)」"
            return SecretaryActionPlan(capture: capture,
                                       detail: "フォルダ「\(path)」を消します。中のノート \(affected.count) 冊と下のフォルダは\(to)へ出ます（戻せます）") {
                let store = try c.resources.requireFolders()
                let fresh = LibraryOperations.deleteFolder(path, tree: store.tree, documents: c.repo.allNotes())
                try c.resources.updateFolders(fresh.tree, now: c.now)
                for (id, group) in fresh.groups.sorted(by: { $0.key < $1.key }) {
                    try c.edit(id) { $0.group = group }
                }
                return SecretaryActionOutcome("フォルダ「\(path)」を消しました（ノート \(fresh.groups.count) 冊は\(to)へ）")
            }
        }
    }

    // ================= ページ =================

    @MainActor
    private static func pageHandlers(_ table: inout [String: SecretaryActionHandler]) {
        table["page_set_template"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            guard let style = PageTemplateStyle(rawValue: a.secString("paper") ?? "") else {
                throw SecretaryActionError("paper は \(papers.joined(separator: " / ")) のどれかにしてください")
            }
            let paper = PagePaper(rawValue: a.secString("paperColor") ?? "white") ?? .white
            let template = PageTemplate(style: style, paper: paper, spacingMm: Std.clamp(a.secNumber("spacingMm") ?? 8, 4, 20))
            let page = target.page
            let pdf = hasPDF(doc.id, c.resources)
            var imageDir: URL?
            if template.needsImage { imageDir = try c.resources.requireImageDirectory() }
            let directory = imageDir
            return SecretaryActionPlan(
                capture: [["t": "pageFields", "note": .string(doc.id), "page": .string(page.id)]],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目の用紙を「\(style.label)・\(paper.label)」に（もとの背景は残ります）"
            ) {
                var key = ""
                if let directory {
                    let w = page.imageWidth, h = page.imageHeight
                    let made = await Task.detached { PageTemplateRenderer.write(template, width: w, height: h, into: directory) }.value
                    guard let made else { throw SecretaryActionError("用紙の画像を作れませんでした") }
                    key = made
                }
                try editPage(c, doc.id, page.id) { p in
                    p.applyTemplate(template, imageKey: key, hasPDFBackground: pdf && p.imageKey.isEmpty)
                }
                return SecretaryActionOutcome("ページの用紙を「\(style.label)」にしました")
            }
        }

        table["page_reset_background"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            guard target.page.originalImageKey != nil else {
                throw SecretaryActionError("このページには戻すもとの背景がありません")
            }
            let pageID = target.page.id
            return SecretaryActionPlan(
                capture: [["t": "pageFields", "note": .string(doc.id), "page": .string(pageID)]],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目を、もとの背景に戻します"
            ) {
                try editPage(c, doc.id, pageID) { p in
                    p.restoreOriginalBackground()
                    p.extra.removeValue(forKey: "backgroundSpacingMm")
                }
                return SecretaryActionOutcome("ページの背景をもとに戻しました")
            }
        }

        table["page_clear_ink"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            let kind = a.secString("kind") ?? "all"
            func keep(_ s: Stroke) -> Bool {
                switch kind {
                case "pen": s.isMarker
                case "marker": !s.isMarker
                default: false
                }
            }
            // 消すのは、今ある線だけ（控えを取っている間に本人が書いた線は消さない）。
            let gone = Set(target.page.strokes.filter { !keep($0) }.map(\.id))
            let count = target.page.strokes.filter { !keep($0) }.count
            if count == 0 { throw SecretaryActionError("消す線がありません") }
            let pageID = target.page.id
            let what = kind == "pen" ? "ペンの線" : (kind == "marker" ? "蛍光ペンの線" : "手書きの線")
            return SecretaryActionPlan(
                capture: [pageListCapture(doc.id, pageID, "strokes", ids: gone)],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目の\(what) \(count) 本を消します（戻せます）"
            ) {
                var removed = 0
                try editPage(c, doc.id, pageID) { p in
                    let before = p.strokes.count
                    p.strokes.removeAll { gone.contains($0.id) }
                    removed = before - p.strokes.count
                }
                return SecretaryActionOutcome("\(what)を \(removed) 本消しました")
            }
        }

        table["ink_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            let ids = Set(Sup.strings(a["ids"]))
            if ids.isEmpty { throw SecretaryActionError("消す線の id がありません") }
            let found = target.page.strokes.filter { ids.contains($0.id) }.count
            if found == 0 { throw SecretaryActionError("線が見つかりません（page_read で id を調べてください）") }
            let pageID = target.page.id
            return SecretaryActionPlan(
                capture: [pageListCapture(doc.id, pageID, "strokes", ids: ids)],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目の手書きの線 \(found) 本を消します（戻せます）"
            ) {
                var removed = 0
                try editPage(c, doc.id, pageID) { p in
                    let before = p.strokes.count
                    p.strokes.removeAll { ids.contains($0.id) }
                    removed = before - p.strokes.count
                }
                return SecretaryActionOutcome("手書きの線を \(removed) 本消しました", data: ["removed": .number(Double(removed))])
            }
        }
    }

    // ================= 中身（画像・付箋・文字の書式） =================

    @MainActor
    private static func contentHandlers(_ table: inout [String: SecretaryActionHandler]) {
        table["image_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            let data = try decodeImage(a.secString("data") ?? "")
            let directory = try c.resources.requireImageDirectory()
            let page = target.page
            let id = c.newID()
            let kb = max(1, data.count / 1024)
            return SecretaryActionPlan(
                capture: [itemCapture(doc.id, page.id, "imageNotes", id)],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目に画像（\(kb)KB）を貼ります"
            ) {
                let result: SecretaryObject = ["id": .string(id), "page": .string(page.id)]
                if c.repo.note(id: doc.id)?.pages.first(where: { $0.id == page.id })?.imageNotes.contains(where: { $0.id == id }) == true {
                    return SecretaryActionOutcome("すでに貼ってあります", data: result)
                }
                let imported = await Task.detached { ImageStore.importImage(data, into: directory) }.value
                guard let imported else { throw SecretaryActionError("画像を読めませんでした") }
                let W = page.imageWidth, H = page.imageHeight
                let natural = CGSize(width: imported.pixelWidth, height: imported.pixelHeight)
                var size: CGSize
                if let wr = a.secNumber("width") {
                    let w = Std.clamp(wr, 0.01, 1) * W
                    let h = a.secNumber("height").map { Std.clamp($0, 0.01, 1) * H }
                        ?? (natural.width > 0 ? w * natural.height / natural.width : w)
                    size = CGSize(width: w, height: h)
                } else if let hr = a.secNumber("height") {
                    let h = Std.clamp(hr, 0.01, 1) * H
                    size = CGSize(width: natural.height > 0 ? h * natural.width / natural.height : h, height: h)
                } else {
                    size = ImageGeometry.fitted(natural: natural, within: CGSize(width: W / 2, height: H / 2))
                }
                let x = min(Std.clamp(a.secNumber("x") ?? 0.1, 0, 0.98) * W, max(0, W - size.width))
                let y = min(Std.clamp(a.secNumber("y") ?? 0.1, 0, 0.98) * H, max(0, H - size.height))
                let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
                try editPage(c, doc.id, page.id) { p in
                    if p.imageNotes.contains(where: { $0.id == id }) { return }
                    p.imageNotes.append(ImageNote(id: id, rect: rect, imageKey: imported.key))
                }
                var out = result
                out["rect"] = Std.rectJSON(rect)
                return SecretaryActionOutcome("画像を貼りました", data: out)
            }
        }

        table["image_move"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let (page, image) = try findImage(doc, a)
            if a.secNumber("x") == nil, a.secNumber("y") == nil, a.secNumber("width") == nil, a.secNumber("height") == nil,
               a.secNumber("rotation") == nil {
                throw SecretaryActionError("変える項目（x・y・width・height・rotation）がありません")
            }
            return SecretaryActionPlan(capture: [itemCapture(doc.id, page.id, "imageNotes", image.id)],
                                       detail: "「\(doc.title)」の画像の位置・大きさを変えます") {
                try editPage(c, doc.id, page.id) { p in
                    guard let i = p.imageNotes.firstIndex(where: { $0.id == image.id }) else {
                        throw SecretaryActionError("画像が見つかりません: \(image.id)")
                    }
                    p.imageNotes[i].rect = movedRect(p.imageNotes[i].rect, a, page: p, keepAspect: true)
                    if let r = a.secNumber("rotation") { p.imageNotes[i].rotation = r.truncatingRemainder(dividingBy: 360) }
                }
                return SecretaryActionOutcome("画像を動かしました")
            }
        }

        table["image_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let (page, image) = try findImage(doc, a)
            return SecretaryActionPlan(capture: [itemCapture(doc.id, page.id, "imageNotes", image.id)],
                                       detail: "「\(doc.title)」の画像を1枚外します（戻せます）") {
                try editPage(c, doc.id, page.id) { p in p.imageNotes.removeAll { $0.id == image.id } }
                return SecretaryActionOutcome("画像を外しました")
            }
        }

        table["sticker_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try Std.resolvePage(doc, a["page"])
            let page = target.page
            let id = c.newID()
            let w = page.imageWidth, h = page.imageHeight
            let x = Std.clamp(a.secNumber("x") ?? 0.1, 0, 0.98)
            let y = Std.clamp(a.secNumber("y") ?? 0.1, 0, 0.98)
            let sw = Std.clamp(a.secNumber("width") ?? 0.3, 0.01, 1)
            let sh = Std.clamp(a.secNumber("height") ?? 0.04, 0.005, 1)
            let rect = CGRect(x: x * w, y: y * h, width: sw * w, height: sh * h)
            let label = Sup.trimmed(a, "label") ?? ""
            let color = try Sup.color(a)
            return SecretaryActionPlan(
                capture: [itemCapture(doc.id, page.id, "stickers", id)],
                detail: "「\(doc.title)」の \(target.index + 1) ページ目に暗記付箋" + (label.isEmpty ? "" : "「\(label)」")
            ) {
                try editPage(c, doc.id, page.id) { p in
                    if p.stickers.contains(where: { $0.id == id }) { return }
                    var extra = MarkerSticker.newRecordFields
                    extra["label"] = .string(label)
                    let auto = MarkerPalette.colors[p.stickers.count % MarkerPalette.colors.count].argb
                    p.stickers.append(MarkerSticker(id: id, rect: rect, color: color ?? auto, mask: nil, maskWidth: nil, extra: extra))
                }
                return SecretaryActionOutcome("暗記付箋を足しました", data: ["id": .string(id), "page": .string(page.id)])
            }
        }

        table["sticker_set"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let (page, sticker) = try findSticker(doc, a)
            let label = a.secString("label")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let color = try Sup.color(a)
            let moves = ["x", "y", "width", "height"].contains { a.secNumber($0) != nil }
            if label == nil, color == nil, !moves { throw SecretaryActionError("変える項目（label・color・x・y・width・height）がありません") }
            if moves, sticker.isBand { throw SecretaryActionError("なぞって作った帯の付箋は動かせません（名前と色だけ変えられます）") }
            return SecretaryActionPlan(capture: [itemCapture(doc.id, page.id, "stickers", sticker.id)],
                                       detail: "暗記付箋「\(Sup.stickerLabel(sticker))」を直します") {
                try editPage(c, doc.id, page.id) { p in
                    guard let i = p.stickers.firstIndex(where: { $0.id == sticker.id }) else {
                        throw SecretaryActionError("付箋が見つかりません: \(sticker.id)")
                    }
                    if let label { p.stickers[i].extra["label"] = .string(label) }
                    if let color { p.stickers[i].color = color }
                    if moves { p.stickers[i].rect = movedRect(p.stickers[i].rect, a, page: p, keepAspect: false) }
                }
                return SecretaryActionOutcome("暗記付箋を直しました")
            }
        }

        table["sticker_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let (page, sticker) = try findSticker(doc, a)
            let label = Sup.stickerLabel(sticker)
            return SecretaryActionPlan(capture: [itemCapture(doc.id, page.id, "stickers", sticker.id)],
                                       detail: "暗記付箋" + (label.isEmpty ? "" : "「\(label)」") + "を外します（覚え具合の記録ごと。戻せます）") {
                try editPage(c, doc.id, page.id) { p in p.stickers.removeAll { $0.id == sticker.id } }
                return SecretaryActionOutcome("暗記付箋を外しました")
            }
        }

        table["text_style"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let found = try Std.findText(doc, id: a.secString("id") ?? "", page: a["page"])
            let boxColor = try Sup.color(a, "boxColor")
            let keys = ["bold", "italic", "underline", "strike", "align", "box", "boxColor", "font", "rotation"]
            if !keys.contains(where: { k in a[k].map { !$0.isNull } ?? false }) {
                throw SecretaryActionError("変える書式がありません（\(keys.joined(separator: "・"))）")
            }
            let pageID = found.page.id, noteID = found.note.id
            return SecretaryActionPlan(capture: [itemCapture(doc.id, pageID, "textNotes", noteID)],
                                       detail: "「\(Std.clip(found.note.text, 40))」の書式を変えます") {
                try editPage(c, doc.id, pageID) { p in
                    guard let i = p.textNotes.firstIndex(where: { $0.id == noteID }) else {
                        throw SecretaryActionError("テキストボックスが見つかりません: \(noteID)")
                    }
                    var t = p.textNotes[i]
                    if let v = a.secBool("bold") { t.bold = v }
                    if let v = a.secBool("italic") { t.italic = v }
                    if let v = a.secBool("underline") { t.underline = v }
                    if let v = a.secBool("strike") { t.strike = v }
                    switch a.secString("align") {
                    case "left"?: t.align = 0
                    case "center"?: t.align = 1
                    case "right"?: t.align = 2
                    default: break
                    }
                    switch a.secString("box") {
                    case "none"?: t.boxStyle = 0
                    case "fill"?: t.boxStyle = 1
                    case "border"?: t.boxStyle = 2
                    default: break
                    }
                    if let boxColor { t.boxColor = boxColor }
                    if let font = a.secString("font") { t.fontFamily = font.trimmingCharacters(in: .whitespaces) }
                    if let r = a.secNumber("rotation") { t.rotation = r.truncatingRemainder(dividingBy: 360) }
                    t.editedAt = Int(c.now.timeIntervalSince1970 * 1000)
                    p.textNotes[i] = t
                }
                return SecretaryActionOutcome("文字の書式を変えました")
            }
        }
    }

    static func findImage(_ doc: StudyDocument, _ a: SecretaryObject) throws -> (StudyPage, ImageNote) {
        let id = a.secString("id") ?? ""
        let pages: [StudyPage]
        if let ref = a["page"], !ref.isNull { pages = [try Std.resolvePage(doc, ref).page] } else { pages = doc.pages }
        for p in pages {
            if let i = p.imageNotes.first(where: { $0.id == id }) { return (p, i) }
        }
        throw SecretaryActionError("画像が見つかりません: \(id)")
    }

    static func findSticker(_ doc: StudyDocument, _ a: SecretaryObject) throws -> (StudyPage, MarkerSticker) {
        let id = a.secString("id") ?? ""
        let pages: [StudyPage]
        if let ref = a["page"], !ref.isNull { pages = [try Std.resolvePage(doc, ref).page] } else { pages = doc.pages }
        for p in pages {
            if let s = p.stickers.first(where: { $0.id == id }) { return (p, s) }
        }
        throw SecretaryActionError("付箋が見つかりません: \(id)")
    }
}
