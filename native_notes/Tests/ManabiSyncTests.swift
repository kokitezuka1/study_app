import XCTest
@testable import PrintNoteNotes

/// 学びのたねとノートアプリの束を合わせる（ManabiSync・ManabiSyncBridge）。
/// カード id ごとに1枚・新しいほう（同じならノートアプリ）・覚え具合も合わせる・暗号化されたものは読まない。
@MainActor
final class ManabiSyncTests: XCTestCase {
    private func value(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private func card(_ id: String, _ front: String, _ answer: String = "a", part: String = "main") -> Flashcard {
        Flashcard(id: id, front: front, answer: answer, part: part)
    }

    private let day = Date(timeIntervalSince1970: 1_797_000_000)

    // MARK: 指紋

    func testFingerprintIgnoresEditedOnly() {
        var a = card("d:1", "Q")
        let plain = ManabiCardMerge.fingerprint(a)
        a.extra["edited"] = .number(123)
        XCTAssertEqual(ManabiCardMerge.fingerprint(a), plain)
        XCTAssertEqual(ManabiCardMerge.edited(a), 123)
        a.answer = "b"
        XCTAssertNotEqual(ManabiCardMerge.fingerprint(a), plain)
        XCTAssertEqual(ManabiCardMerge.fnv1a("abc"), ManabiCardMerge.fnv1a("abc"))
    }

    // MARK: 合わせ方

    func testTwoWayMergeKeepsNoteAppOnTieAddsNewAndSkipsSameContent() {
        let local = [card("n:1", "Q1", "A1"), card("n:2", "Q2", "A2")]
        let incoming = [card("n:1", "Q1", "other"), card("n:3", "Q3", "A3"), card("n:9", " Q2 ", "A2")]
        let out = ManabiCardMerge.merge(local: local, incoming: incoming, base: nil)
        XCTAssertEqual(out.cards.map(\.id), ["n:1", "n:2", "n:3"])
        XCTAssertEqual(out.cards[0].answer, "A1")
        XCTAssertEqual(out.conflicts, 1)
        XCTAssertEqual(out.added, 1)
        XCTAssertEqual(out.aliases, ["n:9": "n:2"])
        XCTAssertTrue(out.removed.isEmpty)
    }

    func testTwoWayMergeUsesNewerEdited() {
        var mine = card("n:1", "Q1", "A1")
        mine.extra["edited"] = .number(1000)
        var theirs = card("n:1", "Q1", "fixed on web")
        theirs.extra["edited"] = .number(2000)
        let out = ManabiCardMerge.merge(local: [mine], incoming: [theirs], base: nil)
        XCTAssertEqual(out.cards.map(\.answer), ["fixed on web"])
        XCTAssertTrue(out.keptLocal.isEmpty)
    }

    func testThreeWayMergeSeesEditsAndDeletionsOnBothSides() {
        let a = card("d:1", "A"), b = card("d:2", "B"), c = card("d:3", "C"), g = card("d:7", "G")
        let base = ManabiCardMerge.fingerprints([a, b, c, g])
        var a2 = a
        a2.answer = "changed here"
        var c2 = c
        c2.answer = "changed there"
        let e = card("d:5", "E"), f = card("d:6", "F")
        // 手元: a を変え、b を消し、e を作った。相手: c を変え、g を消し、f を作った。
        let out = ManabiCardMerge.merge(local: [a2, c, g, e], incoming: [a, b, c2, f], base: base)
        XCTAssertEqual(out.cards.map(\.id), ["d:1", "d:3", "d:5", "d:6"])
        XCTAssertEqual(out.cards[0].answer, "changed here")
        XCTAssertEqual(out.cards[1].answer, "changed there")
        XCTAssertEqual(Set(out.removed), ["d:2", "d:7"])
        XCTAssertEqual(out.keptLocal, ["d:1", "d:5"])
        XCTAssertEqual(out.added, 1)
        XCTAssertEqual(out.conflicts, 0)
    }

    func testSnapshotPolicyTakesIncomingAsIs() {
        let out = ManabiCardMerge.merge(local: [card("v:1", "old"), card("v:2", "gone")],
                                        incoming: [card("v:1", "fixed"), card("v:3", "new"), card("v:3", "dup")],
                                        base: nil, policy: .snapshot)
        XCTAssertEqual(out.cards.map(\.front), ["fixed", "new"])
        XCTAssertEqual(out.removed, ["v:2"])
        XCTAssertEqual(out.added, 1)
    }

    func testMergeInfoAddsPartsAndFillsEmptyFields() {
        let local = DeckInfo(id: "chat-n", title: "Nのカード", parts: [DeckPart(part: "main")])
        let incoming = DeckInfo(id: "chat-n", title: "x", subject: "英語",
                                parts: [DeckPart(part: "main"), DeckPart(part: "extra")])
        let info = ManabiCardMerge.mergeInfo(local: local, incoming: incoming,
                                             cards: [card("chat-n:1", "a"), card("chat-n:2", "b", part: "web")])
        XCTAssertEqual(info.title, "Nのカード")
        XCTAssertEqual(info.subject, "英語")
        XCTAssertEqual(info.parts.map(\.part), ["main", "extra", "web"])
        XCTAssertEqual(info.parts.map(\.count), [1, 0, 1])
        XCTAssertEqual(info.count, 2)
    }

    // MARK: 暗号化されたもの（解かない）

    func testEncryptedShapesAreRecognisedWithoutDecrypting() {
        let page = #"<script>var D = {"s":"AAAA","i":600000,"v":"BBBB","c":"CCCC"}; crypto.subtle.decrypt({}, k, b)</script>"#
        XCTAssertTrue(ManabiEncryptionCheck.looksEncrypted(page))
        XCTAssertTrue(ManabiEncryptionCheck.looksEncrypted("{\"salt\":\"c2FsdA==\",\"iter\":600000,\"iv\":\"aXY=\"}\nQUJDREVG"))
        XCTAssertTrue(ManabiEncryptionCheck.looksEncrypted(#"{"s":"x","i":1,"v":"y","c":"z"}"#))
        XCTAssertTrue(ManabiEncryptionCheck.looksEncrypted(String(repeating: "QUJDRA==", count: 64)))
        XCTAssertTrue(ManabiEncryptionCheck.looksEncrypted(Data([0x1F, 0x8B, 0x08, 0x00])))

        let js = #"window.CARD_DECKS.push({"id":"m1","title":"T","cards":[]});"#
        XCTAssertFalse(ManabiEncryptionCheck.looksEncrypted(js))
        XCTAssertFalse(ManabiEncryptionCheck.looksEncrypted(Data(js.utf8)))
        XCTAssertFalse(ManabiEncryptionCheck.looksEncrypted(#"[{"id":"a","title":"A","cards":[]}]"#))
        XCTAssertFalse(ManabiEncryptionCheck.looksEncrypted("not json"))
    }

    func testEncryptedFileIsSkipped() {
        let store = CardStore(device: "ipad")
        let r = DeckFileImport.importText(#"{"s":"x","i":1,"v":"y","c":"z"}"#, into: store)
        XCTAssertEqual(r, DeckFileImport.Result(decks: 0, skipped: 0, encrypted: 1))
        XCTAssertTrue(store.decks.isEmpty)
    }

    // MARK: 学びのたねの書き出しの読み込み

    func testImportMergesNoteDeckAndMovesProgressToSameCard() throws {
        let store = CardStore(device: "ipad")
        AICardDeck.add([AICardDraft(front: "Q1", back: "A1"), AICardDraft(front: "Q2", back: "A2")],
                       noteID: "n1", noteTitle: "N", subject: "英語", to: store, now: day)
        let later = day.addingTimeInterval(3600).millis
        let bundle = """
        {"decks":[{"id":"chat-n1","title":"Nのカード","parts":[{"key":"main","by":"part","from":0,"to":2}],
          "cards":[{"id":"chat-n1:1","part":"main","front":"Q1","answer":"changed on web"},
                   {"id":"chat-n1:7","part":"main","front":"Q2","answer":"A2"},
                   {"id":"chat-n1:8","part":"main","front":"Q3","answer":"A3"}]}],
         "progress":{"chat-n1":{"cards":{"chat-n1:7":{"st":5,"df":4,"ph":2,"due":1,"t":\(later),"n":3}}}}}
        """
        let r = ManabiImport.importText(bundle, into: store)
        XCTAssertEqual(r, ManabiImport.Result(decks: 1, skipped: 0, encrypted: 0, newCards: 1, progressCards: 1))
        XCTAssertEqual(store.cardsOf("chat-n1").map(\.id), ["chat-n1:1", "chat-n1:2", "chat-n1:8"])
        XCTAssertEqual(store.cardsOf("chat-n1").first?.answer, "A1")
        // 学びのたねの chat-n1:7 は手元の chat-n1:2 と同じカードなので、覚え具合もそちらへ。
        XCTAssertEqual(store.stateOf("chat-n1", "chat-n1:2").reps, 3)
        XCTAssertEqual(store.pendingProgressKv().map(\.key), ["cardProgress:chat-n1:ipad"])
        // 古い覚え具合では上書きしない。
        let older = try value(#"{"decks":[],"progress":{"chat-n1":{"cards":{"chat-n1:2":{"n":1,"t":1}}}}}"#)
        let olderText = ManabiDeckFormat.jsonText(older)
        XCTAssertEqual(ManabiImport.importText(olderText, into: store).progressCards, 0)
        XCTAssertEqual(store.stateOf("chat-n1", "chat-n1:2").reps, 3)
    }

    func testImportKeepsBookDecksAsBeforeAndMarksNewDecks() {
        let store = CardStore(device: "ipad")
        store.setDeck(DeckInfo(id: "vintage", title: "Vintage", parts: [DeckPart(part: "0")]),
                      cards: [card("vintage:0:1", "old", part: "0"), card("vintage:0:2", "gone", part: "0")])
        let js = """
        window.CARD_DECKS = window.CARD_DECKS || [];
        window.CARD_DECKS.push({"id":"vintage","title":"Vintage","parts":[{"key":"0","by":"part","from":0,"to":0}],
          "cards":[{"id":"vintage:0:1","part":"0","front":"fixed","answer":"a"},{"id":"vintage:0:3","part":"0","front":"new","answer":"b"}]});
        window.CARD_DECKS.push({"id":"m9","title":"新しい教材","cards":[{"id":"m9:0:1","part":"0","front":"x","answer":"y"}]});
        """
        let r = DeckFileImport.importText(js, into: store)
        XCTAssertEqual(r, DeckFileImport.Result(decks: 2, skipped: 0))
        XCTAssertEqual(store.cardsOf("vintage").map(\.front), ["fixed", "new"])
        XCTAssertNil(store.decks["vintage"]?.extra["source"])
        XCTAssertFalse(ManabiImport.isNoteOwned(store.decks["vintage"]!))
        XCTAssertEqual(store.decks["m9"]?.extra["source"]?.stringValue, "manabi")
        XCTAssertTrue(ManabiImport.isNoteOwned(store.decks["m9"]!))
        XCTAssertEqual(store.cardsOf("m9").map(\.id), ["m9:0:1"])
        XCTAssertEqual(store.decks["m9"]?.parts.map(\.part), ["0"])
    }

    func testExportToManabiAndBackKeepsIdsWithoutDuplicates() {
        let store = CardStore(device: "ipad")
        AICardDeck.add([AICardDraft(front: "Q1", back: "A1"), AICardDraft(front: "Q2", back: "A2")],
                       noteID: "n1", noteTitle: "N", subject: "英語", to: store, now: day)
        var cards = store.cardsOf("chat-n1")
        cards[0].extra["edited"] = .number(42)
        store.setDeck(store.decks["chat-n1"]!, cards: cards)
        let script = store.manabiScript(decks: ["chat-n1"])

        // 学びのたねの形にして戻すと、同じ id・同じ中身（edited も残る）。
        let other = CardStore(device: "mac")
        XCTAssertEqual(ManabiImport.importText(script, into: other).decks, 1)
        XCTAssertEqual(other.cardsOf("chat-n1"), store.cardsOf("chat-n1"))
        XCTAssertEqual(other.decks["chat-n1"]?.extra["source"]?.stringValue, "chat")
        XCTAssertEqual(ManabiCardMerge.edited(other.cardsOf("chat-n1")[0]), 42)

        // 同じものを何度入れても増えない。
        let again = ManabiImport.importText(script, into: store)
        XCTAssertEqual(again.newCards, 0)
        XCTAssertEqual(store.cardsOf("chat-n1").count, 2)
    }

    // MARK: 家のサーバーでの受け渡し（設定がオンのときだけ）

    private func makeBridge(enabled: Bool = true) throws -> (ManabiSyncBridge, CardLibrary, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manabi-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ManabiSyncTests-\(UUID().uuidString)"))
        ManabiSyncBridge.setEnabled(enabled, defaults: defaults)
        let library = CardLibrary(folder: root.appendingPathComponent("cards", isDirectory: true), defaults: defaults)
        let bridge = ManabiSyncBridge(library: library, stateURL: root.appendingPathComponent("manabi-sync.json"),
                                      defaults: defaults)
        bridge.now = { Date(millis: 5000) }
        return (bridge, library, root)
    }

    private func ids(_ part: JSONValue?) -> [String] {
        (part?["cards"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
    }

    func testOffByDefaultAndDoesNothingWhenOff() async throws {
        let suite = "ManabiSyncTests-default-\(UUID().uuidString)"
        let fresh = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertFalse(ManabiSyncBridge.isEnabled(fresh))

        let (bridge, library, root) = try makeBridge(enabled: false)
        defer { try? FileManager.default.removeItem(at: root) }
        AICardDeck.add([AICardDraft(front: "Q1", back: "A1")], noteID: "n1", noteTitle: "N", subject: "",
                       to: library.store, now: day)
        XCTAssertFalse(bridge.intercept(key: "decks", value: .object([:])))
        XCTAssertFalse(bridge.hasPending)
        let remote = FakeManabiRemote()
        await bridge.flush(to: remote)
        let gets = await remote.gets
        XCTAssertEqual(gets, 0)
    }

    func testFlushSendsNoteDecksMergedWithServerAndPropagatesDeletion() async throws {
        let (bridge, library, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = library.store
        AICardDeck.add([AICardDraft(front: "Q1", back: "A1"), AICardDraft(front: "Q2", back: "A2")],
                       noteID: "n1", noteTitle: "N", subject: "英語", to: store, now: day)
        store.setDeck(DeckInfo(id: "vintage", title: "Vintage", parts: [DeckPart(part: "0")]),
                      cards: [card("vintage:0:1", "v", part: "0")])
        let index = try value(#"""
        {"vintage":{"title":"Vintage","parts":{"0":{"from":0,"to":0}}},
         "chat-n1":{"title":"Nのカード","style":"qa","source":"chat","parts":{"main":{"from":0,"to":0}}}}
        """#)
        let part = try value(#"{"cards":[{"id":"chat-n1:5","front":"from another device","answer":"x"}]}"#)
        let remote = FakeManabiRemote(["decks": index, "deck:chat-n1:main": part])
        XCTAssertEqual(bridge.pendingDecks(), ["chat-n1"])

        await bridge.flush(to: remote)
        let sent = await remote.value("deck:chat-n1:main")
        XCTAssertEqual(ids(sent), ["chat-n1:1", "chat-n1:2", "chat-n1:5"])
        // ノートアプリで作ったカードには、変えた時刻を付けて送る。
        XCTAssertEqual(sent?["cards"]?.arrayValue?.first?["edited"]?.numberValue, 5000)
        let sentIndex = await remote.value("decks")
        XCTAssertNotNil(sentIndex?["vintage"])
        XCTAssertEqual(sentIndex?["chat-n1"]?["count"]?.numberValue, 3)
        XCTAssertEqual(store.cardsOf("chat-n1").map(\.id), ["chat-n1:1", "chat-n1:2", "chat-n1:5"])
        XCTAssertEqual(bridge.pendingDecks(), [])
        let puts = await remote.puts
        XCTAssertFalse(puts.contains("deck:vintage:0"))

        // 手元で1枚消すと、次の送信でサーバーからも消える。
        let info = try XCTUnwrap(store.decks["chat-n1"])
        store.setDeck(info, cards: store.cardsOf("chat-n1").filter { $0.id != "chat-n1:2" })
        XCTAssertEqual(bridge.pendingDecks(), ["chat-n1"])
        await bridge.flush(to: remote)
        let after = await remote.value("deck:chat-n1:main")
        XCTAssertEqual(ids(after), ["chat-n1:1", "chat-n1:5"])

        // 覚え書きはファイルに残る（アプリを開き直しても、どちらで消したか分かる）。
        let saved = ManabiSyncState.load(from: root.appendingPathComponent("manabi-sync.json"))
        XCTAssertEqual(Set(saved.base["chat-n1"]?.keys.map { $0 } ?? []), ["chat-n1:1", "chat-n1:5"])
    }

    func testReceiveKeepsUnsentNoteCardsAndLeavesBookDecksAlone() throws {
        let (bridge, library, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = library.store
        AICardDeck.add([AICardDraft(front: "Q1", back: "A1")], noteID: "n1", noteTitle: "N", subject: "",
                       to: store, now: day)
        // サーバーの目次にはまだ無い束も、手元から消さない。
        XCTAssertTrue(bridge.intercept(key: "decks", value: try value(#"{"vintage":{"title":"Vintage","parts":{"0":{"from":0,"to":0}}}}"#)))
        XCTAssertNotNil(store.decks["chat-n1"])
        XCTAssertNotNil(store.decks["vintage"])
        // ほかの端末で足したカードは、置き換えずに合わせる。
        XCTAssertTrue(bridge.intercept(key: "deck:chat-n1:main",
                                       value: try value(#"{"cards":[{"id":"chat-n1:9","front":"other device","answer":"b"}]}"#)))
        XCTAssertEqual(store.cardsOf("chat-n1").map(\.id), ["chat-n1:1", "chat-n1:9"])
        XCTAssertEqual(bridge.pendingDecks(), ["chat-n1"])
        // 本の束は今までどおり（受け口は何もしない）。
        XCTAssertFalse(bridge.intercept(key: "deck:vintage:0", value: nil))
    }

    func testCardSyncBridgeUsesInterceptorFirst() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manabi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = CardLibrary(folder: root, defaults: UserDefaults(suiteName: "ManabiSyncTests-\(UUID().uuidString)") ?? .standard)
        let bridge = CardSyncBridge(library: library)
        var seen: [String] = []
        bridge.deckInterceptor = { key, _ in
            seen.append(key)
            return key == "decks"
        }
        bridge.receive(prefix: "decks", key: "", value: .object(["x": .object(["title": .string("X")])]))
        XCTAssertNil(library.store.decks["x"])
        bridge.receive(prefix: "deck:", key: "x:0", value: .object(["cards": .array([])]))
        XCTAssertEqual(seen, ["decks", "deck:x:0"])
    }

    func testStateRoundTrips() {
        var state = ManabiSyncState()
        state.base = ["chat-n1": ["chat-n1:1": "abc"], "vocab-x": [:]]
        XCTAssertEqual(ManabiSyncState(json: state.json), state)
    }
}

/// 家のサーバーの kv の代わり。
actor FakeManabiRemote: ManabiDeckRemote {
    private var kv: [String: JSONValue]
    private(set) var puts: [String] = []
    private(set) var gets = 0

    init(_ kv: [String: JSONValue] = [:]) {
        self.kv = kv
    }

    func getKV(_ key: String) async throws -> JSONValue? {
        gets += 1
        return kv[key]
    }

    func putKV(_ key: String, _ value: JSONValue?) async {
        puts.append(key)
        kv[key] = value
    }

    func value(_ key: String) -> JSONValue? { kv[key] }
}
