import CoreShims

extension HomeSyncEngine {
    /// 送りたいノートのうち、係が変えたノート（mine）だけを送る。送れなかったものは理由つきで返し、待つ列に残す。
    ///
    /// ふつうの送信（flushPushes）は使わない: 受信しただけのノートにも、形をそろえるための送信が予定されることがあり、
    /// 係が頼まれていないノートを書くことになるため。
    func pushMine(_ mine: Set<String>) async -> [String: String] {
        var failed: [String: String] = [:]
        for id in mine.sorted() where pushQueue.contains(id) {
            pushQueue.removeAll { $0 == id }
            do {
                try await push(id)
            } catch {
                if !pushQueue.contains(id) { pushQueue.append(id) }
                failed[id] = error.localizedDescription
            }
        }
        persistQueue()
        return failed
    }

    func enqueue(_ ids: [String]) {
        for id in ids where !pushQueue.contains(id) { pushQueue.append(id) }
        persistQueue()
    }
}

/// 受信で書き変わったノートの名前をためておく所。
private final class ReceivedNotes: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []
    func add(_ id: String) { lock.withLock { _ = ids.insert(id) } }
    func take() -> [String] { lock.withLock { defer { ids = [] }; return ids.sorted() } }
}

/// 家のサーバーの「ノートの係」。iPad と同じ同期の決まりで動く、画面の無い端末。
///
/// - ノートの写しを持ち、同期サーバーから受信して新しくしておく。
/// - 命令を1つ受けるたびに: 受信 → 控え → 変える → 送る。iPad が閉じていても進む。
/// - iPad は、次に開いた時（開いていればすぐ）に受信して、部品ごとに合わせる。
@MainActor
final class NoteWorker {
    struct Settings {
        var directory: URL
        /// 命令で変えたノートを、ほかの端末の書き込みと行き違っていないか見守る時間。
        var guardWindow: TimeInterval = 48 * 3600
        var now: @Sendable () -> Date = { Date() }
    }

    /// 命令の答え。端末に任せるものは handled = false（今までどおり、端末あての命令として出す）。
    struct Answer {
        var handled: Bool
        var reason = ""
        var result: SecretaryObject = [:]

        var json: SecretaryJSON {
            handled ? ["handled": true, "result": .object(result)] : ["handled": false, "reason": .string(reason)]
        }
    }

    let settings: Settings
    /// 版と行に付く、この係の名前。
    let device: String
    let engine: HomeSyncEngine
    let repo: ServerNoteRepository
    let center: SecretaryActionCenter
    let local: FileHomeSyncLocal
    let state: any HomeSyncStateStore
    private let kv: ServerKVTransport
    private let api: any HomeSyncAPI
    private let images: ServerPageImages
    private let received = ReceivedNotes()
    private var listening = false
    private var tail: Task<Void, Never>?
    private static let guardPrefix = "mine:"

    init(api base: any HomeSyncAPI, settings: Settings) throws {
        self.settings = settings
        self.api = base
        let notes = settings.directory.appendingPathComponent("notes", isDirectory: true)
        let imageDirectory = notes.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        let state = FileHomeSyncState(folder: settings.directory.appendingPathComponent("sync", isDirectory: true))
        self.state = state
        local = FileHomeSyncLocal(notesDirectory: notes, imagesDirectory: imageDirectory)
        let now = settings.now
        // 端末の名前（版の最後に付く）。行の device にも入るので、アプリはすぐに受信しに来る。
        let device = state.string("device") ?? "srv" + String(UInt32.random(in: 0...UInt32.max), radix: 36)
        state.set("device", .string(device))
        self.device = device
        engine = HomeSyncEngine(
            api: NotesOnlyAPI(base: base), local: local, state: state,
            clock: HybridLogicalClock(device: device, now: { Int64((now().timeIntervalSince1970 * 1000).rounded(.down)) }),
            device: device, automatic: false, now: now)
        repo = ServerNoteRepository(directory: notes)
        kv = ServerKVTransport(api: base, now: now)
        images = ServerPageImages(api: base, state: state, imageDirectory: imageDirectory,
                                  pdfCache: settings.directory.appendingPathComponent("pdf-cache", isDirectory: true))
        center = SecretaryActionCenter(transport: kv, repo: repo, registry: Self.registry(images.environment()), clock: now)
        center.resources = SecretaryResources(imageDirectory: imageDirectory)
        // 本人の決めごと（12/28「許可なしで実行。その代わり前の版を保存して戻せるように」）はアプリと同じ。控えを取れないものは動かさない。
        let defaults = UserDefaults(suiteName: "note-worker") ?? .standard
        defaults.set(true, forKey: SecretaryAutoRunSettings.enabledKey)
        defaults.set(0, forKey: SecretaryAutoRunSettings.sinceKey)
        center.autoRun = SecretaryAutoRunSettings(defaults: defaults)
        center.undoStore = SecretaryUndoStore(directory: settings.directory.appendingPathComponent("undo", isDirectory: true))
        let history = NoteHistoryStore(directory: settings.directory.appendingPathComponent("history", isDirectory: true),
                                       notesDirectory: notes, now: now)
        center.keepVersion = { history.saveBeforeSecretaryInBackground($0) }
    }

