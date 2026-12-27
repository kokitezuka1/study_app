import Network
import UIKit

extension Notification.Name {
    /// 同期の様子が変わった（object は HomeSyncController）。
    static let homeSyncStatusDidChange = Notification.Name("HomeSyncStatusDidChange")
    /// 他の端末の変更をノートに取り込んだ・ノートが消された（userInfo["noteID"]）。
    /// PDF の背景が届いたときは userInfo["pdf"] が true（開いている編集画面は背景を読み直す）。
    static let homeSyncNoteDidChange = Notification.Name("HomeSyncNoteDidChange")
}

/// Wi-Fi につながっているか（前もって保存の条件）。
final class HomeSyncNetworkWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var wifi = false

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let onWiFi = path.status == .satisfied
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            self?.setWiFi(onWiFi)
        }
        monitor.start(queue: DispatchQueue(label: "notes.sync.network", qos: .utility))
    }

    deinit { monitor.cancel() }

    var onWiFi: Bool { lock.withLock { wifi } }

    private func setWiFi(_ value: Bool) {
        lock.withLock { wifi = value }
    }
}

/// アプリの中の同期の入口（画面から使う）。設定を読み、同期エンジンを作って動かし、様子を知らせる。
///
/// 使い方（つなぐ側）:
/// - 起動時に `HomeSyncController.make(store:cards:)` を作って持ち、`start()`。
/// - ノートを保存したら `noteSaved(id)`、開いた・読み直したら `noteOpened(id)`、消す前に `noteWillDelete(...)`。
/// - 裏へ回る・前面へ戻るで `sceneDidEnterBackground()` / `sceneWillEnterForeground()`。
/// - `.homeSyncNoteDidChange` を受けたら、一覧・開いている画面をファイルから読み直す。
@MainActor
final class HomeSyncController {
    /// アプリで1つ（make で作ったもの）。
    private(set) static var shared: HomeSyncController?

    let notesDirectory: URL
    let imagesDirectory: URL
    let pdfDirectory: URL?
    let stateFolder: URL
    let cards: CardSyncBridge?
    /// 学びのたねと合わせる束の受け渡し（単語帳の設定でオンにしたときだけ働く。最初はオフ）。
    let manabi: ManabiSyncBridge?
    /// 参考書の kv `refBooks`（端末の参考書の一覧と同じもの）。
    private(set) lazy var refBooks = RefBookSyncBridge(store: .shared)
    /// 授業でわからなかったことの kv `classQuestion:{id}`。
    private(set) lazy var classQuestions = ClassQuestionSyncBridge(store: ClassQuestionStore.shared)
    /// 暗記の途中経過の kv `quiz:{キー}`。
    private(set) lazy var quizProgress = QuizProgressSyncBridge(store: QuizProgressStore.shared)
    /// フォルダの AI 問題の kv `groupQuiz:{id}`。
    private(set) lazy var groupQuizzes = GroupQuizSyncBridge(store: GroupQuizStore.shared)
    /// カードをやった時間 `cardTime:{日}:{端末}`・調べた英単語 `lookupWord:{語}`（送るだけ）。
    private(set) lazy var studyLog = StudyLogSyncBridge(
        store: .shared, device: CardLibrary.deviceName(defaults),
        titles: { [weak self] id in self?.cards?.library.store.decks[id]?.title })
    /// フォルダ（ノートの無いフォルダ・色・お気に入り）の kv `library:folders`。
    private(set) lazy var folders = FolderSyncBridge(
        directory: notesDirectory.appendingPathComponent("library", isDirectory: true), defaults: defaults)
    /// 予定・目標・受講予定表・朝のまとめ。無ければ AppServices のものを使う（テストで差し替える）。
    var agendaHub: AgendaHub?
    private(set) var agenda: AgendaSyncBridge?
    /// 録音と文字起こし・要約（同期を始めている間だけ）。
    private(set) var recordings: RecordingSyncBridge?
    /// ノートの PDF の背景（同期を始めている間だけ）。
    private(set) var pdfBackgrounds: PDFBackgroundSyncBridge?
    private let defaults: UserDefaults
    /// 組み込みの値（空の欄に使う。テストでは差し替える）。
    let builtIn: HomeServerDefaults

