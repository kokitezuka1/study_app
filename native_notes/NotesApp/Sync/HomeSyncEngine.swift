import Foundation

/// 同期の今の様子（設定画面・一覧に出す）。
struct HomeSyncSnapshot: Sendable, Equatable {
    var enabled = false
    var busy = false
    var lastSyncAt: Date?
    var lastError: String?
    /// まだ送れていない変更があるノートの数。
    var pendingPushCount = 0
    /// うまく送れないノートの数。
    var pushErrorCount = 0
    /// まだ送れていない小さなデータ（kv）の数。
    var pendingKvCount = 0
    /// サーバーにあって、まだ受け取っていないノートの数（入れ直した直後など）。
    var waitingNoteCount = 0
}

/// ページの画像と文字の配置が、この端末にどれだけ入っているか。
struct HomeSyncBlobCoverage: Sendable, Equatable {
    var stored = 0
    var total = 0
    var isComplete: Bool { stored >= total }
}

/// 他の端末から届いた kv の1行を受け取る口。key は頭（prefix）を除いたもの、value は削除なら nil。
typealias HomeSyncKvHandler = @Sendable (_ key: String, _ value: JSONValue?, _ record: JSONObject) async -> Void

/// 送り直しの待ち時間（だんだん長く。上限あり）。
struct SyncBackoff: Sendable, Equatable {
    var base: TimeInterval = 15
    var maximum: TimeInterval = 300

    /// attempt 回目（1から）の失敗のあとに待つ秒数。
    func delay(attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        let factor = pow(2.0, Double(min(attempt - 1, 30)))
        return min(base * factor, maximum)
    }
}

