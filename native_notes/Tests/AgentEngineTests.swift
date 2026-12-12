import XCTest
@testable import PrintNoteNotes

/// にせの AI（決まった返事を順に返す。通信はしない）。
final class FakeAgentModel: AgentLanguageModel, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private var prompts: [String] = []
    let isConfigured = true

    init(_ replies: [String]) {
        self.replies = replies
    }

    func complete(_ prompt: String) async throws -> String {
        lock.withLock {
            prompts.append(prompt)
            if replies.isEmpty { return #"{"say":"おわりました","actions":[],"done":true}"# }
            return replies.removeFirst()
        }
    }

    var recordedPrompts: [String] { lock.withLock { prompts } }
}

/// エージェント: 返事の読み取り・権限の判断・依頼文・履歴の保存と戻す順・依頼の流れ（にせの AI とメモリのノートで）。
@MainActor
final class AgentEngineTests: XCTestCase {
    /// 2026-12-12 12:00:00（日本時間）。
    private let base = Date(timeIntervalSince1970: 1_797_044_400)

    private final class ModeBox {
        var mode: AgentPermissionMode
        init(_ mode: AgentPermissionMode) { self.mode = mode }
    }

    private func makeNotes() -> InMemorySecretaryRepository {
        var doc = StudyDocument.blank(title: "数学", now: base.addingTimeInterval(-3600), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1")]
        doc.pages[0].textNotes = [TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                                           text: "二次関数", color: TextNote.defaultColor, fontSize: 34.72)]
        let other = StudyDocument.blank(title: "英語", now: base.addingTimeInterval(-7200), id: "n2")
        return InMemorySecretaryRepository([doc, other])
    }

