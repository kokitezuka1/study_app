import XCTest
@testable import PrintNoteNotes

// MARK: 偽物（通信しない）

/// メモリの中の PocketBase もどき（notes・pages・kv・blobs のコレクション）。
actor FakeHomeServer: HomeSyncAPI {
    private var collections: [String: [String: JSONObject]] = [:]
    private var files: [String: Data] = [:]
    private var seq = 0
    private(set) var offline = false
    private(set) var writes = 0

    func setOffline(_ value: Bool) { offline = value }

    private func check() throws {
        if offline { throw HomeSyncError.unreachable("テスト") }
    }

    private func nextUpdated() -> String {
        seq += 1
        return "2026-12-12 00:00:00." + String(format: "%06d", seq) + "Z"
    }

    // 調べる・仕込む道具
    func record(_ collection: String, _ id: String) -> JSONObject? { collections[collection]?[id] }
    func count(_ collection: String) -> Int { collections[collection]?.count ?? 0 }
    func putRaw(_ collection: String, _ id: String, _ record: JSONObject) {
        var r = record
        r["id"] = .string(id)
        r["updated"] = .string(nextUpdated())
        collections[collection, default: [:]][id] = r
    }
    func putFile(_ key: String, _ data: Data) {
        let id = HomeSyncRecordID.blob(key)
        files[key] = data
        putRaw("blobs", id, ["key": .string(key), "file": .string("\(id).bin")])
    }

    // HomeSyncAPI
    func get(_ collection: String, _ id: String) async throws -> JSONObject? {
        try check()
        return collections[collection]?[id]
    }

    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws {
        try check()
        var r = collections[collection]?[id] ?? ["id": .string(id)]
        for (k, v) in data { r[k] = v }
        r["updated"] = .string(nextUpdated())
        collections[collection, default: [:]][id] = r
        writes += 1
    }

    func delete(_ collection: String, _ id: String) async throws {
        try check()
        collections[collection]?[id] = nil
        writes += 1
    }

    private func sorted(_ collection: String) -> [JSONObject] {
        (collections[collection] ?? [:]).values.sorted { a, b in
            let ua = SyncJSON.string(a["updated"]) ?? "", ub = SyncJSON.string(b["updated"]) ?? ""
            if ua != ub { return ua < ub }
            return (SyncJSON.string(a["id"]) ?? "") < (SyncJSON.string(b["id"]) ?? "")
        }
    }

    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] {
        try check()
        let after = sorted(collection).filter { r in
            let u = SyncJSON.string(r["updated"]) ?? "", id = SyncJSON.string(r["id"]) ?? ""
            if since.isEmpty { return true }
            if sinceId.isEmpty { return u > since }
            return u > since || (u == since && id > sinceId)
        }
        return Array(after.prefix(perPage))
    }

    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] {
        try check()
        var rows = sorted(collection)
        let prefix = "note_id = \""
        if filter.hasPrefix(prefix) {
            let noteID = String(filter.dropFirst(prefix.count).dropLast())
            rows = rows.filter { SyncJSON.string($0["note_id"]) == noteID }
        }
        return Array(rows.prefix(limit))
    }

    func listIds(_ collection: String) async throws -> Set<String> {
        try check()
        return Set((collections[collection] ?? [:]).keys)
    }

    func uploadBlob(_ key: String, _ data: Data) async throws {
        try check()
        if files[key] != nil { return }
        putFile(key, data)
        writes += 1
    }

    func downloadBlob(_ key: String) async throws -> Data? {
        try check()
        return files[key]
    }

    func blobFilePaths(_ keys: [String]) async throws -> [String: String] {
        try check()
        var out: [String: String] = [:]
        for k in keys where files[k] != nil {
            let id = HomeSyncRecordID.blob(k)
            out[k] = "/api/files/blobs/\(id)/\(id).bin"
        }
        return out
    }

    func deleteBlob(_ key: String) async throws {
        try check()
        files[key] = nil
        collections["blobs"]?[HomeSyncRecordID.blob(key)] = nil
    }
}

