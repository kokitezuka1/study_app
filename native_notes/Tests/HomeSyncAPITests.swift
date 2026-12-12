import XCTest
@testable import PrintNoteNotes

/// 送った要求を覚え、決めた答えを返す偽の HTTP（通信しない）。
final class FakeHomeTransport: HomeHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [HomeHTTPRequest] = []
    private let answer: @Sendable (HomeHTTPRequest) -> HomeHTTPResponse

    init(answer: @escaping @Sendable (HomeHTTPRequest) -> HomeHTTPResponse) {
        self.answer = answer
    }

    var requests: [HomeHTTPRequest] { lock.withLock { sent } }

    func send(_ request: HomeHTTPRequest) async throws -> HomeHTTPResponse {
        lock.withLock { sent.append(request) }
        return answer(request)
    }

    static func response(_ status: Int, _ json: String = "{}") -> HomeHTTPResponse {
        HomeHTTPResponse(status: status, body: Data(json.utf8))
    }
}

/// サーバーとのやりとり（今のアプリの home_sync_api.dart と同じ形か）を確かめる。
final class HomeSyncAPITests: XCTestCase {
    func testRecordIDsMatchTheFlutterApp() {
        // sha1("n:note-1") などの16進の先頭15文字。
        XCTAssertEqual(HomeSyncRecordID.note("note-1"), "8ce524674dbb083")
        XCTAssertEqual(HomeSyncRecordID.page("page-1"), "e81699497d16a61")
        XCTAssertEqual(HomeSyncRecordID.kv("testRanges"), "3730fce6686da5d")
        XCTAssertEqual(HomeSyncRecordID.blob("img.jpg"), "7ba9f9e044c8962")
    }

