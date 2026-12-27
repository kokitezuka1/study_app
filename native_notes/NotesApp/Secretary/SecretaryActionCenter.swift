import Foundation
import UIKit

/// 秘書から届いた命令のうち、本人の確認を待っているもの（秘書の画面のカード）。
struct SecretaryPendingAction: Identifiable, Equatable {
    var id: String
    var name: String
    /// カードの題（「ノートの題を変える」）。
    var title: String
    /// 何が変わるか（「「数学」→「数学Ⅱ」」）。
    var detail: String
    var args: SecretaryObject
    var receivedAt: Date
    var expires: Date?
    /// この端末あての命令か（`device` の指定あり）。
    var directed: Bool
    /// 消す・外す・上書きする命令か（定義の `destructive`）。「実行」を赤くし、もう一度たずねる。
    var destructive = false
}

/// 実行中の、データを変える命令（長い命令の途中の知らせ）。
struct SecretaryRunningAction: Identifiable, Equatable {
    var id: String
    /// カードの題（「PDF からノートを作る」）。
    var title: String
    /// いま何をしているか（「PDF を読んでいます」）。
    var message = ""
    var done: Int?
    var total: Int?
    var startedAt: Date

    /// 「PDF を読んでいます（12/300）」。
    var label: String {
        var text = message.isEmpty ? "実行しています…" : message
        if let done, let total, total > 0 { text += "（\(done)/\(total)）" }
        return text
    }

    /// 結果の running に添える形（`{message, done?, total?}`）。
    var json: SecretaryJSON {
        var o: SecretaryObject = ["message": .string(message)]
        if let done { o["done"] = .number(Double(done)) }
        if let total { o["total"] = .number(Double(total)) }
        return .object(o)
    }
}

/// この端末で実行した、データを変える命令の記録（元に戻す口つき）。
struct SecretaryActionRecord: Identifiable, Equatable {
    var id: String
    var name: String
    var title: String
    var summary: String
    var at: Date
    /// 戻すための控えの token（無ければ戻せない）。
    var inverseToken: String?
    var undone = false
}

/// 秘書（家のサーバーの秘書など）が、アプリの中を操作するための受け口。今のアプリの SecretaryActions と同じ通り道:
/// - `secretary:appActions`  アプリが書く: 命令の一覧と指紋（version）
/// - `secretary:appcmd:<id>` 秘書が書く: 命令
/// - `secretary:appres:<id>` アプリが書く: 結果（running → done / failed）
/// - `secretary:appsnap:<token>` アプリが書く: 触る前の控え（戻す命令の材料）
/// - `secretary:presence:<端末>` アプリが書く: どの端末が前面にあるか
///
/// 守ること:
/// - 読むだけの命令はすぐ実行する。データを変える命令は、カードで本人が「実行」を押してから動く（「やめる」なら failed を返す）。
/// - 書く命令は、実行の直前に触るものの控えを書き、結果に「戻す命令」（restore_snapshot）を付ける。
/// - 完全な削除はしない（ノートはゴミ箱へ）。同じ命令を2台が受けても、実行するのは1台。
@MainActor
final class SecretaryActionCenter {
    nonisolated static let didChange = Notification.Name("SecretaryActionCenterDidChange")

    nonisolated static let cmdPrefix = "secretary:appcmd:"
    nonisolated static let resPrefix = "secretary:appres:"
    nonisolated static let snapPrefix = "secretary:appsnap:"
    nonisolated static let presencePrefix = "secretary:presence:"
    nonisolated static let catalogKey = "secretary:appActions"
    /// 控えの大きさの上限（超える操作は、戻せないので実行しない）。
    nonisolated static let maxSnapshotBytes = 4 * 1024 * 1024
    /// 結果の data の大きさの上限（超えたら削る）。
    nonisolated static let maxDataBytes = 200 * 1024
    /// 命令の期限の既定（`expires` が無いとき、`at` からこの時間）。
    static let defaultExpiry: TimeInterval = 24 * 3600