/// メモリの中のノートと画像。
final class MemoryHomeSyncLocal: HomeSyncLocal, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var docs: [String: JSONObject] = [:]
    private var blobs: [String: Data] = [:]

    func put(_ id: String, _ doc: JSONObject?) { lock.withLock { docs[id] = doc } }

    func documentIDs() -> [String] { lock.withLock { docs.keys.sorted() } }
    func document(_ id: String) -> JSONObject? { lock.withLock { docs[id] } }

    @discardableResult
    func updateDocument(_ id: String, _ body: (JSONObject?) -> JSONObject?) -> JSONObject? {
        lock.withLock {
            guard let next = body(docs[id]) else { return nil }
            docs[id] = next
            return next
        }
    }

    func removeDocument(_ id: String) { lock.withLock { docs[id] = nil } }
    func blob(_ key: String) -> Data? { lock.withLock { blobs[key] } }
    func hasBlob(_ key: String) -> Bool { lock.withLock { blobs[key] != nil } }
    func writeBlob(_ key: String, _ data: Data) { lock.withLock { blobs[key] = data } }
}

/// 届いた kv を覚える。
actor KvRecorder {
    private(set) var received: [(key: String, value: JSONValue?)] = []
    func add(_ key: String, _ value: JSONValue?) { received.append((key, value)) }
    var keys: [String] { received.map { $0.key } }
}

// MARK: テスト

/// 同期エンジン（今のアプリの home_sync_engine.dart と同じ流れ）を、偽のサーバーで確かめる。
final class HomeSyncEngineTests: XCTestCase {
    private let noteID = "note-1"

