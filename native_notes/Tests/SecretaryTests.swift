import XCTest
@testable import PrintNoteNotes

/// 秘書の画面: 会話・承認待ち・やったことの読み方、命令の定義と確かめ、確認待ちと控え（にせの通り道で。通信はしない）。
@MainActor
final class SecretaryTests: XCTestCase {
    /// 2026-12-12 12:00:00（日本時間）。
    private let base = Date(timeIntervalSince1970: 1_797_044_400)
    private var now = Date(timeIntervalSince1970: 1_797_044_400)
    private let today = "2026-12-12"

    private func iso(_ offset: TimeInterval) -> SecretaryJSON {
        .string(SecretaryTime.jstISO(base.addingTimeInterval(offset)))
    }

    private func makeService(_ transport: SecretaryTransport?, cacheURL: URL? = nil) -> SecretaryService {
        SecretaryService(transport: transport, cacheURL: cacheURL, clock: { [unowned self] in self.now })
    }

    // MARK: - 時刻

    func testTimeHelpersUseJapanTime() {
        XCTAssertEqual(SecretaryTime.jstDate(base), today)
        XCTAssertEqual(SecretaryTime.jstISO(base), "2026-12-12T12:00:00+09:00")
        XCTAssertEqual(SecretaryTime.parse(.string("2026-12-12T12:00:00+09:00")), base)
        XCTAssertEqual(SecretaryTime.parse(.number(1_797_044_400)), base)
        XCTAssertEqual(SecretaryTime.parse(.number(1_797_044_400_000)), base)
        XCTAssertNil(SecretaryTime.parse(.string("")))
        XCTAssertNil(SecretaryTime.parse(nil))
    }