    let transport: SecretaryTransport
    let repo: SecretaryNoteRepository
    var registry: SecretaryActionRegistry
    var clock: () -> Date
    /// 複数の端末が同時に受けたとき、最後に running を書いた端末だけが実行するための待ち（秒）。
    var claimSettle: TimeInterval = 1
    /// 自分の running が止まったまま残っているとき、やり直してよいと見なす時間。
    var staleRunning: TimeInterval = 10 * 60
    /// 前面にいる間、新しい命令を見に行く間隔。
    var pollInterval: TimeInterval = 15
    /// 前面にいる間、新しい命令のキーだけを見に行く間隔（最初の命令も長く待たせないため）。
    var quickPollInterval: TimeInterval = 3
    /// 命令が続いて来そうな間（この端末あての命令が来てから `busyWindow` 秒）の、その間隔。
    var busyPollInterval: TimeInterval = 1
    var busyWindow: TimeInterval = 90
    /// 電池を節約する時（低電力モード）は、いつもの間隔（`pollInterval`）だけにする。
    var savesPower: @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// 数秒おきの見張りで、もう見たキー（中身を何度も取りに行かないため。取りこぼしは `scanPending` が拾う）。
    private var glanced: Set<String> = []
    private var busyUntil: Date?
    /// 画面を開く口（アプリの外枠が付ける）。開けなければ例外を投げる。
    var openHandler: (@MainActor (SecretaryObject) throws -> Void)?
    /// ノートのほかに触るもの（フォルダ・単語カード・予定など）。nil ならアプリのもの（`SecretaryResources.current`）。
    var resources: SecretaryResources?
    /// この端末でロックしているノートの id の全部。端末の様子に入れて、家のサーバーがロックしたノートを触らないようにする。
    /// nil（調べる口が無い）なら書かない。書いていない端末があると、サーバーは「分からない」として断る。
    var lockedIDs: (@MainActor () -> Set<String>)?
    /// ロックが変わった知らせの名前（付けた時だけ、変わるたびに端末の様子を書き直す）。
    var lockChange: Notification.Name?

    /// 確認を待っている命令（古い順）。
    private(set) var pending: [SecretaryPendingAction] = []
    /// この端末で実行した、データを変える命令（新しい順・最大50）。
    private(set) var history: [SecretaryActionRecord] = []
    /// いま実行している、データを変える命令（古い順。長い命令は途中の知らせを持つ）。
    private(set) var running: [SecretaryRunningAction] = []
    /// 途中の知らせを、結果の running（`progress`）としてサーバーへ書く間隔（秒）。
    var progressWriteInterval: TimeInterval = 3
    private var progressWrites: [String: Task<Void, Never>] = [:]
    private var progressWrittenAt: [String: Date] = [:]
    private var progressPostedAt: TimeInterval = 0

    private var results: [String: SecretaryObject] = [:]
    private var inflight: Set<String> = []
    private var snapCache: [String: SecretaryObject] = [:]
    private var tail: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var foreground = true
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var localSerial = 0

