import Foundation

/// 参考書（RefBookStore）の kv `refBooks` を、家のサーバーの同期につなぐ（今のアプリの RefBooks.attach と同じ）。
/// - 送る: この端末で参考書を登録・編集・削除したとき（`RefBookStore.hasUnsentKv`）、`{"books": [...], "updated": ...}` を丸ごと。
/// - 受け取る: キーがちょうど `refBooks` の行だけ。`updated` がこちらより新しいときだけ使う（`RefBookStore.applyKv`）。
/// 今のアプリが送った参考書（行は `[本, PDF, 側, 印]`）も、そのまま読める。
@MainActor
final class RefBookSyncBridge {
    static let key = RefBookStore.key

    let store: RefBookStore

    init(store: RefBookStore) {
        self.store = store
    }

    var hasPending: Bool { store.hasUnsentKv }

    /// 他の端末から届いた kv を取り込む（`refBooks` の後ろに何か付いたキーは使わない）。
    func receive(key: String, value: JSONValue?) {
        guard key.isEmpty else { return }
        store.applyKv(json: value)
    }

    /// 同期エンジンに受け口を付ける。
    func attach(to engine: HomeSyncEngine) async {
        await engine.onKv(prefix: Self.key) { [weak self] key, value, _ in
            guard let bridge = self else { return }
            await bridge.receive(key: key, value: value)
        }
    }

    /// 送る分を同期エンジンへ渡す（エンジンが覚えて、つながったときに送る）。
    func flush(to engine: HomeSyncEngine) async {
        guard let value = store.takeUnsentKv() else { return }
        await engine.putKv(Self.key, value)
    }
}
