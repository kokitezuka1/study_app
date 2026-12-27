import UIKit

/// アプリで1つずつ持つもの（予定・秘書・同期など）をまとめて置く場所。
/// 一覧や編集画面から、初期化の引数を増やさずに使えるようにする。
@MainActor
final class AppServices {
    private(set) static var shared: AppServices?

    let store: DocumentStore
    let cards: CardLibrary
    let agenda: AgendaHub
    let secretary: SecretaryEnvironment
    let sync: HomeSyncController

    private init(store: DocumentStore, cards: CardLibrary) {
        self.store = store
        self.cards = cards
        agenda = AgendaHub.makeDefault(documents: store, cards: cards)
        secretary = SecretaryEnvironment.bootstrap(store: store)
        sync = HomeSyncController.make(store: store, cards: cards)
    }

    /// 家のサーバーとの同期を始めてよいか。シミュレーターでは、本物のノート（サーバーの94件など）に
    /// 触れないよう、起動引数 `-AllowHomeSync` を付けた時だけ同期する（12/22 シミュレーターでの確認用）。
    static var homeSyncAllowed: Bool {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("-AllowHomeSync")
        #else
        return true
        #endif
    }

    /// アプリの起動時に一度だけ呼ぶ。
    static func start(store: DocumentStore, cards: CardLibrary) {
        guard shared == nil else { return }
        let services = AppServices(store: store, cards: cards)
        shared = services
        cards.store.plannedRanges = { [weak agenda = services.agenda.agenda] in
            guard let agenda, let today = agenda.agenda(for: agenda.today) else { return [] }
            return today.blocks.flatMap { $0.items.compactMap(\.cards) }
        }
        ExternalAccess.start()
        ThemeService.shared.start()
        PowerSaver.shared.start()
        // 画面に関わらないもの（同期など）は、ノートの一覧を裏で読み終えてから始める（12/20「起動の黒い画面が長い」）。
        // 先に始めると、同期が一覧を読み直す時に、まだ読んでいないノートをメインで全部読んでしまう。
        store.warmList {
            // ネットの様子の見張り（家のサーバーに届かないときの言い方と、Wi-Fi に入ったときのつなぎ直し）。
            HomeNetworkMonitor.start()
            if Self.homeSyncAllowed { services.sync.start() }
            NotificationService.shared.start()
            // 予定が変わるたびに予定の通知を予約し直し、押したら予定を開く。
            AgendaNotificationBridge.shared.start(hub: services.agenda)
            // ウィジェット「今日の進み具合」に、今日の予定と今週の受講の数を渡す（App Group がある組み立てだけ）。
            StudyProgressPublisher.shared.start(hub: services.agenda)
            PodcastService.shared.resume()
        }
    }

    /// 裏へ回る前に、手元の保存を書き切る。
    func didEnterBackground() {
        agenda.saveNow()
        MorningAudio.shared.saveNow()
        RecordingStore.shared.flush()
        sync.sceneDidEnterBackground()
        // 閉じている間も、ときどき家のサーバーと送受信する（Platform/AppDelegate.swift）。
        BackgroundRefresh.schedule()
    }

    func willEnterForeground() {
        sync.sceneWillEnterForeground()
        SharedImportCoordinator.shared.refreshPending()
    }

    /// ノートを消す直前に呼ぶ（同期は消える前の画像の名前を読むので、ファイルがあるうちに）。
    func noteWillDelete(_ id: String) {
        sync.noteWillDelete(id)
        NoteRecorder.shared.stopIfRecording(docID: id)
        RecordingStore.shared.deleteAll(docID: id)
        NoteHistory.store(for: store).deleteAll(noteID: id)
        NoteLock.shared.forget(id)
    }
}
