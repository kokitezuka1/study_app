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

    /// 手元に束が1つも無いとき、サーバーの目次・カード・覚え具合をまとめて取り直す。
    /// （前の版では、ページの受信が途中で切れると kv まで届かず、単語帳が0のままだった。
    ///  受信の位置はもう先へ進んでいることがあるので、位置に頼らず直接読む。）
    /// 読むだけで、サーバーには何も書かない。
    func backfillIfEmpty(api: any HomeSyncAPI) async {
        guard library.store.deckList.isEmpty else { return }
        do {
            let index = try await api.list("kv", filter: "key = \"decks\" && deleted != true", sort: "key", limit: 1)
            guard let first = index.first, let value = Self.value(of: first) else { return }
            receive(prefix: "", key: "decks", value: value)
            for prefix in ["deck:", "cardProgress:"] {
                var after = ""
                while true {
                    var filter = "key ~ \"\(prefix)\" && deleted != true"
                    if !after.isEmpty { filter += " && key > \"\(after)\"" }
                    let rows = try await api.list("kv", filter: filter, sort: "key", limit: Self.backfillPage)
                    for row in rows {
                        guard let key = SyncJSON.string(row["key"]), key.hasPrefix(prefix),
                              let value = Self.value(of: row) else { continue }
                        receive(prefix: "", key: key, value: value)
                    }
                    guard rows.count >= Self.backfillPage, let last = rows.last.flatMap({ SyncJSON.string($0["key"]) }) else { break }
                    after = last
                }
            }
        } catch {
            // つながらない: 次に同期を始めたときにもう一度試す。
        }
    }

    static let backfillPage = 200

    /// kv の行の中身（同期エンジンの受け取りと同じ形にする）。
    private static func value(of record: JSONObject) -> JSONValue? {
        switch record["data"] {
        case .object?: return record["data"]
        case .array(let items)?: return .object(["items": .array(items)])
        default: return nil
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
