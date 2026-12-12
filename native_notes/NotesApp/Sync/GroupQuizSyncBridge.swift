import Foundation

/// フォルダの AI 問題（GroupQuizStore）の kv `groupQuiz:{セットのid}`（今のアプリの home_sync_engine.dart の groupQuiz: と同じ）。
/// - 送る: この端末で作った・答えた・消したセット（消したものは削除の行）。送り待ちはアプリを閉じても残る。
/// - 受け取る: 届いた値でそのまま入れ替え、削除の行なら消す（今のアプリの putLocalGroupQuiz と同じ）。
@MainActor
final class GroupQuizSyncBridge {
    static let prefix = GroupQuizStore.kvPrefix

    let store: GroupQuizStore

    init(store: GroupQuizStore) {
        self.store = store
    }

    var hasPending: Bool { !store.pendingIDs.isEmpty }

    /// 他の端末から届いた kv（key は頭を除いた id）。
    func receive(key: String, value: JSONValue?) {
        store.applyKv(id: key, value: value)
    }

    func attach(to engine: HomeSyncEngine) async {
        await engine.onKv(prefix: Self.prefix) { [weak self] key, value, _ in
            guard let bridge = self else { return }
            await bridge.receive(key: key, value: value)
        }
    }

    /// 送る分を同期エンジンへ渡す（エンジンが覚えて、つながったときに送る）。
    func flush(to engine: HomeSyncEngine) async {
        let pending = store.pendingKv()
        store.markSent()
        for (key, value) in pending {
            await engine.putKv(key, value)
        }
    }
}
