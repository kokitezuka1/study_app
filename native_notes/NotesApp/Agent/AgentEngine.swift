import Foundation

// MARK: - AI とのやりとりの口

/// エージェントが使う AI（依頼文を渡して、返事の文を受け取る）。テストではにせものに替える。
protocol AgentLanguageModel: Sendable {
    /// サーバーの設定があるか。
    var isConfigured: Bool { get }
    func complete(_ prompt: String) async throws -> String
    /// ページの絵（JPEG）をつけて頼む。
    func complete(_ prompt: String, images: [Data]) async throws -> String
}

extension AgentLanguageModel {
    /// 絵を受け取れない AI は、文だけで頼む。
    func complete(_ prompt: String, images: [Data]) async throws -> String {
        try await complete(prompt)
    }
}

/// 自宅サーバーの AI 中継（設定の画面で入れたアドレスと合言葉を使う。ここには何も書かない）。
struct HomeServerAgentModel: AgentLanguageModel {
    /// 使う設定（呼ぶたびに読む。AI の設定を入れたら、画面を開き直さなくても効く）。
    private let settings: @Sendable () -> AIServerSettings
    private let makeClient: @Sendable (AIServerSettings) -> AIClient

    /// 既定は AI の設定（AISettingsStore.load。空の欄は共通の設定・ほかの機能・組み込みの値）。
    init(settings: @escaping @Sendable () -> AIServerSettings = { AISettingsStore.load() }) {
        self.settings = settings
        makeClient = { AIClient(settings: $0) }
    }

    /// 決まった送り口で使う（テスト用）。
    init(client: AIClient) {
        let fixed = client.settings
        settings = { fixed }
        makeClient = { _ in client }
    }

    var isConfigured: Bool { settings().hasAI }

    func complete(_ prompt: String) async throws -> String {
        try await complete(prompt, images: [])
    }

    func complete(_ prompt: String, images: [Data]) async throws -> String {
        try await makeClient(settings()).generate(Self.request(prompt: prompt, images: images))
    }

    /// サーバーに送る依頼（ページの絵は images に JPEG で入れる。送るときに base64 になる）。
    nonisolated static func request(prompt: String, images: [Data]) -> AIGenerateRequest {
        var request = AIGenerateRequest(prompt: prompt)
        request.images = Array(images.prefix(AgentLookTool.maxImagesPerTurn))
        request.json = true
        request.schema = AgentPrompt.replySchema
        request.model = .sonnet
        request.lean = true
        request.timeout = images.isEmpty ? 180 : 240
        return request
    }
}

// MARK: - エンジン

/// 依頼を受けて、AI に命令を選ばせ、権限のモードに従って実行し、結果を AI に返す、をくり返す。
/// - 読むだけの命令はすぐ実行して、結果（短く切ったもの）を次の番で AI に渡す。
/// - データを変える命令は、実行の直前に控えを取って履歴に残す（履歴からいつでも戻せる）。
/// - 確認が要る命令は、画面の「実行 / やめる」を待つ。止めるボタンで、待ちも含めてすぐ止まる。
@MainActor
final class AgentEngine {
    /// AI に返事させる回数の上限（1依頼あたり）。
    nonisolated static let maxSteps = 8
    /// 1回の返事で実行する命令の上限。
    nonisolated static let maxActionsPerReply = 6
    /// エージェントには渡さない命令（秘書の控えの仕組みを使うもの・端末を選ぶもの）。
    nonisolated static let excludedActions: Set<String> = ["restore_snapshot", "devices_list"]

    let context: AgentContext
    var repo: SecretaryNoteRepository { context.repo }
    var history: AgentHistoryStore { context.history }

    /// 画面を描き直す合図。
    var onChange: (@MainActor () -> Void)?

    private(set) var items: [AgentItem] = []
    private(set) var isRunning = false
    /// 動いている間の、いま何をしているか（「考えています…」など）。
    private(set) var status: String?

    private var turns: [AgentTurn] = []
    private var task: Task<Void, Never>?
    private var waiters: [String: CheckedContinuation<Bool, Never>] = [:]
    private var serial = 0
    private var warnedThisRun = false
    /// 次の番の依頼につけるページの絵（その番だけ。送ったら空にする）。
    private var pendingLooks: [AgentPageLook] = []

    init(context: AgentContext) {
        self.context = context
    }

    // MARK: 命令の一覧

