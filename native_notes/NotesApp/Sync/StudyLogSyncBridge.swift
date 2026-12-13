import Foundation

/// 勉強の小さな記録（StudyLogStore）の kv を、家のサーバーへ送る（今のアプリの flashcards.dart と同じキー）。
/// - `cardTime:{yyyyMMdd}:{端末}`: その日にこの端末で束ごとにカードをやった時間（その日の合計で上書き）。
/// - `lookupWord:{語}`: 調べた英単語（家のサーバーが束「調べた英単語」のカードにする）。
/// どちらも送るだけで、受け取らない（今のアプリも受け取らない）。なので受け口の版（kvHandlersVersion）は変えない。
@MainActor
final class StudyLogSyncBridge {
    let store: StudyLogStore
    /// cardTime のキーに入れる端末の名前（単語帳の覚え具合と同じ名前）。
    let device: String
    /// 束の id から題（cardTime の titles に入れる）。
    private let titles: @MainActor (String) -> String?

    init(store: StudyLogStore, device: String, titles: @escaping @MainActor (String) -> String? = { _ in nil }) {
        self.store = store
        self.device = device
        self.titles = titles
    }

    var hasPending: Bool { store.hasPending }

    /// 送る分を同期エンジンへ渡す（エンジンが覚えて、つながったときに送る）。
    func flush(to engine: HomeSyncEngine) async {
        guard store.hasPending else { return }
        let pending = store.pendingKv(device: device, titles: titles)
        store.markSent()
        for (key, value) in pending {
            await engine.putKv(key, value)
        }
    }
}
