import Foundation

/// 確認の画面に出すもの。
struct ExternalConfirmationRequest: Equatable, Sendable {
    var title: String
    var detail: String
    var reason: String
    var destructive: Bool
    var source: ExternalSource
    /// 結果を返す先（リンクの x-success の scheme と host）。
    var callbackTarget: String?

    /// Siri・ショートカットの確認に出す文。
    var prompt: String {
        var lines = [title]
        if !detail.isEmpty { lines.append(detail) }
        if let callbackTarget { lines.append("結果を返す先: \(callbackTarget)") }
        lines.append("実行しますか？")
        return lines.joined(separator: "\n")
    }
}

/// 外からの命令の結果。
struct ExternalActionResult: Equatable, Sendable {
    var summary: String
    var data: SecretaryObject?
    /// 「外からの変更」の記録の id（書く命令のとき）。
    var logEntryID: String?

    /// data の JSON（キーを並べたもの）。
    var dataJSON: String? {
        guard let data else { return nil }
        return String(decoding: SecretaryJSON.object(data).canonicalData, as: UTF8.self)
    }

    /// ショートカットに返す文（1行目に結果、2行目から JSON）。
    var text: String {
        guard let dataJSON else { return summary }
        return summary + "\n" + dataJSON
    }
}

/// 本人がやめた。
struct ExternalActionDeclined: Error, LocalizedError, Equatable {
    var errorDescription: String? { "やめました" }
}

/// 確かめる前の命令（`prepare` が作り、`commit` で動かす）。
struct ExternalPreparedAction {
    var name: String
    var title: String
    var detail: String
    var args: SecretaryObject
    var readOnly: Bool
    var destructive: Bool
    var source: ExternalSource
    var permission: ExternalPermission
    var cmdID: String
    var callbackTarget: String?
    var plan: SecretaryActionPlan

    /// 確かめる必要があれば、その中身。
    var confirmation: ExternalConfirmationRequest? {
        guard case .confirm(let reason) = permission else { return nil }
        return ExternalConfirmationRequest(title: title, detail: detail, reason: reason, destructive: destructive,
                                           source: source, callbackTarget: callbackTarget)
    }
}

/// 外（ショートカット・Siri・リンク）からの命令を、秘書の命令の表を通して動かす。
/// 書く命令は、動かす前に触るものの控えを取り、「外からの変更」に記録する（あとで元に戻せる）。
@MainActor
final class ExternalActionRunner {
    /// 外からは使わせない命令（端末の指定が要るものは別に断る）。
    nonisolated static let blockedNames: Set<String> = ["restore_snapshot"]

    let repo: SecretaryNoteRepository
    let log: ExternalActionLog
    let settings: ExternalAccessSettings
    var makeRegistry: @MainActor () -> SecretaryActionRegistry
    /// ロックしたノートか（ロックしたノートは外から読んだり変えたりしない）。
    var isLocked: @MainActor (String) -> Bool
    var clock: () -> Date
    private var serial = 0

    init(repo: SecretaryNoteRepository,
         log: ExternalActionLog,
         settings: ExternalAccessSettings,
         makeRegistry: @escaping @MainActor () -> SecretaryActionRegistry = { SecretaryActionRegistry.standard() },
         isLocked: @escaping @MainActor (String) -> Bool = { NoteLock.shared.isLocked($0) },
         clock: @escaping () -> Date = Date.init) {
        self.repo = repo
        self.log = log
        self.settings = settings
        self.makeRegistry = makeRegistry
        self.isLocked = isLocked
        self.clock = clock
    }

    // MARK: アプリに1つ

    private static var instance: ExternalActionRunner?

    /// アプリの本物（裏で起こされたときも、ノートの置き場所を AppServices と同じ作り方で用意する）。
    static var shared: ExternalActionRunner {
        if let instance { return instance }
        let runner = ExternalActionRunner(repo: ExternalAccess.repository(),
                                          log: ExternalActionLog(url: ExternalActionLog.defaultURL()),
                                          settings: ExternalAccessSettings.shared)
        instance = runner
        return runner
    }

    // MARK: 引数