    private func obj(_ json: String) -> JSONObject {
        guard case .object(let o) = try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
            fatalError("not an object")
        }
        return o
    }

    private var sampleNote: JSONObject {
        obj("""
        {"id":"note-1","title":"化学","sync":true,"created":"2026-12-01T00:00:00.000Z","updated":"2026-12-01T00:00:00.000Z",
         "pages":[{"id":"p1","img":"bg.png","w":1000,"h":1400,
                   "strokes":[{"id":"s1","color":1,"width":2,"pts":[0,0,1,1]}]}]}
        """)
    }

    private struct Device {
        let engine: HomeSyncEngine
        let local: MemoryHomeSyncLocal
        let state: MemoryHomeSyncState
    }

    private func device(_ name: String, _ server: FakeHomeServer) -> Device {
        let local = MemoryHomeSyncLocal()
        let state = MemoryHomeSyncState()
        let engine = HomeSyncEngine(api: server, local: local, state: state,
                                    clock: HybridLogicalClock(device: name), device: name, automatic: false)
        return Device(engine: engine, local: local, state: state)
    }

    private func strokeIDs(_ doc: JSONObject?, page: String = "p1") -> [String] {
        let p = SyncJSON.maps(doc?["pages"]).first { SyncJSON.string($0["id"]) == page }
        return SyncJSON.maps(p?["strokes"]).compactMap { SyncJSON.string($0["id"]) }
    }

    /// ページ p1 のストロークを書き換える（画面が保存したのと同じく、版は付けない）。
    private func editStrokes(_ d: Device, _ change: (inout [JSONObject]) -> Void) {
        d.local.updateDocument(noteID) { doc in
            guard var doc else { return nil }
            doc["pages"] = SyncJSON.list(SyncJSON.maps(doc["pages"]).map { p in
                guard SyncJSON.string(p["id"]) == "p1" else { return p }
                var copy = p
                var list = SyncJSON.maps(p["strokes"])
                change(&list)
                copy["strokes"] = SyncJSON.list(list)
                return copy
            })
            return doc
        }
    }

    private func withoutUpdated(_ doc: JSONObject?) -> JSONObject? {
        guard var doc else { return nil }
        doc["updated"] = nil
        return doc
    }

    // MARK: 送る

    func testFirstPushWritesNotePagesAndImages() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        a.local.put(noteID, sampleNote)
        a.local.writeBlob("bg.png", Data([1, 2, 3]))

        await a.engine.initialSync()

        let note = await server.record("notes", HomeSyncRecordID.note(noteID))
        XCTAssertEqual(note?["deleted"], .bool(false))
        XCTAssertEqual(note?["device"], .string("dA"))
        let meta = SyncJSON.object(note?["meta"])
        XCTAssertEqual(meta?["crdt"], .number(1))
        XCTAssertEqual(meta?["pageIds"], .array([.string("p1")]))
        XCTAssertNil(meta?["pages"])
        XCTAssertNil(meta?["updated"])

        let page = await server.record("pages", HomeSyncRecordID.page("p1"))
        XCTAssertEqual(page?["note_id"], .string(noteID))
        let data = SyncJSON.object(page?["data"])
        XCTAssertEqual(data?["crdt"], .number(1))
        XCTAssertNotNil(SyncJSON.string(SyncJSON.maps(data?["strokes"]).first?["v"]))

        let downloaded = try await server.downloadBlob("bg.png")
        XCTAssertEqual(downloaded, Data([1, 2, 3]))
        let blobSent = await a.engine.isBlobOnServer("bg.png")
        XCTAssertTrue(blobSent)
        // 手元のノートにも版が付いた。
        let localPage = SyncJSON.maps(a.local.document(noteID)?["pages"]).first
        XCTAssertNotNil(SyncJSON.string(SyncJSON.maps(localPage?["strokes"]).first?["v"]))
        let pending = await a.engine.pendingPushCount
        XCTAssertEqual(pending, 0)
        let last = await a.engine.lastSyncAt
        XCTAssertNotNil(last)
    }

    func testPushingAgainWithoutChangesWritesNothing() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        let before = await server.writes
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        let after = await server.writes
        XCTAssertEqual(before, after)
    }

    // MARK: 受け取る

    func testAnotherDeviceReceivesTheNoteWithoutWritingBack() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        let writes = await server.writes

        let b = device("dB", server)
        await b.engine.initialSync()
        let doc = b.local.document(noteID)
        XCTAssertEqual(SyncJSON.string(doc?["title"]), "化学")
        XCTAssertEqual(strokeIDs(doc), ["s1"])
        XCTAssertEqual(doc?["pages"], a.local.document(noteID)?["pages"])
        let after = await server.writes
        XCTAssertEqual(writes, after, "受け取っただけの端末は書き戻さない")
    }

    func testEditsOnTwoDevicesBothSurvive() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        await b.engine.initialSync()

        editStrokes(a) { $0.append(["id": .string("sA"), "pts": .array([])]) }
        editStrokes(b) { $0.append(["id": .string("sB"), "pts": .array([])]) }
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        await b.engine.schedulePush(noteID)
        await b.engine.flushPushes()
        await a.engine.pullNow()

        XCTAssertEqual(Set(strokeIDs(a.local.document(noteID))), ["s1", "sA", "sB"])
        XCTAssertEqual(Set(strokeIDs(b.local.document(noteID))), ["s1", "sA", "sB"])
        XCTAssertEqual(withoutUpdated(a.local.document(noteID)), withoutUpdated(b.local.document(noteID)))
    }

    func testDeletedStrokeStaysDeletedOnTheOtherDevice() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        await b.engine.initialSync()

        editStrokes(a) { $0.removeAll() }
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        await b.engine.pullNow()
        XCTAssertEqual(strokeIDs(b.local.document(noteID)), [])

        // B が古いまま送っても、消したものは戻らない。
        await b.engine.schedulePush(noteID)
        await b.engine.flushPushes()
        await a.engine.pullNow()
        XCTAssertEqual(strokeIDs(a.local.document(noteID)), [])
    }

    /// 画面が古い内容のまま保存しても（取り込んだ分を知らない）、取り込んだ分は消えない。
    func testStaleEditorSaveDoesNotDeleteReceivedStrokes() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        await b.engine.initialSync()
        let staleOnB = b.local.document(noteID)!

        editStrokes(a) { $0.append(["id": .string("sA"), "pts": .array([])]) }
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        await b.engine.pullNow()
        XCTAssertEqual(Set(strokeIDs(b.local.document(noteID))), ["s1", "sA"])

        // B の画面が、取り込む前の内容に自分の線を足して書いた。
        b.local.put(noteID, staleOnB)
        editStrokes(b) { $0.append(["id": .string("sB"), "pts": .array([])]) }
        await b.engine.schedulePush(noteID)
        await b.engine.flushPushes()
        XCTAssertEqual(Set(strokeIDs(b.local.document(noteID))), ["s1", "sA", "sB"])
        await a.engine.pullNow()
        XCTAssertEqual(Set(strokeIDs(a.local.document(noteID))), ["s1", "sA", "sB"])
    }

    func testDeletedNoteDisappearsOnTheOtherDevice() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        a.local.put(noteID, sampleNote)
        a.local.writeBlob("bg.png", Data([9]))
        await a.engine.initialSync()
        await b.engine.initialSync()
        XCTAssertNotNil(b.local.document(noteID))

        a.local.removeDocument(noteID)
        await a.engine.removeRemote(noteID, imageKeys: ["bg.png"])
        let note = await server.record("notes", HomeSyncRecordID.note(noteID))
        XCTAssertEqual(note?["deleted"], .bool(true))
        let pageCount = await server.count("pages")
        XCTAssertEqual(pageCount, 0)
        let image = try await server.downloadBlob("bg.png")
        XCTAssertNil(image)

        await b.engine.pullNow()
        XCTAssertNil(b.local.document(noteID))
    }

    // MARK: この端末だけに保存（sync: false）

    private func localOnly(_ doc: JSONObject?) -> JSONObject? {
        guard var doc else { return nil }
        doc["sync"] = .bool(false)
        return doc
    }

    func testLocalOnlyNoteIsNeverSent() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        a.local.put(noteID, localOnly(sampleNote))
        a.local.writeBlob("bg.png", Data([1]))
        await a.engine.initialSync()
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        let notes = await server.count("notes")
        let pages = await server.count("pages")
        let blobSent = await a.engine.isBlobOnServer("bg.png")
        XCTAssertEqual(notes, 0)
        XCTAssertEqual(pages, 0)
        XCTAssertFalse(blobSent, "この端末だけのノートの画像も送らない")
    }

    func testTurningSyncOffRemovesTheServerCopyButKeepsTheLocalOne() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        await b.engine.initialSync()
        XCTAssertNotNil(b.local.document(noteID))

        // 本棚の「この端末だけに保存」と同じ: ファイルに sync: false を書いてから、サーバーの分を消す（画像は残す）。
        a.local.put(noteID, localOnly(a.local.document(noteID)))
        await a.engine.removeRemote(noteID, imageKeys: [])
        let note = await server.record("notes", HomeSyncRecordID.note(noteID))
        XCTAssertEqual(note?["deleted"], .bool(true))
        await a.engine.pullNow()
        XCTAssertNotNil(a.local.document(noteID), "この端末のノートは残る")
        XCTAssertEqual(strokeIDs(a.local.document(noteID)), ["s1"])

        await b.engine.pullNow()
        XCTAssertNil(b.local.document(noteID), "ほかの端末からは消える（今のアプリと同じ）")
    }

    func testLocalOnlyCopyIgnoresChangesFromOtherDevices() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        await b.engine.initialSync()

        // B だけ「この端末だけに保存」にした（ここでは B のサーバーの分は消さずに、受け取らないことだけを見る）。
        b.local.put(noteID, localOnly(b.local.document(noteID)))
        editStrokes(a) { $0.append(["id": .string("sA"), "pts": .array([])]) }
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        await b.engine.pullNow()
        XCTAssertEqual(strokeIDs(b.local.document(noteID)), ["s1"], "この端末だけのノートには、ほかの端末の変更を混ぜない")
        XCTAssertEqual(b.local.document(noteID)?["sync"], .bool(false))
    }

    func testTurningSyncBackOnSendsTheNoteAgain() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        a.local.put(noteID, sampleNote)
        await a.engine.initialSync()
        a.local.put(noteID, localOnly(a.local.document(noteID)))
        await a.engine.removeRemote(noteID, imageKeys: [])

        var doc = a.local.document(noteID)
        doc?["sync"] = .bool(true)
        doc?["updated"] = .string("2026-12-12T00:00:00.000Z")
        a.local.put(noteID, doc)
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        let note = await server.record("notes", HomeSyncRecordID.note(noteID))
        XCTAssertEqual(note?["deleted"], .bool(false))
        let b = device("dB", server)
        await b.engine.initialSync()
        XCTAssertEqual(strokeIDs(b.local.document(noteID)), ["s1"])
    }

    func testPushFailureIsRetriedAndThenClears() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        a.local.put(noteID, sampleNote)
        await server.setOffline(true)
        await a.engine.schedulePush(noteID)
        await a.engine.flushPushes()
        var pending = await a.engine.pendingPushCount
        var error = await a.engine.lastError
        XCTAssertEqual(pending, 1)
        XCTAssertNotNil(error)
        let unsent = await a.engine.hasLongUnsent(noteID, olderThan: -1)
        XCTAssertTrue(unsent)

        await server.setOffline(false)
        await a.engine.flushPushes()
        pending = await a.engine.pendingPushCount
        error = await a.engine.lastError
        XCTAssertEqual(pending, 0)
        XCTAssertNil(error)
        // 送り待ちは覚え書きにも残る（次の起動で続きを送れるように）。
        XCTAssertEqual(a.state.stringList("pushQueue"), [])
    }

    func testPullFailureIsReportedAndBacksOff() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        await server.setOffline(true)
        await a.engine.pullNow()
        let error = await a.engine.lastError
        XCTAssertNotNil(error)
        let delay = await a.engine.nextPullDelay()
        XCTAssertEqual(delay, 30)
        await a.engine.pullNow()
        let longer = await a.engine.nextPullDelay()
        XCTAssertEqual(longer, 60)
        await server.setOffline(false)
        await a.engine.pullNow()
        let cleared = await a.engine.lastError
        XCTAssertNil(cleared)
    }

    // MARK: 古い端末の行

    func testLegacyRowsWithoutMarkerAreAdopted() async {
        let server = FakeHomeServer()
        await server.putRaw("notes", HomeSyncRecordID.note(noteID), [
            "note_id": .string(noteID),
            "meta": .object(["id": .string(noteID), "title": .string("古い題"), "pageIds": .array([.string("p1")]),
                             "created": .string("2026-12-01T00:00:00.000Z")]),
            "edited": .number(1_000), "deleted": .bool(false), "device": .string("old"),
        ])
        await server.putRaw("pages", HomeSyncRecordID.page("p1"), [
            "note_id": .string(noteID), "page_id": .string("p1"),
            "data": .object(["id": .string("p1"), "w": .number(10), "h": .number(10),
                             "strokes": .array([.object(["id": .string("s1"), "color": .number(1)])])]),
            "edited": .number(1_000), "deleted": .bool(false), "device": .string("old"),
        ])
        let b = device("dB", server)
        await b.engine.pullNow()
        XCTAssertEqual(SyncJSON.string(b.local.document(noteID)?["title"]), "古い題")
        XCTAssertEqual(strokeIDs(b.local.document(noteID)), ["s1"])

        // 古い端末が（ずっと後に）線の色を変えた。送った時刻が版になり、手元の版に勝つ。
        await server.putRaw("pages", HomeSyncRecordID.page("p1"), [
            "note_id": .string(noteID), "page_id": .string("p1"),
            "data": .object(["id": .string("p1"), "w": .number(10), "h": .number(10),
                             "strokes": .array([.object(["id": .string("s1"), "color": .number(5)])])]),
            "edited": .number(9_000_000_000_000), "deleted": .bool(false), "device": .string("old"),
        ])
        await b.engine.pullNow()
        let p1 = SyncJSON.maps(b.local.document(noteID)?["pages"]).first
        XCTAssertEqual(SyncJSON.maps(p1?["strokes"]).first?["color"], .number(5))
    }

    // MARK: kv

    func testKvIsSentAndDeliveredToTheOtherDeviceOnly() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        let fromA = KvRecorder(), fromB = KvRecorder()
        await a.engine.onKv(prefix: "cardProgress:") { key, value, _ in await fromA.add(key, value) }
        await b.engine.onKv(prefix: "cardProgress:") { key, value, _ in await fromB.add(key, value) }

        let value: JSONValue = .object(["cards": .object(["d:1:1": .object(["t": .number(5)])])])
        await a.engine.putKv("cardProgress:d:dA", value)
        let row = await server.record("kv", HomeSyncRecordID.kv("cardProgress:d:dA"))
        XCTAssertEqual(row?["key"], .string("cardProgress:d:dA"))
        XCTAssertEqual(row?["data"], value)
        XCTAssertEqual(row?["deleted"], .bool(false))
        XCTAssertEqual(a.state.keys(withPrefix: "pendingKv:"), [])

        await a.engine.pullNow()
        await b.engine.pullNow()
        let aKeys = await fromA.keys
        let bReceived = await fromB.received
        XCTAssertEqual(aKeys, [], "自分が送ったものは受け取らない")
        XCTAssertEqual(bReceived.map { $0.key }, ["d:dA"])
        XCTAssertEqual(bReceived.first?.value, value)

        // 消す（nil）と、deleted の行になり、受け取る側には nil が届く。
        await a.engine.putKv("cardProgress:d:dA", nil)
        let deleted = await server.record("kv", HomeSyncRecordID.kv("cardProgress:d:dA"))
        XCTAssertEqual(deleted?["deleted"], .bool(true))
        await b.engine.pullNow()
        let last = await fromB.received.last
        XCTAssertEqual(last?.key, "d:dA")
        XCTAssertNil(last?.value)
    }

    func testKvArrivingBeforeTheHandlerIsKeptAndArraysBecomeItems() async {
        let server = FakeHomeServer()
        await server.putRaw("kv", HomeSyncRecordID.kv("testRanges"), [
            "key": .string("testRanges"), "data": .object(["deck": .object(["label": .string("小テスト")])]),
            "edited": .number(1), "deleted": .bool(false), "device": .string("server"),
        ])
        await server.putRaw("kv", HomeSyncRecordID.kv("secretary:list"), [
            "key": .string("secretary:list"), "data": .array([.number(1), .number(2)]),
            "edited": .number(1), "deleted": .bool(false), "device": .string("server"),
        ])
        let b = device("dB", server)
        await b.engine.pullNow()
        let recorder = KvRecorder()
        await b.engine.onKv(prefix: "testRanges") { key, value, _ in await recorder.add("testRanges" + key, value) }
        await b.engine.onKv(prefix: "secretary:") { key, value, _ in await recorder.add(key, value) }
        let received = await recorder.received
        XCTAssertEqual(received.map { $0.key }.sorted(), ["list", "testRanges"])
        let list = received.first { $0.key == "list" }?.value
        XCTAssertEqual(list, .object(["items": .array([.number(1), .number(2)])]))
    }

    func testKvIsKeptWhileOfflineAndSentLater() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        await server.setOffline(true)
        await a.engine.putKv("cardSession:all", .object(["left": .array([]), "at": .number(1)]))
        XCTAssertEqual(a.state.keys(withPrefix: "pendingKv:"), ["pendingKv:cardSession:all"])
        let hasPending = await a.engine.hasPendingKv { $0.hasPrefix("cardSession:") }
        XCTAssertTrue(hasPending)
        await server.setOffline(false)
        await a.engine.syncNow()
        XCTAssertEqual(a.state.keys(withPrefix: "pendingKv:"), [])
        let row = await server.record("kv", HomeSyncRecordID.kv("cardSession:all"))
        XCTAssertNotNil(row)
    }

    // MARK: ファイル

    func testEnsureBlobDownloadsOnceAndKeepsItLocally() async {
        let server = FakeHomeServer()
        await server.putFile("img1", Data([7, 7]))
        let b = device("dB", server)
        let data = await b.engine.ensureBlob("img1", retries: [0])
        XCTAssertEqual(data, Data([7, 7]))
        XCTAssertEqual(b.local.blob("img1"), Data([7, 7]))
        let onServer = await b.engine.isBlobOnServer("img1")
        XCTAssertTrue(onServer)
        let missing = await b.engine.ensureBlob("nothing", retries: [0])
        XCTAssertNil(missing)
        // ほかのフォルダを指す名前は取らない。
        let unsafe = await b.engine.ensureBlob("../x", retries: [0])
        XCTAssertNil(unsafe)
    }

    func testPrefetchFetchesImagesAndTextLayouts() async {
        let server = FakeHomeServer()
        await server.putFile("img2", Data([1]))
        await server.putFile("txl-img2", Data([2]))
        let b = device("dB", server)
        b.local.put("n", obj(#"{"id":"n","title":"t","updated":"2026-12-01T00:00:00.000Z","pages":[{"id":"p","img":"img2","tlk":"txl-img2"}]}"#))
        b.local.put("trash", obj(#"{"id":"trash","title":"t","trashed":"2026-12-01","pages":[{"id":"q","img":"img3"}]}"#))
        let keys = await b.engine.missingBlobKeys()
        XCTAssertEqual(keys, ["txl-img2", "img2"])
        let fetched = await b.engine.prefetchMissingBlobs { true }
        XCTAssertEqual(fetched, 2)
        XCTAssertEqual(b.local.blob("txl-img2"), Data([2]))
        let none = await b.engine.prefetchMissingBlobs { false }
        XCTAssertEqual(none, 0)
    }

    func testFirstBasisVersionsOnlyNewPartsOfAVersionedNote() {
        let state = MemoryHomeSyncState()
        let clock = HybridLogicalClock(device: "dX")
        var doc = obj(#"{"id":"n","title":"t","pages":[{"id":"p","strokes":[{"id":"old","v":"0000000000001-0000-a"},{"id":"new"}]}]}"#)
        doc = HomeSyncEngine.stamped("n", doc, state: state, clock: clock)
        let strokes = SyncJSON.maps(SyncJSON.maps(doc["pages"]).first?["strokes"])
        XCTAssertEqual(strokes.first?["v"], .string("0000000000001-0000-a"))
        XCTAssertNotNil(SyncJSON.string(strokes.last?["v"]))
        XCTAssertNotEqual(strokes.last?["v"], .string("0000000000001-0000-a"))
        XCTAssertEqual(state.basis("n"), doc)
    }

    // MARK: 単語帳

    @MainActor
    func testCardBridgeCollectsPendingKvAndAppliesReceivedOnes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cards-sync-\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: "cards-sync-\(UUID().uuidString)")!
        let library = CardLibrary(folder: folder, defaults: defaults)
        let bridge = CardSyncBridge(library: library)
        XCTAssertFalse(bridge.hasPending)
        library.store.setSession("all", .object(["left": .array([.string("d|1")]), "at": .number(10)]))
        XCTAssertTrue(bridge.hasPending)
        let pending = bridge.takePending()
        XCTAssertEqual(pending.map { $0.key }, ["cardSession:all"])
        XCTAssertFalse(bridge.hasPending)
        XCTAssertTrue(bridge.takePending().isEmpty)

        bridge.receive(prefix: "cardSession:", key: "other",
                       value: .object(["left": .array([.string("d|2")]), "at": .number(20)]))
        XCTAssertNotNil(library.store.session("other"))
        try? FileManager.default.removeItem(at: folder)
    }
}
