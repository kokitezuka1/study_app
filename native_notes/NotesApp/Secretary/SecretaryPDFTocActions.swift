import Foundation
import PDFKit

private typealias Std = SecretaryStandardActions
private typealias Sup = SecretaryActionSupport

/// PDF を読んだ結果（ノートの座標のページの大きさ・ページの文字・見出しの候補・しおり）。裏のスレッドで作る。
struct SecretaryPDFInfo: Sendable, Equatable {
    /// PDF のしおり（目次）の1項目。`page` は 0 から数えたページの位置。
    struct Mark: Sendable, Equatable {
        var title: String
        var level: Int
        var page: Int
    }

    /// ノートの座標（150dpi のピクセル）でのページの大きさ。
    var sizes: [PDFPageSize]
    /// ページの文字（PDF の文字の層。無ければ空）。
    var texts: [String]
    /// ページの見出しの候補（目次づくり用。`TocRules` の規則で拾う）。
    var headings: [[String]]
    var outline: [Mark]
}

/// PDF を取り込む命令（`pdf_import`・`pdf_append`。今のアプリの secretary_pdf_actions.dart と同じ名前・引数）と、
/// 目次を直す命令（`toc_generate`・`toc_add`・`toc_delete`・`toc_merge`）。
///
/// - PDF は `blob`（家のサーバーのファイル置き場のキー。実行の時に取ってくる）か `data`（base64、8MBまで）で受け取る。
/// - 取り込んだページの id は `<命令id>-p<番号>`（今のアプリと同じ）。背景は「ファイル」からの取り込みと同じく、
///   ノートの PDF（`pdf/<ノートid>.pdf`）と対応表（`pdf/<ノートid>.pages.json`）で敷く。
/// - PDF の文字の層はページの `txt`（抽出文字）に、しおりは目次（`src: pdf`）に入れる。
/// - どれも実行の前の中身を控えに取るので戻せる。ノートの PDF のファイルは消さない（戻すとページを外すだけ）。
enum SecretaryPDFTocActions {
    /// base64 で直接渡す PDF の上限（kv の1行に入る大きさ）。大きい PDF は blob で渡す。
    static let maxInlinePDFBytes = 8 * 1024 * 1024
    /// blob で取ってくる PDF の上限。
    static let maxPDFBytes = 300 * 1024 * 1024
    /// 1つのノートのページ数の上限。
    static let maxPages = 2000
    /// 1ページに残す抽出文字の上限と、1つの PDF の全体の上限（戻すための控えが大きくなりすぎないように）。
    static let maxTextPerPage = 3000
    static let maxTextTotal = 1_000_000
    /// しおりから目次に入れる項目の上限。
    static let maxOutline = 500

    private static let blobArg = "家のサーバーの blobs に置いた PDF のキー（例: secretary/<名前>.pdf）。data とどちらか1つ"
    private static let dataArg = "PDF そのもの（base64、8MBまで）。blob とどちらか1つ"

