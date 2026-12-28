import CoreShims
import Foundation
import XCTest
@testable import PrintNoteNotes

/// 家のサーバーの係と、iPad（アプリの同期そのもの）が、同じノートを触る時の試験。中身はすべて作り物。
@MainActor
final class NoteWorkerTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/tmp")
    private var server = FakeServer()
    private var clock = Clock()
    private var serial = 0

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("worker-tests-\(UUID().uuidString)")
        server = FakeServer()
        clock = Clock()
        serial = 0
        ServerHelper.shared = nil
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func makeWorker() throws -> NoteWorker {
        let clock = self.clock
        return try NoteWorker(api: server, settings: .init(directory: folder.appendingPathComponent("worker"), now: { clock.date }))
    }

    private var openScreens = false

    private func makeTablet(_ name: String = "ipad") -> Tablet {
        Tablet(server, folder: folder.appendingPathComponent(name), name: name, clock: clock, hasOpenScreen: openScreens)
    }

    /// iPad がノートを1冊持っていて、同期も済んでいる所から始める。
    private func start(_ pages: [StudyPage]) async throws -> (Tablet, NoteWorker) {
        let tablet = makeTablet()
        var doc = StudyDocument.blank(title: "見本", now: clock.date, id: "n1")
        doc.pages = pages
        _ = tablet.local.updateDocument("n1") { _ in try? ServerNoteRepository.json(doc) }
        await tablet.engine.schedulePush("n1")
        await tablet.sync()
        await setLocks("ipad", [])
        let worker = try makeWorker()
        let ok = await worker.refresh()
        XCTAssertTrue(ok)
        clock.advance(1)
        return (tablet, worker)
    }

    @discardableResult
    private func run(_ worker: NoteWorker, _ action: String, _ args: SecretaryObject, id: String? = nil,
                     file: StaticString = #filePath, line: UInt = #line) async -> NoteWorker.Answer {
        serial += 1
        clock.advance(0.5)
        let answer = await worker.run(id: id ?? "c\(serial)", action: action, args: args)
        return answer
    }

    private func refused(_ worker: NoteWorker, _ action: String, _ args: SecretaryObject, file: StaticString = #filePath, line: UInt = #line) async {
        let a = await run(worker, action, args)
        XCTAssertFalse(a.handled, "端末に任せるはず: \(a.result)", file: file, line: line)
    }

    private func ok(_ a: NoteWorker.Answer, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(a.handled, "端末へ回された: \(a.reason)", file: file, line: line)
        XCTAssertEqual(a.result["state"]?.string, "done", "\(a.result)", file: file, line: line)
    }

    /// 全員が落ち着くまで同期し、3つ（iPad・係・サーバー）の中身が同じことを確かめる。
    private func settle(_ tablets: [Tablet], _ worker: NoteWorker, file: StaticString = #filePath, line: UInt = #line) async -> StudyDocument? {
        for _ in 0..<4 {
            for t in tablets { await t.sync() }
            await worker.refresh()
        }
        let expected = worker.local.document("n1").map(Self.content)
        for t in tablets { XCTAssertEqual(t.local.document("n1").map(Self.content), expected, "端末と係の中身が違う", file: file, line: line) }
        let rows = await server.all("pages")
        for page in SyncJSON.maps(worker.local.document("n1")?["pages"]) {
            let row = rows.first { $0["page_id"] == page["id"] }
            var data = SyncJSON.object(row?["data"]) ?? [:]
            data["crdt"] = nil
            XCTAssertEqual(jsonFingerprint(data), jsonFingerprint(page), "サーバーの行と係の中身が違う", file: file, line: line)
        }
        return tablets.first?.document("n1")
    }

    private static func content(_ json: JSONObject) -> String {
        var j = json
        j["updated"] = nil
        return jsonFingerprint(j)
    }

    // MARK: iPad が閉じている

    func testReadsAndEditsWhileTheTabletIsClosed() async throws {
        let (tablet, worker) = try await start([page("p1", [stroke("s1"), stroke("s2")]), page("p2")])
        let read = await run(worker, "page_read", ["note": "n1", "page": 1])
        ok(read)
        let added = await run(worker, "text_add", ["note": "n1", "page": 1, "text": "光合成"])
        ok(added)
        XCTAssertEqual(added.result["synced"], true)

        // iPad を開く。
        await tablet.sync()
        let doc = try XCTUnwrap(tablet.document("n1"))
        XCTAssertEqual(doc.pages[0].textNotes.map(\.text), ["光合成"])
        XCTAssertEqual(doc.pages[0].strokes.map(\.id), ["s1", "s2"])
        let result = await server.kv("secretary:appres:c2")
        XCTAssertEqual(SyncJSON.string(result?["state"]), "done")
    }

    func testReadingWritesNothingToNotes() async throws {
        let (_, worker) = try await start([page("p1", [stroke("s1")])])
        await server.clearWrites()
        for (name, args) in [("notes_list", [:]), ("note_read", ["note": "n1"]), ("notes_search", ["query": "見本"]),
                             ("note_export_text", ["note": "n1"]), ("vocab_list", [:]), ("toc_read", ["note": "n1"])] as [(String, SecretaryObject)] {
            let a = await run(worker, name, args)
            ok(a)
        }
        let writes = await server.writes
        XCTAssertEqual(writes, [])
    }

    func testOnlyTheTouchedPageIsWritten() async throws {
        let (_, worker) = try await start((1...6).map { page("p\($0)", [stroke("s\($0)")]) })
        await server.clearWrites()
        ok(await run(worker, "sticker_add", ["note": "n1", "page": 4, "label": "答え"]))
        let writes = await server.writes.map { String($0.split(separator: ":").last ?? "") }
        XCTAssertEqual(writes, ["p4"])
    }

    /// 係の版が古くて知らない項目・丸めると変わる数があっても、触っていない所はそのまま。
    func testUnknownFieldsAndOddNumbersAreKept() async throws {
        let (_, worker) = try await start([page("p1", [stroke("s1")])])
        let id = HomeSyncRecordID.page("p1")
        let found = await server.row("pages", id)
        var row = try XCTUnwrap(found)
        var data = try XCTUnwrap(SyncJSON.object(row["data"]))
        var strokes = SyncJSON.maps(data["strokes"])
        strokes[0]["pts"] = .array([10.123456, 11.987654, 12.5, 13.25].map { .number($0) })
        strokes[0]["future"] = .object(["glow": .number(0.123456)])
        strokes[0]["v"] = .string("1798000000500-0000-ipad")
        data["strokes"] = SyncJSON.list(strokes)
        data["futurePage"] = .string("新しい欄")
        data["v"] = .string("1798000000500-0000-ipad")
        row["data"] = .object(data)
        await server.put("pages", id, row)

        ok(await run(worker, "text_add", ["note": "n1", "page": 1, "text": "メモ"]))
        ok(await run(worker, "page_set_template", ["note": "n1", "page": 1, "paper": "blank"]))
        let after = await server.row("pages", id)
        let now = try XCTUnwrap(SyncJSON.object(after?["data"]))
        XCTAssertEqual(SyncJSON.maps(now["strokes"]).first, strokes[0], "触っていない線の中身か版が変わった")
        XCTAssertEqual(now["futurePage"], .string("新しい欄"))
        XCTAssertEqual(SyncJSON.maps(now["textNotes"]).count, 1)
    }

    // MARK: つながっていない iPad の書き込みと合わさる

    func testOfflineHandwritingSurvivesEveryKindOfEdit() async throws {
        let (tablet, worker) = try await start([page("p1", [stroke("s1"), stroke("s2")]), page("p2", [stroke("s3")]), page("p3")])
        // iPad は圏外で書き続けている。
        await tablet.write("n1") { d in
            d.pages[0].strokes.append(stroke("mine1", 100))
            d.pages[1].strokes.append(stroke("mine2", 200))
            d.pages[0].strokes.removeAll { $0.id == "s2" } // 本人が消した
        }
        // その間に、サーバーで編集。
        ok(await run(worker, "text_add", ["note": "n1", "page": "p1", "text": "解説"]))
        ok(await run(worker, "ink_delete", ["note": "n1", "page": "p1", "ids": ["s1"]]))
        ok(await run(worker, "page_clear_ink", ["note": "n1", "page": "p2"]))
        ok(await run(worker, "page_move", ["note": "n1", "page": "p3", "to": 1]))
        ok(await run(worker, "page_add", ["note": "n1", "at": 2]))
        ok(await run(worker, "note_rename", ["note": "n1", "title": "新しい題"]))
        ok(await run(worker, "batch", ["steps": [["action": "sticker_add", "args": ["note": "n1", "page": "p2"]],
                                                 ["action": "outline_add", "args": ["note": "n1", "page": "p2", "title": "章"]]]]))
        clock.advance(60)

        let settled = await settle([tablet], worker)
        let doc = try XCTUnwrap(settled)
        let p1 = try XCTUnwrap(doc.pages.first { $0.id == "p1" }), p2 = try XCTUnwrap(doc.pages.first { $0.id == "p2" })
        XCTAssertEqual(p1.strokes.map(\.id), ["mine1"], "本人の線が残り、本人が消した線・Duetが消した線は戻らない")
        XCTAssertEqual(p2.strokes.map(\.id), ["mine2"], "ページの線をまとめて消しても、見えていなかった本人の線は残る")
        XCTAssertEqual(p1.textNotes.map(\.text), ["解説"])
        XCTAssertEqual(p2.stickers.count, 1)
        XCTAssertEqual(doc.title, "新しい題")
        XCTAssertEqual(doc.pages.count, 4)
        XCTAssertEqual(doc.pages.first?.id, "p3")
    }

    /// 係が送る途中（サーバーのページを読んだ後、書く前）に、iPad が同じページを送った。
    func testTabletWritesBetweenTheWorkersReadAndWrite() async throws {
        let (tablet, worker) = try await start([page("p1", [stroke("s1")])])
        await tablet.write("n1") { $0.pages[0].strokes.append(stroke("mine", 50)) }
        let device = worker.device
        await server.beforeNextWrite(to: "pages", by: device) { await tablet.engine.flushPushes() }
        ok(await run(worker, "text_add", ["note": "n1", "page": 1, "text": "同時"]))
        let settled = await settle([tablet], worker)
        let doc = try XCTUnwrap(settled)
        XCTAssertEqual(doc.pages[0].strokes.map(\.id), ["s1", "mine"])
        XCTAssertEqual(doc.pages[0].textNotes.map(\.text), ["同時"])
    }

    /// Duet が本人の線を消し、iPad がそれを受け取った後に Duet が戻した。iPad は戻したことを知らずに書き続ける。
    func testStrokesDuetBroughtBackSurviveWritingOnTheTablet() async throws {
        openScreens = true
        let (tablet, worker) = try await start([page("p1", [stroke("s1"), stroke("s2")])])
        await tablet.write("n1") { $0.pages[0].strokes.append(stroke("mine1", 50)) }
        await tablet.sync()
        await tablet.reload("n1")
        let erased = await run(worker, "ink_delete", ["note": "n1", "page": 1, "ids": ["s1", "mine1"]])
        ok(erased)
        await tablet.sync()
        await tablet.reload("n1")
        let token = try XCTUnwrap(erased.result["inverse"]?["args"]?["token"])
        ok(await run(worker, "restore_snapshot", ["token": token]))
        clock.advance(5)
        await tablet.write("n1") { $0.pages[0].strokes.append(stroke("mine2", 70)) }
        let settled = await settle([tablet], worker)
        XCTAssertEqual(Set(settled?.pages[0].strokes.map(\.id) ?? []), ["s1", "s2", "mine1", "mine2"])
    }

    /// 逆: iPad が送る途中に、係が同じページを書いた。
    func testWorkerWritesBetweenTheTabletsReadAndWrite() async throws {
        let (tablet, worker) = try await start([page("p1", [stroke("s1")])])
        await tablet.write("n1") { $0.pages[0].strokes.append(stroke("mine", 50)) }
        await server.beforeNextWrite(to: "pages", by: "ipad") { @MainActor in
            _ = await worker.run(id: "race", action: "text_add", args: ["note": "n1", "page": 1, "text": "同時"])
        }
        await tablet.engine.flushPushes()
        // iPad を閉じたままでも、係の次の受信で直る。
        await worker.refresh()
        let row = await server.row("pages", HomeSyncRecordID.page("p1"))
        let data = SyncJSON.object(row?["data"]) ?? [:]
        XCTAssertEqual(Set(SyncJSON.maps(data["strokes"]).map(DocCRDT.idKey)), ["s1", "mine"])
        XCTAssertEqual(SyncJSON.maps(data["textNotes"]).count, 1, "iPad の上書きで消えた文字を、係が送り直す")
        let settled = await settle([tablet], worker)
        XCTAssertEqual(settled?.pages[0].textNotes.map(\.text), ["同時"])
    }

    /// 同じ文字の箱を両方で直した時だけは、後で直したほうが残る（アプリどうしと同じ決まり）。
    func testSameTextBoxEditedOnBothSidesKeepsTheLaterOne() async throws {
        var p = page("p1", [stroke("s1")])
        p.textNotes = [TextNote(id: "t1", rect: CGRect(x: 0, y: 0, width: 200, height: 40), text: "はじめ", color: 0xFF000000, fontSize: 20)]
        let (tablet, worker) = try await start([p])
        ok(await run(worker, "text_edit", ["note": "n1", "id": "t1", "text": "Duet"]))
        clock.advance(10)
        await tablet.write("n1") { $0.pages[0].textNotes[0].text = "本人" }
        let settled = await settle([tablet], worker)
        XCTAssertEqual(settled?.pages[0].textNotes.map(\.text), ["本人"])
    }

    // MARK: 控えと「戻す」

    func testUndoBringsBackOnlyWhatDuetChanged() async throws {
        var p = page("p1", [stroke("s1"), stroke("s2")])
        p.textNotes = [TextNote(id: "t1", rect: CGRect(x: 0, y: 0, width: 200, height: 40), text: "もと", color: 0xFF000000, fontSize: 20)]
        let (tablet, worker) = try await start([p])
        let edit = await run(worker, "batch", ["steps": [
            ["action": "text_edit", "args": ["note": "n1", "id": "t1", "text": "直した"]],
            ["action": "ink_delete", "args": ["note": "n1", "page": 1, "ids": ["s1"]]],
            ["action": "sticker_add", "args": ["note": "n1", "page": 1]],
        ]])
        ok(edit)
        let token = try XCTUnwrap(edit.result["inverse"]?["args"]?["token"]?.string)
        let snapshot = await server.kv("secretary:appsnap:\(token)")
        XCTAssertNotNil(snapshot, "控えはサーバーにもあるので、iPad からも戻せる")
        await tablet.sync()
        // 本人が、そのあとに書いた。
        await tablet.write("n1") { $0.pages[0].strokes.append(stroke("later", 70)) }
        await tablet.sync()

        let undo = await run(worker, "restore_snapshot", ["token": .string(token)])
        ok(undo)
        let settled = await settle([tablet], worker)
        let doc = try XCTUnwrap(settled)
        XCTAssertEqual(Set(doc.pages[0].strokes.map(\.id)), ["s1", "s2", "later"])
        XCTAssertEqual(doc.pages[0].textNotes.map(\.text), ["もと"])
        XCTAssertEqual(doc.pages[0].stickers.count, 0)

        // 戻したことも、さらに戻せる。
        let redo = try XCTUnwrap(undo.result["inverse"]?["args"]?["token"]?.string)
        ok(await run(worker, "restore_snapshot", ["token": .string(redo)]))
        let again = await settle([tablet], worker)
        XCTAssertEqual(again?.pages[0].textNotes.map(\.text), ["直した"])
        XCTAssertEqual(Set(again?.pages[0].strokes.map(\.id) ?? []), ["s2", "later"])
    }

    func testVersionBeforeTheEditIsKept() async throws {
        let (_, worker) = try await start([page("p1", [stroke("s1")])])
        ok(await run(worker, "page_clear_ink", ["note": "n1", "page": 1]))
        let history = NoteHistoryStore(directory: folder.appendingPathComponent("worker/history"))
        for _ in 0..<50 where history.list(noteID: "n1").isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(history.list(noteID: "n1").first?.label, NoteVersionLabel.beforeSecretary)
    }

    // MARK: 端末に任せるもの

    func testPageRemovalIsLeftToTheDevice() async throws {
        let (_, worker) = try await start([page("p1"), page("p2")])
        await refused(worker, "page_delete", ["note": "n1", "page": 2])
        await refused(worker, "batch", ["steps": [["action": "text_add", "args": ["note": "n1", "text": "a"]],
                                                            ["action": "page_delete", "args": ["note": "n1", "page": 1]]]])
        let added = await run(worker, "page_add", ["note": "n1"])
        ok(added)
        let token = added.result["inverse"]?["args"]?["token"] ?? .null
        await refused(worker, "restore_snapshot", ["token": token])
        XCTAssertEqual(worker.repo.note(id: "n1")?.pages.count, 3)
        // 端末に任せた命令は、結果を書かない（端末が受け取れるように）。
        let result = await server.kv("secretary:appres:c1")
        XCTAssertNil(result)
    }

    func testOtherDataAndScreensAreLeftToTheDevice() async throws {
        let (_, worker) = try await start([page("p1")])
        for name in ["card_add", "agenda_check", "folder_create", "open", "screen_read", "explain_play", "pdf_import", "figure_add",
                     "note_merge", "sync_now", "知らない命令"] {
            let a = await run(worker, name, [:])
            XCTAssertFalse(a.handled, name)
        }
    }

    func testPDFPagesAreLeftToTheDevice() async throws {
        let (_, worker) = try await start([page("p1")])
        await server.putKv("pdfPages:n1", .object(["pages": .object(["p1": .number(0)])]))
        await refused(worker, "page_duplicate", ["note": "n1", "page": 1])
        await refused(worker, "page_set_template", ["note": "n1", "page": 1, "paper": "grid"])
    }

    // MARK: ロックしたノート

    /// 端末の様子（アプリが書くもの）。ids が nil なら、一覧を書かない前の版。
    private func setLocks(_ device: String, _ ids: [String]?) async {
        var row: JSONObject = ["name": .string(device), "foreground": .bool(false)]
        if let ids { row["locked"] = .array(ids.map { .string($0) }) }
        await server.putKv("secretary:presence:\(device)", .object(row))
    }

    private func addSecondNote(_ tablet: Tablet) async {
        var doc = StudyDocument.blank(title: "ひみつ", now: clock.date, id: "n2")
        doc.pages = [page("q1", [stroke("s9")])]
        doc.pages[0].textNotes = [TextNote(id: "t9", rect: CGRect(x: 0, y: 0, width: 200, height: 40), text: "見本の中身", color: 0xFF000000, fontSize: 20)]
        _ = tablet.local.updateDocument("n2") { _ in try? ServerNoteRepository.json(doc) }
        await tablet.engine.schedulePush("n2")
        await tablet.sync()
    }

    func testLockedNotesAreNeitherReadNorChanged() async throws {
        let (tablet, worker) = try await start([page("p1", [stroke("s1")])])
        await addSecondNote(tablet)
        let before = await run(worker, "text_add", ["note": "n2", "page": 1, "text": "まえ"])
        ok(before)
        let token = before.result["inverse"]?["args"]?["token"] ?? .null
        await setLocks("ipad", ["n2"])
        await server.clearWrites()

        for (name, args) in [
            ("note_read", ["note": "n2"]), ("page_read", ["note": "n2", "page": 1]), ("note_export_text", ["note": "n2"]),
            ("page_image", ["note": "n2", "page": 1]), ("text_add", ["note": "n2", "text": "a"]), ("ink_delete", ["note": "n2", "ids": ["s9"]]),
            ("note_rename", ["note": "n2", "title": "a"]), ("note_trash", ["note": "n2"]), ("restore_snapshot", ["token": token]),
            ("batch", ["steps": [["action": "text_add", "args": ["note": "n1", "text": "a"]], ["action": "text_add", "args": ["note": "n2", "text": "a"]]]]),
            ("read_many", ["steps": [["action": "note_read", "args": ["note": "n2"]]]]),
        ] as [(String, SecretaryObject)] {
            await refused(worker, name, args)
        }
        // たくさんのノートを見る命令にも、題も中身も出ない。
        for (name, args) in [("notes_list", [:]), ("notes_search", ["query": "見本"]), ("notes_search", ["query": "ひみつ"])] as [(String, SecretaryObject)] {
            let a = await run(worker, name, args)
            ok(a)
            let text = String(decoding: SecretaryJSON.object(a.result).canonicalData, as: UTF8.self)
            XCTAssertFalse(text.contains("n2") || text.contains("見本の中身"), "\(name): \(text)")
            XCTAssertEqual(a.result["lockedSkipped"], 1)
        }
        let writes = await server.writes
        XCTAssertEqual(writes, [])

        // ほかのノートは動く。ロックを外せば、すぐ動く。
        ok(await run(worker, "text_add", ["note": "n1", "text": "ふつう"]))
        await setLocks("ipad", [])
        ok(await run(worker, "note_read", ["note": "n2"]))
    }

    /// 1台でも、ロックの一覧を知らせていない端末があれば、何も読まず、何も変えない。
    func testNothingRunsWhileLocksAreUnknown() async throws {
        let (_, worker) = try await start([page("p1", [stroke("s1")])])
        await setLocks("iphone", nil)
        await server.clearWrites()
        for (name, args) in [("notes_list", [:]), ("note_read", ["note": "n1"]), ("text_add", ["note": "n1", "text": "a"]),
                             ("note_create", ["title": "a"])] as [(String, SecretaryObject)] {
            let a = await run(worker, name, args)
            XCTAssertFalse(a.handled, name)
            XCTAssertTrue(a.reason.contains("iphone"), a.reason)
        }
        let writes = await server.writes
        XCTAssertEqual(writes, [])
        let result = await server.kv("secretary:appres:c1")
        XCTAssertNil(result, "端末が受け取れるように、結果は書かない")

        // 本人に聞いて書いた一覧で補える。アプリが新しくなって一覧を書けば、そちらを使う。
        let file = folder.appendingPathComponent("worker/locks.json")
        try Data(#"{"iphone": ["n1"]}"#.utf8).write(to: file)
        await refused(worker, "note_read", ["note": "n1"])
        await setLocks("iphone", [])
        ok(await run(worker, "note_read", ["note": "n1"]))
    }

    /// どちらか1台でロックしていれば、ロックしたノート。
    func testALockOnEitherDeviceCounts() async throws {
        let (_, worker) = try await start([page("p1")])
        await setLocks("iphone", ["n1"])
        await refused(worker, "note_read", ["note": "n1"])
        await setLocks("iphone", [])
        await setLocks("ipad", ["n1"])
        await refused(worker, "note_read", ["note": "n1"])
    }

    func testNoDevicesMeansUnknown() async throws {
        let worker = try makeWorker()
        let none = await worker.locks()
        guard case .unknown = none else { return XCTFail() }
        await server.setOffline(true)
        let offline = await worker.locks()
        guard case .unknown = offline else { return XCTFail() }
    }

    // MARK: つまずいた時

    func testSameCommandTwiceRunsOnce() async throws {
        let (_, worker) = try await start([page("p1")])
        ok(await run(worker, "text_add", ["note": "n1", "text": "一度"], id: "same"))
        ok(await run(worker, "text_add", ["note": "n1", "text": "一度"], id: "same"))
        XCTAssertEqual(worker.repo.note(id: "n1")?.pages[0].textNotes.count, 1)
    }

    func testBadArgumentsFailWithoutChanges() async throws {
        let (_, worker) = try await start([page("p1")])
        await server.clearWrites()
        let a = await run(worker, "text_add", ["note": "n1", "page": 9, "text": "a"])
        XCTAssertTrue(a.handled)
        XCTAssertEqual(a.result["state"]?.string, "failed")
        let writes = await server.writes
        XCTAssertEqual(writes, [])
    }

    /// サーバーに無いノート（端末だけに保存したもの）は、失敗にせず、持っている端末に回す。
    func testNotesTheServerDoesNotHaveAreLeftToTheDevice() async throws {
        let (tablet, worker) = try await start([page("p1")])
        var doc = StudyDocument.blank(title: "端末だけ", now: clock.date, id: "local")
        doc.pages = [page("l1")]
        doc.syncEnabled = false
        _ = tablet.local.updateDocument("local") { _ in try? ServerNoteRepository.json(doc) }
        await tablet.engine.schedulePush("local")
        await tablet.sync()
        await refused(worker, "note_read", ["note": "local"])
        await refused(worker, "text_add", ["note": "local", "text": "a"])
        await refused(worker, "read_many", ["steps": [["action": "note_read", "args": ["note": "n1"]], ["action": "note_read", "args": ["note": "local"]]]])
        let result = await server.kv("secretary:appres:c1")
        XCTAssertNil(result)
    }

    func testUnsentEditIsSentAfterReconnectAndRestart() async throws {
        let (tablet, worker) = try await start([page("p1", [stroke("s1")])])
        let device = worker.device, server = self.server
        await server.beforeNextWrite(to: "pages", by: device) { await server.setOffline(true) }
        let a = await run(worker, "text_add", ["note": "n1", "text": "途中"])
        XCTAssertEqual(a.result["synced"], false)
        await server.setOffline(false)
        // 係を立ち上げ直す。
        let next = try makeWorker()
        await next.refresh()
        await next.recover()
        let settled = await settle([tablet], next)
        XCTAssertEqual(settled?.pages[0].textNotes.map(\.text), ["途中"])
        XCTAssertEqual(settled?.pages[0].strokes.map(\.id), ["s1"])
    }

    func testNewNoteReachesTheTablet() async throws {
        let (tablet, worker) = try await start([page("p1")])
        let made = await run(worker, "note_create", ["title": "新しいノート", "folder": "国語/古文"])
        ok(made)
        let id = try XCTUnwrap(made.result["data"]?["id"]?.string)
        await tablet.sync()
        XCTAssertEqual(tablet.document(id)?.group, "国語/古文")
    }

    /// 前のアプリの形（版の無い行）を受け取っただけでは、サーバーのノートを書き換えない。
    func testReceivingOldRowsDoesNotRewriteThem() async throws {
        var doc = StudyDocument.blank(title: "古い", now: clock.date, id: "old")
        doc.pages = [page("o1", [stroke("a")]), page("o2")]
        let json = try ServerNoteRepository.json(doc)
        for p in SyncJSON.maps(json["pages"]) {
            await server.put("pages", HomeSyncRecordID.page(DocCRDT.idKey(p)), ["note_id": .string("old"), "page_id": p["id"]!, "data": .object(p),
                                                                               "edited": .number(1_797_000_000_000), "deleted": .bool(false), "device": .string("flutter")])
        }
        await server.put("notes", HomeSyncRecordID.note("old"), ["note_id": .string("old"), "meta": .object(HomeSyncEngine.metaOf(json)),
                                                                "edited": .number(1_797_000_000_000), "deleted": .bool(false), "device": .string("flutter")])
        let (_, worker) = try await start([page("p1")])
        await server.clearWrites()
        await worker.refresh()
        await worker.recover()
        ok(await run(worker, "text_add", ["note": "n1", "text": "別のノート"]))
        let writes = await server.writes
        XCTAssertEqual(writes, ["\(worker.device):p1"])
        XCTAssertEqual(worker.repo.note(id: "old")?.pages.count, 2)
    }

    // MARK: でたらめな順番

    /// iPad 2台と係が、つながったり切れたりしながら、でたらめに書く・消す・戻す。書き込みの途中への割り込みも入れる。
    /// 最後に全員をつなぐと: 中身が全員同じ・本人の消していない線は全部ある・消した線は戻らない。
    func testRandomInterleavingsNeverLoseHandwriting() async throws {
        let env = ProcessInfo.processInfo.environment
        let from = Int(env["WORKER_FUZZ_FROM"] ?? "") ?? 1
        for seed in from..<(from + (Int(env["WORKER_FUZZ"] ?? "") ?? 40)) {
            try await setUp()
            openScreens = seed.isMultiple(of: 2) // 直したアプリと、直す前のアプリ
            var random = Seeded(s: UInt64(seed))
            let (first, worker) = try await start((1...3).map { page("p\($0)", [stroke("b\($0)a"), stroke("b\($0)c")]) })
            let second = makeTablet("iphone")
            await second.sync()
            let tablets = [first, second]
            var alive = Set((1...3).flatMap { ["b\($0)a", "b\($0)c"] }), gone: Set<String> = []
            var broughtBack: Set<String> = []
            var tokens: [(token: SecretaryJSON, ids: [String])] = []

            for step in 0..<40 {
                clock.advance(Double.random(in: 0.001...5, using: &random))
                let tablet = tablets.randomElement(using: &random)!
                let pageID = "p\(Int.random(in: 1...3, using: &random))"
                switch Int.random(in: 0..<12, using: &random) {
                case 0...3: // 本人が書く
                    let id = "u\(seed)-\(step)"
                    await tablet.write("n1") { d in
                        guard let i = d.pages.firstIndex(where: { $0.id == pageID }) else { return XCTFail("ページが無い") }
                        d.pages[i].strokes.append(stroke(id, Double(step)))
                    }
                    alive.insert(id)
                case 4: // 本人が消す
                    var erased: String?
                    let pick = Int.random(in: 0..<1000, using: &random)
                    await tablet.write("n1") { d in
                        guard let i = d.pages.firstIndex(where: { $0.id == pageID }), !d.pages[i].strokes.isEmpty else { return }
                        erased = d.pages[i].strokes.remove(at: pick % d.pages[i].strokes.count).id
                    }
                    if let erased { alive.remove(erased); gone.insert(erased) }
                    if Bool.random(using: &random) { await tablet.reload("n1") }
                case 5, 6: // 同期する（しばらくしない端末もある）
                    if Bool.random(using: &random) {
                        await server.beforeNextWrite(to: "pages", by: tablet === first ? "ipad" : "iphone") { @MainActor in
                            _ = await worker.run(id: "r\(seed)-\(step)", action: "text_add", args: ["note": .string("n1"), "page": .string(pageID), "text": .string("割り込み")])
                        }
                    }
                    await tablet.sync()
                case 7: // Duet が線を消す
                    let visible = worker.repo.note(id: "n1")?.pages.first { $0.id == pageID }?.strokes.map(\.id) ?? []
                    guard let id = visible.randomElement(using: &random) else { continue }
                    let a = await run(worker, "ink_delete", ["note": "n1", "page": .string(pageID), "ids": .array([.string(id)])], id: "d\(seed)-\(step)")
                    if a.result["state"] == "done", let token = a.result["inverse"]?["args"]?["token"] {
                        alive.remove(id)
                        tokens.append((token, [id]))
                    }
                case 8: // Duet が足す・並べ替える
                    let other = tablets.randomElement(using: &random)!
                    await server.beforeNextWrite(to: "pages", by: worker.device) { await other.engine.flushPushes() }
                    ok(await run(worker, "text_add", ["note": "n1", "page": .string(pageID), "text": .string("t\(step)")], id: "t\(seed)-\(step)"))
                case 9:
                    ok(await run(worker, "page_move", ["note": "n1", "page": .string(pageID), "to": .number(Double(Int.random(in: 1...3, using: &random)))], id: "m\(seed)-\(step)"))
                case 10: // Duet の変更を戻す
                    guard let last = tokens.popLast() else { continue }
                    ok(await run(worker, "restore_snapshot", ["token": last.token], id: "z\(seed)-\(step)"))
                    for id in last.ids where !gone.contains(id) { alive.insert(id); broughtBack.insert(id) }
                default:
                    await worker.refresh()
                }
            }
            let settled = await settle(tablets, worker)
            let doc = try XCTUnwrap(settled)
            let now = Set(doc.pages.flatMap { $0.strokes.map(\.id) })
            // 本人が消したのを係がまだ知らずに「戻した」線は、戻ることがある（戻すほうが後なので）。消えるほうは1本も許さない。
            let lost = alive.subtracting(now)
            // 直す前のアプリは、Duet が消した線を受け取った後の最初の書き込みで、その「消した」印に自分の新しい版を付ける。
            // ちょうどその前に Duet が戻していると、また消える（もう一度戻せる）。それ以外は1本も許さない。
            XCTAssertEqual(openScreens ? lost : lost.subtracting(broughtBack), [], "seed \(seed): 本人の線が消えた")
            if !lost.isEmpty { print("seed \(seed): 戻した線がまた消えた \(lost.count)") }
            XCTAssertEqual(doc.pages.count, 3, "seed \(seed)")
            if !failureMessages.isEmpty { break }
        }
    }

    private var failureMessages: [String] { (testRun?.totalFailureCount ?? 0) > 0 ? ["x"] : [] }
}
