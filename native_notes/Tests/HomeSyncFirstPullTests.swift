import XCTest
@testable import PrintNoteNotes

/// 途中で切れる・遅いサーバー（中身は FakeHomeServer）。
actor FlakyHomeServer: HomeSyncAPI {
    let inner: FakeHomeServer
    /// 読み込みをあと何回までつなぐか（nil ならずっとつながる）。
    private var readsLeft: Int?
    private var dropError: Error = HomeSyncError.unreachable("テスト")
    /// このノートのページを取ろうとすると、いつも時間切れになる。
    private var slowNotes: Set<String> = []
    private(set) var log: [String] = []

    init(_ inner: FakeHomeServer) { self.inner = inner }

    func drop(afterReads count: Int?, error: Error = HomeSyncError.unreachable("テスト")) {
        readsLeft = count
        dropError = error
    }
    func setSlow(_ notes: Set<String>) { slowNotes = notes }
    func clearLog() { log = [] }

    private func read(_ what: String) throws {
        log.append(what)
        guard let left = readsLeft else { return }
        if left <= 0 { throw dropError }
        readsLeft = left - 1
    }

    func get(_ collection: String, _ id: String) async throws -> JSONObject? {
        try read("get:\(collection)")
        let record = try await inner.get(collection, id)
        if collection == "pages", let note = SyncJSON.string(record?["note_id"]), slowNotes.contains(note) {
            throw HomeSyncError.timeout
        }
        return record
    }
    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws {
        try read("upsert:\(collection)")
        try await inner.upsert(collection, id, data)
    }
    func delete(_ collection: String, _ id: String) async throws { try await inner.delete(collection, id) }
    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] {
        try read("since:\(collection)")
        return try await inner.listSince(collection, since: since, sinceId: sinceId, perPage: perPage)
    }
    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] {
        try read("list:\(collection)")
        if slowNotes.contains(where: { filter.contains("\"\($0)\"") }) { throw HomeSyncError.timeout }
        return try await inner.list(collection, filter: filter, sort: sort, limit: limit)
    }
    func listIds(_ collection: String) async throws -> Set<String> { try await inner.listIds(collection) }
    func uploadBlob(_ key: String, _ data: Data) async throws { try await inner.uploadBlob(key, data) }
    func downloadBlob(_ key: String) async throws -> Data? { try await inner.downloadBlob(key) }
    func blobFilePaths(_ keys: [String]) async throws -> [String: String] { try await inner.blobFilePaths(keys) }
    func deleteBlob(_ key: String) async throws { try await inner.deleteBlob(key) }
}