    private func makeEngine(_ repo: InMemorySecretaryRepository, replies: [String], mode: ModeBox,
                            history: AgentHistoryStore? = nil) -> (AgentEngine, FakeAgentModel, AgentHistoryStore) {
        let model = FakeAgentModel(replies)
        let store = history ?? AgentHistoryStore(fileURL: nil)
        let now = base
        let context = AgentContext(noteID: "n1", pageIndex: 1, selectedText: "二次関数", repo: repo, history: store,
                                   model: model, registry: { SecretaryActionRegistry.standard() },
                                   mode: { mode.mode }, prepare: {},
                                   pageImages: { _, pages in pages.map { _ -> Data? in nil } }, clock: { now })
        return (AgentEngine(context: context), model, store)
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    /// 確認待ちになるまで待つ（にせの AI は別のスレッドで返事するので、少しずつ待つ）。
    private func waitForQuestion(_ engine: AgentEngine) async throws {
        for _ in 0..<300 {
            if engine.isWaitingForAnswer { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("確認待ちになりませんでした")
    }

    private func lastConfirmID(_ engine: AgentEngine) -> String? {
        engine.items.last { item in
            if case .confirm = item.kind { return true }
            return false
        }?.id
    }

    private func steps(_ engine: AgentEngine) -> [AgentStepInfo] {
        engine.items.compactMap { item in
            if case .step(let s) = item.kind { return s }
            return nil
        }
    }

    // MARK: - 返事の読み取り

    func testParsesBareJSON() {
        let reply = AgentReplyParser.parse(#"{"say":"読みます","actions":[{"name":"note_read","args":{"note":"n1"}}],"done":false}"#)
        XCTAssertTrue(reply.structured)
        XCTAssertEqual(reply.say, "読みます")
        XCTAssertEqual(reply.actions, [AgentActionCall(name: "note_read", args: ["note": "n1"])])
        XCTAssertFalse(reply.done)
    }

    func testParsesFencedJSONWithProseAround() {
        let text = """
        わかりました。次のようにします。
        ```json
        {"say": "題を変えます", "actions": [{"name": "note_rename", "args": {"note": "n1", "title": "数学 {改}"}}], "done": true}
        ```
        以上です。
        """
        let reply = AgentReplyParser.parse(text)
        XCTAssertEqual(reply.say, "題を変えます")
        XCTAssertEqual(reply.actions.first?.args["title"], "数学 {改}")
        XCTAssertTrue(reply.done)
    }

    func testParsesObjectInsideTextAndTrailingCommas() {
        let text = #"考えた結果: {"say":"OK","actions":[{"name":"page_add","args":{"note":"n1","at":2,},},],} おわり"#
        let reply = AgentReplyParser.parse(text)
        XCTAssertTrue(reply.structured)
        XCTAssertEqual(reply.actions.first?.name, "page_add")
        XCTAssertEqual(reply.actions.first?.args["at"], .number(2))
        // done が無ければ、命令があるときは「続く」。
        XCTAssertFalse(reply.done)
    }

    func testBracesAndQuotesInsideStringsDoNotConfuseTheScanner() {
        let text = #"{"say":"「}」と \"{\" を含む","actions":[],"done":true}"#
        let reply = AgentReplyParser.parse(text)
        XCTAssertTrue(reply.structured)
        XCTAssertEqual(reply.say, #"「}」と "{" を含む"#)
        XCTAssertTrue(reply.actions.isEmpty)
    }

    func testAcceptsAliasesAndStringArgs() {
        let text = #"{"message":"やります","actions":[{"action":"note_rename","arguments":"{\"note\":\"n1\",\"title\":\"x\"}"}],"done":"true"}"#
        let reply = AgentReplyParser.parse(text)
        XCTAssertEqual(reply.say, "やります")
        XCTAssertEqual(reply.actions, [AgentActionCall(name: "note_rename", args: ["note": "n1", "title": "x"])])
        XCTAssertTrue(reply.done)
    }

    func testPlainTextBecomesSayAndDoesNothing() {
        let reply = AgentReplyParser.parse("  ごめんなさい、わかりませんでした。 ")
        XCTAssertFalse(reply.structured)
        XCTAssertEqual(reply.say, "ごめんなさい、わかりませんでした。")
        XCTAssertTrue(reply.actions.isEmpty)
        XCTAssertTrue(reply.done)
        // 返事の形でない JSON も、命令としては使わない。
        let other = AgentReplyParser.parse(#"{"foo": 1}"#)
        XCTAssertFalse(other.structured)
        XCTAssertTrue(other.actions.isEmpty)
    }

    func testSkipsBrokenCandidateAndUsesNextOne() {
        let text = #"{壊れた} それから {"say":"二つ目","actions":[]}"#
        let reply = AgentReplyParser.parse(text)
        XCTAssertEqual(reply.say, "二つ目")
        XCTAssertTrue(reply.done)
    }

    func testRemovingTrailingCommasKeepsStrings() {
        XCTAssertEqual(AgentReplyParser.removingTrailingCommas(#"{"a":[1,2,],"b":"x, }",}"#), #"{"a":[1,2],"b":"x, }"}"#)
    }

    // MARK: - 権限の判断

    func testPermissionDecisions() {
        func d(_ m: AgentPermissionMode, ro: Bool = false, destructive: Bool = false, undoable: Bool = true,
               warned: Bool = false) -> AgentDecision {
            AgentPolicy.decide(mode: m, readOnly: ro, destructive: destructive, undoable: undoable, warnedThisRun: warned)
        }
        // 読むだけの命令は、どのモードでもすぐ動く。
        for m in AgentPermissionMode.allCases { XCTAssertEqual(d(m, ro: true), .run) }
        // 読むだけモード: 変える命令は断る。
        if case .refuse = d(.readOnly) {} else { XCTFail("読むだけモードは断るはず") }
        // 1つずつ確認: いつも聞く。
        XCTAssertEqual(d(.confirmEach), .confirm)
        XCTAssertEqual(d(.confirmEach, destructive: true), .confirm)
        // 任せる: ふつうの変更は動く。消す系・戻せない変更は聞く。
        XCTAssertEqual(d(.auto), .run)
        XCTAssertEqual(d(.auto, destructive: true), .confirm)
        XCTAssertEqual(d(.auto, undoable: false), .confirm)
        // 全部任せる: 消す系は依頼ごとに1回だけ警告。
        XCTAssertEqual(d(.full), .run)
        XCTAssertEqual(d(.full, destructive: true), .warnOnce)
        XCTAssertEqual(d(.full, destructive: true, warned: true), .run)
        XCTAssertEqual(d(.full, undoable: false), .warnOnce)
    }

    func testModeIsStoredInDefaults() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "agent-tests-\(UUID().uuidString)"))
        XCTAssertEqual(AgentSettings.mode(defaults: defaults), .confirmEach)
        AgentSettings.setMode(.auto, defaults: defaults)
        XCTAssertEqual(AgentSettings.mode(defaults: defaults), .auto)
        defaults.set("bogus", forKey: AgentSettings.modeKey)
        XCTAssertEqual(AgentSettings.mode(defaults: defaults), .confirmEach)
        XCTAssertEqual(AgentPermissionMode.allCases.map(\.label), ["読むだけ", "1つずつ確認", "任せる", "全部任せる"])
    }

    // MARK: - 命令の一覧と依頼文

    func testCatalogUsesRegistryGenerically() {
        var registry = SecretaryActionRegistry.standard()
        registry.definitions.append(SecretaryActionDefinition(
            name: "zz_custom", description: "テスト用の命令", args: ["x": .string("値", required: true)]))
        registry.handlers["zz_custom"] = { _, _ in .read(SecretaryActionOutcome("ok")) }
        // 実行のしかたが無い命令は出さない。
        registry.definitions.append(SecretaryActionDefinition(name: "zz_nohandler", description: "なし", args: [:]))

        let defs = AgentEngine.availableDefinitions(registry)
        let names = Set(defs.map(\.name))
        XCTAssertTrue(names.contains("zz_custom"))
        XCTAssertFalse(names.contains("zz_nohandler"))
        XCTAssertFalse(names.contains("restore_snapshot"))
        XCTAssertFalse(defs.contains { $0.needsDevice })
        // 表の命令（端末を選ぶもの・除外以外）は、すべて一覧に入る。
        let expected = registry.definitions.filter {
            !$0.needsDevice && registry.handlers[$0.name] != nil && !AgentEngine.excludedActions.contains($0.name)
        }.count
        XCTAssertEqual(defs.count, expected)

        let situation = AgentSituation(now: base, noteID: "n1", noteTitle: "数学", pageNumber: 2, pageID: "p1",
                                       pageCount: 2, selectedText: "二次関数", mode: .auto)
        let prompt = AgentPrompt.build(definitions: defs, situation: situation,
                                       turns: [AgentTurn(role: .user, text: "整理して")], stepsLeft: 8)
        XCTAssertTrue(prompt.contains("- zz_custom [変更]: テスト用の命令"))
        XCTAssertTrue(prompt.contains("x (string・必須): 値"))
        XCTAssertTrue(prompt.contains("[読むだけ]"))
        XCTAssertTrue(prompt.contains("2026-12-12（土）"))
        XCTAssertTrue(prompt.contains("「数学」（id: n1、全2ページ）"))
        XCTAssertTrue(prompt.contains("2ページ目（page id: p1）"))
        XCTAssertTrue(prompt.contains("二次関数"))
        XCTAssertTrue(prompt.contains("任せる"))
        XCTAssertTrue(prompt.contains("【本人】\n整理して"))
        if let trash = defs.first(where: { $0.name == "note_trash" }) {
            XCTAssertTrue(AgentPrompt.catalogLine(trash).contains("[変更・消す系]"))
        }
    }

    func testHistoryInPromptKeepsNewestWithinBudget() {
        let turns = (0..<50).map { AgentTurn(role: .results, text: "結果\($0) " + String(repeating: "あ", count: 100)) }
        let text = AgentPrompt.history(turns, budget: 1_000)
        XCTAssertTrue(text.contains("結果49"))
        XCTAssertFalse(text.contains("結果0 "))
        XCTAssertTrue(text.hasPrefix("（これより前のやりとりは省略）"))
    }

    func testResultLineClipsLongData() {
        let data: SecretaryObject = ["text": .string(String(repeating: "x", count: 20_000))]
        let line = AgentPrompt.resultLine(name: "note_read", ok: true, summary: "読みました", data: data)
        XCTAssertTrue(line.hasPrefix("note_read: 成功 — 読みました"))
        XCTAssertLessThan(line.count, AgentPrompt.resultLimit + 200)
        XCTAssertTrue(line.hasSuffix("…（以下省略）"))
    }

    // MARK: - 履歴の保存と戻す順

    private func entry(_ id: String, run: String, at offset: TimeInterval, undone: Bool = false) -> AgentHistoryEntry {
        var e = AgentHistoryEntry(id: id, runID: run, request: "依頼\(run)", action: "note_rename", title: "題を変える",
                                  detail: "a→b", summary: "変えました", at: base.addingTimeInterval(offset),
                                  snapshots: [["t": "doc", "id": "n1", "exists": true, "values": ["title": "数学"]]],
                                  noteIDs: ["n1"])
        e.undone = undone
        return e
    }

    func testHistoryPersistenceRoundTrip() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = AgentHistoryStore(fileURL: url)
        store.append(entry("a", run: "r1", at: 0))
        store.append(entry("b", run: "r1", at: 1))
        store.append(entry("c", run: "r2", at: 2, undone: true))
        store.flush()

        let reloaded = AgentHistoryStore(fileURL: url)
        XCTAssertEqual(reloaded.entries, store.entries)
        XCTAssertEqual(reloaded.entries.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(reloaded.entries[0].at, base)
        XCTAssertEqual(reloaded.runs.map(\.runID), ["r2", "r1"])
        XCTAssertEqual(reloaded.runs.last?.entries.map(\.id), ["a", "b"])
        XCTAssertEqual(reloaded.lastUndoableRun?.runID, "r1")

        reloaded.clear()
        reloaded.flush()
        XCTAssertTrue(AgentHistoryStore(fileURL: url).entries.isEmpty)
    }

    func testHistoryIsCappedAt300() {
        let store = AgentHistoryStore(fileURL: nil)
        for i in 0..<(AgentHistoryStore.maxEntries + 5) {
            store.append(entry("e\(i)", run: "r", at: TimeInterval(i)))
        }
        XCTAssertEqual(store.entries.count, AgentHistoryStore.maxEntries)
        XCTAssertEqual(store.entries.first?.id, "e5")
    }

    func testUndoOrderIsNewestFirstAndSkipsUndone() {
        let list = [entry("a", run: "r", at: 0), entry("b", run: "r", at: 5), entry("c", run: "r", at: 5),
                    entry("d", run: "r", at: 9, undone: true)]
        XCTAssertEqual(AgentHistoryStore.undoOrder(list), ["c", "b", "a"])
    }

    func testUndoRunRestoresOriginalAndRedoReappliesStep() async throws {
        let repo = makeNotes()
        let replies = [
            #"{"say":"2回変えます","actions":[{"name":"note_rename","args":{"note":"n1","title":"A"}},{"name":"note_rename","args":{"note":"n1","title":"B"}}],"done":true}"#,
        ]
        let (engine, _, history) = makeEngine(repo, replies: replies, mode: ModeBox(.auto))
        await engine.send("題を変えて")?.value
        XCTAssertEqual(repo.note(id: "n1")?.title, "B")
        XCTAssertEqual(history.entries.count, 2)
        let runID = try XCTUnwrap(history.entries.first?.runID)
        XCTAssertTrue(history.entries.allSatisfy { $0.runID == runID && $0.request == "題を変えて" })
        XCTAssertTrue(history.hasLaterChanges(after: history.entries[0].id))

        // 新しい方だけ戻す → A。
        let second = history.entries[1].id
        try history.undo(second, repo: repo, now: base)
        XCTAssertEqual(repo.note(id: "n1")?.title, "A")
        XCTAssertTrue(history.entry(second)?.undone == true)
        XCTAssertThrowsError(try history.undo(second, repo: repo, now: base))
        // やり直す → B。
        try history.redo(second, repo: repo, now: base)
        XCTAssertEqual(repo.note(id: "n1")?.title, "B")

        // 依頼をまとめて戻す（新しい順）→ 元の「数学」。
        let count = try history.undoRun(runID, repo: repo, now: base)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertNil(history.lastUndoableRun)
        XCTAssertNil(try history.undoLastRun(repo: repo, now: base))
    }

    // MARK: - 依頼の流れ

    func testReadThenWriteInAutoModeFeedsResultsBack() async throws {
        let repo = makeNotes()
        let replies = [
            #"{"say":"まず読みます","actions":[{"name":"note_read","args":{"note":"n1"}}],"done":false}"#,
            #"{"say":"まとめを足しました","actions":[{"name":"text_add","args":{"note":"n1","page":2,"text":"まとめ"}}],"done":true}"#,
        ]
        let (engine, model, history) = makeEngine(repo, replies: replies, mode: ModeBox(.auto))
        await engine.send("このノートを整理して")?.value

        XCTAssertFalse(engine.isRunning)
        let prompts = model.recordedPrompts
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts[0].contains("このノートを整理して"))
        XCTAssertTrue(prompts[0].contains("2ページ目（page id: p1）"))
        // 2回目の依頼文には、読んだ結果が入っている。
        XCTAssertTrue(prompts[1].contains("note_read: 成功"))
        XCTAssertTrue(prompts[1].contains("二次関数"))

        let page = try XCTUnwrap(repo.note(id: "n1")?.pages[1])
        XCTAssertEqual(page.textNotes.map(\.text), ["まとめ"])
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries.first?.action, "text_add")
        XCTAssertEqual(history.entries.first?.noteIDs, ["n1"])
        XCTAssertEqual(steps(engine).map(\.name), ["note_read", "text_add"])
        XCTAssertEqual(steps(engine).last?.historyID, history.entries.first?.id)

        // 会話の行から戻すと、足したテキストボックスが消える。
        try engine.undo(historyID: try XCTUnwrap(history.entries.first?.id))
        XCTAssertEqual(repo.note(id: "n1")?.pages[1].textNotes.count, 0)
    }

    func testConfirmEachWaitsForRunButton() async throws {
        let repo = makeNotes()
        let replies = [#"{"say":"題を変えます","actions":[{"name":"note_rename","args":{"note":"n1","title":"数学II"}}],"done":true}"#]
        let (engine, _, history) = makeEngine(repo, replies: replies, mode: ModeBox(.confirmEach))
        let task = engine.send("題を数学IIに")
        try await waitForQuestion(engine)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学", "確認の前には変えない")
        let id = try XCTUnwrap(lastConfirmID(engine))
        engine.answer(id, approve: true)
        await task?.value
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学II")
        XCTAssertEqual(history.entries.count, 1)
        if case .confirm(let info)? = engine.items.first(where: { $0.id == id })?.kind {
            XCTAssertEqual(info.state, .approved)
            XCTAssertEqual(info.detail, "「数学」→「数学II」")
        } else {
            XCTFail("確認の行がありません")
        }
    }

    func testDeclineStopsTheRequest() async throws {
        let repo = makeNotes()
        let replies = [#"{"say":"2つします","actions":[{"name":"note_rename","args":{"note":"n1","title":"x"}},{"name":"note_rename","args":{"note":"n2","title":"y"}}],"done":true}"#]
        let (engine, model, history) = makeEngine(repo, replies: replies, mode: ModeBox(.confirmEach))
        let task = engine.send("変えて")
        try await waitForQuestion(engine)
        engine.answer(try XCTUnwrap(lastConfirmID(engine)), approve: false)
        await task?.value
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertEqual(repo.note(id: "n2")?.title, "英語", "やめたあとの命令は実行しない")
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(model.recordedPrompts.count, 1)
    }

    func testReadOnlyModeRefusesWrites() async throws {
        let repo = makeNotes()
        let replies = [#"{"say":"ゴミ箱へ","actions":[{"name":"note_trash","args":{"note":"n1"}}],"done":true}"#,
                       #"{"say":"読むだけなので変えませんでした","actions":[],"done":true}"#]
        let (engine, model, history) = makeEngine(repo, replies: replies, mode: ModeBox(.readOnly))
        await engine.send("消して")?.value
        XCTAssertNil(repo.note(id: "n1")?.secretaryTrashedAt)
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(steps(engine).first?.ok, false)
        // 断った理由を AI に返して、もう一度答えさせる。
        XCTAssertEqual(model.recordedPrompts.count, 2)
        XCTAssertTrue(model.recordedPrompts[1].contains("読むだけ"))
    }

    func testFullModeWarnsOnceForDestructive() async throws {
        let repo = makeNotes()
        let replies = [#"{"say":"2冊ゴミ箱へ","actions":[{"name":"note_trash","args":{"note":"n1"}},{"name":"note_trash","args":{"note":"n2"}}],"done":true}"#]
        let (engine, _, history) = makeEngine(repo, replies: replies, mode: ModeBox(.full))
        let task = engine.send("両方消して")
        try await waitForQuestion(engine)
        let id = try XCTUnwrap(lastConfirmID(engine))
        if case .confirm(let info)? = engine.items.first(where: { $0.id == id })?.kind {
            XCTAssertTrue(info.isWarning)
        }
        engine.answer(id, approve: true)
        await task?.value
        XCTAssertNotNil(repo.note(id: "n1")?.secretaryTrashedAt)
        XCTAssertNotNil(repo.note(id: "n2")?.secretaryTrashedAt)
        XCTAssertEqual(history.entries.count, 2)
        let confirms = engine.items.filter { if case .confirm = $0.kind { return true } else { return false } }
        XCTAssertEqual(confirms.count, 1, "警告は依頼ごとに1回だけ")
    }

    func testStopWhileWaitingChangesNothing() async throws {
        let repo = makeNotes()
        let replies = [#"{"say":"変えます","actions":[{"name":"note_rename","args":{"note":"n1","title":"x"}}],"done":true}"#]
        let (engine, _, history) = makeEngine(repo, replies: replies, mode: ModeBox(.confirmEach))
        let task = engine.send("変えて")
        try await waitForQuestion(engine)
        engine.stop()
        await task?.value
        XCTAssertFalse(engine.isRunning)
        XCTAssertFalse(engine.isWaitingForAnswer)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testUnknownActionAndBadArgsAreReportedToTheModel() async {
        let repo = makeNotes()
        let replies = [
            #"{"say":"やります","actions":[{"name":"launch_rocket","args":{}},{"name":"note_rename","args":{"note":"n1"}}],"done":true}"#,
            #"{"say":"できませんでした","actions":[],"done":true}"#,
        ]
        let (engine, model, history) = makeEngine(repo, replies: replies, mode: ModeBox(.auto))
        await engine.send("ロケットを飛ばして")?.value
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(steps(engine).map(\.ok), [false, false])
        let second = model.recordedPrompts.last ?? ""
        XCTAssertTrue(second.contains("使えない命令です: launch_rocket"))
        XCTAssertTrue(second.contains("引数「title」が必要です"))
    }

    func testStopsAfterStepLimit() async {
        let repo = makeNotes()
        let loop = #"{"say":"","actions":[{"name":"notes_list","args":{}}],"done":false}"#
        let (engine, model, _) = makeEngine(repo, replies: Array(repeating: loop, count: 20), mode: ModeBox(.auto))
        await engine.send("ずっと調べて")?.value
        XCTAssertEqual(model.recordedPrompts.count, AgentEngine.maxSteps)
        if case .notice(let text, _)? = engine.items.last?.kind {
            XCTAssertTrue(text.contains("上限"))
        } else {
            XCTFail("上限のお知らせがありません")
        }
    }

    func testSymbolsFollowNames() {
        XCTAssertEqual(AgentSymbols.symbol(for: "note_trash", readOnly: false, destructive: true), "trash")
        XCTAssertEqual(AgentSymbols.symbol(for: "note_read", readOnly: true, destructive: false), "eye")
        XCTAssertEqual(AgentSymbols.symbol(for: "text_add", readOnly: false, destructive: false), "character.textbox")
        XCTAssertEqual(AgentSymbols.symbol(for: "outline_add", readOnly: false, destructive: false), "list.bullet.indent")
        XCTAssertEqual(AgentSymbols.symbol(for: "something_new", readOnly: false, destructive: false), "gearshape")
    }
}