    /// 保存した設定（設定の画面に出す値）。
    private(set) var config: HomeSyncConfig
    private(set) var engine: HomeSyncEngine?
    private(set) var snapshot = HomeSyncSnapshot()
    private let network = HomeSyncNetworkWatcher()
    private var cardsTask: Task<Void, Never>?
    private var lastPrefetch: Date?
    private var lastSpaceCheck: (at: Date, ok: Bool)?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// ネットの様子の知らせ（家の Wi-Fi に入ったら、待ち時間を待たずに送受信する）。
    private var networkObserver: NSObjectProtocol?
    private var lastNetworkSync: Date?
    /// 今の送り口（realtime を後から入れる時にも使う）。
    private var transport: URLSessionHomeTransport?
    /// 変わったらすぐ受け取る（設定でオンの時だけ。Sync/HomeRealtime.swift）。
    private var realtime: HomeRealtimeClient?

    init(notesDirectory: URL, imagesDirectory: URL, pdfDirectory: URL?, stateFolder: URL,
         cards: CardLibrary?, defaults: UserDefaults = .standard, builtIn: HomeServerDefaults = .bundled) {
        self.notesDirectory = notesDirectory
        self.imagesDirectory = imagesDirectory
        self.pdfDirectory = pdfDirectory
        self.stateFolder = stateFolder
        self.cards = cards.map(CardSyncBridge.init(library:))
        manabi = cards.map {
            ManabiSyncBridge(library: $0, stateURL: stateFolder.appendingPathComponent("manabi-sync.json"), defaults: defaults)
        }
        self.defaults = defaults
        self.builtIn = builtIn
        config = HomeSyncConfig.load(defaults)
    }

    /// アプリの保存先（DocumentStore）と単語帳から作る。
    static func make(store: DocumentStore, cards: CardLibrary?) -> HomeSyncController {
        let folder = (try? FileHomeSyncState.defaultFolder())
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("home-sync", isDirectory: true)
        let controller = HomeSyncController(notesDirectory: store.directory, imagesDirectory: store.images.directory,
                                            pdfDirectory: store.pdfDirectory, stateFolder: folder, cards: cards)
        shared = controller
        return controller
    }

    /// 保存した合言葉（キーチェーン。設定の画面に出す値）。
    var savedSyncKey: String { HomeSyncKeychain.read() ?? "" }

    /// 使う合言葉（保存した合言葉が空なら組み込みの合言葉）。
    var syncKey: String { builtIn.effectiveSyncKey(saved: savedSyncKey) }

    /// 使う設定（空の欄は組み込みのアドレス・証明書）。
    var effectiveConfig: HomeSyncConfig { builtIn.applied(to: config) }

    /// アドレスと合言葉がそろっていて、同期を使う設定か。
    var isConfigured: Bool { config.enabled && effectiveConfig.hasAddress && !syncKey.isEmpty }

    // MARK: 始める・止める