    /// 引数の JSON（空なら引数なし）。オブジェクトでなければ例外。
    nonisolated static func parseArgs(_ text: String?) throws -> SecretaryObject {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let json = SecretaryJSON.parse(Data(trimmed.utf8)) else {
            throw SecretaryActionError("引数の JSON が読めません")
        }
        guard let object = json.object else {
            throw SecretaryActionError("引数は JSON のオブジェクト（{ ... }）にしてください")
        }
        return object
    }

    /// 命令があるか（ショートカットの専用の口が、無い命令をていねいに断るため）。
    func definition(_ name: String) -> SecretaryActionDefinition? {
        makeRegistry().definition(name)
    }

    // MARK: 動かす

    /// 確かめる前の下ごしらえ（引数・ロック・設定を確かめ、計画を立てる）。
    func prepare(name: String, args: SecretaryObject, source: ExternalSource,
                 callbackTarget: String? = nil) async throws -> ExternalPreparedAction {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let registry = makeRegistry()
        guard let def = registry.definition(trimmedName), let handler = registry.handlers[trimmedName] else {
            throw SecretaryActionError("知らない命令です: \(trimmedName)")
        }
        if Self.blockedNames.contains(trimmedName) {
            throw SecretaryActionError("「\(trimmedName)」は外からは使えません（戻すのは 設定 > 外からの操作 > 外からの変更 から）")
        }
        if def.needsDevice {
            throw SecretaryActionError("「\(trimmedName)」は外からは使えません（ノートを開くのは「ノートを開く」か printnote://open を使ってください）")
        }
        try def.validate(args)
        try checkLocks(args)
        let permission = ExternalAccessPolicy.decide(readOnly: def.readOnly, destructive: def.destructive,
                                                     policy: settings.writePolicy, source: source,
                                                     hasCallback: callbackTarget != nil)
        if case .deny(let message) = permission { throw SecretaryActionError(message) }
        let cmdID = newCommandID()
        let plan = try await handler(context(cmdID), args)
        return ExternalPreparedAction(
            name: trimmedName, title: def.confirmTitle ?? def.description, detail: plan.detail, args: args,
            readOnly: def.readOnly, destructive: def.destructive, source: source, permission: permission,
            cmdID: cmdID, callbackTarget: callbackTarget, plan: plan
        )
    }

    /// 動かす。確認が要る命令は、呼ぶ側が確かめてから呼ぶ。
    /// 書く命令は、今の中身で計画を立て直し、控えを取ってから動かして記録する。
    func commit(_ prepared: ExternalPreparedAction) async throws -> ExternalActionResult {
        if prepared.readOnly {
            let outcome = try await prepared.plan.run()
            return ExternalActionResult(summary: outcome.summary, data: outcome.data.map { SecretaryActionCenter.fit($0) })
        }
        if settings.writePolicy == .off && prepared.source != .undo {
            throw SecretaryActionError(ExternalAccessPolicy.deniedMessage)
        }
        let registry = makeRegistry()
        guard let handler = registry.handlers[prepared.name] else {
            throw SecretaryActionError("知らない命令です: \(prepared.name)")
        }
        try checkLocks(prepared.args)
        let plan = try await handler(context(prepared.cmdID), prepared.args)
        let parts = try capture(plan.capture)
        let outcome = try await plan.run()
        let entry = ExternalActionLogEntry(id: prepared.cmdID, at: clock(), source: prepared.source, action: prepared.name,
                                           title: prepared.title, summary: outcome.summary, parts: parts)
        log.append(entry)
        return ExternalActionResult(summary: outcome.summary, data: outcome.data.map { SecretaryActionCenter.fit($0) },
                                    logEntryID: entry.id)
    }

    /// まとめて: 下ごしらえ → 要るなら確かめる → 動かす。やめたら `ExternalActionDeclined`。
    func run(name: String, args: SecretaryObject, source: ExternalSource, callbackTarget: String? = nil,
             confirm: @MainActor (ExternalConfirmationRequest) async -> Bool) async throws -> ExternalActionResult {
        let prepared = try await prepare(name: name, args: args, source: source, callbackTarget: callbackTarget)
        if let request = prepared.confirmation {
            guard await confirm(request) else { throw ExternalActionDeclined() }
        }
        return try await commit(prepared)
    }

