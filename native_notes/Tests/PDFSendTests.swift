import XCTest
@testable import PrintNoteNotes

/// ファイルを断る・つながらない家のサーバー（PDF を送る所だけ）。
private actor PickyHomeServer: HomeSyncAPI {
    var files: [String: Data] = [:]
    /// 送ろうとした順（キー）。
    var tried: [String] = []
    var rows: [String: JSONObject] = [:]
    var limit = 100
    var offline = false
    var delay: UInt64 = 0

    func set(offline: Bool) { self.offline = offline }
    func set(limit: Int) { self.limit = limit }
    func set(delay: UInt64) { self.delay = delay }
    func forget(_ key: String) { files[key] = nil }

    func get(_ collection: String, _ id: String) async throws -> JSONObject? { rows[collection + id] }
    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws { rows[collection + id] = data }
    func delete(_ collection: String, _ id: String) async throws { rows[collection + id] = nil }
    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] { [] }
    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] { [] }
    func listIds(_ collection: String) async throws -> Set<String> { [] }
    func uploadBlob(_ key: String, _ data: Data) async throws {
        if offline { throw HomeSyncError.unreachable("https://secret.example:1") }
        tried.append(key)
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        guard data.count <= limit else {
            throw HomeSyncError.server(status: 400, message: "ファイルの送信 に失敗しました(400): Failed to create record. "
                + "Failed to upload x.bin - the maximum allowed file size is 62914560 bytes.")
        }
        files[key] = data
    }
    func downloadBlob(_ key: String) async throws -> Data? { files[key] }
    func blobFilePaths(_ keys: [String]) async throws -> [String: String] {
        if offline { throw HomeSyncError.unreachable("https://secret.example:1") }
        return Dictionary(uniqueKeysWithValues: keys.filter { files[$0] != nil }.map { ($0, "/x") })
    }
    func downloadBlob(_ key: String, path: String) async throws -> Data? { files[key] }
    func deleteBlob(_ key: String) async throws { files[key] = nil }
}