    /// 設定がそろっていれば同期を始める（そろっていなければ何もしない）。
    func start() {
        // シミュレーターでは、-AllowHomeSync を付けた時だけ（設定画面からつなぎ直しても同じ）。
        guard AppServices.homeSyncAllowed else {
            publish(HomeSyncSnapshot())
            return
        }
        guard engine == nil, isConfigured else {
            publish(engine == nil ? HomeSyncSnapshot() : snapshot)
            return
        }
        let effective = effectiveConfig
        let transport = URLSessionHomeTransport(addresses: effective.cleanAddresses,
                                                rootCertificatePEM: effective.rootCertificatePEM)
        let api = HomeSyncClient(transport: transport, key: syncKey)
        self.transport = transport
        let state = FileHomeSyncState(folder: stateFolder)
        Self.redeliverKvIfNeeded(state: state)
        let local = FileHomeSyncLocal(notesDirectory: notesDirectory, imagesDirectory: imagesDirectory,
                                      pdfDirectory: pdfDirectory)
        let device = HomeSyncEngine.deviceID(state: state)
        let engine = HomeSyncEngine(api: api, local: local, state: state, clock: HybridLogicalClock(device: device),
                                    device: device)
        self.engine = engine
        // アプリと同じだけ生きるので、強く持ってよい（古いエンジンは止めて手放す）。
        let controller = self
        let cards = self.cards
        let refBooks = self.refBooks
        let classQuestions = self.classQuestions
        let quizProgress = self.quizProgress
        let folders = self.folders
        let studyLog = self.studyLog
        let agenda = (agendaHub ?? AppServices.shared?.agenda).map { AgendaSyncBridge(hub: $0) }
        self.agenda = agenda
        if let cards, let manabi {
            // オフのあいだは intercept が何もしないので、今までどおり。
            cards.deckInterceptor = { [weak manabi] key, value in manabi?.intercept(key: key, value: value) ?? false }
            manabi.remote = HomeSyncManabiRemote(engine: engine, api: api)
        }
        let recordings = RecordingSyncBridge(store: RecordingStore.shared, state: state)
        self.recordings = recordings
        let notesDirectory = self.notesDirectory
        let pdfs: PDFBackgroundSyncBridge? = pdfDirectory.map { directory in
            PDFBackgroundSyncBridge(pdfDirectory: directory, notesDirectory: notesDirectory, state: state)
        }
        pdfs?.onPDFArrived = { [weak self] noteID in self?.remotePDFChanged(noteID) }
        // 自動の送り直しは、前もって保存と同じ条件（Wi-Fi など）の時だけ。
        pdfs?.mayRetry = { [weak self] in self?.prefetchAllowedNow() ?? false }
        self.pdfBackgrounds = pdfs
        // 参考書を登録・編集したら、すぐ送る。授業でわからなかったことも同じ。
        refBooks.store.onLocalSave = { [weak self] in self?.refBooksChanged() }
        classQuestions.store.onLocalSave = { [weak self] in self?.smallKvChanged() }
        groupQuizzes.store.onLocalSave = { [weak self] in self?.smallKvChanged() }
        Task {
            await engine.setHandlers(
                status: { snapshot in Task { @MainActor in controller.received(snapshot, from: engine) } },
                remoteChange: { noteID in Task { @MainActor in controller.remoteChanged(noteID) } })
            if let cards {
                await cards.attach(to: engine)
                await cards.flush(to: engine)
                await cards.backfillIfEmpty(api: api)
            }
            await refBooks.attach(to: engine)
            await refBooks.flush(to: engine)
            await classQuestions.attach(to: engine)
            await classQuestions.flush(to: engine)
            await quizProgress.attach(to: engine)
            await quizProgress.flush(to: engine)
            await groupQuizzes.attach(to: engine)
            await groupQuizzes.flush(to: engine)
            await folders.attach(to: engine)
            await folders.flush(to: engine)
            await studyLog.flush(to: engine)
            if let agenda { await agenda.attach(to: engine, api: api) }
            await recordings.attach(to: engine)
            if let pdfs { await pdfs.attach(to: engine) }
            await engine.start()
            // 大きなファイル（前からあった録音・PDF）は、受け口を付けて同期を始めてから送る。
            await recordings.backfill()
            if let pdfs { await pdfs.pushAll(force: true) }
        }
        startCardsLoop()
        watchNetwork()
        if effective.realtime { startRealtime() }
    }

    // MARK: 変わったらすぐ受け取る（realtime）

    /// realtime をつなぐ（同期を始めている間だけ）。届いたら同期エンジンが少し後に受信する。
    private func startRealtime() {
        guard let engine, let transport else { return }
        stopRealtime()
        let client = HomeRealtimeClient(
            stream: transport,
            send: { request in try await transport.send(request) },
            syncKey: syncKey,
            onChange: { message in
                guard case .change(_, _, _, let key, let device) = message else { return }
                // 秘書の命令なら、数秒おきの見張りを待たずに見に行く。
                if let key, key.hasPrefix(SecretaryActionCenter.cmdPrefix) {
                    await MainActor.run { AppServices.shared?.secretary.actions?.nudge() }
                }
                await engine.realtimeChanged(device: device)
            },
            onConnected: { connected in await engine.setRealtimeConnected(connected) }
        )
        realtime = client
        Task { await client.start() }
    }

