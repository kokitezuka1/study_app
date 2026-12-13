import Foundation

// 学びのたねと合わせるための、家のサーバーでの束の受け渡し（設定がオンのときだけ。最初はオフ）。
// 考え方は docs/MANABI-SYNC.md。
//
// - 親はノートアプリ。ノートアプリの束（ManabiImport.isNoteOwned）だけを、家のサーバーの
//   kv `decks`（目次）と `deck:{束}:{部分}`（カード）へ送る。本の束（サーバーが作る教材）は送らない。
// - 送るときは、サーバーの今の形を読んでからカード id ごとに合わせる（ManabiCardMerge）。
//   前にそろえたときの指紋（基準）を覚えておき、どちらで変えた・消したかを見分ける。
// - 受け取るときも、ノートアプリの束は置き換えずに合わせる（まだ送っていない手元のカードを消さない）。
// - 学びのたねのサイト・サーバーには何も書かない（学びのたねは、この kv を自分の作り方で読む）。

/// 束の kv の読み書きの口（テストでは差し替える）。
protocol ManabiDeckRemote: Sendable {
    func getKV(_ key: String) async throws -> JSONValue?
    func putKV(_ key: String, _ value: JSONValue?) async
}

/// 同期と同じサーバー・同じ合言葉で読み、書くのは同期エンジンに預ける（つながらなければ後で送る）。
struct HomeSyncManabiRemote: ManabiDeckRemote {
    let engine: HomeSyncEngine
    let api: HomeSyncAPI

    func getKV(_ key: String) async throws -> JSONValue? {
        guard let record = try await api.get("kv", HomeSyncRecordID.kv(key)),
              record["deleted"] != .bool(true) else { return nil }
        return SyncJSON.nonNull(record["data"])
    }

    func putKV(_ key: String, _ value: JSONValue?) async {
        await engine.putKv(key, value)
    }
}

/// 束ごとの「前にサーバーとそろえたときのカードの指紋」（束 → カード id → 指紋）。
struct ManabiSyncState: Equatable, Sendable {
    var base: [String: [String: String]] = [:]

    init() {}

    init(json: JSONValue) {
        for (deck, value) in json["base"]?.objectValue ?? [:] {
            var prints: [String: String] = [:]
            for (id, fp) in value.objectValue ?? [:] {
                if let text = fp.stringValue { prints[id] = text }
            }
            base[deck] = prints
        }
    }

    var json: JSONValue {
        var decks: [String: JSONValue] = [:]
        for (deck, prints) in base {
            var map: [String: JSONValue] = [:]
            for (id, fp) in prints { map[id] = .string(fp) }
            decks[deck] = .object(map)
        }
        return .object(["base": .object(decks)])
    }

