import XCTest
@testable import PrintNoteNotes

/// 画像の取り方を見るサーバー（途中で切れる・いくつ同時に頼まれたか・頼まれた順）。
actor BlobHomeServer: HomeSyncAPI {
    let inner = FakeHomeServer()
    private(set) var log: [String] = []
    private(set) var pathRequests = 0
    private(set) var peak = 0
    private var running = 0
    private var dropAfter: Int?
    private var delay: UInt64 = 0
    private var onFetch: (@Sendable (Int) async -> Void)?

    func setDrop(after count: Int?) { dropAfter = count }
    func setDelay(_ nanoseconds: UInt64) { delay = nanoseconds }
    func setOnFetch(_ body: @escaping @Sendable (Int) async -> Void) { onFetch = body }
    func clearLog() { log = [] }

    func downloadBlob(_ key: String, path: String) async throws -> Data? {
        if let left = dropAfter {
            if left <= 0 { throw HomeSyncError.unreachable("テスト") }
            dropAfter = left - 1
        }
        log.append(key)
        await onFetch?(log.count)
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        return try await inner.downloadBlob(key)
    }

    func blobFilePaths(_ keys: [String]) async throws -> [String: String] {
        pathRequests += 1
        return try await inner.blobFilePaths(keys)
    }

    func get(_ collection: String, _ id: String) async throws -> JSONObject? { try await inner.get(collection, id) }
    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws { try await inner.upsert(collection, id, data) }
    func delete(_ collection: String, _ id: String) async throws { try await inner.delete(collection, id) }
    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] {
        try await inner.listSince(collection, since: since, sinceId: sinceId, perPage: perPage)
    }
    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] {
        try await inner.list(collection, filter: filter, sort: sort, limit: limit)
    }
    func listIds(_ collection: String) async throws -> Set<String> { try await inner.listIds(collection) }
    func uploadBlob(_ key: String, _ data: Data) async throws { try await inner.uploadBlob(key, data) }
    func downloadBlob(_ key: String) async throws -> Data? { try await inner.downloadBlob(key) }
    func deleteBlob(_ key: String) async throws { try await inner.deleteBlob(key) }
}

/// テキストのページの画像を、開く前に端末へ入れておく（12/26「テキストのロードが遅い・オフラインでも使えるように」）。
final class OfflinePagesTests: XCTestCase {
    private struct Phone {
        let engine: HomeSyncEngine
        let local: MemoryHomeSyncLocal
    }

    private func phone(_ server: BlobHomeServer) -> Phone {
        let local = MemoryHomeSyncLocal()
        return Phone(engine: HomeSyncEngine(api: server, local: local, state: MemoryHomeSyncState(),
                                            clock: HybridLogicalClock(device: "dPhone"), device: "dPhone", automatic: false),
                     local: local)
    }

    /// 画像 `<id>-<番号>` のページが並ぶノートを、端末（中身だけ）とサーバー（画像だけ）に置く。
    private func put(_ id: String, title: String, updated: String, pages: Int, in phone: Phone, _ server: BlobHomeServer) async {
        let keys = (0..<pages).map { String(format: "\(id)-%03d", $0) }
        phone.local.put(id, ["id": .string(id), "title": .string(title), "updated": .string(updated),
                             "pages": .array(keys.map { .object(["id": .string("p-\($0)"), "img": .string($0)]) })])
        for key in keys { await server.inner.putFile(key, Data([1])) }
    }

    func testTextsComeBeforeNewerNotes() async {
        let server = BlobHomeServer()
        let p = phone(server)
        await put("new", title: "数列", updated: "2026-12-24T00:00:00.000Z", pages: 2, in: p, server)
        await put("text", title: "ベーシックレベル漢文-テキスト", updated: "2026-11-16T00:00:00.000Z", pages: 2, in: p, server)
        let keys = await p.engine.missingBlobKeys()
        XCTAssertEqual(keys, ["text-000", "text-001", "new-000", "new-001"])
    }

