import Foundation

/// 単語帳（CardStore）の kv を、家のサーバーの同期につなぐ。
/// - 送る: 覚え具合 `cardProgress:{束}:{端末}`・次のテストの範囲 `testRanges`・続き `cardSession:{名前}`
/// - 受け取る: 上のものと、目次 `decks`・カード `deck:{束}:{部分}`（他の端末・サーバーが書いたもの）
@MainActor
final class CardSyncBridge {
    /// 受け取る kv のキーの頭。
    static let prefixes = ["decks", "deck:", "cardProgress:", "testRanges", "cardSession:"]

    let library: CardLibrary
    /// 届いた kv を先に見る口（学びのたねとの合わせ方。オンのときだけ。true なら取り込み済み）。
    var deckInterceptor: (@MainActor (String, JSONValue?) -> Bool)?

    init(library: CardLibrary) {
        self.library = library
    }

    /// 送る分があるか。
    var hasPending: Bool {
        let store = library.store
        return !store.dirtyProgress.isEmpty || store.testRangesDirty || !store.dirtySessions.isEmpty
    }

    /// 送る分（kv のキーと値）を集め、送った印を付ける。
    func takePending() -> [(key: String, value: JSONValue)] {
        let store = library.store
        var out = store.pendingProgressKv()
        store.markProgressSent()
        if let ranges = store.pendingTestRangesKv() { out.append(ranges) }
        store.markTestRangesSent()
        out += store.pendingSessionKv()
        store.markSessionsSent()
        return out
    }

    /// 他の端末から届いた kv を取り込む。
    func receive(prefix: String, key: String, value: JSONValue?) {
        if let deckInterceptor, deckInterceptor(prefix + key, value) { return }
        library.store.applyKv(key: prefix + key, value: value)
    }

    /// 同期エンジンに受け口を付ける。
    func attach(to engine: HomeSyncEngine) async {
        for prefix in Self.prefixes {
            await engine.onKv(prefix: prefix) { [weak self] key, value, _ in
                guard let bridge = self else { return }
                await bridge.receive(prefix: prefix, key: key, value: value)
            }
        }
    }

    /// 送る分を同期エンジンへ渡す（エンジンが覚えて、つながったときに送る）。
    func flush(to engine: HomeSyncEngine) async {
        let pending = takePending()
        for (key, value) in pending {
            await engine.putKv(key, value)
        }
    }
}