    static func load(from url: URL) -> ManabiSyncState {
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return ManabiSyncState() }
        return ManabiSyncState(json: value)
    }

    func save(to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(json) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor
final class ManabiSyncBridge {
    /// 設定（UserDefaults）。無ければオフ。
    static let enabledKey = "manabi.sync.enabled"

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: enabledKey) }

    static func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) { defaults.set(on, forKey: enabledKey) }

    let library: CardLibrary
    let stateURL: URL
    private let defaults: UserDefaults
    private(set) var state: ManabiSyncState
    /// サーバーへの口（同期を始めている間だけ）。
    var remote: (any ManabiDeckRemote)?
    /// 今の時刻（テストで差し替える）。
    var now: () -> Date = { Date() }
    private var flushing = false
    /// 束 → （指紋を出したときのカード, 指紋）。カードが変わっていなければ使い回す。
    private var printCache: [String: (cards: [Flashcard], prints: [String: String])] = [:]

    init(library: CardLibrary, stateURL: URL, defaults: UserDefaults = .standard) {
        self.library = library
        self.stateURL = stateURL
        self.defaults = defaults
        state = ManabiSyncState.load(from: stateURL)
    }

    var isEnabled: Bool { Self.isEnabled(defaults) }

    private var store: CardStore { library.store }

    // MARK: 送る分

    /// 送る分がある（オンで、前にそろえたときから変わったノートアプリの束がある）か。
    var hasPending: Bool { isEnabled && !pendingDecks().isEmpty }

    /// 前にそろえたときから変わった、ノートアプリの束。
    func pendingDecks() -> [String] {
        store.deckList.filter { ManabiImport.isNoteOwned($0) }.map(\.id).filter { id in
            prints(of: id) != (state.base[id] ?? [:])
        }
    }

    private func prints(of deck: String) -> [String: String] {
        let cards = store.cardsOf(deck)
        if let cached = printCache[deck], cached.cards == cards { return cached.prints }
        let result = ManabiCardMerge.fingerprints(cards)
        printCache[deck] = (cards, result)
        return result
    }

    /// 同期を始めている間の口で送る。
    func flush() async {
        guard let remote else { return }
        await flush(to: remote)
    }

    /// 変わったノートアプリの束を、サーバーの今の形と合わせて送り、合わせた形を手元にも入れる。
    /// 読めなかったら何もせず、次の見回りで送り直す。
    func flush(to remote: any ManabiDeckRemote) async {
        guard isEnabled, !flushing else { return }
        let ids = pendingDecks()
        guard !ids.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        do {
            var index = try await remote.getKV("decks")?.objectValue ?? [:]
            var wrote = false
            for id in ids {
                guard let before = store.decks[id] else { continue }
                var remoteInfo: DeckInfo?
                if let entry = index[id]?.objectValue { remoteInfo = DeckInfo(id: id, json: entry) }
                var partNames = before.parts.map(\.part)
                for p in remoteInfo?.parts ?? [] where !partNames.contains(p.part) { partNames.append(p.part) }
                for c in store.cardsOf(id) where !partNames.contains(c.part) { partNames.append(c.part) }
                var remoteCards: [Flashcard] = []
                for part in partNames {
                    let list = try await remote.getKV("deck:\(id):\(part)")?.objectValue?["cards"]?.arrayValue ?? []
                    remoteCards += list.compactMap { Flashcard(json: $0, fallbackPart: part) }
                }
                // 読んでいる間に手元が変わってもよいように、ここで読み直して合わせる。
                guard let local = store.decks[id] else { continue }
                let merged = ManabiCardMerge.merge(local: store.cardsOf(id), incoming: remoteCards, base: state.base[id])
                let cards = ManabiCardMerge.stamped(merged.cards, ids: merged.keptLocal, at: now().millis)
                let info = ManabiCardMerge.mergeInfo(local: local, incoming: remoteInfo ?? local, cards: cards)
                store.setDeck(info, cards: cards)
                state.base[id] = ManabiCardMerge.fingerprints(cards)
                index[id] = info.serverJSON
                wrote = true
                for part in info.parts {
                    let list = cards.filter { $0.part == part.part }
                    await remote.putKV("deck:\(id):\(part.part)",
                                       .object(["cards": .array(list.map { $0.json(includePart: false) })]))
                }
            }
            if wrote { await remote.putKV("decks", .object(index)) }
            state.save(to: stateURL)
        } catch {
            // つながらない・読めない: 基準は変えずに、次の見回りで送り直す。
        }
    }

    // MARK: 受け取る

    /// CardSyncBridge から: 届いた kv をノートアプリの束として合わせて入れたら true（オフなら何もしない）。
    func intercept(key: String, value: JSONValue?) -> Bool {
        guard isEnabled else { return false }
        if key == "decks" {
            receiveIndex(value)
            return true
        }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.first == "deck", parts.count >= 3 else { return false }
        let deck = parts[1]
        let part = parts[2...].joined(separator: ":")
        let owned = store.decks[deck].map { ManabiImport.isNoteOwned($0) } ?? false
        guard owned || state.base[deck] != nil else { return false }
        receivePart(deck: deck, part: part, value: value)
        return true
    }

    /// 目次: サーバーの目次を使い、まだ送っていないノートアプリの束は残す。
    private func receiveIndex(_ value: JSONValue?) {
        var next = value?.objectValue ?? [:]
        for info in store.deckList where ManabiImport.isNoteOwned(info) {
            if let entry = next[info.id]?.objectValue {
                // 両方にある: サーバーの目次に、手元にしか無い部分を足す。
                let remoteInfo = DeckInfo(id: info.id, json: entry)
                next[info.id] = ManabiCardMerge.mergeInfo(local: remoteInfo, incoming: info, cards: store.cardsOf(info.id)).serverJSON
            } else if state.base[info.id] == nil {
                // まだ送っていない束（次の送信でサーバーにも入る）。
                next[info.id] = info.serverJSON
            } else {
                // 前は送ってあったのに無い: ほかの端末で消された束。手元からも外す。
                state.base[info.id] = nil
            }
        }
        state.save(to: stateURL)
        store.applyKv(key: "decks", value: .object(next))
    }

    /// カードの1部分: 置き換えずに、カード id ごとに合わせる。サーバーの今の形を基準として覚える。
    private func receivePart(deck: String, part: String, value: JSONValue?) {
        let remoteCards = (value?.objectValue?["cards"]?.arrayValue ?? []).compactMap { Flashcard(json: $0, fallbackPart: part) }
        let localCards = store.cardsOf(deck).filter { $0.part == part }
        let merged = ManabiCardMerge.merge(local: localCards, incoming: remoteCards, base: state.base[deck])
        var prints = state.base[deck] ?? [:]
        let remotePrints = ManabiCardMerge.fingerprints(remoteCards)
        var touchedIDs = Set(localCards.map(\.id))
        touchedIDs.formUnion(remotePrints.keys)
        touchedIDs.formUnion(merged.removed)
        for id in touchedIDs { prints[id] = remotePrints[id] }
        state.base[deck] = prints
        state.save(to: stateURL)
        store.applyKv(key: "deck:\(deck):\(part)",
                      value: .object(["cards": .array(merged.cards.map { $0.json(includePart: false) })]))
    }
}