    /// エージェントが使える命令（表に増えた命令も、そのまま入る）。
    static func availableDefinitions(_ registry: SecretaryActionRegistry) -> [SecretaryActionDefinition] {
        registry.definitions.filter { def in
            !def.needsDevice && !excludedActions.contains(def.name) && registry.handlers[def.name] != nil
        }
    }

    // MARK: 状況

    func situation() -> AgentSituation {
        var s = AgentSituation(now: context.clock(), mode: context.mode())
        s.selectedText = context.selectedText
        guard let noteID = context.noteID else { return s }
        s.noteID = noteID
        if let doc = repo.note(id: noteID) {
            s.noteTitle = doc.title
            s.pageCount = doc.pages.count
            if let index = context.pageIndex, doc.pages.indices.contains(index) {
                s.pageNumber = index + 1
                s.pageID = doc.pages[index].id
            }
        } else if let index = context.pageIndex {
            s.pageNumber = index + 1
        }
        return s
    }

    // MARK: 依頼

    /// 依頼を送る。動いている間は受けない。動きの Task を返す（テストで終わりを待つため）。
    @discardableResult
    func send(_ text: String) -> Task<Void, Never>? {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isRunning else { return nil }
        isRunning = true
        warnedThisRun = false
        pendingLooks.removeAll()
        let runID = Self.makeRunID(now: context.clock())
        append(.user(request))
        turns.append(AgentTurn(role: .user, text: request))
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(request: request, runID: runID)
        }
        self.task = task
        return task
    }

    /// 止める（考えている途中でも、確認を待っている途中でも）。
    func stop() {
        guard isRunning else { return }
        task?.cancel()
        for (id, waiter) in waiters {
            setConfirmState(id, .declined)
            waiter.resume(returning: false)
        }
        waiters.removeAll()
        status = "止めています…"
        changed()
    }

    /// 会話を新しくする（動いていないときだけ）。
    func reset() {
        guard !isRunning else { return }
        items.removeAll()
        turns.removeAll()
        changed()
    }

    /// 確認の行の「実行」「やめる」。
    func answer(_ itemID: String, approve: Bool) {
        guard let waiter = waiters.removeValue(forKey: itemID) else { return }
        setConfirmState(itemID, approve ? .approved : .declined)
        waiter.resume(returning: approve)
    }

    /// 確認を待っている行があるか。
    var isWaitingForAnswer: Bool { !waiters.isEmpty }

    // MARK: 流れ

    private func run(request: String, runID: String) async {
        defer { finish() }
        let registry = context.registry()
        // 秘書の命令の表に、エージェントだけの「ページを見る」を足す。
        let definitions = Self.availableDefinitions(registry) + [AgentLookTool.definition]
        let allowed = Set(definitions.map(\.name))

        for step in 0..<Self.maxSteps {
            if Task.isCancelled { break }
            // 依頼の最初の番には、見ているページの絵をつける（手書きや図も見えるように）。
            if step == 0 { await attachCurrentPage() }
            if Task.isCancelled { break }
            setStatus("考えています…")
            let looks = pendingLooks
            pendingLooks.removeAll()
            let prompt = AgentPrompt.build(definitions: definitions, situation: situation(), turns: turns,
                                           stepsLeft: Self.maxSteps - step, looks: looks)
            let raw: String
            do {
                raw = try await context.model.complete(prompt, images: looks.map(\.image))
            } catch {
                if Task.isCancelled || error is CancellationError { break }
                append(.notice(Self.message(for: error), isError: true))
                return
            }
            if Task.isCancelled { break }

            let reply = AgentReplyParser.parse(raw)
            if !reply.say.isEmpty {
                append(.assistant(reply.say))
            } else if reply.actions.isEmpty {
                append(.notice("AI の返事を読めませんでした。言い方を変えてもう一度頼んでください。", isError: true))
            }
            turns.append(AgentTurn(role: .assistant, text: AgentPrompt.assistantRecord(reply)))
            if reply.actions.isEmpty { return }

            var lines: [String] = []
            var needsFollowUp = !reply.done
            var stoppedByUser = false
            for (index, call) in reply.actions.prefix(Self.maxActionsPerReply).enumerated() {
                if Task.isCancelled { break }
                let cmdID = "agent-\(runID)-\(step + 1)-\(index + 1)"
                let outcome = await perform(call, registry: registry, allowed: allowed, runID: runID,
                                            request: request, cmdID: cmdID)
                lines.append(outcome.line)
                switch outcome.kind {
                case .ok:
                    break
                case .failed:
                    needsFollowUp = true
                case .declined:
                    stoppedByUser = true
                }
                if stoppedByUser { break }
            }
            if reply.actions.count > Self.maxActionsPerReply && !stoppedByUser {
                lines.append("（1回に\(Self.maxActionsPerReply)個を超えた命令は実行していません。続きは次の返事で）")
                needsFollowUp = true
            }
            if stoppedByUser { lines.append("本人がやめたので、この依頼はここで止めました。") }
            // ページを見たら、絵を見せるためにもう一度考えさせる（AI が done にしていても）。
            if !pendingLooks.isEmpty && !stoppedByUser { needsFollowUp = true }
            turns.append(AgentTurn(role: .results, text: lines.joined(separator: "\n")))

            if Task.isCancelled { break }
            if stoppedByUser {
                append(.notice("やめたので、ここで止めました。", isError: false))
                return
            }
            if !needsFollowUp { return }
            if step == Self.maxSteps - 1 {
                append(.notice("手順の上限（\(Self.maxSteps)回）に達したので止めました。続けるときは「続けて」と送ってください。", isError: false))
            }
        }
        if Task.isCancelled {
            append(.notice("止めました。ここまでの変更は履歴から戻せます。", isError: false))
        }
    }

    private func finish() {
        isRunning = false
        status = nil
        task = nil
        pendingLooks.removeAll()
        for (id, waiter) in waiters {
            setConfirmState(id, .declined)
            waiter.resume(returning: false)
        }
        waiters.removeAll()
        changed()
    }

    // MARK: 命令1つ

    struct StepOutcome {
        enum Kind { case ok, failed, declined }
        var kind: Kind
        /// AI に返す結果の行。
        var line: String
    }

    private func makeContext(_ cmdID: String) -> SecretaryActionContext {
        SecretaryActionContext(repo: repo, cmdID: cmdID, now: context.clock(), center: nil)
    }

    private func perform(_ call: AgentActionCall, registry: SecretaryActionRegistry, allowed: Set<String>,
                         runID: String, request: String, cmdID: String) async -> StepOutcome {
        // ページを見る（読むだけなので、どのモードでも動く）。
        if call.name == AgentLookTool.name { return await look(call) }
        guard allowed.contains(call.name), let def = registry.definition(call.name),
              let handler = registry.handlers[call.name] else {
            let message = "使えない命令です: \(call.name)"
            appendStep(AgentStepInfo(name: call.name, title: call.name, detail: "", result: message, ok: false,
                                     readOnly: true, destructive: false, historyID: nil))
            return StepOutcome(kind: .failed, line: AgentPrompt.resultLine(name: call.name, ok: false, summary: message, data: nil))
        }
        let title = def.confirmTitle ?? def.description
        do {
            try def.validate(call.args)
            context.prepare()
            setStatus(def.readOnly ? "「\(Self.short(title))」を調べています…" : "「\(Self.short(title))」を準備しています…")
            let plan = try await handler(makeContext(cmdID), call.args)
            if def.readOnly {
                let outcome = try await plan.run()
                appendStep(AgentStepInfo(name: def.name, title: title, detail: plan.detail, result: outcome.summary, ok: true,
                                         readOnly: true, destructive: false, historyID: nil))
                return StepOutcome(kind: .ok, line: AgentPrompt.resultLine(name: def.name, ok: true, summary: outcome.summary,
                                                                           data: outcome.data))
            }

            let undoable = !plan.capture.isEmpty
            let decision = AgentPolicy.decide(mode: context.mode(), readOnly: false, destructive: def.destructive,
                                              undoable: undoable, warnedThisRun: warnedThisRun)
            switch decision {
            case .refuse(let reason):
                appendStep(AgentStepInfo(name: def.name, title: title, detail: plan.detail, result: reason, ok: false,
                                         readOnly: false, destructive: def.destructive, historyID: nil))
                return StepOutcome(kind: .failed, line: AgentPrompt.resultLine(name: def.name, ok: false, summary: reason, data: nil))
            case .confirm, .warnOnce:
                let info = AgentConfirmInfo(name: def.name, title: title, detail: plan.detail, destructive: def.destructive,
                                            undoable: undoable, isWarning: decision == .warnOnce, state: .waiting)
                let approved = await ask(info)
                if !approved || Task.isCancelled {
                    return StepOutcome(kind: .declined, line: AgentPrompt.resultLine(name: def.name, ok: false,
                                                                                     summary: "本人がやめました", data: nil))
                }
                if decision == .warnOnce { warnedThisRun = true }
            case .run:
                break
            }
            if Task.isCancelled {
                return StepOutcome(kind: .declined, line: AgentPrompt.resultLine(name: def.name, ok: false, summary: "止めました", data: nil))
            }
            return await execute(def, handler: handler, call: call, runID: runID, request: request, cmdID: cmdID)
        } catch {
            let message = Self.message(for: error)
            appendStep(AgentStepInfo(name: def.name, title: title, detail: "", result: message, ok: false,
                                     readOnly: def.readOnly, destructive: def.destructive, historyID: nil))
            return StepOutcome(kind: .failed, line: AgentPrompt.resultLine(name: def.name, ok: false, summary: message, data: nil))
        }
    }

    /// データを変える命令を実行する（計画を今の中身で立て直し、控えを取り、動かし、履歴に残す）。
    private func execute(_ def: SecretaryActionDefinition, handler: SecretaryActionHandler, call: AgentActionCall,
                         runID: String, request: String, cmdID: String) async -> StepOutcome {
        let title = def.confirmTitle ?? def.description
        setStatus("「\(Self.short(title))」を実行しています…")
        context.prepare()
        var entry: AgentHistoryEntry?
        do {
            // 確認を待つ間に中身が変わっていても、今の中身で動く（同じ cmdID なので、作るものの id も同じ）。
            let plan = try await handler(makeContext(cmdID), call.args)
            let snapshots = try AgentHistoryStore.capture(plan.capture, repo: repo)
            entry = AgentHistoryEntry(
                id: cmdID, runID: runID, request: AgentPrompt.clip(request, 200), action: def.name, title: title,
                detail: plan.detail, summary: "", at: context.clock(), snapshots: snapshots,
                noteIDs: AgentHistoryEntry.noteIDs(in: plan.capture)
            )
            let outcome = try await plan.run()
            var done = entry!
            done.summary = outcome.summary
            history.append(done)
            appendStep(AgentStepInfo(name: def.name, title: title, detail: plan.detail, result: outcome.summary, ok: true,
                                     readOnly: false, destructive: def.destructive,
                                     historyID: done.canUndo ? done.id : nil))
            return StepOutcome(kind: .ok, line: AgentPrompt.resultLine(name: def.name, ok: true, summary: outcome.summary,
                                                                       data: outcome.data))
        } catch {
            let message = Self.message(for: error)
            var historyID: String?
            // 控えを取ったあとで失敗したら、途中まで変わっているかもしれないので、戻せるように残す。
            if var failed = entry {
                failed.summary = "途中で失敗しました（\(message)）"
                failed.failed = true
                history.append(failed)
                historyID = failed.canUndo ? failed.id : nil
            }
            appendStep(AgentStepInfo(name: def.name, title: title, detail: entry?.detail ?? "", result: message, ok: false,
                                     readOnly: false, destructive: def.destructive, historyID: historyID))
            return StepOutcome(kind: .failed, line: AgentPrompt.resultLine(name: def.name, ok: false, summary: message, data: nil))
        }
    }

    // MARK: ページを見る

    /// 見ているページの絵を、次の番の依頼につける（作れなければ、何もつけない）。
    private func attachCurrentPage() async {
        guard context.model.isConfigured, let noteID = context.noteID, let index = context.pageIndex else { return }
        context.prepare()
        guard let doc = repo.note(id: noteID), doc.pages.indices.contains(index) else { return }
        setStatus("ページを見ています…")
        let images = await context.pageImages(doc.id, [doc.pages[index]])
        guard let first = images.first, let data = first else { return }
        pendingLooks.append(AgentPageLook(noteID: doc.id, noteTitle: doc.title, pageNumber: index + 1, image: data))
    }

    /// `look_at_pages`: 頼まれたページの絵を作って、次の番の依頼につける。
    private func look(_ call: AgentActionCall) async -> StepOutcome {
        let name = AgentLookTool.name
        let title = "ページを見る"
        func failure(_ message: String) -> StepOutcome {
            appendStep(AgentStepInfo(name: name, title: title, detail: "", result: message, ok: false,
                                     readOnly: true, destructive: false, historyID: nil))
            return StepOutcome(kind: .failed, line: AgentPrompt.resultLine(name: name, ok: false, summary: message, data: nil))
        }
        let given = call.args["note"]?.trimmedString ?? ""
        guard let noteID = given.isEmpty ? context.noteID : given else {
            return failure("見るノートを note で指定してください（notes_list で id を調べる）")
        }
        context.prepare()
        guard let doc = repo.note(id: noteID) else { return failure("ノートが見つかりません: \(noteID)") }
        let room = AgentLookTool.maxImagesPerTurn - pendingLooks.count
        guard room > 0 else {
            return failure("1つの番で見られる絵は\(AgentLookTool.maxImagesPerTurn)枚までです。続きは次の返事で頼んでください")
        }
        let already = Set(pendingLooks.filter { $0.noteID == doc.id }.map(\.pageNumber))
        let selection = AgentLookTool.select(call.args["pages"] ?? call.args["page"], pageCount: doc.pages.count,
                                             limit: min(AgentLookTool.maxPagesPerCall, room), excluding: already)
        guard !selection.pages.isEmpty else {
            if !already.isEmpty && selection.outOfRange.isEmpty {
                let message = "\(AgentLookTool.describe(already.sorted()))の絵は、もう次の番に添付します"
                appendStep(AgentStepInfo(name: name, title: title, detail: "", result: message, ok: true,
                                         readOnly: true, destructive: false, historyID: nil))
                return StepOutcome(kind: .ok, line: AgentPrompt.resultLine(name: name, ok: true, summary: message, data: nil))
            }
            return failure("見るページがありません（1〜\(doc.pages.count) のページ番号で指定してください）")
        }
        setStatus("ページを見ています…")
        let images = await context.pageImages(doc.id, selection.pages.map { doc.pages[$0 - 1] })
        if Task.isCancelled {
            return StepOutcome(kind: .declined, line: AgentPrompt.resultLine(name: name, ok: false, summary: "止めました", data: nil))
        }
        var looked: [Int] = []
        var failed: [Int] = []
        for (i, number) in selection.pages.enumerated() {
            if i < images.count, let data = images[i] {
                pendingLooks.append(AgentPageLook(noteID: doc.id, noteTitle: doc.title, pageNumber: number, image: data))
                looked.append(number)
            } else {
                failed.append(number)
            }
        }
        guard !looked.isEmpty else { return failure("ページの絵を作れませんでした") }
        let summary = AgentLookTool.summary(title: doc.title, looked: looked, selection: selection, failed: failed)
        appendStep(AgentStepInfo(name: name, title: title, detail: "「\(Self.short(doc.title))」の\(AgentLookTool.describe(looked))",
                                 result: summary, ok: true, readOnly: true, destructive: false, historyID: nil))
        return StepOutcome(kind: .ok, line: AgentPrompt.resultLine(name: name, ok: true, summary: summary, data: nil))
    }

    // MARK: 確認

    private func ask(_ info: AgentConfirmInfo) async -> Bool {
        let id = append(.confirm(info))
        setStatus(info.isWarning ? "続けてよいか確認しています" : "「実行」を待っています")
        if Task.isCancelled {
            setConfirmState(id, .declined)
            return false
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            waiters[id] = continuation
        }
    }

    private func setConfirmState(_ id: String, _ state: AgentConfirmState) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .confirm(var info) = items[i].kind else { return }
        info.state = state
        items[i].kind = .confirm(info)
        changed()
    }

    // MARK: 戻す（会話の行から）

    /// 履歴の1件を戻す。結果の文を返す（失敗なら例外）。
    @discardableResult
    func undo(historyID: String) throws -> String {
        context.prepare()
        let entry = try history.undo(historyID, repo: repo, now: context.clock())
        let message = "「\(entry.title)」を元に戻しました"
        append(.notice(message, isError: false))
        return message
    }

    // MARK: 行

    @discardableResult
    private func append(_ kind: AgentItem.Kind) -> String {
        serial += 1
        let id = "i\(serial)"
        items.append(AgentItem(id: id, kind: kind))
        changed()
        return id
    }

    private func appendStep(_ info: AgentStepInfo) {
        append(.step(info))
    }

    private func setStatus(_ text: String) {
        status = text
        changed()
    }

    private func changed() {
        onChange?()
    }

    // MARK: 小さな道具

    nonisolated static func makeRunID(now: Date) -> String {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let random = UUID().uuidString.prefix(6).lowercased()
        return "\(ms)-\(random)"
    }

    nonisolated static func short(_ s: String) -> String {
        s.count > 24 ? String(s.prefix(24)) + "…" : s
    }

    nonisolated static func message(for error: Error) -> String {
        if let e = error as? SecretaryActionError { return e.message }
        if let e = error as? AIError { return e.errorDescription ?? "AI でエラーが起きました" }
        return error.localizedDescription
    }
}