/// 本の PDF を送る所（1冊が断られても、ほかの本は送る。断られた本を何度も送らない）。
@MainActor
final class PDFSendTests: XCTestCase {
    private var folder: URL!
    private var state = MemoryHomeSyncState()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-send-\(UUID().uuidString)")
        state = MemoryHomeSyncState()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("pdf"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func book(_ id: String, bytes: Int) throws {
        try Data("{\"id\":\"\(id)\"}".utf8).write(to: folder.appendingPathComponent("notes/\(id).json"))
        let pdf = folder.appendingPathComponent("pdf")
        try Data(repeating: 1, count: bytes).write(to: DocumentStore.pdfFile(in: pdf, noteID: id))
        try JSONEncoder().encode(["p-\(id)": 0]).write(to: DocumentStore.pageMapFile(in: pdf, noteID: id))
    }

    private func bridge(_ server: PickyHomeServer) async -> (PDFBackgroundSyncBridge, HomeSyncEngine) {
        let engine = HomeSyncEngine(api: server, local: MemoryHomeSyncLocalStub(), state: state,
                                    clock: HybridLogicalClock(device: "dA"), device: "dA")
        let bridge = PDFBackgroundSyncBridge(pdfDirectory: folder.appendingPathComponent("pdf"),
                                             notesDirectory: folder.appendingPathComponent("notes"), state: state)
        bridge.mayRetry = { false }
        await bridge.attach(to: engine)
        return (bridge, engine)
    }

    func testOneRefusedBookDoesNotHoldUpTheOthers() async throws {
        // 前は id の順で、いつも a から始めて、a が断られると b も c も送らなかった。
        try book("a", bytes: 500)
        try book("b", bytes: 80)
        try book("c", bytes: 20)
        let server = PickyHomeServer()
        let (bridge, engine) = await bridge(server)
        defer { withExtendedLifetime(engine) {} }
        await bridge.pushAll(force: true)
        let tried = await server.tried
        XCTAssertEqual(tried, ["pdf/c.pdf", "pdf/b.pdf", "pdf/a.pdf"], "小さい本から")
        let progress = await bridge.progress()
        XCTAssertEqual(progress.total, 3)
        XCTAssertEqual(progress.onServer, 2)
        XCTAssertTrue(progress.confirmed)
        XCTAssertEqual(progress.waiting, [.init(note: "a", bytes: 500, reason: "サーバーの上限（60MB）より大きい")])
    }

    func testRefusedBookIsNotSentAgainOnEverySaveOrLaunch() async throws {
        try book("a", bytes: 500)
        let server = PickyHomeServer()
        var now = Date()
        var (bridge, engine) = await bridge(server)
        bridge.now = { now }
        await bridge.pushAll(force: true)
        for _ in 0..<20 { await bridge.push(noteID: "a") }
        await bridge.pushAll()
        // 開き直しても覚えている。
        (bridge, engine) = await self.bridge(server)
        bridge.now = { now }
        await bridge.pushAll(force: true)
        await bridge.push(noteID: "a")
        var count = await server.tried.count
        XCTAssertEqual(count, 1)
        let waiting = await bridge.progress().waiting
        XCTAssertEqual(waiting.first?.reason, "サーバーの上限（60MB）より大きい")

        // 本人の「今すぐ同期」は、10分空いていれば送ってみる。名指しなら、すぐ送る。
        await bridge.pushAll(force: true, asked: true)
        count = await server.tried.count
        XCTAssertEqual(count, 1)
        now += 11 * 60
        await bridge.pushAll(force: true, asked: true)
        count = await server.tried.count
        XCTAssertEqual(count, 2)
        // サーバーの上限が上がったら届いて、理由も消える。
        await server.set(limit: 1000)
        await bridge.pushAll(force: true, first: "a")
        let progress = await bridge.progress()
        XCTAssertEqual(progress.onServer, 1)
        XCTAssertTrue(progress.waiting.isEmpty)
        XCTAssertNil(state.value("pdfRefused:a"))
        withExtendedLifetime(engine) {}
    }

    func testRefusedBookIsTriedAgainTheNextDay() async throws {
        try book("a", bytes: 500)
        let server = PickyHomeServer()
        var now = Date()
        let (bridge, engine) = await bridge(server)
        bridge.now = { now }
        await bridge.pushAll(force: true)
        now += PDFBackgroundSyncBridge.refusedWait + 1
        await bridge.pushAll(force: true)
        let count = await server.tried.count
        XCTAssertEqual(count, 2)
        withExtendedLifetime(engine) {}
    }

    func testOfflineStopsAtOnceAndNeverShowsAddresses() async throws {
        try book("a", bytes: 10)
        try book("b", bytes: 20)
        let server = PickyHomeServer()
        await server.set(offline: true)
        let (bridge, engine) = await bridge(server)
        await bridge.pushAll(force: true)
        let progress = await bridge.progress()
        XCTAssertFalse(progress.confirmed)
        XCTAssertEqual(progress.waiting.compactMap(\.reason), ["サーバーにつながらない・途中で切れた"], "2冊目は試さない")
        XCTAssertFalse(progress.waiting.contains { $0.reason?.contains("example") ?? false })
        await server.set(offline: false)
        await bridge.pushAll(force: true)
        let after = await bridge.progress()
        XCTAssertEqual(after.onServer, 2)
        withExtendedLifetime(engine) {}
    }

    func testABookMarkedAsSentButMissingIsSentAgain() async throws {
        try book("a", bytes: 10)
        let server = PickyHomeServer()
        let (bridge, engine) = await bridge(server)
        await bridge.pushAll(force: true)
        await server.forget("pdf/a.pdf")
        await bridge.pushAll(force: true)
        let there = await server.files["pdf/a.pdf"]
        XCTAssertNotNil(there)
        withExtendedLifetime(engine) {}
    }

    func testSavingWhileSendingDoesNotSendTwice() async throws {
        try book("a", bytes: 10)
        let server = PickyHomeServer()
        await server.set(delay: 200_000_000)
        let (bridge, engine) = await bridge(server)
        async let all: Void = bridge.pushAll(force: true)
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 20_000_000)
            Task { await bridge.push(noteID: "a") }
        }
        await all
        let count = await server.tried.count
        XCTAssertEqual(count, 1)
        withExtendedLifetime(engine) {}
    }

    func testReasonsAreShortAndSafe() {
        XCTAssertEqual(PDFSendFailure(HomeSyncError.server(status: 401, message: "x")).stopsAll, true)
        XCTAssertEqual(PDFSendFailure(HomeSyncError.server(status: 413, message: "x")).refused, true)
        XCTAssertEqual(PDFSendFailure(HomeSyncError.server(status: 502, message: "https://secret")).reason, "サーバーの中でエラー（502）")
        XCTAssertNil(PDFSendFailure.limitBytes(in: "Failed"))
        XCTAssertEqual(PDFSendFailure.megabytes(62_914_560), "60MB")
        XCTAssertEqual(PDFSendFailure.megabytes(3_500_000), "3.3MB")
    }
}

/// ノートを持たない手元（PDF の送信には使わない）。
private final class MemoryHomeSyncLocalStub: HomeSyncLocal, @unchecked Sendable {
    func documentIDs() -> [String] { [] }
    func document(_ id: String) -> JSONObject? { nil }
    func updateDocument(_ id: String, _ body: (JSONObject?) -> JSONObject?) -> JSONObject? { nil }
    func removeDocument(_ id: String) {}
    func blob(_ key: String) -> Data? { nil }
    func hasBlob(_ key: String) -> Bool { false }
    func writeBlob(_ key: String, _ data: Data) {}
}