    static var definitions: [SecretaryActionDefinition] {
        [
            // ---- PDF ----
            SecretaryActionDefinition(
                name: "pdf_import",
                description: "PDF からノートを新しく作る（「ファイル」からの取り込みと同じ。文字の層・しおりの目次つき。数百ページは数分かかる）",
                args: [
                    "blob": .string(blobArg),
                    "data": .string(dataArg),
                    "title": .string("ノートの題", required: true),
                    "folder": .string("フォルダの道筋（英語/単語 のように。省略は未分類）"),
                    "subject": .string("教科"),
                ], confirmTitle: "PDF からノートを作る"),
            SecretaryActionDefinition(
                name: "pdf_append",
                description: "既存のノートの最後（または指定のページの位置）に、PDF のページを足す（今のページ・書き込みは触らない。戻すと足したページだけ外す）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "blob": .string(blobArg),
                    "data": .string(dataArg),
                    "at": .integer("何ページ目から入れるか（1から。省略は最後）"),
                ], confirmTitle: "ノートに PDF のページを足す"),

            // ---- 目次 ----
            SecretaryActionDefinition(
                name: "toc_generate",
                description: "ノートの目次を、ページの見出しから作り直す（本人が直した章・PDFのしおりは残る。AIは使わない。控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "regenerate": .boolean("全ページを調べ直す（既定 true）。false なら、まだ目次に入っていないページだけ足す"),
                ], confirmTitle: "目次を作り直す", destructive: true),
            SecretaryActionDefinition(
                name: "toc_add",
                description: "指定のページから新しい章を始める（本人が足した章になり、作り直しでも残る）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "page": .any("\(Std.pageArg)（章が始まるページ）", required: true),
                    "title": .string("章の題", required: true),
                    "level": .integer("1=章、2=節（省略はそのページの今の章と同じ）"),
                ], confirmTitle: "目次に章を足す"),
            SecretaryActionDefinition(
                name: "toc_delete",
                description: "目次の章を外す（自動で作った章は、作り直しでも戻さない。控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "id": .string("目次の項目の id（toc_read で調べる）", required: true),
                ], confirmTitle: "目次の章を外す", destructive: true),
            SecretaryActionDefinition(
                name: "toc_merge",
                description: "目次の章と、すぐ下の同じ水準の章をまとめる（下の章を外す。控えがあるので戻せる）",
                args: [
                    "note": .string(Std.noteArg, required: true),
                    "id": .string("残す章の id（toc_read で調べる）", required: true),
                ], confirmTitle: "目次の章をまとめる", destructive: true),
        ]
    }

    // MARK: PDF の受け取り

    /// PDF の渡され方。
    enum Source: Sendable {
        case inline(Data)
        case blob(String)

        var label: String {
            switch self {
            case .inline(let data): "\(SecretaryPDFTocActions.sizeText(data.count))の PDF"
            case .blob(let key): "サーバーの「\(key)」"
            }
        }
    }

    static func sizeText(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 ? String(format: "%.1fMB", Double(bytes) / 1024 / 1024) : "\(max(1, bytes / 1024))KB"
    }

    /// 引数の PDF（data は下ごしらえで読んで確かめる。blob は実行の時に取ってくる）。
    static func pdfSource(_ a: SecretaryObject) throws -> Source {
        let blob = Sup.trimmed(a, "blob") ?? ""
        let data = a.secString("data") ?? ""
        if !blob.isEmpty && !data.isEmpty { throw SecretaryActionError("blob と data は、どちらか1つにしてください") }
        if !data.isEmpty { return .inline(try decodePDF(data)) }
        if !blob.isEmpty { return .blob(blob) }
        throw SecretaryActionError("PDF の blob（サーバーのファイル置き場のキー）か data（base64）が必要です")
    }

    /// base64 の PDF（data: の前置きも受ける）。
    static func decodePDF(_ raw: String) throws -> Data {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") {
            text = String(text[text.index(after: comma)...])
        }
        if text.utf8.count > maxInlinePDFBytes / 3 * 4 + 1024 {
            throw SecretaryActionError("PDF が大きすぎます（data は8MBまで。大きい PDF は blob で渡してください）")
        }
        guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), !data.isEmpty else {
            throw SecretaryActionError("PDF の base64 が読めません")
        }
        if data.count > maxInlinePDFBytes {
            throw SecretaryActionError("PDF が大きすぎます（data は8MBまで。大きい PDF は blob で渡してください）")
        }
        try checkPDF(data)
        return data
    }

    /// PDF の頭（%PDF-）と大きさを確かめる。
    static func checkPDF(_ data: Data) throws {
        if data.count > maxPDFBytes { throw SecretaryActionError("PDF が大きすぎます（\(sizeText(maxPDFBytes))まで）") }
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else {
            throw SecretaryActionError("PDF ではないようです（%PDF- で始まっていません）")
        }
    }

    /// PDF のバイト列（blob なら家のサーバーから取ってくる）。
    @MainActor
    static func loadBytes(_ c: SecretaryActionContext, _ source: Source) async throws -> Data {
        switch source {
        case .inline(let data):
            return data
        case .blob(let key):
            guard let loader = c.resources.blobLoader else {
                throw SecretaryActionError("この端末からはサーバーのファイル置き場（blobs）を読めません。data（base64）で渡してください")
            }
            c.progress("サーバーから PDF を取ってきています")
            let found: Data?
            do {
                found = try await loader(key)
            } catch let e as SecretaryActionError {
                throw e
            } catch {
                throw SecretaryActionError("PDF「\(key)」をサーバーから取れませんでした: \(error.localizedDescription)")
            }
            guard let data = found, !data.isEmpty else {
                throw SecretaryActionError("PDF「\(key)」がサーバーのファイル置き場（blobs）に見つかりません")
            }
            try checkPDF(data)
            return data
        }
    }

    // MARK: PDF を読む（裏のスレッド）

    /// PDF を開いて、ページの大きさ・文字・見出しの候補・しおりを読む。UI に触らないので、どのスレッドからでも呼べる。
    /// `progress` は数十ページごとに（読んだページ数, 全ページ数）で呼ぶ。
    static func readPDF(_ data: Data, progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> SecretaryPDFInfo {
        guard let pdf = PDFDocument(data: data) else {
            throw SecretaryActionError("PDF を開けませんでした（壊れているかもしれません）")
        }
        if pdf.isLocked { throw SecretaryActionError("鍵のかかった PDF は取り込めません") }
        let count = pdf.pageCount
        guard count > 0 else { throw SecretaryActionError("PDF にページがありません（読めない PDF かもしれません）") }
        guard count <= maxPages else { throw SecretaryActionError("PDF のページが多すぎます（\(count) ページ。\(maxPages) ページまで）") }

        var sizes: [PDFPageSize] = []
        var texts: [String] = []
        var headings: [[String]] = []
        var budget = maxTextTotal
        for i in 0..<count {
            guard let page = pdf.page(at: i) else {
                // 読めないページは A4 の白紙の大きさにする（ページの数と位置はそろえる）。
                sizes.append(NotePageGeometry.pixelSize(of: PDFPageSize(width: 595, height: 842)))
                texts.append("")
                headings.append([])
                continue
            }
            let box = page.bounds(for: .cropBox)
            let quarter = ((page.rotation % 360) + 360) % 360
            let turned = quarter == 90 || quarter == 270
            let points = turned
                ? PDFPageSize(width: Double(box.height), height: Double(box.width))
                : PDFPageSize(width: Double(box.width), height: Double(box.height))
            sizes.append(NotePageGeometry.pixelSize(of: points))

            var text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > maxTextPerPage { text = String(text.prefix(maxTextPerPage)) }
            let cost = text.utf8.count
            if cost > budget { text = "" } else { budget -= cost }
            texts.append(text)
            headings.append(text.isEmpty ? [] : TocRules.top(TocRules.fromText(text)).map(\.text))
            if let progress, (i + 1) % 25 == 0 || i + 1 == count { progress(i + 1, count) }
        }

        var marks: [SecretaryPDFInfo.Mark] = []
        func walk(_ node: PDFOutline, level: Int) {
            for k in 0..<node.numberOfChildren {
                guard marks.count < maxOutline, let child = node.child(at: k) else { continue }
                let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, let target = child.destination?.page {
                    let index = pdf.index(for: target)
                    if index >= 0 && index < count {
                        marks.append(SecretaryPDFInfo.Mark(title: String(title.prefix(120)), level: level, page: index))
                    }
                }
                // 目次は章（1）と節（2）まで。
                if level < 2 { walk(child, level: level + 1) }
            }
        }
        if let root = pdf.outlineRoot { walk(root, level: 1) }
        return SecretaryPDFInfo(sizes: sizes, texts: texts, headings: headings, outline: marks)
    }

    /// 裏のスレッドで PDF を読む（途中の知らせつき）。
    @MainActor
    static func readInBackground(_ c: SecretaryActionContext, _ data: Data) async throws -> SecretaryPDFInfo {
        c.progress("PDF を読んでいます")
        let report: @Sendable (Int, Int) -> Void = { done, total in
            Task { @MainActor in c.progress("PDF を読んでいます", done: done, total: total) }
        }
        return try await Task.detached(priority: .userInitiated) {
            try SecretaryPDFTocActions.readPDF(data, progress: report)
        }.value
    }

    // MARK: ページ・目次・ファイル

    static func pageID(_ cmd: String, _ n: Int) -> String { "\(cmd)-p\(n)" }

    /// 命令 `prefix` が足したページの id（`<prefix>-p<番号>`）か。
    static func isAddedPage(_ id: String, prefix: String) -> Bool {
        let head = prefix + "-p"
        guard !prefix.isEmpty, id.hasPrefix(head) else { return false }
        let rest = id.dropFirst(head.count)
        return !rest.isEmpty && rest.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// 読んだ PDF から、ノートのページを作る（背景は PDF。文字の層は `txt`、見出しの候補は `hd`）。
    static func makePages(_ info: SecretaryPDFInfo, cmd: String) -> [StudyPage] {
        info.sizes.enumerated().map { i, size in
            let id = pageID(cmd, i + 1)
            var page = StudyPage(id: id, imageKey: PDFNotePageMapping.backgroundKey(pageID: id),
                                 imageWidth: size.width, imageHeight: size.height)
            let text = i < info.texts.count ? info.texts[i] : ""
            if !text.isEmpty { page.extra["txt"] = .string(text) }
            let heads = i < info.headings.count ? info.headings[i] : []
            if !heads.isEmpty { page.headings = heads }
            return page
        }
    }

    /// PDF のしおりを、目次の項目（`src: pdf`。作り直しでも残る）にする。
    static func tocEntries(_ info: SecretaryPDFInfo, pages: [StudyPage], cmd: String) -> [TocEntry] {
        info.outline.enumerated().compactMap { k, mark in
            guard pages.indices.contains(mark.page) else { return nil }
            return TocEntry(id: "\(cmd)-t\(k + 1)", title: mark.title, level: min(max(mark.level, 1), 2),
                            pageID: pages[mark.page].id, source: TocEntry.sourcePDF)
        }
    }

    /// ノートの PDF（背景）とページの対応表を書く。`append` で、前からある PDF の後ろにページをつなぐ
    /// （前のページの番号は変わらないので、開いている編集画面の背景もずれない）。UI に触らない。
    static func writePDF(_ data: Data, noteID: String, pageIDs: [String], directory: URL, append: Bool) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let pdfURL = DocumentStore.pdfFile(in: directory, noteID: noteID)
        let mapURL = DocumentStore.pageMapFile(in: directory, noteID: noteID)
        var map: [String: Int] = [:]
        var offset = 0
        if append && manager.fileExists(atPath: pdfURL.path) {
            guard let base = PDFDocument(url: pdfURL), let added = PDFDocument(data: data) else {
                throw SecretaryActionError("今のノートの PDF を開けなかったので、ページを足せませんでした")
            }
            offset = base.pageCount
            map = PDFPageMapFile.read(mapURL)
            for i in 0..<added.pageCount {
                guard let page = added.page(at: i) else { continue }
                base.insert((page.copy() as? PDFPage) ?? page, at: base.pageCount)
            }
            let temp = directory.appendingPathComponent("\(noteID).\(UUID().uuidString).tmp.pdf")
            guard base.write(to: temp) else {
                try? manager.removeItem(at: temp)
                throw SecretaryActionError("ノートの PDF の後ろに、ページをつなげられませんでした")
            }
            _ = try manager.replaceItemAt(pdfURL, withItemAt: temp)
        } else {
            try data.write(to: pdfURL, options: .atomic)
        }
        for (i, id) in pageIDs.enumerated() { map[id] = offset + i }
        try JSONEncoder().encode(map).write(to: mapURL, options: .atomic)
    }

    /// 裏のスレッドでファイルを書く。
    @MainActor
    static func writeFiles(_ c: SecretaryActionContext, _ data: Data, noteID: String, pageIDs: [String], append: Bool) async throws {
        guard let directory = c.resources.pdfDirectory else {
            throw SecretaryActionError("PDF の置き場所がありません（この端末では PDF を取り込めません）")
        }
        try await Task.detached(priority: .userInitiated) {
            try SecretaryPDFTocActions.writePDF(data, noteID: noteID, pageIDs: pageIDs, directory: directory, append: append)
        }.value
    }

    // MARK: 実行のしかた

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]
        pdfHandlers(&table)
        tocHandlers(&table)
        return table
    }

    // ================= PDF =================

    @MainActor
    private static func pdfHandlers(_ table: inout [String: SecretaryActionHandler]) {
        table["pdf_import"] = { c, a in
            let title = Sup.trimmed(a, "title") ?? ""
            if title.isEmpty { throw SecretaryActionError("題が空です") }
            let source = try pdfSource(a)
            if c.resources.pdfDirectory == nil {
                throw SecretaryActionError("PDF の置き場所がありません（この端末では PDF を取り込めません）")
            }
            let folder = Std.cleanFolder(a.secString("folder"))
            let subject = Sup.trimmed(a, "subject") ?? ""
            let id = c.newID()
            let cmd = c.cmdID
            var detail = "\(source.label)から、ノート「\(title)」を作ります"
            if !folder.isEmpty { detail += "（フォルダ「\(folder)」）" }
            if !subject.isEmpty { detail += "・教科「\(subject)」" }
            return SecretaryActionPlan(capture: [["t": "doc", "id": .string(id)]], detail: detail) {
                if c.repo.note(id: id) != nil {
                    return SecretaryActionOutcome("「\(title)」はすでに取り込んであります", data: ["id": .string(id)])
                }
                let data = try await loadBytes(c, source)
                let info = try await readInBackground(c, data)
                c.progress("ノートを作っています", done: info.sizes.count, total: info.sizes.count)
                let pages = makePages(info, cmd: cmd)
                let toc = tocEntries(info, pages: pages, cmd: cmd)
                try await writeFiles(c, data, noteID: id, pageIDs: pages.map(\.id), append: false)
                var doc = StudyDocument.blank(title: title, now: c.now, id: id)
                doc.pages = pages
                doc.group = folder
                doc.subject = subject
                if !toc.isEmpty { doc.toc = toc }
                try c.repo.save(doc)
                return SecretaryActionOutcome(
                    "PDF から「\(title)」（\(pages.count) ページ、目次 \(toc.count) 件）を作りました",
                    data: ["id": .string(id), "pages": .number(Double(pages.count)), "toc": .number(Double(toc.count)),
                           "folder": .string(folder)])
            }
        }

        table["pdf_append"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let source = try pdfSource(a)
            let at = a.secInt("at")
            if let at, at < 1 { throw SecretaryActionError("at は1以上にしてください") }
            if c.resources.pdfDirectory == nil {
                throw SecretaryActionError("PDF の置き場所がありません（この端末では PDF を取り込めません）")
            }
            let cmd = c.cmdID
            let place = at.map { "\(min($0, doc.pages.count + 1)) ページ目に" } ?? "最後に"
            let capture: [SecretaryObject] = [
                ["t": "pagesAdded", "note": .string(doc.id), "prefix": .string(cmd)],
                ["t": "toc", "note": .string(doc.id)],
            ]
            return SecretaryActionPlan(capture: capture,
                                       detail: "「\(doc.title)」の\(place)、\(source.label)のページを足します（今のページ・書き込みは触りません）") {
                let current = try c.doc(doc.id)
                if current.pages.contains(where: { isAddedPage($0.id, prefix: cmd) }) {
                    return SecretaryActionOutcome("「\(current.title)」にはすでに足してあります", data: ["note": .string(doc.id)])
                }
                let data = try await loadBytes(c, source)
                let info = try await readInBackground(c, data)
                if current.pages.count + info.sizes.count > maxPages {
                    throw SecretaryActionError("ページが多すぎます（足すと \(current.pages.count + info.sizes.count) ページ。\(maxPages) ページまで）")
                }
                c.progress("ノートにつないでいます", done: info.sizes.count, total: info.sizes.count)
                let pages = makePages(info, cmd: cmd)
                let toc = tocEntries(info, pages: pages, cmd: cmd)
                try await writeFiles(c, data, noteID: doc.id, pageIDs: pages.map(\.id), append: true)
                var index = 0
                try c.edit(doc.id) { d in
                    index = at.map { min(max($0 - 1, 0), d.pages.count) } ?? d.pages.count
                    d.pages.insert(contentsOf: pages, at: index)
                    if !toc.isEmpty { d.toc = d.toc + toc }
                }
                return SecretaryActionOutcome(
                    "「\(current.title)」の \(index + 1) ページ目から、PDF の \(pages.count) ページを足しました（開いている編集画面は、開き直すと背景が出ます）",
                    data: ["note": .string(doc.id), "added": .number(Double(pages.count)), "firstPage": .number(Double(index + 1)),
                           "pageIds": .array(pages.map { .string($0.id) }), "toc": .number(Double(toc.count))])
            }
        }
    }

    // ================= 目次 =================

    static func tocCapture(_ note: String) -> SecretaryObject { ["t": "toc", "note": .string(note)] }

    @MainActor
    private static func tocHandlers(_ table: inout [String: SecretaryActionHandler]) {
        table["toc_generate"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let regenerate = a.secBool("regenerate") ?? true
            if TocBuilder.inputs(of: doc).isEmpty {
                throw SecretaryActionError("文字のあるページがありません（ノートを開いて、ページの文字の読み取りが済んでから）")
            }
            let detail = regenerate
                ? "「\(doc.title)」の目次を、ページの見出しから作り直します（本人が直した章・PDF のしおりは残ります）"
                : "「\(doc.title)」の、まだ目次に入っていないページの見出しを足します"
            return SecretaryActionPlan(capture: [tocCapture(doc.id)], detail: detail) {
                var result = TocResult(entries: [])
                try c.edit(doc.id) { d in
                    result = TocBuilder.buildWithRules(&d, regenerate: regenerate, now: c.now)
                }
                return SecretaryActionOutcome(
                    "目次を作りました（\(result.entries.count) 項目、見出しだけで作りました）",
                    data: ["count": .number(Double(result.entries.count)), "usedAi": .bool(false),
                           "analyzedPages": .number(Double(result.analyzedPages))])
            }
        }

        table["toc_add"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let (index, page) = try Std.resolvePage(doc, a["page"])
            let title = Sup.trimmed(a, "title") ?? ""
            if title.isEmpty { throw SecretaryActionError("題が空です") }
            let level: Int
            if let raw = a.secInt("level") {
                guard raw == 1 || raw == 2 else { throw SecretaryActionError("level は 1（章）か 2（節）にしてください") }
                level = raw
            } else {
                level = doc.currentToc(pageIndex: index)?.level ?? 1
            }
            let id = c.newID()
            let pageID = page.id
            return SecretaryActionPlan(capture: [tocCapture(doc.id)],
                                       detail: "「\(doc.title)」の \(index + 1) ページ目から、\(level == 1 ? "章" : "節")「\(title)」を始めます") {
                try c.edit(doc.id) { d in
                    guard d.pages.contains(where: { $0.id == pageID }) else {
                        throw SecretaryActionError("ページが見つかりません: \(pageID)")
                    }
                    var list = d.toc
                    if list.contains(where: { $0.id == id }) { return }
                    list.append(TocEntry(id: id, title: title, level: level, pageID: pageID, source: TocEntry.sourceUser))
                    d.toc = list
                }
                return SecretaryActionOutcome("目次に「\(title)」を足しました", data: ["id": .string(id), "page": .number(Double(index + 1))])
            }
        }

        table["toc_delete"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let id = a.secString("id") ?? ""
            guard let entry = doc.toc.first(where: { $0.id == id }) else { throw SecretaryActionError("目次の項目が見つかりません: \(id)") }
            return SecretaryActionPlan(capture: [tocCapture(doc.id)], detail: "「\(doc.title)」の目次から「\(entry.title)」を外します（戻せます）") {
                try c.edit(doc.id) { d in d.removeToc(id: id) }
                return SecretaryActionOutcome("目次から「\(entry.title)」を外しました")
            }
        }

        table["toc_merge"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let id = a.secString("id") ?? ""
            let sorted = TocNav.sorted(doc.toc, pages: doc.pages)
            guard let at = sorted.firstIndex(where: { $0.id == id }) else { throw SecretaryActionError("目次の項目が見つかりません: \(id)") }
            guard at + 1 < sorted.count else { throw SecretaryActionError("「\(sorted[at].title)」の下に、まとめる章がありません") }
            let title = sorted[at].title
            return SecretaryActionPlan(capture: [tocCapture(doc.id)], detail: "目次の「\(title)」と、すぐ下の章をまとめます（下の章を外します。戻せます）") {
                var removed: TocEntry?
                try c.edit(doc.id) { d in removed = d.mergeTocWithNext(id: id)?.entry }
                guard let removed else { throw SecretaryActionError("「\(title)」の下に、まとめる章がありません") }
                return SecretaryActionOutcome("「\(title)」に「\(removed.title)」をまとめました", data: ["removed": .string(removed.id)])
            }
        }
    }
}