    init(transport: SecretaryTransport, repo: SecretaryNoteRepository, registry: SecretaryActionRegistry,
         clock: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.repo = repo
        self.registry = registry
        self.clock = clock
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: 起動

    /// 一覧と presence を書き、溜まっている命令を見て、前面の間は見張る。
    func start() async {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        if let lockChange {
            observers.append(center.addObserver(forName: lockChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in try? await self?.writePresence() }
            })
        }
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.setForeground(true) }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.setForeground(false) }
        })
        _ = try? await publishCatalog()
        try? await writePresence()
        await scanPending()
        armPolling()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        started = false
    }

    private func setForeground(_ on: Bool) async {
        guard on != foreground else { return }
        foreground = on
        try? await writePresence()
        if on {
            await scanPending()
            armPolling()
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func armPolling() {
        pollTask?.cancel()
        guard foreground, pollInterval > 0 else { return }
        pollTask = Task { [weak self] in
            var sinceScan = 0.0, sincePresence = 0.0
            // つながらない間は、数秒おきに頼み続けない。
            var reachable = true
            while !Task.isCancelled {
                guard let seconds = self?.nextWait(sinceScan: sinceScan, reachable: reachable) else { return }
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                sinceScan += seconds
                sincePresence += seconds
                if sinceScan >= self.pollInterval - 0.001 {
                    sinceScan = 0
                    await self.scanPending()
                    // つながらなかった後は、いつもの見回りの時に1回だけ確かめ直す。
                    if !reachable { reachable = await self.scanNewest() }
                } else {
                    reachable = await self.scanNewest()
                }
                // 5分ごとに presence を書き直す。
                if sincePresence >= 300 {
                    sincePresence = 0
                    try? await self.writePresence()
                }
            }
        }
    }

    // MARK: 一覧・presence

    /// 一覧が変わっていれば（または無ければ）書く。書いたら true。
    @discardableResult
    func publishCatalog() async throws -> Bool {
        let now = registry.catalog(now: clock())
        let current = try? await transport.readKv(Self.catalogKey)
        if let current, current["version"] == now["version"] { return false }
        try await transport.writeKv(Self.catalogKey, now)
        return true
    }

    func writePresence() async throws {
        let device = UIDevice.current
        var row: SecretaryObject = [
            "at": .string(SecretaryTime.jstISO(clock())),
            "foreground": .bool(foreground),
            "platform": .string(device.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"),
            "name": .string(device.name),
        ]
        if let lockedIDs { row["locked"] = .array(lockedIDs().sorted().map { .string($0) }) }
        try await transport.writeKv(Self.presencePrefix + transport.device, .object(row))
    }

    // MARK: 命令を受ける

    /// サーバーにある命令を、古い順に受ける（起動時・前面に戻った時・見張りのたび）。
    func scanPending() async {
        await dropHandledCards()
        guard let rows = try? await transport.listKv(prefix: Self.cmdPrefix, limit: 100) else { return }
        for row in rows.reversed() {
            guard let cmd = row.data.object else { continue }
            await receive(String(row.key.dropFirst(Self.cmdPrefix.count)), cmd)
        }
    }

    /// 命令が続いて来そうな間か。
    var isBusy: Bool { busyUntil.map { clock() < $0 } ?? false }

    /// 次に見に行くまでの秒数。
    func nextWait(sinceScan: TimeInterval, reachable: Bool) -> TimeInterval {
        let rest = max(pollInterval - sinceScan, 0.05)
        guard reachable else { return rest }
        if isBusy { return min(busyPollInterval, rest) }
        return savesPower() ? rest : min(quickPollInterval, rest)
    }

    /// 新しい数件のキーだけを見て、まだ見ていない命令があれば受ける（数秒おきの見張り）。つながれば true。
    @discardableResult
    func scanNewest() async -> Bool {
        guard let keys = try? await transport.listKeys(prefix: Self.cmdPrefix, limit: 5) else { return false }
        for key in keys.reversed() where !glanced.contains(key) {
            let id = String(key.dropFirst(Self.cmdPrefix.count))
            guard results[id] == nil else {
                glanced.insert(key)
                continue
            }
            // 読めなかった命令は、見たことにしない（次にもう一度読む）。
            guard let value = try? await transport.readKv(key) else { continue }
            glanced.insert(key)
            if let cmd = value.object { await receive(id, cmd) }
        }
        if glanced.count > 200 { glanced = Set(keys) }
        return true
    }

    /// 命令を1つずつ（順番に）処理する。
    func receive(_ id: String, _ cmd: SecretaryObject) async {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await self.process(id, cmd)
        }
        tail = task
        await task.value
    }

    private func resultOf(_ id: String) async -> SecretaryObject? {
        if let seen = results[id] { return seen }
        guard let r = try? await transport.readKv(Self.resPrefix + id)?.object else { return nil }
        results[id] = r
        return r
    }

    /// 書いた結果（テスト用）。
    func knownResult(_ id: String) -> SecretaryObject? { results[id] }

    private func writeResult(_ id: String, _ body: SecretaryObject) async {
        var res = body
        res["id"] = .string(id)
        res["device"] = .string(transport.device)
        res["at"] = .string(SecretaryTime.jstISO(clock()))
        results[id] = res
        try? await transport.writeKv(Self.resPrefix + id, .object(res))
    }

    private func fail(_ id: String, _ summary: String, error: String? = nil, inverse: String? = nil,
                      data: SecretaryObject? = nil) async {
        var body: SecretaryObject = ["state": "failed", "ok": false, "summary": .string(summary), "error": .string(error ?? summary)]
        if let inverse { body["inverse"] = Self.inverse(inverse) }
        if let data { body["data"] = .object(Self.fit(data)) }
        await writeResult(id, body)
    }

    nonisolated static func inverse(_ token: String) -> SecretaryJSON {
        ["action": "restore_snapshot", "args": ["token": .string(token)]]
    }

    private func isStale(_ running: SecretaryObject) -> Bool {
        guard let at = SecretaryTime.parse(running["at"]) else { return false }
        return clock().timeIntervalSince(at) > staleRunning
    }

    private func context(_ id: String) -> SecretaryActionContext {
        SecretaryActionContext(repo: repo, cmdID: id, now: clock(), center: self, resources: currentResources)
    }

    /// 今使う「ノートのほかに触るもの」。
    var currentResources: SecretaryResources { resources ?? SecretaryResources.current }

    private func process(_ id: String, _ cmd: SecretaryObject) async {
        guard !id.isEmpty, !inflight.contains(id), !pending.contains(where: { $0.id == id }) else { return }
        // 宛先が別の端末なら、手を出さない。
        let target = cmd["device"]?.string ?? ""
        let me = transport.device
        if !target.isEmpty && target != me { return }
        let directed = target == me
        inflight.insert(id)
        defer { inflight.remove(id) }

        // 1. もう結果がある（running / done / failed）なら手を出さない。
        if let existing = await resultOf(id) {
            let stale = existing["state"]?.string == "running" && existing["device"]?.string == me && isStale(existing)
            if !stale { return }
        }
        // 2. 期限。
        let at = SecretaryTime.parse(cmd["at"])
        let expires = SecretaryTime.parse(cmd["expires"]) ?? at?.addingTimeInterval(Self.defaultExpiry)
        if let expires, clock() > expires {
            await fail(id, "期限が切れていたので実行しませんでした", error: "期限切れ")
            return
        }
        // 3. 命令の中身。
        let name = cmd["action"]?.string ?? ""
        guard let def = registry.definition(name), let handler = registry.handlers[name] else {
            await fail(id, "知らない命令です: \(name)", error: "知らない命令: \(name)")
            return
        }
        if let limit = def.staleAfter, let at, clock().timeIntervalSince(at) > limit {
            await fail(id, "出してから時間がたっていたので実行しませんでした（もう一度出してください）", error: "時間切れ")
            return
        }
        let args = cmd["args"]?.object ?? [:]
        if def.needsDevice && !directed {
            await fail(id, "\(name) は端末（device）の指定が必要です", error: "device の指定が必要です")
            return
        }
        do {
            try def.validate(args)
            if directed { busyUntil = clock().addingTimeInterval(busyWindow) }
            let ctx = context(id)
            let plan = try await handler(ctx, args)
            if def.readOnly {
                _ = await execute(id, def, plan, directed: directed)
            } else {
                // データを変える命令は、本人が確かめてから。
                pending.append(SecretaryPendingAction(
                    id: id, name: name, title: def.confirmTitle ?? def.description, detail: plan.detail, args: args,
                    receivedAt: clock(), expires: expires, directed: directed, destructive: def.destructive
                ))
                changed()
            }
        } catch let e as SecretaryActionError {
            await fail(id, e.message)
        } catch {
            await fail(id, "\(name) でエラーが起きました", error: "\(error)")
        }
    }

    /// 実行する（running で名乗り、控えを取り、動かし、結果を書く）。実行したら true。
    private func execute(_ id: String, _ def: SecretaryActionDefinition, _ plan: SecretaryActionPlan, directed: Bool) async -> Bool {
        await writeResult(id, ["state": "running", "ok": false])
        if !directed && claimSettle > 0 {
            try? await Task.sleep(nanoseconds: UInt64(claimSettle * 1_000_000_000))
            // 書いたあとの、サーバー上の最新を読む（覚えている自分の結果ではなく）。
            if let now = try? await transport.readKv(Self.resPrefix + id)?.object {
                results[id] = now
                if now["device"]?.string != transport.device { return false }
            }
        }
        var token: String?
        if !def.readOnly { beginProgress(id, title: def.confirmTitle ?? def.description) }
        do {
            var inverse: SecretaryJSON?
            if !def.readOnly && !plan.capture.isEmpty {
                let t = try await writeSnapshot(token: id, action: def.name, capture: plan.capture, order: plan.snapshotOrder)
                token = t
                inverse = Self.inverse(t)
            }
            let outcome = try await plan.run()
            // 途中の知らせを書き終えてから、結果を書く（あとから running で上書きしないように）。
            await endProgress(id)
            // 命令が自分で控えを書いた（まとめて実行）。
            if inverse == nil, let own = outcome.snapshotToken {
                token = own
                inverse = Self.inverse(own)
            }
            var body: SecretaryObject = ["state": "done", "ok": true, "summary": .string(outcome.summary)]
            if let data = outcome.data { body["data"] = .object(Self.fit(data)) }
            if let inverse { body["inverse"] = inverse }
            await writeResult(id, body)
            if !def.readOnly {
                record(SecretaryActionRecord(id: id, name: def.name, title: def.confirmTitle ?? def.description,
                                             summary: outcome.summary, at: clock(), inverseToken: token))
            }
            return true
        } catch let e as SecretaryActionError {
            await endProgress(id)
            let undoToken = token ?? e.snapshotToken
            await fail(id, e.message, inverse: undoToken, data: e.data)
            // 途中まで変えてから止まったものも、この端末の記録から戻せるようにする。
            if !def.readOnly, let undoToken {
                record(SecretaryActionRecord(id: id, name: def.name, title: def.confirmTitle ?? def.description,
                                             summary: e.message, at: clock(), inverseToken: undoToken))
            }
        } catch {
            await endProgress(id)
            await fail(id, "\(def.name) でエラーが起きました", error: "\(error)", inverse: token)
        }
        return false
    }

    // MARK: 長い命令の途中の知らせ

    /// 実行を始めた（秘書の画面の上に「実行中」を出す）。
    func beginProgress(_ id: String, title: String) {
        running.removeAll { $0.id == id }
        running.append(SecretaryRunningAction(id: id, title: title, startedAt: clock()))
        changed()
    }

    /// 命令の途中の知らせ（`SecretaryActionContext.progress` から）。画面はすぐ（0.25秒に1回まで）、
    /// サーバーの結果（running の `progress`）は `progressWriteInterval` 秒に1回まで書く。実行中でない命令なら何もしない。
    func reportProgress(_ id: String, message: String, done: Int? = nil, total: Int? = nil) {
        guard let i = running.firstIndex(where: { $0.id == id }) else { return }
        running[i].message = message
        running[i].done = done
        running[i].total = total
        let tick = ProcessInfo.processInfo.systemUptime
        if tick - progressPostedAt >= 0.25 || (done != nil && done == total) {
            progressPostedAt = tick
            changed()
        }
        let now = clock()
        if let last = progressWrittenAt[id], now.timeIntervalSince(last) < progressWriteInterval { return }
        progressWrittenAt[id] = now
        let body: SecretaryObject = ["state": "running", "ok": false, "progress": running[i].json]
        let previous = progressWrites[id]
        // 書くのは順番に。終わった命令の知らせは書かない（結果を running で上書きしないため）。
        progressWrites[id] = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.running.contains(where: { $0.id == id }) else { return }
            await self.writeResult(id, body)
        }
    }

    /// 実行が終わった（途中の知らせの書き込みを待ってから、画面から外す）。
    func endProgress(_ id: String) async {
        let had = running.contains { $0.id == id }
        running.removeAll { $0.id == id }
        progressWrittenAt[id] = nil
        if let last = progressWrites.removeValue(forKey: id) { await last.value }
        if had { changed() }
    }

    private func record(_ r: SecretaryActionRecord) {
        history.insert(r, at: 0)
        if history.count > 50 { history.removeLast(history.count - 50) }
    }

    // MARK: 本人の確認

    /// カードの「実行」。直前に計画を立て直してから実行する（その間に変わっていても、今の中身で動く）。
    @discardableResult
    func confirm(_ id: String) async -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return false }
        let card = pending.remove(at: index)
        changed()
        inflight.insert(id)
        defer {
            inflight.remove(id)
            changed()
        }
        // ほかの端末が先に片付けていたら、何もしない。
        results[id] = nil
        if await resultOf(id) != nil { return false }
        if let expires = card.expires, clock() > expires {
            await fail(id, "期限が切れていたので実行しませんでした", error: "期限切れ")
            return false
        }
        guard let def = registry.definition(card.name), let handler = registry.handlers[card.name] else { return false }
        do {
            let plan = try await handler(context(id), card.args)
            return await execute(id, def, plan, directed: card.directed)
        } catch let e as SecretaryActionError {
            await fail(id, e.message)
        } catch {
            await fail(id, "\(card.name) でエラーが起きました", error: "\(error)")
        }
        return false
    }

    /// カードの「やめる」。秘書には「本人がやめました」と返す。
    func decline(_ id: String) async {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index)
        changed()
        await fail(id, "本人がやめました", error: "declined")
        changed()
    }

    /// ほかの端末が実行・お断りした命令と、期限の切れた命令のカードを外す。
    private func dropHandledCards() async {
        guard !pending.isEmpty else { return }
        var keep: [SecretaryPendingAction] = []
        for card in pending {
            if let expires = card.expires, clock() > expires {
                await fail(card.id, "期限が切れていたので実行しませんでした", error: "期限切れ")
                continue
            }
            if let r = try? await transport.readKv(Self.resPrefix + card.id)?.object {
                results[card.id] = r
                continue
            }
            keep.append(card)
        }
        if keep.count != pending.count {
            pending = keep
            changed()
        }
    }

    // MARK: この端末で元に戻す

    /// 記録の「元に戻す」（本人が確かめたあとで呼ぶ）。戻したことも記録に残し、さらに戻せる。
    @discardableResult
    func undo(_ recordID: String) async -> String? {
        guard let i = history.firstIndex(where: { $0.id == recordID }), let token = history[i].inverseToken,
              !history[i].undone, let handler = registry.handlers["restore_snapshot"],
              let def = registry.definition("restore_snapshot") else { return nil }
        localSerial += 1
        let localID = "local-\(transport.device)-\(Int64(clock().timeIntervalSince1970 * 1000))-\(localSerial)"
        do {
            let plan = try await handler(context(localID), ["token": .string(token)])
            let newToken = try await writeSnapshot(token: localID, action: def.name, capture: plan.capture,
                                                   order: plan.snapshotOrder)
            let outcome = try await plan.run()
            let originalTitle = history.first(where: { $0.id == recordID })?.title ?? ""
            if let j = history.firstIndex(where: { $0.id == recordID }) { history[j].undone = true }
            record(SecretaryActionRecord(id: localID, name: def.name, title: "「\(originalTitle)」を戻す",
                                         summary: outcome.summary, at: clock(), inverseToken: newToken))
            changed()
            return outcome.summary
        } catch {
            changed()
            return nil
        }
    }

    // MARK: 控え

    private func writeSnapshot(token: String, action: String, capture: [SecretaryObject], order: String? = nil) async throws -> String {
        let resources = currentResources
        var parts: [SecretaryJSON] = []
        for d in capture {
            var part = try SecretarySnapshots.capture(d, repo: repo, resources: resources)
            part["_d"] = .object(d)
            parts.append(.object(part))
        }
        return try await storeSnapshot(token: token, action: action, parts: parts, order: order)
    }

    /// 取り終えた控え（`_d` 付きの部分の並び）を書く。まとめて実行は、手順ごとに足しながら書き直す。
    @discardableResult
    func storeSnapshot(token: String, action: String, parts: [SecretaryJSON], order: String? = nil) async throws -> String {
        var snap: SecretaryObject = [
            "token": .string(token), "cmd": .string(token), "action": .string(action),
            "at": .string(SecretaryTime.jstISO(clock())), "device": .string(transport.device), "parts": .array(parts),
        ]
        if let order { snap["order"] = .string(order) }
        if SecretaryJSON.object(snap).byteCount > Self.maxSnapshotBytes {
            throw SecretaryActionError("触るものが大きすぎて、戻すための控えを取れないので実行しません")
        }
        snapCache[token] = snap
        if snapCache.count > 20, let first = snapCache.keys.sorted().first { snapCache[first] = nil }
        try await transport.writeKv(Self.snapPrefix + token, .object(snap))
        return token
    }

    func readSnapshot(_ token: String) async -> SecretaryObject? {
        if let cached = snapCache[token] { return cached }
        return try? await transport.readKv(Self.snapPrefix + token)?.object
    }

    /// 結果の data が大きすぎたら、長い一覧を半分ずつ削って `truncated` を付ける。
    nonisolated static func fit(_ data: SecretaryObject, limit: Int = maxDataBytes) -> SecretaryObject {
        if SecretaryJSON.object(data).byteCount <= limit { return data }
        var out = data
        for (key, value) in data.sorted(by: { $0.key < $1.key }) {
            guard var list = value.array else { continue }
            while list.count > 1 {
                var trial = out
                trial[key] = .array(list)
                if SecretaryJSON.object(trial).byteCount <= limit { break }
                list = Array(list.prefix(list.count / 2))
            }
            out[key] = .array(list)
        }
        out["truncated"] = .bool(true)
        return out
    }
}