    /// 引数を JSON の文字で受ける版。
    func run(name: String, argsJSON: String?, source: ExternalSource, callbackTarget: String? = nil,
             confirm: @MainActor (ExternalConfirmationRequest) async -> Bool) async throws -> ExternalActionResult {
        let args = try Self.parseArgs(argsJSON)
        return try await run(name: name, args: args, source: source, callbackTarget: callbackTarget, confirm: confirm)
    }

    // MARK: 元に戻す

    /// 記録を元に戻す（戻したことも記録に残すので、さらに戻せる）。結果の1行を返す。
    @discardableResult
    func undo(_ id: String) throws -> String {
        guard let entry = log.entry(id) else { throw SecretaryActionError("記録が見つかりません") }
        if entry.undone { throw SecretaryActionError("もう元に戻してあります") }
        if entry.parts.isEmpty { throw SecretaryActionError("戻すための控えが残っていません") }
        if let blocker = ExternalActionLog.blocker(for: id, in: log.entries) {
            throw SecretaryActionError("あとの変更「\(blocker.title)」を先に戻してください")
        }
        let newParts = try capture(entry.descriptors)
        let now = clock()
        for part in entry.parts {
            guard let object = part.object else { continue }
            try SecretarySnapshots.apply(object, repo: repo, now: now)
        }
        log.setUndone(id, true)
        if let original = entry.undoOf { log.setUndone(original, false) }
        let summary = "「\(entry.title)」を元に戻しました"
        log.append(ExternalActionLogEntry(id: newCommandID(), at: now, source: .undo, action: "undo",
                                          title: "「\(entry.title)」を戻す", summary: summary,
                                          parts: newParts, undoOf: id))
        return summary
    }

    // MARK: 小さな道具

    private func context(_ cmdID: String) -> SecretaryActionContext {
        SecretaryActionContext(repo: repo, cmdID: cmdID, now: clock(), center: nil)
    }

    private func newCommandID() -> String {
        serial += 1
        return "ext-\(Int64(clock().timeIntervalSince1970 * 1000))-\(serial)"
    }

    /// 触るものの、今の中身の控え（大きすぎたら動かさない）。
    private func capture(_ descriptors: [SecretaryObject]) throws -> [SecretaryJSON] {
        var parts: [SecretaryJSON] = []
        for d in descriptors {
            var part = try SecretarySnapshots.capture(d, repo: repo)
            part["_d"] = .object(d)
            parts.append(.object(part))
        }
        if SecretaryJSON.array(parts).byteCount > SecretaryActionCenter.maxSnapshotBytes {
            throw SecretaryActionError("触るものが大きすぎて、戻すための控えを取れないので実行しません")
        }
        return parts
    }

    /// ロックしたノートを指す命令は断る。
    private func checkLocks(_ args: SecretaryObject) throws {
        for key in ["note", "noteId", "noteID"] {
            if let id = args[key]?.string, !id.isEmpty, isLocked(id) {
                throw SecretaryActionError("ロックしたノートは、外から読んだり変えたりできません")
            }
        }
    }
}

/// 外からの操作が使う、アプリの部品の取り出し口。
@MainActor
enum ExternalAccess {
    private static var fallbackRepository: SecretaryNoteRepository?

    /// ノートの置き場所。ふつうは AppServices が作った秘書のもの。
    /// まだ無ければ（裏で起こされて外枠より先に呼ばれたとき）、AppServices と同じ置き場所で作る。
    static func repository() -> SecretaryNoteRepository {
        if let repo = AppServices.shared?.secretary.repo { return repo }
        if let repo = SecretaryEnvironment.shared?.repo { return repo }
        if let fallbackRepository { return fallbackRepository }
        let repo: SecretaryNoteRepository
        if let directory = try? DocumentStore.defaultDirectory(), let store = try? DocumentStore(directory: directory) {
            repo = DocumentStoreSecretaryRepository(store: store)
        } else {
            repo = InMemorySecretaryRepository()
        }
        fallbackRepository = repo
        return repo
    }
}
