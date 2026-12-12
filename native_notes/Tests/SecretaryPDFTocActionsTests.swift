import CoreGraphics
import PDFKit
import UIKit
import XCTest
@testable import PrintNoteNotes

/// 秘書の PDF の命令（pdf_import・pdf_append）・目次の命令（toc_generate・toc_add・toc_delete・toc_merge）と、
/// 長い命令の途中の知らせの確かめ。ノートはメモリだけ、PDF は一時フォルダ、通り道もにせもの（通信はしない）。
@MainActor
final class SecretaryPDFTocActionsTests: XCTestCase {
    /// 2026-12-12 12:00:00（日本時間）。
    private let now = Date(timeIntervalSince1970: 1_797_044_400)
    private var pdfDir: URL!

    override func setUp() async throws {
        pdfDir = FileManager.default.temporaryDirectory.appendingPathComponent("secretary-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: pdfDir)
        SecretaryResources.override = nil
    }

    // MARK: - 用意

    private struct Env {
        var repo: InMemorySecretaryRepository
        var center: SecretaryActionCenter
        var transport: InMemorySecretaryTransport
        var resources: SecretaryResources
    }

    private func makeEnv() -> Env {
        var doc = StudyDocument.blank(title: "数学", now: now.addingTimeInterval(-3600), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1")]
        doc.pages[0].textNotes = [TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                                           text: "第1章 二次関数", color: TextNote.defaultColor, fontSize: 34.72)]
        let empty = StudyDocument.blank(title: "白紙", now: now.addingTimeInterval(-7200), id: "n3")
        let repo = InMemorySecretaryRepository([doc, empty])
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let fixed = now
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: .standard(), clock: { fixed })
        center.claimSettle = 0
        let resources = SecretaryResources(pdfDirectory: pdfDir)
        center.resources = resources
        return Env(repo: repo, center: center, transport: transport, resources: resources)
    }