/// 入れ直したばかりの端末の、最初の受信（ノートが全部届くか・途中で切れても続くか）。
final class HomeSyncFirstPullTests: XCTestCase {
    private final class Arrivals: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ id: String) { lock.withLock { if !list.contains(id) { list.append(id) } } }
        var ids: [String] { lock.withLock { list } }
    }

    private struct Phone {
        let engine: HomeSyncEngine
        let local: MemoryHomeSyncLocal
        let state: MemoryHomeSyncState
    }

    /// 進められる時計。
    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_797_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    private func phone(_ api: HomeSyncAPI, local: MemoryHomeSyncLocal = MemoryHomeSyncLocal(),
                       state: MemoryHomeSyncState = MemoryHomeSyncState(), clock: TestClock = TestClock()) -> Phone {
        Phone(engine: HomeSyncEngine(api: api, local: local, state: state,
                                     clock: HybridLogicalClock(device: "dPhone"), device: "dPhone", automatic: false,
                                     now: { clock.now }),
              local: local, state: state)
    }

    /// iPad から (id, ページ数) のノートを順に送ってある家のサーバー。
    private func server(_ notes: [(String, Int)]) async -> FakeHomeServer {
        let server = FakeHomeServer()
        let local = MemoryHomeSyncLocal()
        let pad = HomeSyncEngine(api: server, local: local, state: MemoryHomeSyncState(),
                                 clock: HybridLogicalClock(device: "dPad"), device: "dPad", automatic: false)
        for (id, count) in notes {
            let pages: [JSONObject] = (0..<count).map { i in
                ["id": .string("\(id)-p\(i)"), "w": .number(1000), "h": .number(1400),
                 "strokes": .array([.object(["id": .string("\(id)-s\(i)"), "pts": .array([.number(0), .number(Double(i))])])])]
            }
            local.put(id, ["id": .string(id), "title": .string(id), "sync": .bool(true),
                           "created": .string("2026-12-01T00:00:00.000Z"), "updated": .string("2026-12-01T00:00:00.000Z"),
                           "pages": SyncJSON.list(pages)])
            await pad.schedulePush(id)
            await pad.flushPushes()
        }
        return server
    }

    private func pageCount(_ phone: Phone, _ id: String) -> Int {
        SyncJSON.maps(phone.local.document(id)?["pages"]).count
    }

    func testSmallNotesAppearBeforeBigTextbooks() async {
        let flaky = FlakyHomeServer(await server([("big", 60), ("mid", 12), ("s1", 2), ("s2", 1)]))
        let p = phone(flaky)
        let arrivals = Arrivals()
        await p.engine.setHandlers(status: nil, remoteChange: { arrivals.add($0) })
        await p.engine.pullNow()
        XCTAssertEqual(arrivals.ids, ["s2", "s1", "mid", "big"])
        XCTAssertEqual(pageCount(p, "big"), 60)
    }

    func testLosingTheConnectionMidwayContinuesOnTheNextPull() async {
        let names = (0..<12).map { ("n\($0)", 5) }
        let flaky = FlakyHomeServer(await server(names))
        let p = phone(flaky)
        await flaky.drop(afterReads: 5)
        await p.engine.pullNow()
        XCTAssertLessThan(p.local.documentIDs().count, 12)
        let error = await p.engine.lastError
        XCTAssertNotNil(error)

        await flaky.drop(afterReads: nil)
        await p.engine.pullNow()
        XCTAssertEqual(p.local.documentIDs().count, 12, "つながったら、5分待たずに残りを受け取る")
        for (id, count) in names { XCTAssertEqual(pageCount(p, id), count) }
        let after = await p.engine.lastError
        XCTAssertNil(after)
    }

    func testStayingOfflineStopsAskingForEveryNote() async {
        let flaky = FlakyHomeServer(await server((0..<12).map { ("n\($0)", 5) }))
        let p = phone(flaky)
        await flaky.drop(afterReads: 1, error: HomeSyncError.timeout)
        await p.engine.pullNow()
        let asked = await flaky.log.count
        XCTAssertLessThan(asked, 12, "時間切れを全部のノートでくり返さない")
        await flaky.clearLog()
        await p.engine.pullNow()
        let again = await flaky.log.count
        XCTAssertLessThan(again, 6)
    }

    func testStoppingTheEngineMidwayLosesNothing() async {
        let flaky = FlakyHomeServer(await server((0..<12).map { ("n\($0)", 5) }))
        let first = phone(flaky)
        await flaky.drop(afterReads: 4, error: CancellationError())
        await first.engine.pullNow()
        await flaky.drop(afterReads: nil)
        // 設定を保存し直した・アプリを開き直した（覚え書きとノートはそのまま）。
        let second = phone(flaky, local: first.local, state: first.state)
        await second.engine.pullNow()
        XCTAssertEqual(second.local.documentIDs().count, 12)
    }

    func testOneNoteThatKeepsTimingOutDoesNotHoldBackTheRest() async {
        let inner = await server([("slow", 30), ("a", 3), ("b", 4)])
        try? await inner.upsert("kv", HomeSyncRecordID.kv("agenda:1"),
                                ["key": .string("agenda:1"), "data": .object(["x": .number(1)]), "deleted": .bool(false),
                                 "device": .string("server")])
        let flaky = FlakyHomeServer(inner)
        await flaky.setSlow(["slow"])
        let clock = TestClock()
        let p = phone(flaky, clock: clock)
        let kv = KvRecorder()
        await p.engine.onKv(prefix: "agenda:") { key, value, _ in await kv.add(key, value) }
        await p.engine.pullNow()
        XCTAssertEqual(p.local.documentIDs(), ["a", "b"])
        let keys = await kv.keys
        XCTAssertEqual(keys, ["1"])

        let waiting = await p.engine.snapshot.waitingNoteCount
        XCTAssertEqual(waiting, 1, "設定の画面に、まだのノートの数が出る")

        // 次に取り直す受信でも、予定などの小さなデータは、遅いノートの取り直しより先に聞く。
        clock.advance(6 * 60)
        await flaky.clearLog()
        await p.engine.pullNow()
        let log = await flaky.log
        let kvAt = log.firstIndex(of: "since:kv"), retryAt = log.firstIndex(where: { $0.hasPrefix("list:pages") || $0 == "get:pages" })
        XCTAssertNotNil(kvAt)
        XCTAssertNotNil(retryAt)
        if let kvAt, let retryAt { XCTAssertLessThan(kvAt, retryAt) }

        await flaky.setSlow([])
        clock.advance(6 * 60)
        await p.engine.pullNow()
        XCTAssertEqual(pageCount(p, "slow"), 30)
        let left = await p.engine.snapshot.waitingNoteCount
        XCTAssertEqual(left, 0)
    }

    func testReceivedPagesAreNotMergedASecondTime() async {
        let inner = await server([("big", 90), ("a", 3)])
        let p = phone(FlakyHomeServer(inner))
        await p.engine.pullNow()
        let writes = await inner.writes
        // 版を付け直した（混ぜ直した）なら基準が書き直される。印を付けておいて、残っているかで見る。
        let mark: JSONObject = ["mark": .bool(true)]
        p.state.setBasis("big", mark)
        p.state.set("cursor:pages", nil)
        p.state.set("cursorId:pages", nil)
        await p.engine.pullNow()
        XCTAssertEqual(p.state.basis("big"), mark)
        XCTAssertEqual(pageCount(p, "big"), 90)
        let after = await inner.writes
        XCTAssertEqual(writes, after, "受け取っただけの端末は書き戻さない")
    }

    func testLaterEditsAndDeletesFromTheIPadStillArrive() async {
        let inner = FakeHomeServer()
        let padLocal = MemoryHomeSyncLocal()
        let pad = HomeSyncEngine(api: inner, local: padLocal, state: MemoryHomeSyncState(),
                                 clock: HybridLogicalClock(device: "dPad"), device: "dPad", automatic: false)
        func page(_ id: String, _ strokes: [String]) -> JSONValue {
            .object(["id": .string(id), "strokes": .array(strokes.map { .object(["id": .string($0), "pts": .array([])]) })])
        }
        func save(_ pages: [JSONValue], title: String = "化学") async {
            padLocal.updateDocument("n") { doc in
                var next = doc ?? ["id": .string("n"), "sync": .bool(true), "created": .string("2026-12-01T00:00:00.000Z")]
                next["title"] = .string(title)
                next["updated"] = .string("2026-12-01T00:00:00.000Z")
                next["pages"] = .array(pages)
                return next
            }
            await pad.schedulePush("n")
            await pad.flushPushes()
        }
        await save([page("p1", ["s1"]), page("p2", ["s2"]), page("p3", ["s3"])])
        let p = phone(FlakyHomeServer(inner))
        await p.engine.initialSync()

        await save([page("p1", ["s1", "new"]), page("p2", ["s2"]), page("p4", ["s4"])], title: "化学2")
        await p.engine.pullNow()
        let doc = p.local.document("n")
        XCTAssertEqual(SyncJSON.string(doc?["title"]), "化学2")
        let pages = SyncJSON.maps(doc?["pages"])
        XCTAssertEqual(Set(pages.compactMap { SyncJSON.string($0["id"]) }), ["p1", "p2", "p4"])
        let first = pages.first { SyncJSON.string($0["id"]) == "p1" }
        XCTAssertEqual(SyncJSON.maps(first?["strokes"]).compactMap { SyncJSON.string($0["id"]) }.sorted(), ["new", "s1"])

        // iPhone で書いた分も、iPad に届く。
        p.local.updateDocument("n") { doc in
            var next = doc
            next?["title"] = .string("化学3")
            return next
        }
        await p.engine.schedulePush("n")
        await p.engine.flushPushes()
        await pad.pullNow()
        XCTAssertEqual(SyncJSON.string(padLocal.document("n")?["title"]), "化学3")
    }

    func testMoreThanOneBatchOfNotesAllArrive() async {
        let names = (0..<130).map { ("n\($0)", $0 % 4 + 1) }
        let flaky = FlakyHomeServer(await server(names))
        let p = phone(flaky)
        // 何度切れても、開くたびに続きから受け取る。
        for reads in [30, 60, 45, 80] {
            await flaky.drop(afterReads: reads)
            await p.engine.pullNow()
        }
        await flaky.drop(afterReads: nil)
        await p.engine.pullNow()
        XCTAssertEqual(p.local.documentIDs().count, 130)
        for (id, count) in names { XCTAssertEqual(pageCount(p, id), count, id) }
    }
}