    func testJSONFingerprintIgnoresKeyOrder() {
        let a: SecretaryJSON = ["b": 1, "a": ["x", true]]
        let b = SecretaryJSON.parse(Data(#"{"a":["x",true],"b":1}"#.utf8))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.fingerprint, b?.fingerprint)
        let changed: SecretaryJSON = ["b": 2, "a": ["x", true]]
        XCTAssertNotEqual(a.fingerprint, changed.fingerprint)
    }

    // MARK: - 会話の読み方

    func testParsesMessagesSkippingBrokenOnesAndMergesByTime() {
        let doc: SecretaryJSON = ["messages": [
            ["id": "m2", "at": iso(60), "from": "user", "text": "二通目"],
            ["id": "m1", "at": iso(0), "from": "secretary", "text": "一通目"],
            ["id": "bad1", "at": iso(0), "from": "someone", "text": "知らない書き手"],
            ["id": "bad2", "at": iso(0), "from": "user", "text": "   "],
            ["id": "", "at": iso(0), "from": "user", "text": "id なし"],
            ["id": "bad3", "from": "user", "text": "時刻なし"],
        ]]
        let parsed = SecretaryService.parseMessages(doc)
        XCTAssertEqual(parsed.map(\.id), ["m2", "m1"])
        // 配列そのもの・items でも読める。
        XCTAssertEqual(SecretaryService.parseMessages(doc["messages"]).count, 2)
        XCTAssertEqual(SecretaryService.parseMessages(["items": doc["messages"]!]).count, 2)

        let other = [SecretaryMessage(id: "m1", at: base, from: "secretary", text: "別の写し"),
                     SecretaryMessage(id: "m0", at: base.addingTimeInterval(-10), from: "user", text: "前")]
        let merged = SecretaryService.mergeMessages([parsed, other])
        XCTAssertEqual(merged.map(\.id), ["m0", "m1", "m2"])
        // 同じ id は先に渡したほう。
        XCTAssertEqual(merged[1].text, "一通目")
    }

    func testSendWritesOnlyTheUserKeyAndTracksDelivery() async {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let service = makeService(transport)
        let sent = await service.send("  明日の予定は？ ", device: "ipad-1")
        XCTAssertEqual(sent?.text, "明日の予定は？")
        XCTAssertEqual(transport.writes, ["secretary:chat:\(today):user"])
        let stored = SecretaryService.parseMessages(transport.value("secretary:chat:\(today):user"))
        XCTAssertEqual(stored.map(\.id), [sent?.id].compactMap { $0 })

        guard let msg = sent else { return XCTFail("送れていない") }
        XCTAssertEqual(service.delivery(of: msg, all: service.conversation()), .thinking)
        XCTAssertTrue(service.thinking)
        now = base.addingTimeInterval(91)
        XCTAssertEqual(service.delivery(of: msg, all: service.conversation()), .noReply)

        service.receive("chat:\(today):secretary", ["messages": [
            ["id": "r1", "at": iso(95), "from": "secretary", "text": "10時から数学です", "replyTo": .string(msg.id)],
        ]])
        let all = service.conversation()
        XCTAssertEqual(all.map(\.id), [msg.id, "r1"])
        XCTAssertEqual(service.delivery(of: msg, all: all), .replied)
        XCTAssertFalse(service.thinking)
        // 秘書側の kv は書かない。
        XCTAssertFalse(transport.writes.contains { $0.hasSuffix(":secretary") })
        let empty = await service.send("   ", device: "ipad-1")
        XCTAssertNil(empty)
    }

    func testOfflineMessageIsKeptAndSentLater() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("cache.json")

        let transport = InMemorySecretaryTransport(device: "ipad-1")
        transport.failing = true
        let service = makeService(transport, cacheURL: cache)
        let maybe = await service.send("届くかな", device: "ipad-1")
        let msg = try XCTUnwrap(maybe)
        XCTAssertEqual(service.delivery(of: msg, all: service.conversation()), .unsent)
        XCTAssertNotNil(service.lastError)

        // 端末の写しから読み直しても、まだ届いていないことを覚えている。
        let reopened = makeService(transport, cacheURL: cache)
        XCTAssertEqual(reopened.conversation().map(\.id), [msg.id])
        XCTAssertEqual(reopened.delivery(of: msg, all: reopened.conversation()), .unsent)

        transport.failing = false
        await reopened.flushPending()
        XCTAssertEqual(reopened.delivery(of: msg, all: reopened.conversation()), .thinking)
        XCTAssertEqual(SecretaryService.parseMessages(transport.value("secretary:chat:\(today):user")).map(\.id), [msg.id])

        // 通り道が無い（サーバー未設定）なら、送れていない扱い。
        let local = makeService(nil)
        let maybeLocal = await local.send("ひとりごと", device: "ipad-1")
        let m = try XCTUnwrap(maybeLocal)
        XCTAssertEqual(local.delivery(of: m, all: local.conversation()), .unsent)
    }

    func testReceivingAnotherDevicesUserChatKeepsMine() async {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let service = makeService(transport)
        let mine = await service.send("自分の分", device: "ipad-1")
        service.receive("chat:\(today):user", ["messages": [
            ["id": "phone-1", "at": iso(-30), "from": "user", "text": "スマホから", "device": "phone"],
        ]])
        XCTAssertEqual(service.conversation().map(\.id), ["phone-1", mine?.id].compactMap { $0 })
    }

    func testPruneDropsOldDays() {
        let service = makeService(nil)
        service.receive("chat:2026-12-01:secretary", ["messages": [["id": "old", "at": "2026-12-01T10:00:00+09:00", "from": "secretary", "text": "昔"]]])
        service.receive("notes:2026-12-11", [["id": "n", "at": iso(-86_400), "title": "昨日"]])
        XCTAssertFalse(service.hasValue("chat:2026-12-01:secretary"))
        XCTAssertTrue(service.hasValue("notes:2026-12-11"))
    }

    // MARK: - 承認待ち・やったこと・報告

    func testPendingApprovalsPutLoginsFirstAndDropExpiredOnes() async {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let service = makeService(transport)
        service.receive("approvals", [
            ["id": "a2", "at": iso(-50), "title": "メールを送る", "status": "pending"],
            ["id": "a1", "at": iso(-100), "title": "予定を足す"],
            ["id": "login", "at": iso(-60), "title": "ログイン", "kind": "connector_login", "detail": "コード 4821 を確認"],
            ["id": "old-login", "at": iso(-400), "title": "古いログイン", "kind": "connector_login"],
            ["id": "done", "at": iso(-10), "title": "済み", "status": "approved"],
            ["id": "broken", "at": iso(-10)],
        ])
        XCTAssertEqual(service.pendingApprovals().map(\.id), ["login", "a1", "a2"])
        XCTAssertEqual(service.pendingLogins().first?.confirmCode, "4821")
        XCTAssertEqual(service.badgeCount, 3)

        await service.decide("a1", ok: true)
        await service.decide("a2", ok: false)
        XCTAssertEqual(service.pendingApprovals().map(\.id), ["login"])
        let decisions = SecretaryService.parseDecisions(transport.value("secretary:decisions"))
        XCTAssertEqual(Set(decisions.map(\.id)), ["a1", "a2"])
        XCTAssertEqual(decisions.first { $0.id == "a2" }?.value, "no")
        XCTAssertEqual(transport.writes, ["secretary:decisions", "secretary:decisions"])

        now = base.addingTimeInterval(300)
        XCTAssertTrue(service.pendingLogins().isEmpty)
    }

    func testLatestDecisionWinsPerID() {
        let list = [SecretaryDecision(id: "x", at: base, ok: true),
                    SecretaryDecision(id: "x", at: base.addingTimeInterval(5), ok: false),
                    SecretaryDecision(id: "y", at: base, ok: true)]
        let latest = SecretaryService.latestDecisions(list)
        XCTAssertEqual(latest.map(\.id), ["x", "y"])
        XCTAssertEqual(latest[0].ok, false)
        XCTAssertEqual(SecretaryDecision(json: SecretaryDecision.undo(id: "u", at: base).json)?.isUndo, true)
        XCTAssertNil(SecretaryDecision(json: ["id": "z", "at": iso(0), "decision": "maybe"]))
    }

    func testUndoStateFollowsDecisionsAndWaitsThreeMinutes() async {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let service = makeService(transport)
        service.receive("undo", [
            ["id": "u1", "at": iso(-60), "title": "予定を足した", "status": "done", "kind": "calendar"],
            ["id": "u2", "at": iso(-30), "title": "メモを消した", "status": "undone"],
            ["id": "u3", "at": iso(-20), "title": "失敗", "status": "undo_failed"],
        ])
        XCTAssertEqual(service.undoItems().map(\.id), ["u3", "u2", "u1"])
        XCTAssertEqual(service.undoState("u1"), .available)
        XCTAssertEqual(service.undoState("u2"), .undone)
        XCTAssertEqual(service.undoState("u3"), .failed)
        XCTAssertEqual(service.undoState("nope"), .unknown)
        XCTAssertFalse(service.canUndo("u2"))

        await service.undo("u1")
        XCTAssertEqual(service.undoState("u1"), .undoing)
        XCTAssertTrue(service.undoWaiting)
        XCTAssertEqual(SecretaryService.parseDecisions(transport.value("secretary:decisions")).first?.isUndo, true)
        now = base.addingTimeInterval(181)
        XCTAssertEqual(service.undoState("u1"), .available)
        XCTAssertFalse(service.undoWaiting)
    }

    func testNotesUnreadAndSeen() {
        let service = makeService(nil)
        service.receive("notes:\(today)", ["items": [
            ["id": "n1", "at": iso(-60), "title": "そろそろ休憩", "level": "info"],
            ["id": "n2", "at": iso(-10), "title": "予定を足しました", "kind": "did", "undoId": "u1"],
        ]])
        XCTAssertEqual(service.notesToday().map(\.id), ["n2", "n1"])
        XCTAssertTrue(service.notesToday()[0].canUndo)
        XCTAssertEqual(service.unreadNotes.count, 2)
        service.markNotesSeen()
        XCTAssertEqual(service.unreadNotes.count, 0)
        XCTAssertEqual(service.badgeCount, 0)
    }

    func testReportAndStatus() {
        let service = makeService(nil)
        XCTAssertNil(service.report())
        service.receive("report:2026-12-11", [
            "kind": "evening", "at": iso(-86_400 + 3600),
            "sections": [
                ["key": "study", "level": "ok", "lines": ["数学 40分"]],
                ["key": "systems", "level": "bad", "lines": ["items": ["同期が止まっています", 3]]],
                ["key": "empty"],
            ],
        ])
        let report = service.report()
        XCTAssertEqual(report?.date, "2026-12-11")
        XCTAssertEqual(report?.heading, "夜の報告・13:00")
        XCTAssertEqual(report?.sections.map(\.title), ["勉強", "システムの具合", "empty"])
        XCTAssertEqual(report?.badSections.first?.lines, ["同期が止まっています", "3"])

        service.receive("status", ["at": iso(-60), "alive": true])
        XCTAssertFalse(service.stalled)
        now = base.addingTimeInterval(11 * 60)
        XCTAssertTrue(service.stalled)
    }

    // MARK: - 命令の定義と確かめ

    func testValidationErrorsMatchTheFlutterWording() throws {
        let registry = SecretaryActionRegistry.standard()
        let rename = try XCTUnwrap(registry.definition("note_rename"))
        XCTAssertThrowsError(try rename.validate(["note": "n1"])) { error in
            XCTAssertEqual((error as? SecretaryActionError)?.message, "引数「title」が必要です")
        }
        XCTAssertThrowsError(try rename.validate(["note": "n1", "title": 3])) { error in
            XCTAssertEqual((error as? SecretaryActionError)?.message, "引数「title」の型が違います（string が必要。受け取った型: number）")
        }
        XCTAssertThrowsError(try rename.validate(["note": "n1", "title": ""])) { error in
            XCTAssertEqual((error as? SecretaryActionError)?.message, "引数「title」の型が違います（string が必要。空です）")
        }
        XCTAssertNoThrow(try rename.validate(["note": "n1", "title": "新しい題", "extra": true]))

        let move = try XCTUnwrap(registry.definition("page_move"))
        XCTAssertThrowsError(try move.validate(["note": "n1", "to": 1.5]))
        XCTAssertNoThrow(try move.validate(["note": "n1", "to": 2]))
        XCTAssertNoThrow(try move.validate(["note": "n1", "to": 2, "page": .null]))

        let open = try XCTUnwrap(registry.definition("open"))
        XCTAssertThrowsError(try open.validate(["target": "nowhere"])) { error in
            XCTAssertTrue((error as? SecretaryActionError)?.message.hasPrefix("引数「target」は library / note") == true)
        }
        XCTAssertTrue(open.needsDevice)
        XCTAssertFalse(open.needsConfirmation)
    }

    func testEveryDefinitionHasAHandlerAndWritesNeedConfirmation() {
        let registry = SecretaryActionRegistry.standard()
        let names = registry.definitions.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        for name in names { XCTAssertNotNil(registry.handlers[name], name) }
        for readOnly in ["notes_list", "note_read", "devices_list", "open"] {
            XCTAssertEqual(registry.definition(readOnly)?.readOnly, true, readOnly)
        }
        for write in ["note_rename", "note_trash", "page_delete", "text_add", "outline_delete", "restore_snapshot"] {
            XCTAssertEqual(registry.definition(write)?.needsConfirmation, true, write)
        }
    }

    func testCatalogVersionIsStableAndFollowsDefinitions() {
        var registry = SecretaryActionRegistry.standard()
        let a = registry.catalog(now: base)
        let b = registry.catalog(now: base.addingTimeInterval(3600))
        XCTAssertEqual(a["version"], b["version"])
        XCTAssertEqual(a["actions"]?.array?.count, registry.definitions.count)
        registry.definitions.removeLast()
        XCTAssertNotEqual(registry.catalog(now: base)["version"], a["version"])
    }

    func testFitHalvesLongListsAndMarksTruncated() {
        let rows = (0..<1000).map { SecretaryJSON.string("行 \($0) " + String(repeating: "あ", count: 20)) }
        let fitted = SecretaryActionCenter.fit(["notes": .array(rows), "total": 1000], limit: 4000)
        XCTAssertEqual(fitted["truncated"], .bool(true))
        XCTAssertLessThan(fitted["notes"]?.array?.count ?? 0, 1000)
        XCTAssertLessThanOrEqual(SecretaryJSON.object(fitted).byteCount, 4000 + 40)
        let small: SecretaryObject = ["a": 1]
        XCTAssertEqual(SecretaryActionCenter.fit(small, limit: 4000), small)
    }

    func testHomeKVRecordIDMatchesTheSyncTableShape() {
        let id = HomeKVSecretaryTransport.recordID(forKey: "secretary:chat:2026-12-12:user")
        XCTAssertEqual(id.count, 15)
        XCTAssertTrue(id.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertEqual(id, HomeKVSecretaryTransport.recordID(forKey: "secretary:chat:2026-12-12:user"))
        XCTAssertNotEqual(id, HomeKVSecretaryTransport.recordID(forKey: "secretary:decisions"))
    }

    // MARK: - 確認待ちと控え（命令の受け取り）

    private func makeNotes() -> InMemorySecretaryRepository {
        var doc = StudyDocument.blank(title: "数学", now: base.addingTimeInterval(-3600), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1"), StudyPage.blank(id: "p2")]
        doc.pages[0].textNotes = [TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                                           text: "二次関数", color: TextNote.defaultColor, fontSize: 34.72)]
        doc.outline = [OutlineEntry(id: "o1", pageID: "p0", title: "はじめに")]
        var other = StudyDocument.blank(title: "英語", now: base.addingTimeInterval(-7200), id: "n2")
        other.group = "語学"
        return InMemorySecretaryRepository([doc, other])
    }

    private func makeCenter(_ repo: InMemorySecretaryRepository, device: String = "ipad-1")
        -> (SecretaryActionCenter, InMemorySecretaryTransport) {
        let transport = InMemorySecretaryTransport(device: device)
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: .standard(),
                                           clock: { [unowned self] in self.now })
        center.claimSettle = 0
        return (center, transport)
    }

    private func command(_ action: String, _ args: SecretaryObject = [:], at offset: TimeInterval = -5,
                         device: String? = nil) -> SecretaryJSON {
        var cmd: SecretaryObject = ["action": .string(action), "args": .object(args), "at": iso(offset)]
        if let device { cmd["device"] = .string(device) }
        return .object(cmd)
    }

    private func result(_ t: InMemorySecretaryTransport, _ id: String) -> SecretaryObject? {
        t.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    func testReadOnlyCommandRunsAtOnce() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:c1", command("notes_list", ["folder": "語学"]))
        await center.scanPending()
        XCTAssertTrue(center.pending.isEmpty)
        let res = result(transport, "c1")
        XCTAssertEqual(res?["state"], "done")
        XCTAssertEqual(res?["ok"], .bool(true))
        XCTAssertEqual(res?["device"], "ipad-1")
        XCTAssertEqual(res?["data"]?["notes"]?.array?.compactMap { $0["id"]?.string }, ["n2"])
        XCTAssertNil(res?["inverse"])
        // 2回目は手を出さない。
        await center.scanPending()
        XCTAssertEqual(transport.writes.filter { $0.hasSuffix("c1") }.count, 1) // 読むだけの命令は、done だけを書く
    }

    func testWriteCommandWaitsForConfirmationThenRunsWithSnapshot() async throws {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:c2", command("note_rename", ["note": "n1", "title": "数学II"]))
        await center.scanPending()

        // まだ何も変えない・結果も書かない。
        XCTAssertEqual(center.pending.map(\.id), ["c2"])
        XCTAssertEqual(center.pending.first?.detail, "「数学」→「数学II」")
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertNil(result(transport, "c2"))
        XCTAssertEqual(repo.saveCount, 0)

        let ran = await center.confirm("c2")
        XCTAssertTrue(ran)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学II")
        XCTAssertEqual(repo.note(id: "n1")?.updatedAt, now)
        let res = try XCTUnwrap(result(transport, "c2"))
        XCTAssertEqual(res["state"], "done")
        XCTAssertEqual(res["inverse"], SecretaryActionCenter.inverse("c2"))
        let snap = try XCTUnwrap(transport.value(SecretaryActionCenter.snapPrefix + "c2")?.object)
        XCTAssertEqual(snap["action"], "note_rename")
        XCTAssertEqual(snap["parts"]?.array?.first?["values"]?["title"], "数学")
        XCTAssertEqual(center.history.map(\.id), ["c2"])

        // この端末で元に戻す（戻したことも、さらに戻せる）。
        let summary = await center.undo("c2")
        XCTAssertNotNil(summary)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertEqual(center.history.count, 2)
        XCTAssertTrue(center.history[1].undone)
        let again = await center.undo("c2")
        XCTAssertNil(again)
        let redo = try XCTUnwrap(center.history.first)
        _ = await center.undo(redo.id)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学II")
    }

    func testDeclineWritesFailedAndChangesNothing() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:c3", command("note_trash", ["note": "n1"]))
        await center.scanPending()
        await center.decline("c3")
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertNil(repo.note(id: "n1")?.secretaryTrashedAt)
        XCTAssertEqual(result(transport, "c3")?["state"], "failed")
        XCTAssertEqual(result(transport, "c3")?["summary"], "本人がやめました")
        let ranAfterDecline = await center.confirm("c3")
        XCTAssertFalse(ranAfterDecline)
    }