    /// 命令を受け取らせ、データを変える命令なら確認まで進める。結果を返す。
    @discardableResult
    private func run(_ env: Env, _ action: String, _ args: SecretaryObject, id: String) async -> SecretaryObject? {
        let cmd: SecretaryJSON = .object(["action": .string(action), "args": .object(args),
                                          "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(-5)))])
        env.transport.put(SecretaryActionCenter.cmdPrefix + id, cmd)
        await env.center.scanPending()
        if env.center.pending.contains(where: { $0.id == id }) {
            _ = await env.center.confirm(id)
        }
        return env.transport.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    /// 下ごしらえだけをして、断られた理由を返す。
    private func planError(_ env: Env, _ action: String, _ args: SecretaryObject) async -> String? {
        let registry = SecretaryActionRegistry.standard()
        guard let def = registry.definition(action), let handler = registry.handlers[action] else { return "no action" }
        do {
            try def.validate(args)
            let c = SecretaryActionContext(repo: env.repo, cmdID: "ctx", now: now, center: env.center, resources: env.resources)
            _ = try await handler(c, args)
            return nil
        } catch let e as SecretaryActionError {
            return e.message
        } catch {
            return "\(error)"
        }
    }

    /// A4 の PDF（ページごとに1行の文字）。`outline` があれば、そのページへのしおりを1つ付ける。
    private func makePDF(_ lines: [String], outline: (title: String, page: Int)? = nil) throws -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let data = renderer.pdfData { context in
            for line in lines {
                context.beginPage()
                (line as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        guard let outline else { return data }
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let root = PDFOutline()
        let child = PDFOutline()
        child.label = outline.title
        child.destination = PDFDestination(page: try XCTUnwrap(pdf.page(at: outline.page)), at: .zero)
        root.insertChild(child, at: 0)
        pdf.outlineRoot = root
        return try XCTUnwrap(pdf.dataRepresentation())
    }

    private func pageMap(_ noteID: String) -> [String: Int] {
        PDFPageMapFile.read(DocumentStore.pageMapFile(in: pdfDir, noteID: noteID))
    }

    // MARK: - 一覧

    func testRegistryListsPDFAndTocActionsWithFlags() {
        let registry = SecretaryActionRegistry.standard()
        for name in ["pdf_import", "pdf_append", "toc_generate", "toc_add", "toc_delete", "toc_merge"] {
            let def = registry.definition(name)
            XCTAssertNotNil(def, name)
            XCTAssertNotNil(registry.handlers[name], name)
            XCTAssertEqual(def?.readOnly, false, name)
        }
        let destructive = Set(registry.definitions.filter(\.destructive).map(\.name))
        XCTAssertTrue(destructive.isSuperset(of: ["toc_generate", "toc_delete", "toc_merge"]))
        XCTAssertTrue(destructive.isDisjoint(with: ["pdf_import", "pdf_append", "toc_add"]))
        let names = registry.definitions.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "命令の名前が重なっている")
    }

    // MARK: - PDF

    func testPDFImportMakesANoteWithThePDFAsBackgroundAndUndoTrashesIt() async throws {
        let env = makeEnv()
        let pdf = try makePDF(["Chapter 1 Cells", "Chapter 2 Genes"], outline: ("Genes", 1))
        let imported = await run(env, "pdf_import", [
            "data": .string(pdf.base64EncodedString()), "title": "生物", "folder": "理科/生物", "subject": "生物",
        ], id: "imp")
        let res = try XCTUnwrap(imported)
        XCTAssertEqual(res["state"], "done", "\(res)")
        XCTAssertEqual(res["data"]?["id"], "imp-1")
        XCTAssertEqual(res["inverse"], SecretaryActionCenter.inverse("imp"))

        let doc = try XCTUnwrap(env.repo.note(id: "imp-1"))
        XCTAssertEqual(doc.title, "生物")
        XCTAssertEqual(doc.group, "理科/生物")
        XCTAssertEqual(doc.subject, "生物")
        XCTAssertEqual(doc.pages.map(\.id), ["imp-p1", "imp-p2"])
        XCTAssertEqual(doc.pages[0].imageKey, PDFNotePageMapping.backgroundKey(pageID: "imp-p1"))
        XCTAssertEqual(doc.pages[0].imageWidth, 595 * NotePageGeometry.pixelsPerPoint, accuracy: 0.5)
        XCTAssertEqual(doc.pages[0].imageHeight, 842 * NotePageGeometry.pixelsPerPoint, accuracy: 0.5)
        XCTAssertTrue(doc.pages[0].extractedText?.contains("Chapter 1") == true, "\(String(describing: doc.pages[0].extractedText))")
        XCTAssertEqual(doc.pages[0].headings?.first, "Chapter 1 Cells")
        // しおりは目次（src: pdf）に。
        XCTAssertEqual(doc.toc.map(\.title), ["Genes"])
        XCTAssertEqual(doc.toc.first?.pageID, "imp-p2")
        XCTAssertEqual(doc.toc.first?.source, TocEntry.sourcePDF)
        // 背景の PDF と対応表。
        XCTAssertTrue(FileManager.default.fileExists(atPath: DocumentStore.pdfFile(in: pdfDir, noteID: "imp-1").path))
        XCTAssertEqual(pageMap("imp-1"), ["imp-p1": 0, "imp-p2": 1])
        XCTAssertTrue(env.center.running.isEmpty)

        // 戻すと、作ったノートはゴミ箱へ（消さない）。
        _ = await env.center.undo("imp")
        XCTAssertNotNil(env.repo.note(id: "imp-1")?.secretaryTrashedAt)
    }

    func testPDFAppendJoinsPagesAfterTheNotesPDFAndUndoRemovesOnlyThem() async throws {
        let env = makeEnv()
        let first = try makePDF(["A", "B"]).base64EncodedString()
        await run(env, "pdf_import", ["data": .string(first), "title": "教科書"], id: "imp")
        let appendix = try makePDF(["C"], outline: ("Appendix", 0)).base64EncodedString()
        let appended = await run(env, "pdf_append", ["note": "imp-1", "data": .string(appendix), "at": 2], id: "app")
        let res = try XCTUnwrap(appended)
        XCTAssertEqual(res["state"], "done", "\(res)")
        XCTAssertEqual(res["data"]?["firstPage"], 2)
        XCTAssertEqual(env.repo.note(id: "imp-1")?.pages.map(\.id), ["imp-p1", "app-p1", "imp-p2"])
        XCTAssertEqual(env.repo.note(id: "imp-1")?.toc.map(\.title), ["Appendix"])
        // 前の PDF の後ろにつないだので、前のページの番号は変わらない。
        XCTAssertEqual(pageMap("imp-1"), ["imp-p1": 0, "imp-p2": 1, "app-p1": 2])
        XCTAssertEqual(PDFDocument(url: DocumentStore.pdfFile(in: pdfDir, noteID: "imp-1"))?.pageCount, 3)

        // 同じ命令をもう一度受けても、2回は足さない。
        let again = SecretaryActionContext(repo: env.repo, cmdID: "app", now: now, center: nil, resources: env.resources)
        let same = try makePDF(["C"]).base64EncodedString()
        let handler = try XCTUnwrap(SecretaryActionRegistry.standard().handlers["pdf_append"])
        let plan = try await handler(again, ["note": "imp-1", "data": .string(same)])
        let outcome = try await plan.run()
        XCTAssertTrue(outcome.summary.contains("すでに"), outcome.summary)

        // 戻すと、足したページと目次だけが外れる。
        _ = await env.center.undo("app")
        XCTAssertEqual(env.repo.note(id: "imp-1")?.pages.map(\.id), ["imp-p1", "imp-p2"])
        XCTAssertEqual(env.repo.note(id: "imp-1")?.toc.isEmpty, true)
        // 戻したことを戻すと、元の位置に入れ直す。
        let redo = try XCTUnwrap(env.center.history.first?.id)
        _ = await env.center.undo(redo)
        XCTAssertEqual(env.repo.note(id: "imp-1")?.pages.map(\.id), ["imp-p1", "app-p1", "imp-p2"])
    }

    func testPDFAppendToANoteWithoutPDFStartsItsPDF() async throws {
        let env = makeEnv()
        let x = try makePDF(["X"]).base64EncodedString()
        let appended = await run(env, "pdf_append", ["note": "n1", "data": .string(x)], id: "ap")
        let res = try XCTUnwrap(appended)
        XCTAssertEqual(res["state"], "done", "\(res)")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages.map(\.id), ["p0", "p1", "ap-p1"])
        XCTAssertEqual(pageMap("n1"), ["ap-p1": 0])
    }

    func testPDFFromTheServerBlobUsesTheLoader() async throws {
        let env = makeEnv()
        // 読む口が無い端末では、実行の時に理由つきで断る。
        let failedResult = await run(env, "pdf_import", ["blob": "secretary/a.pdf", "title": "A"], id: "b1")
        let failed = try XCTUnwrap(failedResult)
        XCTAssertEqual(failed["state"], "failed")
        XCTAssertTrue(failed["summary"]?.string?.contains("blobs") == true, "\(failed)")
        XCTAssertTrue(env.center.running.isEmpty)

        let pdf = try makePDF(["Unit 1 Hello"])
        var asked: [String] = []
        env.resources.blobLoader = { key in
            asked.append(key)
            return key == "secretary/a.pdf" ? pdf : nil
        }
        let okResult = await run(env, "pdf_import", ["blob": "secretary/a.pdf", "title": "A"], id: "b2")
        let ok = try XCTUnwrap(okResult)
        XCTAssertEqual(ok["state"], "done", "\(ok)")
        XCTAssertEqual(env.repo.note(id: "b2-1")?.pages.count, 1)
        XCTAssertEqual(asked, ["secretary/a.pdf"])

        let missingResult = await run(env, "pdf_import", ["blob": "secretary/none.pdf", "title": "B"], id: "b3")
        let missing = try XCTUnwrap(missingResult)
        XCTAssertEqual(missing["state"], "failed")
        XCTAssertNil(env.repo.note(id: "b3-1"))
    }

    func testPDFArgumentsAreChecked() async throws {
        let env = makeEnv()
        let pdf = try makePDF(["A"]).base64EncodedString()
        let need = await planError(env, "pdf_import", ["title": "A"])
        XCTAssertTrue(need?.contains("blob") == true, need ?? "")
        let both = await planError(env, "pdf_import", ["title": "A", "blob": "k", "data": .string(pdf)])
        XCTAssertTrue(both?.contains("どちらか1つ") == true, both ?? "")
        let notPDF = await planError(env, "pdf_import", ["title": "A", "data": .string(Data("hello".utf8).base64EncodedString())])
        XCTAssertTrue(notPDF?.contains("PDF ではない") == true, notPDF ?? "")
        let at = await planError(env, "pdf_append", ["note": "n1", "data": .string(pdf), "at": 0])
        XCTAssertNotNil(at)
        let prefixed = await planError(env, "pdf_import", ["title": "A", "data": .string("data:application/pdf;base64," + pdf)])
        XCTAssertNil(prefixed)
        // PDF を置く場所が無い端末では断る。
        env.resources.pdfDirectory = nil
        let noDir = await planError(env, "pdf_import", ["title": "A", "data": .string(pdf)])
        XCTAssertTrue(noDir?.contains("置き場所") == true, noDir ?? "")
    }

    func testReadPDFReadsSizesTextAndOutline() throws {
        let info = try SecretaryPDFTocActions.readPDF(try makePDF(["Lesson 3 Verbs", "plain"], outline: ("Verbs", 0)))
        XCTAssertEqual(info.sizes.count, 2)
        XCTAssertEqual(info.texts.count, 2)
        XCTAssertEqual(info.headings[0], ["Lesson 3 Verbs"])
        XCTAssertEqual(info.headings[1], [])
        XCTAssertEqual(info.outline, [SecretaryPDFInfo.Mark(title: "Verbs", level: 1, page: 0)])
        XCTAssertThrowsError(try SecretaryPDFTocActions.readPDF(Data("%PDF-1.4 broken".utf8)))
    }

    func testAddedPageIDs() {
        XCTAssertTrue(SecretaryPDFTocActions.isAddedPage("cmd-p12", prefix: "cmd"))
        XCTAssertFalse(SecretaryPDFTocActions.isAddedPage("cmd-p", prefix: "cmd"))
        XCTAssertFalse(SecretaryPDFTocActions.isAddedPage("cmd-px", prefix: "cmd"))
        XCTAssertFalse(SecretaryPDFTocActions.isAddedPage("cmd-s1-p1", prefix: "cmd"))
        XCTAssertFalse(SecretaryPDFTocActions.isAddedPage("p1", prefix: ""))
    }

    // MARK: - 目次

    private func setTOC(_ env: Env) throws {
        var doc = try XCTUnwrap(env.repo.note(id: "n1"))
        doc.toc = [
            TocEntry(id: "c1", title: "はじめ", level: 1, pageID: "p0", source: TocEntry.sourceAI),
            TocEntry(id: "c2", title: "つづき", level: 1, pageID: "p1", source: TocEntry.sourceAI),
        ]
        try env.repo.save(doc)
    }

    func testTocMergeDeleteAndAddCanBeUndone() async throws {
        let env = makeEnv()
        try setTOC(env)

        let mergedResult = await run(env, "toc_merge", ["note": "n1", "id": "c1"], id: "tm")
        let merged = try XCTUnwrap(mergedResult)
        XCTAssertEqual(merged["state"], "done", "\(merged)")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.map(\.id), ["c1"])
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.first?.source, TocEntry.sourceUser)
        _ = await env.center.undo("tm")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.map(\.id), ["c1", "c2"])

        await run(env, "toc_delete", ["note": "n1", "id": "c2"], id: "td")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.map(\.id), ["c1"])
        XCTAssertEqual(env.repo.note(id: "n1")?.tocDismissed, ["c2"])
        _ = await env.center.undo("td")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.map(\.id), ["c1", "c2"])
        XCTAssertEqual(env.repo.note(id: "n1")?.tocDismissed, [])

        let addedResult = await run(env, "toc_add", ["note": "n1", "page": 2, "title": "練習", "level": 2], id: "ta")
        let added = try XCTUnwrap(addedResult)
        XCTAssertEqual(added["data"]?["id"], "ta-1")
        let entry = try XCTUnwrap(env.repo.note(id: "n1")?.toc.first { $0.id == "ta-1" })
        XCTAssertEqual(entry.pageID, "p1")
        XCTAssertEqual(entry.level, 2)
        XCTAssertEqual(entry.source, TocEntry.sourceUser)
        _ = await env.center.undo("ta")
        XCTAssertNil(env.repo.note(id: "n1")?.toc.first { $0.id == "ta-1" })

        // 一番下の章は、まとめる相手がいない。
        let last = await planError(env, "toc_merge", ["note": "n1", "id": "c2"])
        XCTAssertNotNil(last)
        let badLevel = await planError(env, "toc_add", ["note": "n1", "page": 1, "title": "x", "level": 3])
        XCTAssertNotNil(badLevel)
    }

    func testTocGenerateUsesHeadingsAndCanBeUndone() async throws {
        let env = makeEnv()
        try setTOC(env)
        let generated = await run(env, "toc_generate", ["note": "n1"], id: "tg")
        let res = try XCTUnwrap(generated)
        XCTAssertEqual(res["state"], "done", "\(res)")
        XCTAssertEqual(res["data"]?["usedAi"], .bool(false))
        let doc = try XCTUnwrap(env.repo.note(id: "n1"))
        XCTAssertTrue(doc.toc.contains { $0.title == "第1章 二次関数" }, "\(doc.toc)")
        // 作り直しで、AI の古い章は入れ替わる。
        XCTAssertFalse(doc.toc.contains { $0.id == "c1" })
        XCTAssertNotNil(doc.tocMeta)
        _ = await env.center.undo("tg")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.map(\.id), ["c1", "c2"])
        XCTAssertNil(env.repo.note(id: "n1")?.tocMeta)

        let noText = await planError(env, "toc_generate", ["note": "n3"])
        XCTAssertTrue(noText?.contains("文字のあるページ") == true, noText ?? "")
    }

    // MARK: - 確認のカード・途中の知らせ

    func testDestructiveFlagReachesTheConfirmCard() async throws {
        let env = makeEnv()
        try setTOC(env)
        let cmd: SecretaryJSON = .object(["action": "toc_delete", "args": ["note": "n1", "id": "c1"],
                                          "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(-5)))])
        env.transport.put(SecretaryActionCenter.cmdPrefix + "card", cmd)
        await env.center.scanPending()
        let card = try XCTUnwrap(env.center.pending.first { $0.id == "card" })
        XCTAssertTrue(card.destructive)
        XCTAssertTrue(SecretaryActionCardView.isDestructive(card))
    }

    func testProgressNoticeIsShownAndWrittenWhileRunning() async throws {
        let env = makeEnv()
        let center = env.center
        center.reportProgress("nobody", message: "無視される")
        XCTAssertTrue(center.running.isEmpty)

        center.beginProgress("job", title: "PDF からノートを作る")
        center.reportProgress("job", message: "PDF を読んでいます", done: 25, total: 300)
        XCTAssertEqual(center.running.first?.label, "PDF を読んでいます（25/300）")
        let key = SecretaryActionCenter.resPrefix + "job"
        for _ in 0..<50 where env.transport.value(key) == nil { await Task.yield() }
        XCTAssertEqual(env.transport.value(key)?["state"], "running")
        XCTAssertEqual(env.transport.value(key)?["progress"]?["done"], 25)
        XCTAssertEqual(env.transport.value(key)?["progress"]?["message"], "PDF を読んでいます")

        await center.endProgress("job")
        XCTAssertTrue(center.running.isEmpty)
        // 終わったあとの知らせは書かない。
        center.reportProgress("job", message: "遅れて届いた", done: 300, total: 300)
        XCTAssertEqual(env.transport.value(key)?["progress"]?["done"], 25)
    }

    func testBatchReportsEachStepAsProgress() async throws {
        let env = makeEnv()
        let context = SecretaryActionContext(repo: env.repo, cmdID: "bt", now: now, center: nil, resources: env.resources)
        var notices: [String] = []
        context.onProgress = { message, _, _ in notices.append(message) }
        let batch = try XCTUnwrap(SecretaryActionRegistry.standard().handlers["batch"])
        let plan = try await batch(context, [
            "steps": .array([
                ["action": "notes_list", "args": [:]],
                ["action": "toc_read", "args": ["note": "n1"]],
            ]),
        ])
        _ = try await plan.run()
        XCTAssertEqual(notices.count, 2)
        XCTAssertTrue(notices[0].hasPrefix("手順 1/2"), notices[0])
    }
}
