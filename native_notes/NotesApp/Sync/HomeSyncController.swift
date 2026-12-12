import Network
import UIKit

extension Notification.Name {
    /// 同期の様子が変わった（object は HomeSyncController）。
    static let homeSyncStatusDidChange = Notification.Name("HomeSyncStatusDidChange")
    /// 他の端末の変更をノートに取り込んだ・ノートが消された（userInfo["noteID"]）。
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
    /// 参考書の kv `refBooks`（端末の参考書の一覧と同じもの）。
    private(set) lazy var refBooks = RefBookSyncBridge(store: .shared)
    private let defaults: UserDefaults

    private(set) var config: HomeSyncConfig
    private(set) var engine: HomeSyncEngine?
    private(set) var snapshot = HomeSyncSnapshot()
    private let network = HomeSyncNetworkWatcher()
    private var cardsTask: Task<Void, Never>?
    private var lastPrefetch: Date?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(notesDirectory: URL, imagesDirectory: URL, pdfDirectory: URL?, stateFolder: URL,
         cards: CardLibrary?, defaults: UserDefaults = .standard) {
        self.notesDirectory = notesDirectory
        self.imagesDirectory = imagesDirectory
        self.pdfDirectory = pdfDirectory
        self.stateFolder = stateFolder
        self.cards = cards.map(CardSyncBridge.init(library:))
        self.defaults = defaults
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

    /// 合言葉（キーチェーン）。
    var syncKey: String { HomeSyncKeychain.read() ?? "" }

    /// アドレスと合言葉がそろっていて、同期を使う設定か。
    var isConfigured: Bool { config.enabled && config.hasAddress && !syncKey.isEmpty }

    // MARK: 始める・止める

    /// 設定がそろっていれば同期を始める（そろっていなければ何もしない）。
    func start() {
        guard engine == nil, isConfigured else {
            publish(engine == nil ? HomeSyncSnapshot() : snapshot)
            return
        }
        let transport = URLSessionHomeTransport(addresses: config.cleanAddresses,
                                                rootCertificatePEM: config.rootCertificatePEM)
        let api = HomeSyncClient(transport: transport, key: syncKey)
        let state = FileHomeSyncState(folder: stateFolder)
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
        // 参考書を登録・編集したら、すぐ送る。
        refBooks.store.onLocalSave = { [weak self] in self?.refBooksChanged() }
        Task {
            await engine.setHandlers(
                status: { snapshot in Task { @MainActor in controller.received(snapshot, from: engine) } },
                remoteChange: { noteID in Task { @MainActor in controller.remoteChanged(noteID) } })
            if let cards {
                await cards.attach(to: engine)
                await cards.flush(to: engine)
            }
            await refBooks.attach(to: engine)
            await refBooks.flush(to: engine)
            await engine.start()
        }
        startCardsLoop()
    }

    /// 止める（設定を変えたとき・同期を切ったとき）。
    func stop() {
        cardsTask?.cancel()
        cardsTask = nil
        refBooks.store.onLocalSave = nil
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
        if mode != .off { prefetchIfAllowed() }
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

    // MARK: 画面からの知らせ

    /// ノートを保存した（DocumentStore に書く予定にした）。少し待ってまとめて送る。
    func noteSaved(_ noteID: String) {
        guard let engine else { return }
        Task { await engine.schedulePush(noteID) }
    }

    /// ノートを開いた・ファイルから読み直した。
    func noteOpened(_ noteID: String) {
        guard let engine else { return }
        Task { await engine.noteOpened(noteID) }
    }

    /// ノートを消す前に呼ぶ（画像のキーを集めるため、ファイルを消す前に）。他の端末からも消える。
    /// 「この端末だけに保存」のノートは、サーバーに無いので何もしない（今のアプリの deleteDocument と同じ。
    /// ほかの端末に同じ id の同期するノートがあっても、消さない）。
    func noteWillDelete(_ noteID: String) {
        guard let engine else { return }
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

    /// 今すぐ送受信する。
    func syncNow() async {
        guard let engine else { return }
        if let cards { await cards.flush(to: engine) }
        await refBooks.flush(to: engine)
        await engine.syncNow()
        await engine.repairBlobs()
    }

    /// 単語帳が変わった（CardLibrary の保存と同じ時に呼ぶと、すぐ送る）。
    func cardsChanged() {
        guard let engine, let cards, cards.hasPending else { return }
        Task { await cards.flush(to: engine) }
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
        Task { [weak self] in
            if let cards = self?.cards { await cards.flush(to: engine) }
            if let refBooks = self?.refBooks { await refBooks.flush(to: engine) }
            await engine.setActive(false)
            self?.endBackgroundTask()
        }
    }

    func sceneWillEnterForeground() {
        guard let engine else { return }
        Task { await engine.setActive(true) }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// 単語帳の送る分を、数秒おきに見る（CardLibrary に手を入れずに済むように）。
    private func startCardsLoop() {
        guard cards != nil else { return }
        cardsTask?.cancel()
        cardsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                self.cardsChanged()
            }
        }
    }

    // MARK: 前もって保存

    private func prefetchAllowedNow() -> Bool {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        let charging = device.batteryState == .charging || device.batteryState == .full
        if ProcessInfo.processInfo.isLowPowerModeEnabled && !charging { return false }
        return config.prefetch.allows(onWiFi: network.onWiFi, charging: charging)
    }

    /// 条件（Wi-Fi・充電）を満たしていれば、手元に無い画像を取ってくる（1分に1回まで）。
    func prefetchIfAllowed() {
        guard let engine, prefetchAllowedNow() else { return }
        if let last = lastPrefetch, Date().timeIntervalSince(last) < 60 { return }
        lastPrefetch = Date()
        let controller = self
        Task {
            await engine.prefetchMissingBlobs { await controller.prefetchAllowedNow() }
        }
    }

    // MARK: 接続を確かめる

    /// 入れたアドレス・合言葉でサーバーに聞いてみる（同期の kv を1件読む）。
    static func testConnection(addresses: [String], rootCertificatePEM: String,
                               syncKey: String) async -> (ok: Bool, message: String) {
        let clean = URLSessionHomeTransport.cleanAddresses(addresses)
        guard !clean.isEmpty else { return (false, "サーバーのアドレスを入れてください") }
        guard !syncKey.isEmpty else { return (false, "合言葉を入れてください") }
        let transport = URLSessionHomeTransport(addresses: clean, rootCertificatePEM: rootCertificatePEM)
        let request = HomeHTTPRequest(method: "GET", path: "/api/collections/kv/records?perPage=1&skipTotal=1",
                                      headers: [HomeSyncClient.keyHeader: syncKey], timeout: 15)
        do {
            let response = try await transport.send(request)
            return describe(response)
        } catch let error as HomeSyncError {
            return (false, error.localizedDescription)
        } catch {
            return (false, "接続できませんでした: \(error.localizedDescription)")
        }
    }

    /// 接続の確かめの答えを、画面に出す文にする。
    static func describe(_ response: HomeHTTPResponse) -> (ok: Bool, message: String) {
        switch response.status {
        case 200..<300: return (true, "接続できました")
        case 401, 403: return (false, "サーバーにはつながりましたが、合言葉が違います")
        case 404: return (false, "サーバーにはつながりましたが、同期の置き場が見つかりません（アドレスを確認してください）")
        default: return (false, "サーバーエラー（\(response.status)）")
        }
    }
}