    func testGetSendsTheKeyHeaderAndTreats404AsMissing() async throws {
        let transport = FakeHomeTransport { request in
            request.path.hasSuffix("/there") ? FakeHomeTransport.response(200, #"{"id":"there","x":1}"#)
                : FakeHomeTransport.response(404)
        }
        let client = HomeSyncClient(transport: transport, key: "test-key")
        let found = try await client.get("notes", "there")
        XCTAssertEqual(found?["x"], .number(1))
        let missing = try await client.get("notes", "gone")
        XCTAssertNil(missing)
        let first = transport.requests.first
        XCTAssertEqual(first?.method, "GET")
        XCTAssertEqual(first?.path, "/api/collections/notes/records/there")
        XCTAssertEqual(first?.headers[HomeSyncClient.keyHeader], "test-key")
        XCTAssertEqual(HomeSyncClient.keyHeader, "X-Printnote-Key")
    }

    func testUpsertCreatesTheRowWhenPatchFindsNothing() async throws {
        let transport = FakeHomeTransport { request in
            request.method == "PATCH" ? FakeHomeTransport.response(404) : FakeHomeTransport.response(200)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.upsert("kv", "abc", ["key": .string("decks")])
        let requests = transport.requests
        XCTAssertEqual(requests.map { $0.method }, ["PATCH", "POST"])
        XCTAssertEqual(requests[0].path, "/api/collections/kv/records/abc")
        XCTAssertEqual(requests[1].path, "/api/collections/kv/records")
        XCTAssertEqual(requests[1].contentType, "application/json")
        let body = SyncJSON.decodeObject(requests[1].body ?? Data())
        XCTAssertEqual(body?["id"], .string("abc"))
        XCTAssertEqual(body?["key"], .string("decks"))
        XCTAssertNil(SyncJSON.decodeObject(requests[0].body ?? Data())?["id"], "更新では id を送らない")
    }

    func testUpsertStopsAtOnePatchWhenTheRowExists() async throws {
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(200) }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.upsert("notes", "n", ["deleted": .bool(false)])
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testServerErrorsCarryStatusAndMessage() async {
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(400, #"{"message":"bad"}"#) }
        let client = HomeSyncClient(transport: transport, key: "k")
        do {
            try await client.upsert("notes", "n", [:])
            XCTFail("失敗するはず")
        } catch let error as HomeSyncError {
            XCTAssertEqual(error.statusCode, 400)
            XCTAssertTrue(error.isServerAnswer)
            XCTAssertTrue(error.localizedDescription.contains("bad"))
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertFalse(HomeSyncError.unreachable("x").isServerAnswer)
    }

    func testListSinceBuildsTheSameFilterAsTheFlutterApp() async throws {
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(200, #"{"items":[{"id":"a"},{"id":"b"}]}"#) }
        let client = HomeSyncClient(transport: transport, key: "k")
        let rows = try await client.listSince("pages", since: "2026-12-01 00:00:00.000Z", sinceId: "x1", perPage: 20)
        XCTAssertEqual(rows.compactMap { SyncJSON.string($0["id"]) }, ["a", "b"])
        let path = transport.requests.first?.path ?? ""
        XCTAssertTrue(path.hasPrefix("/api/collections/pages/records?page=1&perPage=20&sort=updated,id&skipTotal=1&filter="))
        let encoded = String(path.split(separator: "=", maxSplits: 5).last ?? "")
        XCTAssertEqual(encoded.removingPercentEncoding,
                       #"(updated > "2026-12-01 00:00:00.000Z" || (updated = "2026-12-01 00:00:00.000Z" && id > "x1"))"#)
        XCTAssertFalse(encoded.contains(" "))

        XCTAssertEqual(HomeSyncClient.sinceFilter(since: "", sinceId: ""), "")
        XCTAssertEqual(HomeSyncClient.sinceFilter(since: "t", sinceId: ""), #"updated > "t""#)
        XCTAssertEqual(HomeSyncClient.encodeQuery("a b&c=\"d\""), "a%20b%26c%3D%22d%22")
    }

    func testFirstListHasNoFilter() async throws {
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(200, #"{"items":[]}"#) }
        let client = HomeSyncClient(transport: transport, key: "k")
        let rows = try await client.listSince("kv", since: "", sinceId: "", perPage: 100)
        XCTAssertTrue(rows.isEmpty)
        XCTAssertFalse(transport.requests.first?.path.contains("filter=") ?? true)
    }

    func testBlobUploadSendsMultipartWithIdKeyAndFile() async throws {
        let transport = FakeHomeTransport { request in
            request.method == "GET" ? FakeHomeTransport.response(404) : FakeHomeTransport.response(200)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.uploadBlob("img.jpg", Data([0xFF, 0xD8]))
        let post = transport.requests.first { $0.method == "POST" }
        XCTAssertEqual(post?.path, "/api/collections/blobs/records")
        XCTAssertTrue(post?.contentType?.hasPrefix("multipart/form-data; boundary=") ?? false)
        let text = String(decoding: post?.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"id\"\r\n\r\n7ba9f9e044c8962\r\n"))
        XCTAssertTrue(text.contains("name=\"key\"\r\n\r\nimg.jpg\r\n"))
        XCTAssertTrue(text.contains("name=\"file\"; filename=\"7ba9f9e044c8962.bin\""))
    }

    func testBlobUploadSkipsFilesAlreadyOnTheServer() async throws {
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(200, #"{"id":"7ba9f9e044c8962"}"#) }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.uploadBlob("img.jpg", Data([1]))
        XCTAssertEqual(transport.requests.map { $0.method }, ["GET"])
    }

    func testBlobDownloadReadsTheFileNameFromTheRow() async throws {
        let transport = FakeHomeTransport { request in
            if request.path == "/api/collections/blobs/records/7ba9f9e044c8962" {
                return FakeHomeTransport.response(200, #"{"id":"7ba9f9e044c8962","file":"f_abc.bin"}"#)
            }
            if request.path == "/api/files/blobs/7ba9f9e044c8962/f_abc.bin" {
                return HomeHTTPResponse(status: 200, body: Data([5, 6]))
            }
            return FakeHomeTransport.response(404)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        let data = try await client.downloadBlob("img.jpg")
        XCTAssertEqual(data, Data([5, 6]))
        let none = try await client.downloadBlob("other")
        XCTAssertNil(none)
    }

    func testBlobFilePathsMapsKeysToFiles() async throws {
        let transport = FakeHomeTransport { _ in
            FakeHomeTransport.response(200, #"{"items":[{"id":"7ba9f9e044c8962","file":"f.bin"}]}"#)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        let paths = try await client.blobFilePaths(["img.jpg", "missing"])
        XCTAssertEqual(paths, ["img.jpg": "/api/files/blobs/7ba9f9e044c8962/f.bin"])
    }

    func testDeleteIgnoresRowsThatAreAlreadyGone() async throws {
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(404) }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.delete("pages", "p")
        XCTAssertEqual(transport.requests.first?.method, "DELETE")
    }

    func testListIdsReadsEveryPage() async throws {
        let rows: [String] = (0..<500).map { "{\"id\":\"a\($0)\"}" }
        let full = "{\"items\":[" + rows.joined(separator: ",") + "]}"
        let transport = FakeHomeTransport { request in
            if request.path.contains("page=1&") { return FakeHomeTransport.response(200, full) }
            return FakeHomeTransport.response(200, #"{"items":[{"id":"last"}]}"#)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        let ids = try await client.listIds("blobs")
        XCTAssertEqual(ids.count, 501)
        XCTAssertTrue(ids.contains("last"))
        XCTAssertEqual(transport.requests.count, 2)
    }

    // MARK: 設定まわり

    func testAddressesAreCleaned() {
        XCTAssertEqual(URLSessionHomeTransport.cleanAddresses([" https://a.example/ ", "", "https://a.example", "http://b.example//"]),
                       ["https://a.example", "http://b.example"])
        XCTAssertTrue(URLSessionHomeTransport.certificates(fromPEM: "junk").isEmpty)
        XCTAssertTrue(HomeSyncConfig.isValidAddress(""))
        XCTAssertTrue(HomeSyncConfig.isValidAddress("https://server.example:8443"))
        XCTAssertTrue(HomeSyncConfig.isValidAddress("http://192.0.2.1:8090"))
        XCTAssertFalse(HomeSyncConfig.isValidAddress("server.example"))
        XCTAssertFalse(HomeSyncConfig.isValidAddress("ftp://server.example"))
    }

    func testNothingIsBuiltIn() {
        let config = HomeSyncConfig()
        XCTAssertTrue(config.addresses.isEmpty)
        XCTAssertTrue(config.rootCertificatePEM.isEmpty)
        XCTAssertFalse(config.hasAddress)
    }

    func testPrefetchModes() {
        XCTAssertFalse(HomeSyncPrefetchMode.off.allows(onWiFi: true, charging: true))
        XCTAssertTrue(HomeSyncPrefetchMode.always.allows(onWiFi: false, charging: false))
        XCTAssertTrue(HomeSyncPrefetchMode.wifi.allows(onWiFi: true, charging: false))
        XCTAssertFalse(HomeSyncPrefetchMode.wifi.allows(onWiFi: false, charging: true))
        XCTAssertFalse(HomeSyncPrefetchMode.wifiCharging.allows(onWiFi: true, charging: false))
        XCTAssertTrue(HomeSyncPrefetchMode.wifiCharging.allows(onWiFi: true, charging: true))
    }

    @MainActor
    func testConnectionTestMessages() {
        XCTAssertTrue(HomeSyncController.describe(FakeHomeTransport.response(200)).ok)
        XCTAssertFalse(HomeSyncController.describe(FakeHomeTransport.response(401)).ok)
        XCTAssertTrue(HomeSyncController.describe(FakeHomeTransport.response(403)).message.contains("合言葉"))
        XCTAssertFalse(HomeSyncController.describe(FakeHomeTransport.response(404)).ok)
        XCTAssertTrue(HomeSyncController.describe(FakeHomeTransport.response(500)).message.contains("500"))
    }
}