    func testOpenedNoteComesFirst() async {
        let server = BlobHomeServer()
        let p = phone(server)
        await put("a-text", title: "化学-テキスト", updated: "2026-12-01T00:00:00.000Z", pages: 1, in: p, server)
        await put("open", title: "漢字", updated: "2026-10-01T00:00:00.000Z", pages: 1, in: p, server)
        await p.engine.prioritizeBlobs(of: "open")
        let keys = await p.engine.missingBlobKeys()
        XCTAssertEqual(keys, ["open-000", "a-text-000"])
    }

    func testFetchesManyAtOnceWithFewLookups() async {
        let server = BlobHomeServer()
        await server.setDelay(3_000_000)
        let p = phone(server)
        await put("text", title: "テキスト", updated: "2026-11-16T00:00:00.000Z", pages: 100, in: p, server)
        let fetched = await p.engine.prefetchMissingBlobs { true }
        XCTAssertEqual(fetched, 100)
        let lookups = await server.pathRequests
        XCTAssertEqual(lookups, 3, "取り出し口は40枚ずつまとめて聞く")
        let peak = await server.peak
        XCTAssertGreaterThan(peak, 1)
        XCTAssertLessThanOrEqual(peak, HomeSyncEngine.prefetchLanes)
        let coverage = await p.engine.blobCoverage()
        XCTAssertEqual(coverage, HomeSyncBlobCoverage(stored: 100, total: 100))
    }

    func testStopsWhenDisconnectedAndContinuesLater() async {
        let server = BlobHomeServer()
        let p = phone(server)
        await put("text", title: "テキスト", updated: "2026-11-16T00:00:00.000Z", pages: 60, in: p, server)
        await server.setDrop(after: 10)
        let first = await p.engine.prefetchMissingBlobs { true }
        XCTAssertEqual(first, 10)
        await server.setDrop(after: nil)
        let second = await p.engine.prefetchMissingBlobs { true }
        // 切れた時に頼んでいた数枚だけは、少し後に回る。残りはすぐ続きから取る。
        XCTAssertGreaterThanOrEqual(second, 50 - HomeSyncEngine.prefetchLanes)
        let missing = await p.engine.blobCoverage()
        XCTAssertLessThanOrEqual(missing.total - missing.stored, HomeSyncEngine.prefetchLanes)
    }

    func testNoteOpenedOnTheWayJumpsAhead() async {
        let server = BlobHomeServer()
        let p = phone(server)
        await put("text", title: "テキスト", updated: "2026-11-16T00:00:00.000Z", pages: 200, in: p, server)
        await put("open", title: "漢字", updated: "2026-10-01T00:00:00.000Z", pages: 5, in: p, server)
        let engine = p.engine
        await server.setOnFetch { count in if count == 3 { await engine.prioritizeBlobs(of: "open") } }
        let fetched = await engine.prefetchMissingBlobs { true }
        XCTAssertEqual(fetched, 205)
        let log = await server.log
        XCTAssertTrue(log.prefix(HomeSyncEngine.prefetchChunk + 5).contains("open-000"), "次のまとまりから、開いたノートを先にする")
        XCTAssertEqual(Set(log).count, log.count, "同じ画像を2回取らない")
    }

    func testStopsWhenNoLongerAllowed() async {
        let server = BlobHomeServer()
        let p = phone(server)
        await put("text", title: "テキスト", updated: "2026-11-16T00:00:00.000Z", pages: 100, in: p, server)
        // Wi-Fi から外れた後（6枚目から先）は、取らない。
        let fetched = await p.engine.prefetchMissingBlobs { await server.log.count < 6 }
        XCTAssertGreaterThanOrEqual(fetched, 6)
        XCTAssertLessThanOrEqual(fetched, 6 + HomeSyncEngine.prefetchLanes)
    }

    func testOpenedPageWorksWithoutTheServerOnceStored() async {
        let server = BlobHomeServer()
        let p = phone(server)
        await put("text", title: "テキスト", updated: "2026-11-16T00:00:00.000Z", pages: 3, in: p, server)
        await p.engine.prefetchMissingBlobs { true }
        await server.inner.setOffline(true)
        let data = await p.engine.ensureBlob("text-002", retries: [0])
        XCTAssertEqual(data, Data([1]))
    }
}
