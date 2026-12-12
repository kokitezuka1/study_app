import XCTest
@testable import PrintNoteNotes

/// 外からの操作: リンクの読み方・許し方の決まり・外からの変更の記録と元に戻す順番（メモリの置き場所で。通信はしない）。
@MainActor
final class ExternalAPITests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_044_400)
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var tempFiles: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "ExternalAPITests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        tempFiles = []
        try await super.tearDown()
    }

    private func tempURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("external-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("actions.json")
        tempFiles.append(url.deletingLastPathComponent())
        return url
    }

    private func makeRepo() -> InMemorySecretaryRepository {
        var doc = StudyDocument.blank(title: "生物", now: now.addingTimeInterval(-3600), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1")]
        doc.pages[1].textNotes = [TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                                           text: "光合成の仕組みと葉緑体", color: TextNote.defaultColor, fontSize: 34.72)]
        var secret = StudyDocument.blank(title: "日記", now: now.addingTimeInterval(-7200), id: "n2")
        secret.pages[0].textNotes = [TextNote(id: "t2", rect: CGRect(x: 0, y: 0, width: 100, height: 20),
                                              text: "光合成の秘密", color: TextNote.defaultColor, fontSize: 34.72)]
        var trashed = StudyDocument.blank(title: "光合成メモ（古い）", now: now.addingTimeInterval(-9000), id: "n3")
        trashed.secretaryTrashedAt = "2026-12-01T00:00:00.000Z"
        return InMemorySecretaryRepository([doc, secret, trashed])
    }

    private func makeRunner(_ repo: InMemorySecretaryRepository, policy: ExternalWritePolicy = .allow,
                            locked: Set<String> = [], logURL: URL? = nil) -> ExternalActionRunner {
        let settings = ExternalAccessSettings(defaults: defaults)
        settings.writePolicy = policy
        let fixed = now
        return ExternalActionRunner(repo: repo, log: ExternalActionLog(url: logURL), settings: settings,
                                    makeRegistry: { SecretaryActionRegistry.standard() },
                                    isLocked: { locked.contains($0) },
                                    clock: { fixed })
    }

    private func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }

    // MARK: - リンクの読み方

    func testParsesOpenLinkWithPage() throws {
        let url = try XCTUnwrap(URL(string: "printnote://open?note=abc123&page=3"))
        XCTAssertEqual(try ExternalURL.parse(url).get(), .open(note: "abc123", page: 3))
        let noPage = try XCTUnwrap(URL(string: "printnote://open?note=abc123&page=0"))
        XCTAssertEqual(try ExternalURL.parse(noPage).get(), .open(note: "abc123", page: nil))
        let missing = try XCTUnwrap(URL(string: "printnote://open?page=2"))
        XCTAssertEqual(ExternalURL.parse(missing), .failure(.missing("note")))
    }

    func testParsesActionLinkWithArgsAndCallbacks() throws {
        let args = #"{"note":"n1","text":"a+b ＝ 和"}"#
        var c = URLComponents(string: "printnote://action")!
        c.queryItems = [
            URLQueryItem(name: "name", value: "text_add"),
            URLQueryItem(name: "args", value: args),
            URLQueryItem(name: "x-success", value: "shortcuts://x-callback-url/ok?run=1"),
            URLQueryItem(name: "x-error", value: "shortcuts://x-callback-url/ng"),
        ]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let url = try XCTUnwrap(c.url)
        guard case .action(let name, let parsed, let callbacks) = try ExternalURL.parse(url).get() else {
            return XCTFail("action ではない")
        }
        XCTAssertEqual(name, "text_add")
        XCTAssertEqual(parsed, ["note": "n1", "text": "a+b ＝ 和"])
        XCTAssertEqual(callbacks.success?.absoluteString, "shortcuts://x-callback-url/ok?run=1")
        XCTAssertEqual(callbacks.error?.absoluteString, "shortcuts://x-callback-url/ng")
        XCTAssertNil(callbacks.cancel)
        XCTAssertEqual(callbacks.target, "shortcuts://x-callback-url")
    }

    func testParsesXCallbackURLFormAndNoArgs() throws {
        let url = try XCTUnwrap(URL(string: "printnote://x-callback-url/action?name=notes_list"))
        XCTAssertEqual(try ExternalURL.parse(url).get(), .action(name: "notes_list", args: [:], callbacks: ExternalCallbacks()))
    }

    func testRejectsBadArgsAndUnsafeCallbacks() throws {
        let notObject = try XCTUnwrap(URL(string: "printnote://action?name=notes_list&args=%5B1%2C2%5D"))
        XCTAssertEqual(ExternalURL.parse(notObject), .failure(.badArgs("{ ... } のオブジェクトにしてください")))
        let broken = try XCTUnwrap(URL(string: "printnote://action?name=notes_list&args=%7Bnope"))
        XCTAssertEqual(ExternalURL.parse(broken), .failure(.badArgs("JSON ではありません")))
        let js = try XCTUnwrap(URL(string: "printnote://action?name=notes_list&x-success=javascript:alert(1)"))
        XCTAssertEqual(ExternalURL.parse(js), .failure(.badCallback("x-success")))
        let noName = try XCTUnwrap(URL(string: "printnote://action?args=%7B%7D"))
        XCTAssertEqual(ExternalURL.parse(noName), .failure(.missing("name")))
    }

    func testOtherLinksAreLeftForOtherHandlers() throws {
        // 共有の受け取り（printnote:// だけ・ほかの host）や、ほかの scheme は扱わない。
        for raw in ["printnote://", "printnote://import", "https://example.com/open?note=1", "other://open?note=1"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(ExternalURL.parse(url), .failure(.notExternalCommand), raw)
        }
    }

    func testCallbackURLKeepsQueryAndEncodesPlus() throws {
        let base = try XCTUnwrap(URL(string: "shortcuts://x-callback-url/ok?run=1"))
        let result = ExternalActionResult(summary: "1+1 を足しました", data: ["id": "x&y"])
        let url = try XCTUnwrap(ExternalURL.successURL(base, result: result))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "run" }?.value, "1")
        XCTAssertEqual(items.first { $0.name == "result" }?.value, "1+1 を足しました")
        XCTAssertEqual(items.first { $0.name == "data" }?.value, #"{"id":"x&y"}"#)
        XCTAssertFalse(url.absoluteString.contains("+"))

        let error = try XCTUnwrap(ExternalURL.errorURL(base, message: "だめ"))
        let errorItems = URLComponents(url: error, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(errorItems.first { $0.name == "errorMessage" }?.value, "だめ")
        XCTAssertEqual(errorItems.first { $0.name == "errorCode" }?.value, "1")
    }

    func testBuiltLinksParseBack() throws {
        let open = try XCTUnwrap(ExternalURL.openLink(note: "n1", page: 2))
        XCTAssertEqual(try ExternalURL.parse(open).get(), .open(note: "n1", page: 2))
        let action = try XCTUnwrap(ExternalURL.actionLink(name: "note_create", args: ["title": "A+B 英単語"], success: "shortcuts://"))
        guard case .action(let name, let args, let callbacks) = try ExternalURL.parse(action).get() else {
            return XCTFail("action ではない")
        }
        XCTAssertEqual(name, "note_create")
        XCTAssertEqual(args, ["title": "A+B 英単語"])
        XCTAssertEqual(callbacks.success?.absoluteString, "shortcuts://")
    }

    // MARK: - 許し方の決まり

    func testPermissionDecisions() {
        typealias P = ExternalAccessPolicy
        // 読むだけはいつでも（リンクで結果を返すときだけ確かめる）。
        for policy in ExternalWritePolicy.allCases {
            XCTAssertEqual(P.decide(readOnly: true, destructive: false, policy: policy, source: .shortcuts), .run)
            XCTAssertEqual(P.decide(readOnly: true, destructive: false, policy: policy, source: .url), .run)
            XCTAssertTrue(P.decide(readOnly: true, destructive: false, policy: policy, source: .url, hasCallback: true).needsConfirmation)
        }
        // しない: 書く命令は断る。
        XCTAssertEqual(P.decide(readOnly: false, destructive: false, policy: .off, source: .shortcuts), .deny(P.deniedMessage))
        XCTAssertEqual(P.decide(readOnly: false, destructive: false, policy: .off, source: .url), .deny(P.deniedMessage))
        // 毎回確認。
        XCTAssertTrue(P.decide(readOnly: false, destructive: false, policy: .ask, source: .shortcuts).needsConfirmation)
        // 許可する: 消す系とリンクからは確かめる。
        XCTAssertEqual(P.decide(readOnly: false, destructive: false, policy: .allow, source: .shortcuts), .run)
        XCTAssertTrue(P.decide(readOnly: false, destructive: true, policy: .allow, source: .shortcuts).needsConfirmation)
        XCTAssertTrue(P.decide(readOnly: false, destructive: false, policy: .allow, source: .url).needsConfirmation)
    }

    func testSettingsDefaultToAskAndPersist() {
        let settings = ExternalAccessSettings(defaults: defaults)
        XCTAssertEqual(settings.writePolicy, .ask)
        settings.writePolicy = .off
        XCTAssertEqual(ExternalAccessSettings(defaults: defaults).writePolicy, .off)
    }

    func testParseArgs() throws {
        XCTAssertEqual(try ExternalActionRunner.parseArgs(nil), [:])
        XCTAssertEqual(try ExternalActionRunner.parseArgs("  "), [:])
        XCTAssertEqual(try ExternalActionRunner.parseArgs(#"{"a":1}"#), ["a": 1])
        XCTAssertThrowsError(try ExternalActionRunner.parseArgs("[1]"))
        XCTAssertThrowsError(try ExternalActionRunner.parseArgs("{"))
    }

    // MARK: - 動かす

    func testReadRunsWithoutConfirmationEvenWhenWritesAreOff() async throws {
        let runner = makeRunner(makeRepo(), policy: .off)
        var asked = 0
        let result = try await runner.run(name: "notes_list", argsJSON: nil, source: .shortcuts) { _ in
            asked += 1
            return true
        }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(result.data?["total"], 2)
        XCTAssertTrue(runner.log.entries.isEmpty)
    }

    func testWritesAreDeniedWhenOff() async throws {
        let repo = makeRepo()
        let runner = makeRunner(repo, policy: .off)
        do {
            _ = try await runner.run(name: "note_rename", args: ["note": "n1", "title": "x"], source: .shortcuts) { _ in true }
            XCTFail("動いてしまった")
        } catch {
            XCTAssertEqual(message(error), ExternalAccessPolicy.deniedMessage)
        }
        XCTAssertEqual(repo.note(id: "n1")?.title, "生物")
    }

    func testURLWritesAlwaysConfirmAndDeclineChangesNothing() async throws {
        let repo = makeRepo()
        let runner = makeRunner(repo, policy: .allow)
        var requests: [ExternalConfirmationRequest] = []
        do {
            _ = try await runner.run(name: "note_rename", args: ["note": "n1", "title": "生物基礎"], source: .url,
                                     callbackTarget: "shortcuts://x-callback-url") { request in
                requests.append(request)
                return false
            }
            XCTFail("やめたのに動いた")
        } catch {
            XCTAssertTrue(error is ExternalActionDeclined)
        }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.source, .url)
        XCTAssertEqual(requests.first?.callbackTarget, "shortcuts://x-callback-url")
        XCTAssertEqual(repo.note(id: "n1")?.title, "生物")
        XCTAssertTrue(runner.log.entries.isEmpty)
    }

    func testDestructiveConfirmsEvenWhenAllowed() async throws {
        let repo = makeRepo()
        let runner = makeRunner(repo, policy: .allow)
        var asked = 0
        _ = try await runner.run(name: "note_trash", args: ["note": "n1"], source: .shortcuts) { request in
            asked += 1
            XCTAssertTrue(request.destructive)
            return true
        }
        XCTAssertEqual(asked, 1)
        XCTAssertNotNil(repo.note(id: "n1")?.secretaryTrashedAt)
    }

    func testRefusesLockedNotesDeviceActionsAndRestore() async throws {
        let runner = makeRunner(makeRepo(), policy: .allow, locked: ["n2"])
        let cases: [(String, SecretaryObject)] = [
            ("note_read", ["note": "n2"]),
            ("open", ["target": "library"]),
            ("restore_snapshot", ["token": "x"]),
            ("no_such_action", [:]),
        ]
        for (name, args) in cases {
            do {
                _ = try await runner.run(name: name, args: args, source: .shortcuts) { _ in true }
                XCTFail("\(name) が動いてしまった")
            } catch {
                XCTAssertFalse(message(error).isEmpty)
            }
        }
    }

    // MARK: - 記録と元に戻す

    func testUndoOrderAndUndoOfUndo() async throws {
        let repo = makeRepo()
        let runner = makeRunner(repo, policy: .allow)
        let rename = try await runner.run(name: "note_rename", args: ["note": "n1", "title": "生物基礎"], source: .shortcuts) { _ in true }
        let add = try await runner.run(name: "text_add", args: ["note": "n1", "page": 1, "text": "呼吸"], source: .shortcuts) { _ in true }
        let renameID = try XCTUnwrap(rename.logEntryID)
        let addID = try XCTUnwrap(add.logEntryID)
        XCTAssertEqual(runner.log.entries.map(\.id), [addID, renameID])
        XCTAssertEqual(repo.note(id: "n1")?.title, "生物基礎")
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes.count, 1)

        // あとから同じノートを変えたので、古いほうは先に戻せない。
        XCTAssertEqual(ExternalActionLog.blocker(for: renameID, in: runner.log.entries)?.id, addID)
        XCTAssertThrowsError(try runner.undo(renameID))

        try runner.undo(addID)
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes.count, 0)
        XCTAssertEqual(runner.log.entry(addID)?.undone, true)
        // 「元に戻す」の記録は、古い変更を戻すのを邪魔しない。
        XCTAssertNil(ExternalActionLog.blocker(for: renameID, in: runner.log.entries))
        try runner.undo(renameID)
        XCTAssertEqual(repo.note(id: "n1")?.title, "生物")

        // 戻したことも戻せる（いちばん新しい「元に戻す」から）。
        let undoOfRename = try XCTUnwrap(runner.log.entries.first)
        XCTAssertEqual(undoOfRename.undoOf, renameID)
        XCTAssertEqual(undoOfRename.source, .undo)
        try runner.undo(undoOfRename.id)
        XCTAssertEqual(repo.note(id: "n1")?.title, "生物基礎")
        XCTAssertEqual(runner.log.entry(renameID)?.undone, false)
        XCTAssertThrowsError(try runner.undo(undoOfRename.id), "2回は戻せない")
    }

    func testUndoingCreatedNoteMovesItToTrash() async throws {
        let repo = makeRepo()
        let runner = makeRunner(repo, policy: .allow)
        let created = try await runner.run(name: "note_create", args: ["title": "英単語"], source: .shortcuts) { _ in true }
        let id = try XCTUnwrap(created.data?["id"]?.string)
        XCTAssertNil(repo.note(id: id)?.secretaryTrashedAt)
        try runner.undo(try XCTUnwrap(created.logEntryID))
        XCTAssertNotNil(repo.note(id: id)?.secretaryTrashedAt)
    }

    func testLogPersistsAndReloads() async throws {
        let url = tempURL()
        let repo = makeRepo()
        let runner = makeRunner(repo, policy: .allow, logURL: url)
        let result = try await runner.run(name: "note_rename", args: ["note": "n1", "title": "生物基礎"], source: .url) { _ in true }
        let reloaded = ExternalActionLog(url: url)
        XCTAssertEqual(reloaded.entries, runner.log.entries)
        XCTAssertEqual(reloaded.entries.first?.id, result.logEntryID)
        XCTAssertEqual(reloaded.entries.first?.source, .url)
        XCTAssertTrue(reloaded.entries.first?.canUndo == true)

        // 読み直した記録からも戻せる。
        let fixed = now
        let second = ExternalActionRunner(repo: repo, log: reloaded, settings: ExternalAccessSettings(defaults: defaults),
                                          isLocked: { _ in false }, clock: { fixed })
        try second.undo(try XCTUnwrap(result.logEntryID))
        XCTAssertEqual(repo.note(id: "n1")?.title, "生物")
    }

    func testTrimKeepsNewestAndDropsOldSnapshotsFirst() {
        let part: SecretaryJSON = ["t": "doc", "id": "n1", "exists": true, "values": ["title": .string(String(repeating: "あ", count: 300))]]
        let list = (0..<10).map { i in
            ExternalActionLogEntry(id: "e\(i)", at: now, source: .shortcuts, action: "note_rename", title: "t", summary: "s",
                                   parts: [part])
        }
        let counted = ExternalActionLog.trimmed(list, maxCount: 4, maxBytes: .max)
        XCTAssertEqual(counted.map(\.id), ["e0", "e1", "e2", "e3"])

        let size = list[0].partsByteCount
        let sized = ExternalActionLog.trimmed(list, maxCount: 10, maxBytes: size * 3)
        XCTAssertEqual(sized.count, 10)
        XCTAssertEqual(sized.filter { !$0.parts.isEmpty }.map(\.id), ["e0", "e1", "e2"])
        XCTAssertFalse(sized[9].canUndo)
    }

    // MARK: - 読むための道具

    func testSearchSkipsTrashAndLockedContent() {
        let notes = makeRepo().allNotes()
        let hits = ExternalNoteCatalog.search("光合成", in: notes, locked: ["n2"])
        XCTAssertEqual(hits.map(\.noteID), ["n1"])
        XCTAssertEqual(hits.first?.page, 2)
        XCTAssertTrue(hits.first?.snippet.contains("光合成") == true)
        // 題に当たったロックのノートは、題だけ出す。
        let titleHits = ExternalNoteCatalog.search("日記", in: notes, locked: ["n2"])
        XCTAssertEqual(titleHits, [ExternalSearchHit(noteID: "n2", title: "日記", page: nil, snippet: "日記")])
        XCTAssertTrue(ExternalNoteCatalog.format([], query: "x").contains("見つかりません"))
    }

    func testMatchingAndText() {
        let notes = makeRepo().allNotes()
        XCTAssertEqual(ExternalNoteCatalog.matching("", in: notes).map(\.id), ["n1", "n2"])
        XCTAssertEqual(ExternalNoteCatalog.matching("せいぶつ", in: notes).map(\.id), [])
        XCTAssertEqual(ExternalNoteCatalog.matching("生物", in: notes).map(\.id), ["n1"])
        let doc = notes.first { $0.id == "n1" }!
        let text = ExternalNoteCatalog.text(of: doc)
        XCTAssertTrue(text.hasPrefix("生物"))
        XCTAssertTrue(text.contains("— 2 ページ —"))
        XCTAssertTrue(text.contains("光合成の仕組み"))
        XCTAssertEqual(ExternalNoteCatalog.text(of: doc, page: 1), "")
    }
}