    private func stopRealtime() {
        guard let client = realtime else { return }
        realtime = nil
        Task { await client.stop() }
        if let engine {
            Task { await engine.setRealtimeConnected(false) }
        }
    }

    /// 「すぐに受け取る」だけを変える（つなぎ直さない）。
    func setRealtimeEnabled(_ on: Bool) {
        config.realtime = on
        config.save(defaults)
        if on {
            startRealtime()
        } else {
            stopRealtime()
        }
    }

    /// ネットが変わった（家の Wi-Fi に入った・VPN をオンにした など）ら、送れていない変更をすぐ送る。
    /// 知らせは出さない（つながらない間は、端末にためて静かに待つ）。
    private func watchNetwork() {
        guard networkObserver == nil else { return }
        HomeNetworkMonitor.start()
        networkObserver = NotificationCenter.default.addObserver(
            forName: .homeNetworkSituationDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkChanged() }
        }
    }

    private func networkChanged() {
        guard let engine, !HomeNetworkMonitor.shared.situation.isOffline else { return }
        let snapshot = self.snapshot
        guard snapshot.lastError != nil || snapshot.pendingPushCount > 0 || snapshot.pendingKvCount > 0 else { return }
        let now = Date()
        if let last = lastNetworkSync, now.timeIntervalSince(last) < 10 { return }
        lastNetworkSync = now
        Task {
            // 入ったばかりの Wi-Fi はアドレスをもらうまで少しかかる。
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await engine.syncNow()
        }
    }

    /// kv の受け口を増やした版。前の版で受け口が無いまま読み飛ばした行（授業でわからなかったこと・予定・録音など）を
    /// 受け取り直すため、kv の受信の位置を1回だけ最初に戻す（届く値は各機能が新しいほうだけ使うので、二度届いても同じ）。
    static let kvHandlersVersion = "4" // 4: kv をページより先に取るようにした版。単語帳・受講予定表を取り直す

    static func redeliverKvIfNeeded(state: HomeSyncStateStore) {
        guard state.string("kvHandlersVersion") != kvHandlersVersion else { return }
        state.set("cursor:kv", nil)
        state.set("cursorId:kv", nil)
        state.set("kvHandlersVersion", .string(kvHandlersVersion))
    }

    /// 止める（設定を変えたとき・同期を切ったとき）。
    func stop() {
        cardsTask?.cancel()
        cardsTask = nil
        cards?.deckInterceptor = nil
        manabi?.remote = nil
        refBooks.store.onLocalSave = nil
        classQuestions.store.onLocalSave = nil
        agenda?.detach()
        agenda = nil
        recordings?.detach()
        recordings = nil
        pdfBackgrounds?.detach()
        pdfBackgrounds = nil
        stopRealtime()
        transport = nil
        if let engine {
            Task { await engine.stop() }
        }
        engine = nil
        publish(HomeSyncSnapshot())
    }

    /// 新しい設定と合言葉を保存し、つなぎ直す。
    func reconfigure(_ newConfig: HomeSyncConfig, syncKey newKey: String?) {
        newConfig.save(defaults)
        if let newKey { HomeSyncKeychain.write(newKey.trimmingCharacters(in: .whitespacesAndNewlines)) }
        config = newConfig
        stop()
        start()
    }

    /// 前もって保存の設定だけを変える（つなぎ直さない）。
    func setPrefetchMode(_ mode: HomeSyncPrefetchMode) {
        config.prefetch = mode
        config.save(defaults)
        lastPrefetch = nil
        if mode != .off { prefetchIfAllowed(force: true) }
    }

    private func publish(_ snapshot: HomeSyncSnapshot) {
        let previous = self.snapshot
        self.snapshot = snapshot
        NotificationCenter.default.post(name: .homeSyncStatusDidChange, object: self)
        // 受信が終わったら、手元に無い画像を前もって取る。
        if snapshot.lastSyncAt != previous.lastSyncAt { prefetchIfAllowed() }
    }

    /// 今のエンジンからの知らせだけを出す（止めた古いエンジンの知らせは捨てる）。
    private func received(_ snapshot: HomeSyncSnapshot, from source: HomeSyncEngine) {
        guard source === engine else { return }
        publish(snapshot)
    }

    private func remoteChanged(_ noteID: String) {
        NotificationCenter.default.post(name: .homeSyncNoteDidChange, object: self, userInfo: ["noteID": noteID])
    }

    /// PDF の背景（PDF か対応表）が届いた。
    private func remotePDFChanged(_ noteID: String) {
        NotificationCenter.default.post(name: .homeSyncNoteDidChange, object: self,
                                        userInfo: ["noteID": noteID, "pdf": true])
    }

    // MARK: 画面からの知らせ

    /// ノートを保存した（DocumentStore に書く予定にした）。少し待ってまとめて送る。
    func noteSaved(_ noteID: String) {
        guard let engine else { return }
        Task { await engine.schedulePush(noteID) }
        // PDF から作ったノートなら、PDF と対応表（ページを複製すると増える）も送る。
        if let pdfs = pdfBackgrounds {
            Task { await pdfs.push(noteID: noteID) }
        }
    }

    /// 開いている画面が、受信で書き換わったファイルを読み直した（stamp は `DocumentStore.loadWithStamp` の見分け）。
    func noteReloaded(_ noteID: String, stamp: String) {
        guard let engine else { return }
        Task { await engine.noteReloaded(noteID, stamp: stamp) }
    }

    /// ノートを開いた。
    func noteOpened(_ noteID: String) {
        guard let engine else { return }
        Task {
            // 開いたノートの残りのページを、先に手元へ入れる（めくるたびに待たないように）。
            await engine.prioritizeBlobs(of: noteID)
            prefetchIfAllowed(force: true)
            await engine.noteOpened(noteID)
        }
        // PDF の背景がまだ届いていなければ、ここで取る（取れたら編集画面が読み直す）。
        if let pdfs = pdfBackgrounds {
            // 取れなかった時（つながりが弱い時など）は、少し間を空けてもう2回だけ頼む（背景が白いまま残らないように）。
            Task {
                for delay: UInt64 in [0, 3, 10] {
                    if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000_000) }
                    if await pdfs.ensurePDF(noteID: noteID) { return }
                }
            }
        }
    }

    /// ノートを消す前に呼ぶ（画像のキーを集めるため、ファイルを消す前に）。他の端末からも消える。
    /// 「この端末だけに保存」のノートは、サーバーに無いので何もしない（今のアプリの deleteDocument と同じ。
    /// ほかの端末に同じ id の同期するノートがあっても、消さない）。
    func noteWillDelete(_ noteID: String) {
        guard let engine else { return }
        pdfBackgrounds?.noteWillDelete(noteID)
        let local = FileHomeSyncLocal(notesDirectory: notesDirectory, imagesDirectory: imagesDirectory)
        let json = local.document(noteID)
        if json?["sync"] == .bool(false) { return }
        let keys = json.map { Array(HomeSyncKeys.imageKeys($0)) } ?? []
        Task { await engine.removeRemote(noteID, imageKeys: keys) }
    }

    /// 「この端末だけに保存」にした（ファイルは書いたあと）。家のサーバーとほかの端末から消す（画像は残す。今のアプリと同じ）。
    func noteSyncTurnedOff(_ noteID: String) {
        guard let engine else { return }
        Task { await engine.removeRemote(noteID, imageKeys: []) }
    }

    /// 今すぐ送受信する。firstPDF のノートの PDF は、ほかの本より先に送る。asked は、本人が頼んだ時。
    func syncNow(firstPDF: String? = nil, asked: Bool = false) async {
        guard let engine else { return }
        await flushSmallKv(to: engine)
        await engine.syncNow()
        await engine.repairBlobs()
        if let recordings { await recordings.uploadPending(force: true) }
        if let pdfs = pdfBackgrounds { await pdfs.pushAll(force: true, first: firstPDF, asked: asked) }
    }

    /// 小さなデータ（単語帳・参考書・授業でわからなかったこと・暗記の途中経過・フォルダ）の送る分を、エンジンへ渡す。
    private func flushSmallKv(to engine: HomeSyncEngine) async {
        if let cards { await cards.flush(to: engine) }
        await refBooks.flush(to: engine)
        await classQuestions.flush(to: engine)
        await quizProgress.flush(to: engine)
        await groupQuizzes.flush(to: engine)
        await folders.flush(to: engine)
        await studyLog.flush(to: engine)
        if let manabi { await manabi.flush() }
    }

    /// 単語帳が変わった（CardLibrary の保存と同じ時に呼ぶと、すぐ送る）。
    func cardsChanged() {
        guard let engine, let cards, cards.hasPending else { return }
        Task { await cards.flush(to: engine) }
    }

    /// 小さなデータのどれかに送る分があれば送る（数秒おきの見回りと、授業でわからなかったことの保存から）。
    func smallKvChanged() {
        guard let engine else { return }
        let pending = (cards?.hasPending ?? false) || refBooks.hasPending || classQuestions.hasPending
            || quizProgress.hasPending || groupQuizzes.hasPending || folders.hasPending || studyLog.hasPending
            || (manabi?.hasPending ?? false)
        guard pending else { return }
        Task { await self.flushSmallKv(to: engine) }
    }

    /// 参考書が変わった（RefBookStore が保存した）。送り待ちにする。
    func refBooksChanged() {
        guard let engine, refBooks.hasPending else { return }
        let refBooks = self.refBooks
        Task { await refBooks.flush(to: engine) }
    }

    /// 画像・文字の配置が手元に無いとき、サーバーから取ってくる（取れたら手元に書く）。
    func ensureBlob(_ key: String) async -> Data? {
        guard let engine else { return nil }
        return await engine.ensureBlob(key)
    }

    func sceneDidEnterBackground() {
        guard let engine else { return }
        // 裏に回る前に、たまっている変更を送り切る（少しの間だけ動かしてもらう）。
        let app = UIApplication.shared
        if backgroundTask == .invalid {
            backgroundTask = app.beginBackgroundTask(withName: "HomeSync") { [weak self] in
                self?.endBackgroundTask()
            }
        }
        // 裏では realtime のつなぎを保てないので切る（前面に戻ったらつなぎ直す）。
        stopRealtime()
        Task { [weak self] in
            await self?.flushSmallKv(to: engine)
            await engine.setActive(false)
            // 本の PDF を送っている途中なら、もらえる時間の中で送り切る（途中で止めると、次は最初からになる）。
            await self?.pdfBackgrounds?.waitForCurrentSend(seconds: 25)
            self?.endBackgroundTask()
        }
    }

    func sceneWillEnterForeground() {
        guard let engine else { return }
        let recordings = self.recordings
        let pdfs = self.pdfBackgrounds
        if config.realtime && realtime == nil { startRealtime() }
        Task {
            await engine.setActive(true)
            if let recordings { await recordings.uploadPending() }
            if let pdfs { await pdfs.pushAll() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// 小さなデータ（単語帳・暗記の途中経過・フォルダなど）の送る分を、数秒おきに見る
    /// （それぞれの置き場に手を入れずに済むように）。送れなかった録音も、間を空けて送り直す。
    private func startCardsLoop() {
        cardsTask?.cancel()
        cardsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                self.smallKvChanged()
                if let recordings = self.recordings, recordings.hasPending {
                    await recordings.uploadPending()
                }
            }
        }
    }

    // MARK: 前もって保存

    /// 前もって保存を止めている理由（設定の画面に出す）。止めていなければ nil。
    enum PrefetchHold: Equatable {
        case off, needsWiFi, needsCharging, lowPower, noSpace
    }

    /// これより空きが少なくなったら、前もって保存しない（写真やほかのアプリの分を残す）。
    static let minimumFreeBytes: Int64 = 2_000_000_000

    var prefetchHold: PrefetchHold? {
        if config.prefetch == .off { return .off }
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        let charging = device.batteryState == .charging || device.batteryState == .full
        if ProcessInfo.processInfo.isLowPowerModeEnabled && !charging { return .lowPower }
        if !config.prefetch.allows(onWiFi: network.onWiFi, charging: charging) {
            return network.onWiFi ? .needsCharging : .needsWiFi
        }
        return hasFreeSpace() ? nil : .noSpace
    }

    /// 端末の空きがまだあるか（1枚ごとに聞かれるので、10秒は前の答えを使う）。
    private func hasFreeSpace() -> Bool {
        if let last = lastSpaceCheck, Date().timeIntervalSince(last.at) < 10 { return last.ok }
        // URL は前の値を覚えていることがあるので、毎回作り直して聞く。
        let folder = URL(fileURLWithPath: imagesDirectory.path, isDirectory: true)
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        let ok = free.map { $0 > Self.minimumFreeBytes } ?? true
        lastSpaceCheck = (Date(), ok)
        return ok
    }

    private func prefetchAllowedNow() -> Bool { prefetchHold == nil }

    /// 条件（Wi-Fi・充電・空き）を満たしていれば、手元に無い画像と PDF を取ってくる。
    /// force でなければ1分に1回まで（同期のたびに呼ばれるため）。
    func prefetchIfAllowed(force: Bool = false) {
        guard engine != nil, prefetchAllowedNow() else { return }
        if !force, let last = lastPrefetch, Date().timeIntervalSince(last) < 60 { return }
        lastPrefetch = Date()
        Task { await self.prefetchNow() }
    }

    /// 前もって保存を、終わるか条件が外れるまで続ける（裏で起こされた時は、これを待つ）。
    func prefetchNow() async {
        guard let engine else { return }
        let controller = self
        // PDF は1冊が大きいので、数千枚の画像が終わるのを待たせず、並べて取る。
        if let pdfs = pdfBackgrounds {
            Task { await pdfs.fetchWanted { await controller.prefetchAllowedNow() } }
        }
        await engine.prefetchMissingBlobs {
            // 止めた・つなぎ直した後は、古いエンジンでは続けない。
            guard !Task.isCancelled, await controller.engine === engine else { return false }
            return await controller.prefetchAllowedNow()
        }
        // もう別の所から始まっていれば、それが終わるまで待つ（裏で起こされた時に、始まってすぐ終わりにしないため）。
        while !Task.isCancelled, await engine.isPrefetching {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// 端末に入っている画像の数と、まだの PDF の数（設定の画面に出す）。
    func offlineCoverage() async -> (blobs: HomeSyncBlobCoverage, waitingPDFs: Int)? {
        guard let engine else { return nil }
        let blobs = await engine.blobCoverage()
        return (blobs, pdfBackgrounds?.wantedNoteIDs.count ?? 0)
    }

    // MARK: 接続を確かめる

    /// 入れたアドレス・合言葉でサーバーに聞いてみる（同期の kv を1件読む）。
    static func testConnection(addresses: [String], rootCertificatePEM: String,
                               syncKey: String) async -> (ok: Bool, message: String) {
        let problem = await testConnectionProblem(addresses: addresses, rootCertificatePEM: rootCertificatePEM,
                                                  syncKey: syncKey)
        return (problem == nil, problem?.currentMessage ?? "接続できました")
    }

    /// 接続の確かめ（つながれば nil、だめなら理由。HomeServerProblem の文で出す）。
    static func testConnectionProblem(addresses: [String], rootCertificatePEM: String,
                                      syncKey: String) async -> HomeServerProblem? {
        let clean = URLSessionHomeTransport.cleanAddresses(addresses)
        guard !clean.isEmpty else { return .missing(["アドレス"]) }
        guard !syncKey.isEmpty else { return .missing(["合言葉"]) }
        let transport = URLSessionHomeTransport(addresses: clean, rootCertificatePEM: rootCertificatePEM)
        let request = HomeHTTPRequest(method: "GET", path: "/api/collections/kv/records?perPage=1&skipTotal=1",
                                      headers: [HomeSyncClient.keyHeader: syncKey], timeout: 15)
        do {
            let response = try await transport.send(request)
            return HomeServerProblem.from(status: response.status, passphrase: .serverKey)
        } catch {
            return HomeServerProblem.classify(error, passphrase: .serverKey)
                ?? .other("接続できませんでした（\(error.localizedDescription)）")
        }
    }

    /// 接続の確かめの答えを、画面に出す文にする。
    static func describe(_ response: HomeHTTPResponse) -> (ok: Bool, message: String) {
        guard let problem = HomeServerProblem.from(status: response.status, passphrase: .serverKey) else {
            return (true, "接続できました")
        }
        return (false, problem.currentMessage)
    }
}