    func testBadCommandsFailWithReasons() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:old", command("note_rename", ["note": "n1", "title": "x"], at: -25 * 3600))
        transport.put("secretary:appcmd:unknown", command("format_disk"))
        transport.put("secretary:appcmd:args", command("note_rename", ["note": "n1"]))
        transport.put("secretary:appcmd:missing", command("note_rename", ["note": "zzz", "title": "x"]))
        transport.put("secretary:appcmd:last", command("page_delete", ["note": "n2"]))
        transport.put("secretary:appcmd:open", command("open", ["target": "secretary"]))
        await center.scanPending()

        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(result(transport, "old")?["error"], "期限切れ")
        XCTAssertEqual(result(transport, "unknown")?["summary"], "知らない命令です: format_disk")
        XCTAssertEqual(result(transport, "args")?["summary"], "引数「title」が必要です")
        XCTAssertEqual(result(transport, "missing")?["summary"], "ノートが見つかりません: zzz")
        XCTAssertEqual(result(transport, "last")?["summary"], "最後の1ページは消せません")
        XCTAssertEqual(result(transport, "open")?["summary"], "open は端末（device）の指定が必要です")
        for id in ["old", "unknown", "args", "missing", "last", "open"] {
            XCTAssertEqual(result(transport, id)?["state"], "failed", id)
            XCTAssertEqual(result(transport, id)?["ok"], .bool(false), id)
        }
    }

    func testOpenRunsOnlyOnTheNamedDevice() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        var opened: [SecretaryObject] = []
        center.openHandler = { args in opened.append(args) }
        transport.put("secretary:appcmd:o1", command("open", ["target": "note", "note": "n1", "page": 2], device: "ipad-1"))
        transport.put("secretary:appcmd:o2", command("open", ["target": "library"], device: "mac-9"))
        await center.scanPending()
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened.first?["note"], "n1")
        XCTAssertEqual(opened.first?["pageIndex"], 1)
        XCTAssertEqual(result(transport, "o1")?["state"], "done")
        XCTAssertNil(result(transport, "o2"))
    }

    func testCommandWithAResultIsLeftAlone() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:c9", command("note_rename", ["note": "n1", "title": "x"]))
        transport.put("secretary:appres:c9", ["state": "done", "ok": true, "device": "mac-9", "at": iso(-1)])
        await center.scanPending()
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(result(transport, "c9")?["device"], "mac-9")
    }

    func testCardIsDroppedWhenAnotherDeviceHandledIt() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:c10", command("note_rename", ["note": "n1", "title": "x"]))
        await center.scanPending()
        XCTAssertEqual(center.pending.count, 1)
        transport.put("secretary:appres:c10", ["state": "done", "ok": true, "device": "mac-9", "at": iso(0)])
        await center.scanPending()
        XCTAssertTrue(center.pending.isEmpty)
        let ranAfterOther = await center.confirm("c10")
        XCTAssertFalse(ranAfterOther)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
    }

    func testPageDeleteCanBeRestoredBySnapshotCommand() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:d1", command("page_delete", ["note": "n1", "page": 1]))
        await center.scanPending()
        _ = await center.confirm("d1")
        XCTAssertEqual(repo.note(id: "n1")?.pages.map(\.id), ["p1", "p2"])

        let inverse = result(transport, "d1")?["inverse"]
        XCTAssertEqual(inverse?["action"], "restore_snapshot")
        transport.put("secretary:appcmd:d2", command(inverse?["action"]?.string ?? "", inverse?["args"]?.object ?? [:]))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["d2"])
        _ = await center.confirm("d2")
        XCTAssertEqual(repo.note(id: "n1")?.pages.map(\.id), ["p0", "p1", "p2"])
        XCTAssertEqual(repo.note(id: "n1")?.pages.first?.textNotes.first?.text, "二次関数")
        // 戻したことの控えもある。
        XCTAssertNotNil(transport.value(SecretaryActionCenter.snapPrefix + "d2"))
        XCTAssertEqual(result(transport, "d2")?["inverse"], SecretaryActionCenter.inverse("d2"))
    }

    func testTextAddUsesDeterministicIDsAndUndoRemovesIt() async throws {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:t", command("text_add", ["note": "n1", "page": "p0", "text": "解の公式"]))
        await center.scanPending()
        _ = await center.confirm("t")
        let page = try XCTUnwrap(repo.note(id: "n1")?.pages.first)
        XCTAssertEqual(page.textNotes.map(\.id), ["t1", "t-1"])
        let added = page.textNotes[1]
        // 既存の文字の下に置く。大きさは今のアプリと同じ式（幅 × 0.028）。
        XCTAssertGreaterThan(added.rect.minY, 180)
        XCTAssertEqual(added.fontSize, StudyPage.blankWidth * 0.028, accuracy: 0.001)
        XCTAssertEqual(result(transport, "t")?["data"]?["id"], "t-1")

        _ = await center.undo("t")
        XCTAssertEqual(repo.note(id: "n1")?.pages.first?.textNotes.map(\.id), ["t1"])
    }

    func testPageMoveAndOutlineRestore() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:m", command("page_move", ["note": "n1", "page": "p2", "to": 1]))
        transport.put("secretary:appcmd:od", command("outline_delete", ["note": "n1", "id": "o1"]))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["m", "od"])
        _ = await center.confirm("m")
        _ = await center.confirm("od")
        XCTAssertEqual(repo.note(id: "n1")?.pages.map(\.id), ["p2", "p0", "p1"])
        XCTAssertTrue(repo.note(id: "n1")?.outline.isEmpty == true)

        _ = await center.undo("od")
        _ = await center.undo("m")
        XCTAssertEqual(repo.note(id: "n1")?.pages.map(\.id), ["p0", "p1", "p2"])
        XCTAssertEqual(repo.note(id: "n1")?.outline.map(\.title), ["はじめに"])
    }

    func testNoteCreatedBySecretaryGoesToTrashWhenUndone() async {
        let repo = makeNotes()
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:nc", command("note_create", ["title": "化学", "folder": " 理科 / 化学 "]))
        await center.scanPending()
        _ = await center.confirm("nc")
        let created = repo.note(id: "nc-1")
        XCTAssertEqual(created?.title, "化学")
        XCTAssertEqual(created?.group, "理科/化学")
        XCTAssertEqual(created?.pages.map(\.id), ["nc-2"])

        _ = await center.undo("nc")
        XCTAssertNotNil(repo.note(id: "nc-1"), "消さずにゴミ箱へ")
        XCTAssertNotNil(repo.note(id: "nc-1")?.secretaryTrashedAt)
    }

    // MARK: - 控えそのもの

    func testDocSnapshotRoundTripKeepsOtherFields() throws {
        let repo = makeNotes()
        let d: SecretaryObject = ["t": "doc", "id": "n2", "fields": ["title", "group", "trashed"]]
        let part = try SecretarySnapshots.capture(d, repo: repo)
        XCTAssertEqual(part["exists"], .bool(true))
        XCTAssertEqual(part["values"]?["group"], "語学")
        XCTAssertEqual(part["values"]?["trashed"], .null)

        var doc = try XCTUnwrap(repo.note(id: "n2"))
        doc.title = "English"
        doc.group = ""
        doc.subject = "英語"
        doc.secretaryTrashedAt = "2026-12-12T03:00:00.000Z"
        try repo.save(doc)

        try SecretarySnapshots.apply(part, repo: repo, now: now)
        let restored = try XCTUnwrap(repo.note(id: "n2"))
        XCTAssertEqual(restored.title, "英語")
        XCTAssertEqual(restored.group, "語学")
        XCTAssertNil(restored.secretaryTrashedAt)
        // 控えに無い欄は、今のまま。
        XCTAssertEqual(restored.subject, "英語")
        XCTAssertEqual(restored.pages.count, doc.pages.count)
    }

    func testItemAndPageSnapshotsReinsertAtTheirPlace() throws {
        let repo = makeNotes()
        let item = try SecretarySnapshots.capture(["t": "item", "note": "n1", "page": "p0", "list": "textNotes", "id": "t1"], repo: repo)
        let page = try SecretarySnapshots.capture(["t": "page", "note": "n1", "id": "p1"], repo: repo)
        XCTAssertEqual(page["index"], 1)

        var doc = try XCTUnwrap(repo.note(id: "n1"))
        doc.pages[0].textNotes.removeAll()
        doc.pages.remove(at: 1)
        try repo.save(doc)

        try SecretarySnapshots.apply(item, repo: repo, now: now)
        try SecretarySnapshots.apply(page, repo: repo, now: now)
        let restored = try XCTUnwrap(repo.note(id: "n1"))
        XCTAssertEqual(restored.pages.map(\.id), ["p0", "p1", "p2"])
        XCTAssertEqual(restored.pages[0].textNotes.first?.text, "二次関数")
        XCTAssertThrowsError(try SecretarySnapshots.capture(["t": "item", "note": "n1", "page": "p0", "list": "ink", "id": "x"], repo: repo))
        XCTAssertThrowsError(try SecretarySnapshots.capture(["t": "weird"], repo: repo))
    }

    func testReorderKeepsPagesMissingFromTheSnapshot() {
        let pages = ["a", "b", "c", "d"].map { StudyPage.blank(id: $0) }
        XCTAssertEqual(SecretarySnapshots.reorder(pages, by: ["c", "a", "zz"]).map(\.id), ["c", "a", "b", "d"])
    }
}