/// 家のサーバーとの端末間の同期（今のアプリの home_sync_engine.dart を移したもの）。
///
/// - 送信: ノートを保存するたびに（少しまとめて）、変わったページ・ノート情報・画像だけを送る。
/// - 受信: 数秒ごとに、前回より後に更新された行だけを取り込む。
/// - 混ぜ方は DocCRDT: 部品ごとの版と、消した印（墓石）で決める。どの順で混ぜても同じ結果になる。
/// - このアプリの画面は版を付けずに保存するので、送る前・混ぜる前に「基準」（最後に版を付けた内容）との差から
///   版を付ける（stamp）。
actor HomeSyncEngine {
    // 受信の間隔。何かが変わった直後の1分間は短く、それ以外は長く（電池のため）。
    static let pullIntervalBusy: TimeInterval = 4
    static let pullIntervalIdle: TimeInterval = 30
    // 変わったらすぐ知らせる（realtime）がつながっている間の、念のための見回りの間隔。
    // 知らせを落としても、これで追いつく。
    static let pullIntervalRealtimeBusy: TimeInterval = 30
    static let pullIntervalRealtimeIdle: TimeInterval = 120
    /// realtime の知らせから受信するまでに待つ秒数（続けて届く知らせを1回の受信にまとめる）。
    static let realtimePullDelay: TimeInterval = 0.35
    static let busyWindow: TimeInterval = 60
    static let pushDelay: TimeInterval = 1.2
    /// サーバー側の処理が書いた kv の device。受信の頻度を上げ続けないよう、活動に数えない。
    static let serverDevices: Set<String> = ["server", "secretary", "remote"]
    /// サーバーの行に付ける印。この印があるデータは、版を持つ新しい端末が書いたもの。
    static let marker = "crdt"

    let api: HomeSyncAPI
    let local: HomeSyncLocal
    let state: HomeSyncStateStore
    let clock: HybridLogicalClock
    let device: String
    private let now: @Sendable () -> Date
    /// タイマーで自動に送受信するか（テストでは false にして、手で呼ぶ）。
    private let automatic: Bool
    private let pushBackoff: SyncBackoff
    private let pullBackoff: SyncBackoff

    private var onStatus: (@Sendable (HomeSyncSnapshot) -> Void)?
    private var onRemoteChange: (@Sendable (String) -> Void)?

    /// 受信で書いたが、開いている画面がまだ読み直していない中身（ノートの id → 書いた中身と、その時のファイルの見分け）。
    ///
    /// 画面が次に保存するのは、画面が持っている版（前の基準）から作った中身。だから基準は、画面が読み直すまで前のまま待つ。
    /// - 早く新しくすると、画面がまだ知らない届いた部品を「この端末で消した」と数えてしまう。
    /// - 読み直した後も前のままだと、届いた「消した」印に自分の新しい版が付き（ほかの端末が戻しても、また消える）、
    ///   届いた部品を消しても「消した」印が付かない（消したのに戻ってくる）。
    private var unread: [String: (stamp: String?, json: JSONObject)] = [:]
    private let isNoteOpen: @Sendable (String) -> Bool

    private var pushQueue: [String]
    private var pushing = false
    private var pulling = false
    private var flushingKv = false
    private var active = true
    private var pushFailures = 0
    private var pullFailures = 0
    private var lastSyncActivity = Date.distantPast
    private var lastPullAt: Date?
    private var lastBlobCheck: Date?
    private(set) var lastSyncAt: Date?
    private var pushError: String?
    private var pullError: String?
    private var otherError: String?
    private var noteErrors: [String: String] = [:]
    private var unsentSince: [String: Date] = [:]
    private var kvHandlers: [String: HomeSyncKvHandler] = [:]
    /// 受け口がまだ無かった kv の行（キー → 値・行）。
    private var unhandledKv: [String: (JSONValue?, JSONObject)] = [:]
    private var prefetchMisses: [String: Date] = [:]
    /// ノートごとの、画像・文字の配置のキー（ファイルの見分けが同じ間は使い回す）。
    private struct BlobKeysEntry {
        var stamp: String
        var updated: String
        /// 題名に「テキスト」があるノート（スタサプのテキストなど）。
        var isText: Bool
        var skip: Bool
        var keys: [String]
    }
    private var blobKeysCache: [String: BlobKeysEntry] = [:]
    private var prefetching = false
    /// 前もって保存の途中か。
    var isPrefetching: Bool { prefetching }
    /// 開いたノート（新しく開いた順。openedNoteLimit 冊まで）と、並び順が変わった回数。
    private var openedNotes: [String] = []
    private var blobOrderVersion = 0
    /// realtime（SSE）がつながっているか。つながっている間は、見回りの受信の間隔を長くする。
    private(set) var realtimeConnected = false
    /// realtime の知らせで予定した受信。
    private var nudgeTask: Task<Void, Never>?
    /// 今受け取っているまとまりのうち、まだのノートの数。
    private var notesInBatch = 0
    /// 受信している間に、もう一度受信を頼まれた（終わったらすぐ、もう一度受信する）。
    private var pullRequested = false

    private var loopTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var started = false

    init(api: HomeSyncAPI, local: HomeSyncLocal, state: HomeSyncStateStore, clock: HybridLogicalClock,
         device: String, automatic: Bool = true,
         pushBackoff: SyncBackoff = SyncBackoff(base: 15, maximum: 300),
         pullBackoff: SyncBackoff = SyncBackoff(base: 30, maximum: 600),
         isNoteOpen: @escaping @Sendable (String) -> Bool = { OpenNoteCounter.shared.isOpen($0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.isNoteOpen = isNoteOpen
        self.local = local
        self.state = state
        self.clock = clock
        self.device = device
        self.automatic = automatic
        self.pushBackoff = pushBackoff
        self.pullBackoff = pullBackoff
        self.now = now
        self.pushQueue = state.stringList("pushQueue")
        clock.device = device
        clock.restore(state.string("hlc"))
        clock.onAdvance = { [state] value in state.set("hlc", .string(value)) }
    }

    /// 端末の名前（覚え書きに無ければ作る。今のアプリと同じく d + 36進の乱数）。
    static func deviceID(state: HomeSyncStateStore) -> String {
        if let id = state.string("device"), !id.isEmpty { return id }
        let id = "d" + String(UInt32.random(in: 0...UInt32.max), radix: 36)
        state.set("device", .string(id))
        return id
    }

    func setHandlers(status: (@Sendable (HomeSyncSnapshot) -> Void)?, remoteChange: (@Sendable (String) -> Void)?) {
        onStatus = status
        onRemoteChange = remoteChange
        publish()
    }

    // MARK: 様子

    var lastError: String? { pushError ?? pullError ?? otherError }
    var pushErrors: [String: String] { noteErrors }
    var pendingPushCount: Int { pushQueue.count }

    var snapshot: HomeSyncSnapshot {
        HomeSyncSnapshot(enabled: true, busy: pushing || pulling, lastSyncAt: lastSyncAt, lastError: lastError,
                         pendingPushCount: pushQueue.count, pushErrorCount: noteErrors.count,
                         pendingKvCount: state.keys(withPrefix: "pendingKv:").count,
                         waitingNoteCount: notesInBatch + state.keys(withPrefix: Self.failedPrefix).count)
    }

    private func publish() {
        onStatus?(snapshot)
    }

    /// noteID の変更が olderThan より長く送れていないか。
    func hasLongUnsent(_ noteID: String, olderThan: TimeInterval = 120) -> Bool {
        guard let since = unsentSince[noteID] else { return false }
        return now().timeIntervalSince(since) > olderThan
    }

    // MARK: 始める・止める

    /// 同期を始める（最初の送受信のあと、タイマーで受信を続ける）。
    func start() {
        guard !started else { return }
        started = true
        loopTask = Task { [weak self] in
            await self?.initialSync()
            await self?.runPullLoop()
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        pushTask?.cancel()
        pushTask = nil
        nudgeTask?.cancel()
        nudgeTask = nil
        realtimeConnected = false
        started = false
        state.flush()
    }

    /// 前面に戻った（true）・裏に回った（false）。
    func setActive(_ isActive: Bool) async {
        let was = active
        active = isActive
        if isActive && !was {
            await syncNow()
        } else if !isActive {
            // 裏に回る前に、たまっている変更を送り切る。
            await flushPushes()
            state.flush()
            // 受信の途中なら、iOS が待ってくれる間（30秒ほど）は続ける。
            while pulling && !active && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            state.flush()
        }
    }

    private var isBusy: Bool { now().timeIntervalSince(lastSyncActivity) < Self.busyWindow }

    /// 次に受信するまでの秒数（失敗が続いたら長く待つ）。
    func nextPullDelay() -> TimeInterval {
        let normal: TimeInterval
        if realtimeConnected {
            normal = isBusy ? Self.pullIntervalRealtimeBusy : Self.pullIntervalRealtimeIdle
        } else {
            normal = isBusy ? Self.pullIntervalBusy : Self.pullIntervalIdle
        }
        return max(normal, pullBackoff.delay(attempt: pullFailures))
    }

    // MARK: 変わったらすぐ知らせる（realtime）

    /// realtime（Sync/HomeRealtime.swift）がつながった・切れた。
    /// つながった時は、切れていた間の分を取るために一度受信する。
    func setRealtimeConnected(_ connected: Bool) {
        let was = realtimeConnected
        realtimeConnected = connected
        if connected && !was { requestPull() }
    }

    /// realtime の知らせ（ほかの端末がノート・ページ・kv を書いた）。少しだけ待って受信する。
    /// この端末が書いたもの（送った行が戻ってきただけ）は受信しない。
    func realtimeChanged(device from: String?) {
        if let from, from == device { return }
        if let from, !Self.serverDevices.contains(from) { markSyncActivity() }
        requestPull()
    }

    /// 少し後に受信する（もう予定していれば、それにまとめる）。
    private func requestPull(after seconds: TimeInterval = HomeSyncEngine.realtimePullDelay) {
        guard nudgeTask == nil, started else { return }
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            await self?.runRequestedPull()
        }
    }

    private func runRequestedPull() async {
        nudgeTask = nil
        guard active, !Task.isCancelled else { return }
        await pullNow()
    }

    private func runPullLoop() async {
        while !Task.isCancelled {
            let delay = nextPullDelay()
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            if active { await pullNow() }
        }
    }

    private func markSyncActivity() {
        lastSyncActivity = now()
    }

    /// 最初の送受信（起動時）。
    func initialSync() async {
        await pullNow()
        await flushPendingKv()
        await retryPendingDeletes()
        // この端末のノートで、サーバーより新しいもの・まだ無いものを送る（送り済みは指紋で飛ばす）。
        for id in local.documentIDs() {
            if let json = local.document(id), json["sync"] != .bool(false), !pushQueue.contains(id) {
                pushQueue.append(id)
            }
        }
        persistQueue()
        await flushPushes()
    }

    /// 今すぐ送受信する（設定画面の「今すぐ同期」・前面復帰時）。
    func syncNow() async {
        await flushPushes()
        await flushPendingKv()
        await pullNow()
    }

    /// ノートを保存したときに呼ぶ。少し待ってまとめて送る。
    func schedulePush(_ noteID: String) {
        if !pushQueue.contains(noteID) { pushQueue.append(noteID) }
        if unsentSince[noteID] == nil { unsentSince[noteID] = now() }
        persistQueue()
        markSyncActivity()
        publish()
        guard automatic else { return }
        armPush(after: Self.pushDelay)
    }

    private func armPush(after seconds: TimeInterval) {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.flushPushes()
        }
    }

    private func persistQueue() {
        state.set("pushQueue", .array(pushQueue.map { .string($0) }))
    }

    /// ノートを開いたとき・開き直したとき（画面がファイルから読み直したとき）。
    /// 今の内容に版を付けて基準にし、直前に受信していなければ受信する。
    func noteOpened(_ noteID: String) async {
        _ = stampLocal(noteID)
        if let last = lastPullAt, now().timeIntervalSince(last) < 3 { return }
        await pullNow()
    }

    // MARK: 版を付ける

    /// 手元のノートに、基準との差から版を付ける（書き換えたらファイルにも書く）。版を付けた内容を返す。
    @discardableResult
    func stampLocal(_ noteID: String) -> JSONObject? {
        var result: JSONObject?
        let state = self.state, clock = self.clock, hold = isUnread(noteID)
        local.updateDocument(noteID) { current in
            guard let current else { return nil }
            let stamped = Self.stamped(noteID, current, state: state, clock: clock, hold: hold)
            result = stamped
            return stamped == current ? nil : stamped
        }
        return result
    }

    /// 受信で書いた中身を、開いている画面がまだ読み直していないか。
    private func isUnread(_ noteID: String) -> Bool {
        guard unread[noteID] != nil else { return false }
        if isNoteOpen(noteID) { return true }
        unread[noteID] = nil
        return false
    }

    /// 受信で書いた。画面が開いていれば、読み直すまで基準を待たせる。
    private func wroteReceived(_ noteID: String, _ json: JSONObject) {
        unread[noteID] = nil
        guard isNoteOpen(noteID) else { return }
        // ファイルがまだこの中身の時だけ、見分けを覚える（間に画面が保存していたら、読み直しても別の中身）。
        var stamp: String?
        let local = self.local
        local.updateDocument(noteID) { current in
            if current == json { stamp = local.documentStamp(noteID) }
            return nil
        }
        unread[noteID] = (stamp, json)
    }

    /// 開いている画面が、受信で書いた中身を読み直した（stamp は読んだファイルの見分け）。ここで基準を新しくする。
    /// 読んだ後にまた届いていれば何もしない（その知らせで、もう一度読み直す）。
    func noteReloaded(_ noteID: String, stamp: String) {
        guard let received = unread[noteID], received.stamp == stamp,
              state.string("written:\(noteID)") == jsonFingerprint(received.json) else { return }
        state.setBasis(noteID, received.json)
        state.set("written:\(noteID)", nil)
        unread[noteID] = nil
    }

    /// current（ファイルの今の内容）に版を付けたもの。基準も更新する。
    /// hold: 開いている画面がまだ読み直していない（書いたままでも、基準を新しくしない）。
    static func stamped(_ noteID: String, _ current: JSONObject, state: HomeSyncStateStore,
                        clock: HybridLogicalClock, hold: Bool = false) -> JSONObject {
        // 同期エンジンが書いたまま（誰も直していない）なら、もう版は付いている。
        if let written = state.string("written:\(noteID)"), written == jsonFingerprint(current) {
            if hold { return current }
            state.setBasis(noteID, current)
            state.set("written:\(noteID)", nil)
            return current
        }
        let basis = state.basis(noteID) ?? firstBasis(current)
        let result = DocCRDT.stamp(current, basis: basis, clock: clock)
        state.setBasis(noteID, result)
        state.set("written:\(noteID)", nil)
        return result
    }

    /// 初めて版を付けるノートの基準。版を1つも持たない（この端末で作った）ノートは nil（全部が新しい）。
    /// 版を持つノート（今のアプリ・サーバーから来た）は、今の内容から「版の無い部品」だけを除いたもの
    /// （版のある部品はそのまま、版の無い部品は新しい版になる）。
    static func firstBasis(_ current: JSONObject) -> JSONObject? {
        guard DocCRDT.maxVersion(current) != nil else { return nil }
        var basis = current
        basis["pages"] = SyncJSON.list(SyncJSON.maps(current["pages"]).map { page in
            var p = page
            for key in DocCRDT.elementKeys where p[key] != nil {
                p[key] = SyncJSON.list(SyncJSON.maps(page[key]).filter { SyncJSON.string($0["v"]) != nil })
            }
            return p
        })
        return basis
    }

    /// 混ぜた結果を書いたことを覚える（次に版を付けるとき、誰も直していなければそのまま基準にする）。
    private static func rememberWritten(_ noteID: String, _ json: JSONObject, state: HomeSyncStateStore) {
        state.set("written:\(noteID)", .string(jsonFingerprint(json)))
    }

    // MARK: 送信

    /// 送り待ちのノートを送る。
    func flushPushes() async {
        guard !pushing else { return }
        pushing = true
        publish()
        await retryPendingDeletes()
        var tried = pushQueue.count
        var failed = false
        while !pushQueue.isEmpty && tried > 0 {
            tried -= 1
            let id = pushQueue.removeFirst()
            do {
                try await push(id)
                noteErrors[id] = nil
                unsentSince[id] = nil
                if noteErrors.isEmpty { pushError = nil }
            } catch {
                // 送れなかったノートは次の機会にもう一度送る。
                pushQueue.append(id)
                noteErrors[id] = error.localizedDescription
                pushError = "送信できませんでした: \(error.localizedDescription)"
                failed = true
                // サーバーが答えた失敗（そのノートだけの問題）なら次のノートへ。つながらないなら中断。
                if (error as? HomeSyncError)?.isServerAnswer != true { break }
            }
        }
        persistQueue()
        if pushQueue.isEmpty {
            lastSyncAt = now()
            pushFailures = 0
        } else if failed {
            pushFailures += 1
        }
        pushing = false
        publish()
        if !pushQueue.isEmpty && automatic {
            // 失敗したらだんだん長く待つ。送っている間に足されただけなら、いつもの間で送る。
            armPush(after: failed ? pushBackoff.delay(attempt: max(1, pushFailures)) : Self.pushDelay)
        }
    }

    /// 送る時のノート情報（ページを除き、ページの並びを pageIds にしたもの）。
    static func metaOf(_ doc: JSONObject) -> JSONObject {
        var meta = doc
        meta["pages"] = nil
        meta["updated"] = nil
        meta["pageIds"] = .array(SyncJSON.maps(doc["pages"]).map { $0["id"] ?? .null })
        return meta
    }

    private static func plain(_ data: JSONValue?) -> JSONObject {
        var out = SyncJSON.strMap(data)
        out[marker] = nil
        return out
    }

    private static func hasMarker(_ data: JSONValue?) -> Bool {
        SyncJSON.object(data)?[marker] == .number(1)
    }

    private static func withMarker(_ data: JSONObject) -> JSONValue {
        var out = data
        out[marker] = .number(1)
        return .object(out)
    }

    /// 混ぜた結果を、手元の保存時刻より新しい「更新」として書く内容にする。
    static func touched(_ merged: JSONObject, fresh: JSONObject?, remoteEdited: Int64) -> JSONObject {
        let base = fresh.map { SyncJSON.millis(ofISO: $0["updated"]) + 1 } ?? 0
        var out = merged
        out["updated"] = .string(SyncJSON.iso(millis: max(base, remoteEdited)))
        return out
    }

    private static func editedOf(_ record: JSONObject?) -> Int64 {
        SyncJSON.int64(record?["edited"]) ?? 0
    }

    private static func pagesByID(_ json: JSONObject) -> [String: JSONObject] {
        var out: [String: JSONObject] = [:]
        for page in SyncJSON.maps(json["pages"]) {
            if let id = SyncJSON.string(page["id"]) { out[id] = page }
        }
        return out
    }

    private static func pageIDs(_ json: JSONObject) -> [String] {
        SyncJSON.maps(json["pages"]).compactMap { SyncJSON.string($0["id"]) }
    }

    /// ノートを送る。サーバーの内容を取り、混ぜてから送る（手元に無い内容を上書きで消さない）。
    private func push(_ noteID: String) async throws {
        guard var json = stampLocal(noteID), json["sync"] != .bool(false) else { return }

        // ページが参照する画像を先に置く（受け取った側で画像が欠けないように）。
        for key in local.imageKeys(of: json).sorted() {
            if state.bool("blob:\(key)") { continue }
            guard let bytes = local.blob(key) else { continue }
            try await api.uploadBlob(key, bytes)
            state.set("blob:\(key)", .bool(true))
        }

        let edited = SyncJSON.millis(ofISO: json["updated"])
        var changed: [String] = []
        var serverPages: [String: JSONObject] = [:]
        var fragPages: [JSONObject] = []
        var tombs: [String: String] = [:]
        for page in SyncJSON.maps(json["pages"]) {
            guard let pageID = SyncJSON.string(page["id"]) else { continue }
            if state.string("page:\(pageID)") == jsonFingerprint(page) { continue }
            changed.append(pageID)
            guard let record = try await api.get("pages", HomeSyncRecordID.page(pageID)) else { continue }
            let data = record["data"]
            if record["deleted"] == .bool(true) {
                if !Self.hasMarker(data) {
                    tombs[pageID] = HybridLogicalClock.fromMillis(Self.editedOf(record))
                }
                continue
            }
            guard SyncJSON.object(data) != nil else { continue }
            let plain = Self.plain(data)
            serverPages[pageID] = plain
            fragPages.append(Self.hasMarker(data)
                ? plain
                : DocCRDT.adoptLegacyPage(plain, local: page, editedMs: Self.editedOf(record)))
        }

        // ノート情報。ページか情報に未送信の変更があるときだけ、サーバーの分を取る。
        let metaNow = Self.metaOf(json)
        var serverMeta: JSONObject?
        var metaFrag: JSONObject = [:]
        let needMeta = !changed.isEmpty || state.string("meta:\(noteID)") != jsonFingerprint(metaNow)
        if needMeta {
            let record = try await api.get("notes", HomeSyncRecordID.note(noteID))
            if let record, record["deleted"] != .bool(true), SyncJSON.object(record["meta"]) != nil {
                let data = record["meta"]
                let server = Self.plain(data)
                serverMeta = server
                metaFrag = server
                metaFrag["pageIds"] = nil
                if !Self.hasMarker(data) {
                    metaFrag = DocCRDT.adoptLegacyMeta(metaFrag, local: json, editedMs: Self.editedOf(record))
                }
            }
        }
        var frag = metaFrag
        frag["pages"] = SyncJSON.list(fragPages)
        let pagesGone = SyncJSON.stringMap(metaFrag["pagesGone"]).merging(tombs) { _, new in new }
        frag["pagesGone"] = pagesGone.isEmpty ? nil : SyncJSON.value(pagesGone)
        clock.observe(DocCRDT.maxVersion(frag))

        // 送る時の混ぜ合わせでは墓石を捨てない（送る墓石は、まだ伝わり終えていない。DocCRDT.gcBefore）。
        let merged = DocCRDT.mergeDoc(json, frag, gcBeforeMs: nil)
        if merged != json {
            // 混ぜた結果を手元にも書く（書く直前の最新の内容とも混ぜる）。
            var wrote = false
            var latest: JSONObject?
            let state = self.state, clock = self.clock, hold = isUnread(noteID)
            local.updateDocument(noteID) { fresh in
                guard let fresh else { return nil }
                let stamped = Self.stamped(noteID, fresh, state: state, clock: clock, hold: hold)
                let m = DocCRDT.mergeDoc(stamped, frag, gcBeforeMs: nil)
                if m == fresh {
                    latest = fresh
                    return nil
                }
                let out = m == stamped ? stamped : Self.touched(m, fresh: fresh, remoteEdited: edited)
                if m != stamped {
                    wrote = true
                    Self.rememberWritten(noteID, out, state: state)
                }
                latest = out
                return out
            }
            if wrote {
                if let latest { wroteReceived(noteID, latest) }
                onRemoteChange?(noteID)
            }
            // 書いた中身をそのまま使う（ファイルを読み直さない）。
            json = latest ?? local.document(noteID) ?? json
        }

        let pages = Self.pagesByID(json)
        for pageID in changed {
            guard let page = pages[pageID] else { continue }
            let hash = jsonFingerprint(page)
            if serverPages[pageID].map(jsonFingerprint) != hash {
                try await api.upsert("pages", HomeSyncRecordID.page(pageID), [
                    "note_id": .string(noteID),
                    "page_id": .string(pageID),
                    "data": Self.withMarker(page),
                    "edited": .number(Double(edited)),
                    "deleted": .bool(false),
                    "device": .string(device),
                ])
            }
            state.set("page:\(pageID)", .string(hash))
        }

        // 消したページ（墓石がある）は、古い端末のために「消した」行も書く。
        let ids = Self.pageIDs(json)
        let previous = state.stringList("pages:\(noteID)")
        let gone = SyncJSON.object(json["pagesGone"]) ?? [:]
        for removed in previous where pages[removed] == nil && gone[removed] != nil {
            try await api.upsert("pages", HomeSyncRecordID.page(removed), [
                "note_id": .string(noteID),
                "page_id": .string(removed),
                "data": .object([Self.marker: .number(1)]),
                "edited": .number(Double(edited)),
                "deleted": .bool(true),
                "device": .string(device),
            ])
            state.set("page:\(removed)", nil)
        }
        state.set("pages:\(noteID)", .array(ids.map { .string($0) }))

        let meta = Self.metaOf(json)
        let metaHash = jsonFingerprint(meta)
        if needMeta && serverMeta.map(jsonFingerprint) != metaHash {
            try await api.upsert("notes", HomeSyncRecordID.note(noteID), [
                "note_id": .string(noteID),
                "meta": Self.withMarker(meta),
                "edited": .number(Double(edited)),
                "deleted": .bool(false),
                "device": .string(device),
            ])
        }
        state.set("meta:\(noteID)", .string(metaHash))
    }

    /// ノートを消したとき、または同期をオフにしたとき。他の端末からも消える。
    /// 送れなかったときは `pendingDelete:` に残し、次の送信・起動のときにやり直す。
    func removeRemote(_ noteID: String, imageKeys: [String]) async {
        pushQueue.removeAll { $0 == noteID }
        persistQueue()
        unsentSince[noteID] = nil
        noteErrors[noteID] = nil
        state.set("pendingDelete:\(noteID)", .object([
            "images": .array(imageKeys.map { .string($0) }),
            "pages": .array(state.stringList("pages:\(noteID)").map { .string($0) }),
        ]))
        state.setBasis(noteID, nil)
        state.set("written:\(noteID)", nil)
        await runPendingDelete(noteID)
        publish()
    }

    private func runPendingDelete(_ noteID: String) async {
        guard let pending = SyncJSON.object(state.value("pendingDelete:\(noteID)")) else {
            state.set("pendingDelete:\(noteID)", nil)
            return
        }
        do {
            try await api.upsert("notes", HomeSyncRecordID.note(noteID), [
                "note_id": .string(noteID),
                "meta": .object([:]),
                "edited": .number(Double(Int64((now().timeIntervalSince1970 * 1000).rounded()))),
                "deleted": .bool(true),
                "device": .string(device),
            ])
            for pageID in (SyncJSON.array(pending["pages"]) ?? []).compactMap({ SyncJSON.string($0) }) {
                try await api.delete("pages", HomeSyncRecordID.page(pageID))
                state.set("page:\(pageID)", nil)
            }
            // ほかのノートが使っている画像は、サーバーからも消さない。
            let shared = imageKeysUsedByOthers(noteID)
            for key in (SyncJSON.array(pending["images"]) ?? []).compactMap({ SyncJSON.string($0) }) {
                if shared.contains(key) { continue }
                try await api.deleteBlob(key)
                state.set("blob:\(key)", nil)
            }
            state.set("pages:\(noteID)", nil)
            state.set("meta:\(noteID)", nil)
            state.set("pendingDelete:\(noteID)", nil)
            otherError = nil
        } catch {
            otherError = "削除を送れませんでした: \(error.localizedDescription)"
            publish()
        }
    }

    /// 送れていない削除を、もう一度試す。
    private func retryPendingDeletes() async {
        for key in state.keys(withPrefix: "pendingDelete:") {
            await runPendingDelete(String(key.dropFirst("pendingDelete:".count)))
        }
    }

    private func imageKeysUsedByOthers(_ exceptNoteID: String) -> Set<String> {
        var keys: Set<String> = []
        for id in local.documentIDs() where id != exceptNoteID {
            if let json = local.document(id) { keys.formUnion(local.imageKeys(of: json)) }
        }
        return keys
    }

    /// 送り済みの印がある画像が、サーバーから消えていたら、印を外して送り直す（10分に1回まで）。
    func repairBlobs() async {
        if let last = lastBlobCheck, now().timeIntervalSince(last) < 600 { return }
        lastBlobCheck = now()
        do {
            let onServer = try await api.listIds("blobs")
            for id in local.documentIDs() {
                guard let json = local.document(id), json["sync"] != .bool(false) else { continue }
                var missing = false
                for key in local.imageKeys(of: json) where state.bool("blob:\(key)") {
                    if onServer.contains(HomeSyncRecordID.blob(key)) { continue }
                    state.set("blob:\(key)", nil)
                    missing = true
                }
                if missing { schedulePush(id) }
            }
        } catch {
            // 次の機会にまた調べる。
        }
    }

    // MARK: 受信

    func pullNow() async {
        guard !pulling else {
            // 受信の途中で届いた知らせの分は、終わってからもう一度受信して取る。
            pullRequested = true
            return
        }
        pullRequested = false
        pulling = true
        publish()
        var activity = false
        pullError = nil
        let startedAt = now()
        do {
            try await pullCollection("notes", perPage: 100) { batch in
                for record in batch where SyncJSON.string(record["device"]) != self.device { activity = true }
                await self.applyNoteRows(batch)
            }
            // 小さなデータ（単語帳・予定・受講予定表など）は、ページより先に取る。
            // ページは数千行あり、途中で切れると、後ろの kv にいつまでもたどり着かなかった。
            try await pullCollection("kv", perPage: 100) { batch in
                for record in batch {
                    let from = SyncJSON.string(record["device"]) ?? ""
                    if from != self.device && !Self.serverDevices.contains(from) { activity = true }
                    await self.receiveKv(record)
                }
            }
            // 取り直しは、予定などの小さなデータの後（遅いノートが1冊あっても、予定が止まらないように）。
            await retryFailedNotes()
            // ページは大きいので、少しずつ取る。
            try await pullCollection("pages", perPage: 20) { batch in
                for record in batch where SyncJSON.string(record["device"]) != self.device { activity = true }
                var byNote: [String: [JSONObject]] = [:]
                var order: [String] = []
                for record in self.newPageRows(batch) {
                    guard let noteID = SyncJSON.string(record["note_id"]) else { continue }
                    if byNote[noteID] == nil { order.append(noteID) }
                    byNote[noteID, default: []].append(record)
                }
                await self.applyInOrder(order.map { (noteID: $0, meta: nil, pages: byNote[$0] ?? []) })
            }
            if activity { markSyncActivity() }
            lastPullAt = now()
            lastSyncAt = now()
            pullFailures = 0
            state.set(Self.lastPullOkKey, .number(Double(Int64((now().timeIntervalSince1970 * 1000).rounded()))))
            if !state.keys(withPrefix: "pendingKv:").isEmpty { await flushPendingKv() }
        } catch {
            pullError = "受信できませんでした: \(error.localizedDescription)"
            pullFailures += 1
            // つながりが切れて受け取れなかったノートは、5分待たずに、次の受信ですぐ取り直す。
            if Self.isConnectionLoss(error) { retryWithoutWaiting(failedSince: startedAt) }
        }
        notesInBatch = 0
        pulling = false
        publish()
        if pullRequested {
            pullRequested = false
            requestPull()
        }
    }

    /// ノートのページをまとめて取る時の、1回の上限（サーバーの1回の上限に合わせる）。
    static let bulkPageLimit = 500

    /// 最後に受信が最後までうまくいった時刻（ミリ秒）の覚え書きのキー。墓石を捨てるかの判断に使う。
    static let lastPullOkKey = "lastPullOkMs"

    /// 最後に受信が最後までうまくいった時刻（無ければ nil）。
    var lastSuccessfulPull: Date? {
        SyncJSON.int64(state.value(Self.lastPullOkKey)).map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    /// このノートを混ぜる時に墓石を捨てる基準（捨てないなら nil。DocCRDT.gcBefore）。
    private func gcThreshold(for noteID: String) -> Int64? {
        DocCRDT.gcBefore(now: now(), lastSuccessfulPull: lastSuccessfulPull,
                         hasUnsentChanges: pushQueue.contains(noteID) || unsentSince[noteID] != nil)
    }

    /// 位置は「更新時刻と id の組」。1回の取得ごとに保存するので、途中で失敗してもそこから続けられる。
    private func pullCollection(_ name: String, perPage: Int,
                                apply: ([JSONObject]) async -> Void) async throws {
        var cursor = state.string("cursor:\(name)") ?? ""
        var cursorID = state.string("cursorId:\(name)") ?? ""
        while true {
            let batch = try await api.listSince(name, since: cursor, sinceId: cursorID, perPage: perPage)
            guard let last = batch.last else { return }
            await apply(batch)
            cursor = SyncJSON.string(last["updated"]) ?? cursor
            cursorID = SyncJSON.string(last["id"]) ?? ""
            state.set("cursor:\(name)", .string(cursor))
            state.set("cursorId:\(name)", .string(cursorID))
            if batch.count < perPage { return }
        }
    }

    // MARK: 受け取れなかったノート

    /// 受け取れなかったノートの覚え書き（値は失敗した時刻のミリ秒。0 なら次の受信ですぐ取り直す）。
    static let failedPrefix = "failed:"
    /// 続けてこの数のノートで通信が切れたら、つながっていないと見て、残りは次の受信に回す
    /// （時間切れを何十冊分も待たないため）。
    static let connectionLossLimit = 2

    /// サーバーが答えた失敗ではなく、通信が切れた・時間切れ・途中で止めた失敗か。
    static func isConnectionLoss(_ error: Error) -> Bool {
        (error as? HomeSyncError)?.isServerAnswer != true
    }

    private var nowMillis: Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }

    private func markFailed(_ noteID: String, at ms: Int64) {
        state.set(Self.failedPrefix + noteID, .number(Double(ms)))
    }

    private func retryWithoutWaiting(failedSince start: Date) {
        let startMs = Int64((start.timeIntervalSince1970 * 1000).rounded(.down))
        for key in state.keys(withPrefix: Self.failedPrefix) {
            if let at = SyncJSON.int64(state.value(key)), at >= startMs { state.set(key, .number(0)) }
        }
    }

    /// 受け取りに失敗したノート（壊れた行など）で、受信全体を止めない。通信が切れた失敗なら false を返す。
    @discardableResult
    private func applyNote(_ noteID: String, meta: JSONObject?, pages: [JSONObject]) async -> Bool {
        do {
            try await applyRemote(noteID, metaRecord: meta, pageRecords: pages)
            state.set(Self.failedPrefix + noteID, nil)
            return true
        } catch {
            markFailed(noteID, at: nowMillis)
            pullError = "一部のノートを受信できませんでした: \(error.localizedDescription)"
            return !Self.isConnectionLoss(error)
        }
    }

    /// 順に受け取る。つながっていないと分かったら、残りは試さずに次の受信へ回す。
    private func applyInOrder(_ items: [(noteID: String, meta: JSONObject?, pages: [JSONObject])]) async {
        var lost = 0
        for (i, item) in items.enumerated() {
            if lost >= Self.connectionLossLimit || Task.isCancelled {
                markFailed(item.noteID, at: 0)
                continue
            }
            lost = await applyNote(item.noteID, meta: item.meta, pages: item.pages) ? 0 : lost + 1
            if notesInBatch > 0 {
                notesInBatch = items.count - i - 1
                if i % 5 == 4 { publish() }
            }
        }
    }

    /// ノート情報の行を取り込む。ページの少ないノートから順に取るので、何百ページもある教科書を待たずに
    /// ふつうのノートが先に一覧へ出る（ノートどうしは独立なので、順を変えても結果は同じ）。
    private func applyNoteRows(_ batch: [JSONObject]) async {
        let localIDs = Set(local.documentIDs())
        var items: [(noteID: String, meta: JSONObject?, pages: [JSONObject])] = []
        for record in batch {
            guard let noteID = SyncJSON.string(record["note_id"]) else { continue }
            if localIDs.contains(noteID) && alreadyApplied(noteID, record) { continue }
            items.append((noteID: noteID, meta: record, pages: []))
        }
        notesInBatch = items.count
        publish()
        await applyInOrder(Self.smallestFirst(items))
        notesInBatch = 0
    }

    private static func smallestFirst(
        _ items: [(noteID: String, meta: JSONObject?, pages: [JSONObject])]
    ) -> [(noteID: String, meta: JSONObject?, pages: [JSONObject])] {
        let sizes = items.map { SyncJSON.array(SyncJSON.object($0.meta?["meta"])?["pageIds"])?.count ?? 0 }
        return items.indices.sorted { (sizes[$0], $0) < (sizes[$1], $1) }.map { items[$0] }
    }

    /// このノート情報の行は、もう取り込んである（途中で切れて同じまとまりを取り直した時に、読み直しを省く）。
    private func alreadyApplied(_ noteID: String, _ record: JSONObject) -> Bool {
        guard record["deleted"] != .bool(true), state.value(Self.failedPrefix + noteID) == nil,
              Self.hasMarker(record["meta"]), let sent = state.string("meta:\(noteID)") else { return false }
        let plain = Self.plain(record["meta"])
        guard sent == jsonFingerprint(plain) else { return false }
        let gone = SyncJSON.object(plain["pagesGone"]) ?? [:]
        let have = Set(state.stringList("pages:\(noteID)"))
        return (SyncJSON.array(plain["pageIds"]) ?? []).compactMap { SyncJSON.string($0) }
            .allSatisfy { have.contains($0) || gone[$0] != nil }
    }

    /// ページの行のうち、まだ取り込んでいないもの。入れ直した直後は、ノートと一緒に取ったばかりのページが
    /// 何千行もここをもう一度通る。同じ中身を1冊ずつ混ぜ直すと何分もかかり、その間は新しいノートや予定を受け取れない。
    private func newPageRows(_ batch: [JSONObject]) -> [JSONObject] {
        let localIDs = Set(local.documentIDs())
        var pagesOf: [String: Set<String>] = [:]
        return batch.filter { record in
            guard record["deleted"] != .bool(true), Self.hasMarker(record["data"]),
                  let noteID = SyncJSON.string(record["note_id"]), localIDs.contains(noteID),
                  state.value(Self.failedPrefix + noteID) == nil,
                  let pageID = SyncJSON.string(record["page_id"]),
                  let known = state.string("page:\(pageID)") else { return true }
            if pagesOf[noteID] == nil { pagesOf[noteID] = Set(state.stringList("pages:\(noteID)")) }
            guard pagesOf[noteID]?.contains(pageID) == true else { return true }
            return known != jsonFingerprint(Self.plain(record["data"]))
        }
    }

    /// 前に受け取れなかったノートを、サーバーから取り直して試す（サーバーが答えた失敗は5分おき）。
    private func retryFailedNotes() async {
        let nowMs = nowMillis
        let due = state.keys(withPrefix: Self.failedPrefix).filter { key in
            SyncJSON.int64(state.value(key)).map { nowMs - $0 >= 5 * 60 * 1000 } ?? true
        }
        guard !due.isEmpty else { return }
        var items: [(noteID: String, meta: JSONObject?, pages: [JSONObject])] = []
        for key in due {
            let noteID = String(key.dropFirst(Self.failedPrefix.count))
            do {
                items.append((noteID: noteID, meta: try await api.get("notes", HomeSyncRecordID.note(noteID)), pages: []))
            } catch {
                // つながらないなら、次の機会にまた試す。
                if Self.isConnectionLoss(error) { return }
            }
        }
        var lost = 0
        for item in Self.smallestFirst(items) where lost < Self.connectionLossLimit && !Task.isCancelled {
            do {
                // 上限より多い時に新しい行を落とさないよう、新しい順に取って、古い順に戻す。
                let pages = try await api.list("pages", filter: "note_id = \"\(item.noteID)\"", sort: "-updated",
                                               limit: Self.bulkPageLimit)
                let ok = await applyNote(item.noteID, meta: item.meta, pages: pages.reversed())
                lost = ok ? 0 : lost + 1
            } catch {
                markFailed(item.noteID, at: nowMillis)
                pullError = "一部のノートを受信できませんでした: \(error.localizedDescription)"
                lost = Self.isConnectionLoss(error) ? lost + 1 : 0
            }
        }
    }

    private func applyRemote(_ noteID: String, metaRecord givenMeta: JSONObject?,
                             pageRecords: [JSONObject]) async throws {
        var metaRecord = givenMeta
        let localJSON = local.document(noteID)
        if metaRecord?["deleted"] == .bool(true) {
            if let localJSON, localJSON["sync"] != .bool(false) {
                local.removeDocument(noteID)
                state.setBasis(noteID, nil)
                state.set("written:\(noteID)", nil)
                onRemoteChange?(noteID)
            }
            state.set("meta:\(noteID)", nil)
            state.set("pages:\(noteID)", nil)
            return
        }
        if localJSON?["sync"] == .bool(false) { return }

        if metaRecord == nil && localJSON == nil {
            // ページだけ届いた知らないノートは、ノート情報も取ってくる。
            metaRecord = try await api.get("notes", HomeSyncRecordID.note(noteID))
            guard let fetched = metaRecord, fetched["deleted"] != .bool(true) else { return }
            metaRecord = fetched
        }

        // ノート情報から、手元に無いページを取りに行く（通信は書き込みの前に済ませる）。
        var records = pageRecords
        let metaData = metaRecord?["meta"]
        let metaPlain: JSONObject = SyncJSON.object(metaData) != nil ? Self.plain(metaData) : [:]
        let pageIdsOrder = (SyncJSON.array(metaPlain["pageIds"]) ?? []).compactMap { SyncJSON.string($0) }
        if metaRecord != nil {
            let goneMap = SyncJSON.object(metaPlain["pagesGone"]) ?? [:]
            var have = Set(localJSON.map(Self.pageIDs) ?? [])
            for r in pageRecords { if let id = SyncJSON.string(r["page_id"]) { have.insert(id) } }
            var missing = pageIdsOrder.filter { !have.contains($0) && goneMap[$0] == nil }
            // 手元に無いページが多い時（入れ直した直後など）は、そのノートのページをまとめて取る
            // （1ページずつ取ると、何千ページもあるとノートが出るまでとても時間がかかるため）。
            if missing.count >= 3 {
                let wanted = Set(missing)
                var bulk: [JSONObject] = []
                do {
                    bulk = try await api.list("pages", filter: "note_id = \"\(noteID)\"", sort: "updated",
                                              limit: Self.bulkPageLimit)
                } catch let error as HomeSyncError where error.isServerAnswer || error == .timeout {
                    // まとめて取れなかった時（遅い回線で時間切れなど）は、1ページずつ取る。
                }
                for record in bulk {
                    guard let id = SyncJSON.string(record["page_id"]), wanted.contains(id) else { continue }
                    have.insert(id)
                    guard record["deleted"] != .bool(true), SyncJSON.object(record["data"]) != nil else { continue }
                    records.append(record)
                }
                missing = missing.filter { !have.contains($0) }
            }
            for id in missing {
                guard let record = try await api.get("pages", HomeSyncRecordID.page(id)),
                      record["deleted"] != .bool(true), SyncJSON.object(record["data"]) != nil else { continue }
                records.append(record)
            }
        }

        // 受け取った内容を、部品ごとの混ぜ合わせの入力（断片）にする。
        let localPages = localJSON.map(Self.pagesByID) ?? [:]
        var rawPages: [String: JSONObject] = [:]
        var fragPages: [String: JSONObject] = [:]
        var fragOrder: [String] = []
        var tombs: [String: String] = [:]
        var remoteEdited: Int64 = 0
        for record in records {
            guard let pageID = SyncJSON.string(record["page_id"]) else { continue }
            let edited = Self.editedOf(record)
            remoteEdited = max(remoteEdited, edited)
            let data = record["data"]
            if record["deleted"] == .bool(true) {
                // 新しい端末の「消した」行は、ノート情報の pagesGone（版つき）で伝わる。
                if !Self.hasMarker(data) { tombs[pageID] = HybridLogicalClock.fromMillis(edited) }
                continue
            }
            guard SyncJSON.object(data) != nil else { continue }
            let plain = Self.plain(data)
            rawPages[pageID] = plain
            if fragPages[pageID] == nil { fragOrder.append(pageID) }
            fragPages[pageID] = Self.hasMarker(data)
                ? plain
                : DocCRDT.adoptLegacyPage(plain, local: localPages[pageID], editedMs: edited)
        }
        var metaFrag: JSONObject = [:]
        if let metaRecord {
            let edited = Self.editedOf(metaRecord)
            remoteEdited = max(remoteEdited, edited)
            metaFrag = metaPlain
            metaFrag["pageIds"] = nil
            if !Self.hasMarker(metaData) {
                metaFrag = DocCRDT.adoptLegacyMeta(metaFrag, local: localJSON.map(Self.metaOf), editedMs: edited)
            }
        }
        // ノート情報の並び（古い端末のページは z を持たない）の順にそろえる。
        let orderSet = Set(pageIdsOrder)
        var ordered: [JSONObject] = pageIdsOrder.compactMap { fragPages[$0] }
        for id in fragOrder where !orderSet.contains(id) {
            if let p = fragPages[id] { ordered.append(p) }
        }
        var frag = metaFrag
        frag["pages"] = SyncJSON.list(ordered)
        let pagesGone = SyncJSON.stringMap(metaFrag["pagesGone"]).merging(tombs) { _, new in new }
        frag["pagesGone"] = pagesGone.isEmpty ? nil : SyncJSON.value(pagesGone)
        clock.observe(DocCRDT.maxVersion(frag))

        // 読み込み・混ぜ合わせ・書き込みを一続きにする。
        // 墓石を捨てるのは、この端末の受信が追いついていて、このノートに送っていない変更が無い時だけ。
        let gc = gcThreshold(for: noteID)
        var wrote = false
        var result: JSONObject?
        var written: JSONObject?
        let state = self.state, clock = self.clock, hold = isUnread(noteID)
        local.updateDocument(noteID) { fresh in
            if fresh?["sync"] == .bool(false) { return nil }
            guard let fresh else {
                guard SyncJSON.nonNull(frag["id"]) != nil, SyncJSON.nonNull(frag["title"]) != nil else { return nil }
                let merged = Self.touched(DocCRDT.mergeDoc([:], frag, gcBeforeMs: gc), fresh: nil, remoteEdited: remoteEdited)
                result = merged
                wrote = true
                // 新しく届いたノートは、届いた内容が基準。
                state.setBasis(noteID, merged)
                state.set("written:\(noteID)", nil)
                return merged
            }
            let stamped = Self.stamped(noteID, fresh, state: state, clock: clock, hold: hold)
            let merged = DocCRDT.mergeDoc(stamped, frag, gcBeforeMs: gc)
            result = merged
            if merged == fresh { return nil }
            if merged == stamped { return stamped }
            wrote = true
            let out = Self.touched(merged, fresh: fresh, remoteEdited: remoteEdited)
            Self.rememberWritten(noteID, out, state: state)
            written = out
            return out
        }
        guard let merged = result else { return }
        if let written { wroteReceived(noteID, written) }

        // サーバーと同じになったページは「送り済み」。違うもの（手元にだけ足した分など）は送る。
        var needPush = false
        let mergedPages = Self.pagesByID(merged)
        for (pageID, raw) in rawPages {
            guard let page = mergedPages[pageID] else {
                state.set("page:\(pageID)", nil)
                continue
            }
            let hash = jsonFingerprint(page)
            if hash == jsonFingerprint(raw) {
                state.set("page:\(pageID)", .string(hash))
            } else {
                needPush = true
            }
        }
        if metaRecord != nil {
            let metaHash = jsonFingerprint(Self.metaOf(merged))
            if metaHash != jsonFingerprint(metaPlain) {
                needPush = true
            } else if Self.hasMarker(metaData) {
                // サーバーと同じになったノート情報も「送り済み」。
                state.set("meta:\(noteID)", .string(metaHash))
            }
        }
        state.set("pages:\(noteID)", .array(Self.pageIDs(merged).map { .string($0) }))
        if wrote { onRemoteChange?(noteID) }
        if needPush { schedulePush(noteID) }
    }

    // MARK: 小さなデータ（kv）

    /// prefix で始まる kv の行を、他の端末から受け取ったときに handler を呼ぶ。
    /// 受け口が付く前に届いていた分も、ここで渡す。
    func onKv(prefix: String, handler: @escaping HomeSyncKvHandler) async {
        kvHandlers[prefix] = handler
        for key in unhandledKv.keys.sorted() {
            guard handlerFor(key)?.prefix == prefix, let entry = unhandledKv.removeValue(forKey: key) else { continue }
            await deliverKv(key, entry.0, entry.1, handler, prefix)
        }
    }

    /// key に合う受け口。頭が重なるときは、長いほうを使う。
    private func handlerFor(_ key: String) -> (prefix: String, handler: HomeSyncKvHandler)? {
        var best: (prefix: String, handler: HomeSyncKvHandler)?
        for (prefix, handler) in kvHandlers where key.hasPrefix(prefix) {
            if best == nil || prefix.count > best!.prefix.count { best = (prefix, handler) }
        }
        return best
    }

    private func deliverKv(_ key: String, _ value: JSONValue?, _ record: JSONObject,
                           _ handler: HomeSyncKvHandler, _ prefix: String) async {
        // この端末が送ったものは、もう手元にある。
        if SyncJSON.string(record["device"]) == device { return }
        await handler(String(key.dropFirst(prefix.count)), value, record)
    }

    /// kv の1行を、キーの頭に合う受け口へ渡す。受け口がまだ無ければ取っておく。
    private func receiveKv(_ record: JSONObject) async {
        let key = SyncJSON.string(record["key"]) ?? ""
        let data = record["data"]
        let value: JSONValue?
        if record["deleted"] == .bool(true) {
            value = nil
        } else if case .array? = data {
            // 配列で書かれたものは {"items": [...]} にして渡す。
            value = .object(["items": data ?? .array([])])
        } else if case .object? = data {
            value = data
        } else {
            value = nil
        }
        if let entry = handlerFor(key) {
            await deliverKv(key, value, record, entry.handler, entry.prefix)
        } else {
            unhandledKv[key] = (value, record)
        }
    }

    /// 小さなデータを1件送る（nil なら削除）。送れなければ、つながったときに送り直す。
    func putKv(_ key: String, _ data: JSONValue?) async {
        state.set("pendingKv:\(key)", .object([
            "data": data ?? .null,
            "edited": .number(Double(Int64((now().timeIntervalSince1970 * 1000).rounded()))),
        ]))
        publish()
        await flushPendingKv()
    }

    /// まだ送れていない小さなデータ（test に合うキー）があるか。
    func hasPendingKv(_ test: @Sendable (String) -> Bool) -> Bool {
        state.keys(withPrefix: "pendingKv:").contains { test(String($0.dropFirst("pendingKv:".count))) }
    }

    func flushPendingKv() async {
        guard !flushingKv else { return }
        flushingKv = true
        do {
            for stateKey in state.keys(withPrefix: "pendingKv:") {
                let key = String(stateKey.dropFirst("pendingKv:".count))
                guard let pendingValue = state.value(stateKey), let pending = SyncJSON.object(pendingValue) else {
                    state.set(stateKey, nil)
                    continue
                }
                let data = pending["data"]
                let isObject = SyncJSON.object(data) != nil
                try await api.upsert("kv", HomeSyncRecordID.kv(key), [
                    "key": .string(key),
                    "data": isObject ? (data ?? .object([:])) : .object([:]),
                    "edited": pending["edited"] ?? .number(Double(Int64((now().timeIntervalSince1970 * 1000).rounded()))),
                    "deleted": .bool(SyncJSON.nonNull(data) == nil),
                    "device": .string(device),
                ])
                // 送っている間に新しい値が入っていなければ、送り終わり。
                if state.value(stateKey) == pendingValue { state.set(stateKey, nil) }
            }
        } catch {
            otherError = "送信できませんでした: \(error.localizedDescription)"
        }
        flushingKv = false
        publish()
    }

    // MARK: ファイル（画像・文字の配置）

    /// このファイルはサーバーに置いてある（送った・取ってきた）ことが分かっているか。
    func isBlobOnServer(_ key: String) -> Bool { state.bool("blob:\(key)") }

    /// 手元に無ければサーバーから取ってきて手元に置く。画像は少し待って3回まで試す。
    /// エンジンの順番を待たない（受信・混ぜ合わせの最中でも、開いたページの画像をすぐ取りに行く）。
    nonisolated func ensureBlob(_ key: String, retries: [TimeInterval] = [0, 0.6, 2]) async -> Data? {
        if let data = local.blob(key) { return data }
        for delay in retries {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            if let data = await downloadBlob(key) { return data }
        }
        return nil
    }

    /// サーバーから取る（取れたら手元に書く）。
    nonisolated func downloadBlob(_ key: String) async -> Data? {
        guard HomeSyncFiles.isSafeBlobKey(key) else { return nil }
        do {
            guard let data = try await api.downloadBlob(key) else { return nil }
            local.writeBlob(key, data)
            state.set("blob:\(key)", .bool(true))
            return data
        } catch {
            return nil
        }
    }

    /// ほかのものと同じく、ファイルを1つ置く（すでにあれば何もしない）。置けたら true。
    func uploadBlob(_ key: String, _ data: Data) async -> Bool {
        if state.bool("blob:\(key)") { return true }
        do {
            try await api.uploadBlob(key, data)
            state.set("blob:\(key)", .bool(true))
            return true
        } catch {
            return false
        }
    }

    // MARK: 大きなファイル（録音・PDF。今のアプリの putBlob / removeBlob）

    /// 大きなファイルを、メモリに読み込まずに置く（すでにあれば何もしない）。置けた（すでにあった）ら true。
    func uploadBlobFile(_ key: String, from url: URL) async -> Bool {
        (try? await putBlobFile(key, from: url)) != nil
    }

    /// uploadBlobFile と同じ。置けなければ、その理由を投げる。
    func putBlobFile(_ key: String, from url: URL) async throws {
        if state.bool("blob:\(key)") { return }
        try await api.uploadBlobFile(key, fileURL: url)
        state.set("blob:\(key)", .bool(true))
    }

    /// 渡したキーのうち、いまサーバーに本当にあるもの（この端末の「置いた」の印ではなく、サーバーに聞く）。
    /// 印があるのにサーバーに無ければ、印を消す（次の送信で置き直す）。
    func confirmBlobsOnServer(_ keys: [String]) async throws -> Set<String> {
        let found = Set(try await api.blobFilePaths(keys).keys)
        for key in keys where state.bool("blob:\(key)") != found.contains(key) {
            state.set("blob:\(key)", found.contains(key) ? .bool(true) : nil)
        }
        return found
    }

    /// サーバーのファイルを、メモリに読み込まずに destination へ取る。取れたら true。
    func downloadBlobFile(_ key: String, to destination: URL) async -> Bool {
        do {
            guard try await api.downloadBlobFile(key, to: destination) else { return false }
            state.set("blob:\(key)", .bool(true))
            return true
        } catch {
            return false
        }
    }

    /// サーバーのファイルを消す（失敗しても何もしない。今のアプリと同じ）。
    func removeBlob(_ key: String) async {
        do {
            try await api.deleteBlob(key)
            state.set("blob:\(key)", nil)
        } catch {
            // つながらないときは残る（今のアプリと同じく、やり直さない）。
        }
    }

    /// 開いたノート（新しく開いた順）。前もって取る時に、いちばん先にする。
    static let openedNoteLimit = 8

    /// このノートの画像を先に取る（ノートを開いた時）。前もって取っている途中なら、次のまとまりから順番が変わる。
    func prioritizeBlobs(of noteID: String) {
        guard openedNotes.first != noteID else { return }
        openedNotes.removeAll { $0 == noteID }
        openedNotes.insert(noteID, at: 0)
        if openedNotes.count > Self.openedNoteLimit { openedNotes.removeLast() }
        blobOrderVersion += 1
    }

    /// 前もって取る順: 開いたノート（新しく開いた順）→ テキスト（題名に「テキスト」。更新が古いので、更新順だと
    /// いつまでも最後だった。12/26）→ ほかのノート。同じ組の中は、新しく更新されたノートから。
    private func blobRank(noteID: String, isText: Bool) -> Int {
        if let i = openedNotes.firstIndex(of: noteID) { return i }
        return isText ? Self.openedNoteLimit : Self.openedNoteLimit + 1
    }

    /// ゴミ箱に無い・同期するノートの、画像と文字の配置のキー（先に取る順。重なりは除く）。
    /// ノートのファイルが変わっていなければ、前に調べたキーを使う（毎回すべてのノートを読むと重いため）。
    private func blobKeysInOrder() -> [String] {
        var docs: [(rank: Int, updated: String, keys: [String])] = []
        var liveIDs: Set<String> = []
        for id in local.documentIDs() {
            liveIDs.insert(id)
            let stamp = local.documentStamp(id)
            let entry: BlobKeysEntry
            if let stamp, let cached = blobKeysCache[id], cached.stamp == stamp {
                entry = cached
            } else {
                guard let json = local.document(id) else {
                    blobKeysCache[id] = nil
                    continue
                }
                let skip = json["sync"] == .bool(false) || SyncJSON.string(json["trashed"]) != nil
                let list = skip ? [] : HomeSyncKeys.textLayoutKeys(json).sorted() + HomeSyncKeys.imageKeys(json).sorted()
                entry = BlobKeysEntry(stamp: stamp ?? "", updated: SyncJSON.dartString(json["updated"]),
                                      isText: SyncJSON.dartString(json["title"]).contains("テキスト"),
                                      skip: skip, keys: list)
                if stamp != nil { blobKeysCache[id] = entry } else { blobKeysCache[id] = nil }
            }
            if entry.skip { continue }
            docs.append((blobRank(noteID: id, isText: entry.isText), entry.updated, entry.keys))
        }
        for id in blobKeysCache.keys where !liveIDs.contains(id) {
            blobKeysCache[id] = nil
        }
        docs.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return SyncJSON.compare(a.updated, b.updated) > 0
        }
        var seen: Set<String> = []
        var keys: [String] = []
        for doc in docs {
            for key in doc.keys where seen.insert(key).inserted && HomeSyncFiles.isSafeBlobKey(key) {
                keys.append(key)
            }
        }
        return keys
    }

    /// 手元に無い画像と文字の配置のキー（先に取る順）。少し前にサーバーに無いと分かったものは除く。
    func missingBlobKeys() -> [String] {
        let current = now()
        return blobKeysInOrder().filter { key in
            if let miss = prefetchMisses[key], current.timeIntervalSince(miss) < 600 { return false }
            return !local.hasBlob(key)
        }
    }

    /// 画像と文字の配置の、手元にある数・全部の数（設定の画面に出す）。
    func blobCoverage() -> HomeSyncBlobCoverage {
        let keys = blobKeysInOrder()
        return HomeSyncBlobCoverage(stored: keys.reduce(0) { $0 + (local.hasBlob($1) ? 1 : 0) }, total: keys.count)
    }

    /// 一度に取り出し口を調べる数（サーバーに聞く1回分）と、同時に取る数。
    static let prefetchChunk = 40
    static let prefetchLanes = 4

    private enum BlobFetch: Sendable {
        case stored, missing, disconnected, cannotStore, stopped
    }

    /// 手元に無い画像・文字の配置を、サーバーから前もって取ってくる（1つごとに allowed を確かめる）。取れた数。
    ///
    /// 前は1つずつ、行を引く・中身を取るの2往復で取っていて、数千枚のテキストがいつまでも終わらなかった（12/26）。
    /// 取り出し口をまとめて調べ、中身は同時に prefetchLanes 個ずつ取る。
    /// つながらなくなったら、そこで止める（残りを「無い」と数えない。次に同期できた時に続きから取る）。
    @discardableResult
    func prefetchMissingBlobs(allowed: @escaping @Sendable () async -> Bool) async -> Int {
        guard !prefetching else { return 0 }
        prefetching = true
        defer { prefetching = false }
        var fetched = 0
        var order = blobOrderVersion
        var keys = missingBlobKeys()[...]
        while !keys.isEmpty {
            if order != blobOrderVersion {
                // 途中でノートを開いた: そのノートの分を先にして、並べ直す。
                order = blobOrderVersion
                keys = missingBlobKeys()[...]
                continue
            }
            guard await allowed() else { return fetched }
            let chunk = Array(keys.prefix(Self.prefetchChunk))
            keys = keys.dropFirst(chunk.count)
            guard let paths = try? await api.blobFilePaths(chunk) else { return fetched }
            for key in chunk where paths[key] == nil { prefetchMisses[key] = now() }
            let results = await fetchBlobs(chunk.compactMap { key in paths[key].map { (key, $0) } }, allowed: allowed)
            var stop = false
            for (key, result) in results {
                switch result {
                case .stored:
                    prefetchMisses[key] = nil
                    fetched += 1
                case .missing:
                    prefetchMisses[key] = now()
                case .disconnected:
                    // いつも時間切れになる1枚があっても、次の回はその先へ進めるように、少しの間は後回しにする。
                    prefetchMisses[key] = now()
                    stop = true
                case .cannotStore, .stopped:
                    stop = true
                }
            }
            if stop { return fetched }
        }
        return fetched
    }

    /// 取り出し口の分かっているファイルを、同時にいくつか取って手元に置く。つながらない・置けない時は、残りを頼まない。
    private nonisolated func fetchBlobs(_ items: [(key: String, path: String)],
                                        allowed: @escaping @Sendable () async -> Bool) async -> [(String, BlobFetch)] {
        await withTaskGroup(of: (String, BlobFetch).self) { group in
            var results: [(String, BlobFetch)] = []
            var next = 0
            var stopped = false
            func addNext() {
                guard !stopped, next < items.count else { return }
                let item = items[next]
                next += 1
                group.addTask { (item.key, await self.fetchBlob(item.key, path: item.path, allowed: allowed)) }
            }
            for _ in 0..<Self.prefetchLanes { addNext() }
            while let result = await group.next() {
                results.append(result)
                switch result.1 {
                case .stored, .missing: break
                case .disconnected, .cannotStore, .stopped: stopped = true
                }
                addNext()
            }
            return results
        }
    }

    private nonisolated func fetchBlob(_ key: String, path: String,
                                       allowed: @Sendable () async -> Bool) async -> BlobFetch {
        guard await allowed() else { return .stopped }
        // 待っている間に、開いたページの頼みで届いていることがある。
        if local.hasBlob(key) { return .stored }
        do {
            guard let data = try await api.downloadBlob(key, path: path) else { return .missing }
            local.writeBlob(key, data)
            state.set("blob:\(key)", .bool(true))
            // 書けていなければ（空きが無いなど）、取り続けても無駄なので止める。
            return local.hasBlob(key) ? .stored : .cannotStore
        } catch {
            return Self.isConnectionLoss(error) ? .disconnected : .missing
        }
    }
}