    static func registry(_ pageImages: SecretaryPageImageEnvironment) -> SecretaryActionRegistry {
        var registry = SecretaryActionRegistry(definitions: SecretaryStandardActions.definitions,
                                               handlers: SecretaryStandardActions.handlers())
        registry.add(SecretaryReadActions.definitions, SecretaryReadActions.handlers())
        registry.add(SecretaryMoreActions.definitions, SecretaryMoreActions.handlers())
        registry.add(SecretaryPDFTocActions.definitions, SecretaryPDFTocActions.handlers())
        registry.add(SecretaryPageImageActions.definitions, SecretaryPageImageActions.handlers(pageImages))
        SecretaryLookupActions.install(into: &registry)
        SecretaryBatchAction.install(into: &registry)
        return registry
    }

    // MARK: 1つずつ動かす

    private func inOrder<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        tail = Task { @MainActor in _ = await task.value }
        return await task.value
    }

    // MARK: 受信と見守り

    /// 一度でも最後まで受信できたか（まだなら、写しがそろっていないので命令は端末に任せる）。
    var isReady: Bool { SyncJSON.number(state.value(HomeSyncEngine.lastPullOkKey)) != nil }

    /// 起動の時に1回: 前に止まった時、変えたのに送っていないノートがあれば送る。
    func recover() async {
        await inOrder {
            for id in self.local.documentIDs() {
                let before = self.local.document(id)
                if let after = await self.engine.stampLocal(id), after != before { self.watch([id]) }
            }
            await self.engine.enqueue(Array(self.guarded()))
            _ = await self.engine.pushMine(self.guarded())
            self.state.flush()
        }
    }

    /// 受信する。係が変えたノートで、ほかの端末の書き込みと行き違っていたら、合わせて送り直す。つながれば true。
    @discardableResult
    func refresh() async -> Bool {
        await inOrder { await self.pull() }
    }

    private func pull() async -> Bool {
        if !listening {
            listening = true
            let received = self.received
            await engine.setHandlers(status: nil, remoteChange: { received.add($0) })
        }
        await engine.pullNow()
        let ok = await engine.lastError == nil
        await settleReceived()
        let mine = guarded()
        if !mine.isEmpty { _ = await engine.pushMine(mine) }
        return ok
    }

    /// ほかの端末から届いて混ざった中身を、次の差分の「もと」にする（命令で変える前に必ず）。
    /// これをしないと、届いた線や「消した」印に、係の新しい版が付く。すると、本人がその後にした変更に勝ってしまう。
    private func settleReceived() async {
        for id in received.take() { _ = await engine.stampLocal(id) }
    }

    private func watch(_ ids: [String]) {
        for id in ids { state.set(Self.guardPrefix + id, .number(settings.now().timeIntervalSince1970)) }
    }

    /// 係が最近変えたノート（この間に行き違いが見つかったら、送り直してよいノート）。
    func guarded() -> Set<String> {
        var out: Set<String> = []
        for key in state.keys(withPrefix: Self.guardPrefix) {
            let at = SyncJSON.number(state.value(key)) ?? 0
            if settings.now().timeIntervalSince1970 - at > settings.guardWindow {
                state.set(key, nil)
            } else {
                out.insert(String(key.dropFirst(Self.guardPrefix.count)))
            }
        }
        return out
    }

    /// 命令のすぐ後など、行き違いを早く見つけたい間か。
    var isWatchful: Bool {
        state.keys(withPrefix: Self.guardPrefix).contains {
            settings.now().timeIntervalSince1970 - (SyncJSON.number(state.value($0)) ?? 0) < 120
        }
    }

    // MARK: 命令

    func run(id: String, action: String, args: SecretaryObject) async -> Answer {
        await inOrder { await self.process(id, action, args) }
    }

    /// 本人がロックしたノート。ロックは端末ごとの設定で、ノートの中身には書かれていない。
    enum Locks: Equatable {
        case known(Set<String>)
        /// 見分けられない（理由）。何も読まず、何も変えない。
        case unknown(String)
    }

    /// どの端末かが、ロックしたノートの一覧（端末の様子の `locked`）を1つでも書いていなければ「分からない」とする。
    /// 一覧を書かない前の版の端末は、`locks.json`（本人に聞いて書く。`{"端末の名前": ["ノートの id", …]}`）で補える。
    func locks() async -> Locks {
        guard let rows = try? await kv.listKv(prefix: SecretaryActionCenter.presencePrefix, limit: 200) else {
            return .unknown("端末の様子を読めませんでした")
        }
        guard !rows.isEmpty else { return .unknown("ロックの一覧を知らせた端末が、まだありません") }
        let file = settings.directory.appendingPathComponent("locks.json")
        let told = (try? Data(contentsOf: file)).flatMap { SecretaryJSON.parse($0)?.object } ?? [:]
        var ids: Set<String> = [], silent: [String] = []
        for row in rows {
            let device = String(row.key.dropFirst(SecretaryActionCenter.presencePrefix.count))
            guard let list = (row.data["locked"] ?? told[device])?.array else {
                silent.append(row.data["name"]?.string ?? device)
                continue
            }
            ids.formUnion(list.compactMap(\.string))
        }
        return silent.isEmpty ? .known(ids) : .unknown("ロックの一覧をまだ知らせていない端末があります（\(silent.joined(separator: "・"))）")
    }

    private func process(_ id: String, _ action: String, _ args: SecretaryObject) async -> Answer {
        func device(_ why: String) -> Answer { Answer(handled: false, reason: why) }
        if case .device(let why) = ServerPolicy.decide(action, args) { return device(why) }
        // いちばん新しい中身から始める（iPad が送り終えた書き込みは、ここで入る）。
        guard await pull() || isReady else { return device("同期サーバーから受信できませんでした") }
        guard isReady else { return device("ノートの写しがまだそろっていません") }
        let locked: Set<String>
        switch await locks() {
        case .unknown(let why): return device("ロックしたノートを見分けられないので動かしません。" + why)
        case .known(let ids): locked = ids
        }
        repo.hidden = locked // 一覧・検索・まとめて読むにも出さない
        if !locked.isDisjoint(with: SecretaryAutoRunPolicy.noteIDs(args)) { return device("ロックしたノートです") }
        // サーバーに無いノート（「この端末だけに保存」・まだ送っていないもの）は、持っている端末が動かせるように回す。
        // この命令の中で作るノート（id は「命令の id-番号」）は除く。
        let unknown = SecretaryAutoRunPolicy.noteIDs(args).filter {
            !$0.hasPrefix(id + "-") && repo.note(id: $0) == nil
        }
        if !unknown.isEmpty { return device("サーバーに無いノートです") }
        if let why = await blocker(action, args, locked: locked) { return device(why) }

        await center.receive(id, ["action": .string(action), "args": .object(args), "at": .string(SecretaryTime.jstISO(settings.now())),
                                  "device": .string(kv.device)])
        // カードで聞くことになったもの（控えを言わない命令など）は、サーバーでは動かさない。
        if center.pending.contains(where: { $0.id == id }) {
            await center.decline(id)
            return device("確かめてから動かす命令です")
        }
        guard var result = center.knownResult(id) else {
            return Answer(handled: true, result: ["state": "failed", "ok": false, "summary": "結果を読めませんでした", "error": "no result"])
        }
        let skipped = repo.hiddenCount
        if skipped > 0, ServerPolicy.readsManyNotes(action) { result["lockedSkipped"] = .number(Double(skipped)) }
        let edited = repo.takeEdited()
        guard !edited.isEmpty else { return Answer(handled: true, result: result) }

        watch(edited)
        await engine.enqueue(edited)
        let failed = await engine.pushMine(Set(edited))
        state.flush()
        if failed.isEmpty {
            result["synced"] = true
        } else {
            // 変更は手元の写しに残っていて、次の受信のたびに送り直す。
            result["synced"] = false
            result["note"] = "変更は家のサーバーの係が持っていて、同期サーバーへはまだ送れていません（続けて送り直します）"
            try? await kv.writeKv(SecretaryActionCenter.resPrefix + id, .object(result))
        }
        return Answer(handled: true, result: result)
    }

    /// 中身を見ないと決められない分（nil なら動かしてよい）。
    private func blocker(_ action: String, _ args: SecretaryObject, locked: Set<String>) async -> String? {
        if action == "restore_snapshot" {
            guard let snapshot = await center.readSnapshot(args["token"]?.string ?? "") else { return nil }
            let notes = (snapshot["parts"]?.array ?? []).compactMap { $0["note"]?.string ?? ($0["t"] == "doc" ? $0["id"]?.string : nil) }
            if !locked.isDisjoint(with: notes) { return "ロックしたノートです" }
            let decision = ServerPolicy.decideRestore(snapshot) { note, page in
                self.repo.note(id: note)?.pages.contains { $0.id == page } ?? false
            }
            if case .device(let why) = decision { return why }
        }
        // PDF の背景のページの複製・用紙の変更は、背景との対応を持つ端末で。
        let steps = action == "batch" ? (args["steps"]?.array ?? []) : [["action": .string(action), "args": .object(args)]]
        for step in steps where ["page_duplicate", "page_set_template"].contains(step["action"]?.string ?? "") {
            guard let note = step["args"]?["note"]?.string, repo.note(id: note) != nil else { continue }
            do {
                if try await images.pdfMap(note) != nil { return "PDF から作ったノートのページです" }
            } catch {
                return "同期サーバーから読めませんでした"
            }
        }
        return nil
    }
}
