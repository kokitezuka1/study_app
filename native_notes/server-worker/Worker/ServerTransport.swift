import CoreShims
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 同じ機械の PocketBase への HTTP（合言葉のヘッダーは HomeSyncClient が付ける）。
final class LocalHTTPTransport: HomeHTTPTransport, @unchecked Sendable {
    let base: URL
    private let session: URLSession

    init(base: URL) {
        self.base = base
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config)
    }

    func send(_ request: HomeHTTPRequest) async throws -> HomeHTTPResponse {
        guard let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + request.path) else {
            throw HomeSyncError.notConfigured
        }
        var r = URLRequest(url: url, timeoutInterval: request.timeout)
        r.httpMethod = request.method
        for (name, value) in request.headers { r.setValue(value, forHTTPHeaderField: name) }
        if let type = request.contentType { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        r.httpBody = request.body
        do {
            let (data, response) = try await session.data(for: r)
            return HomeHTTPResponse(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch let error as URLError where error.code == .timedOut {
            throw HomeSyncError.timeout
        } catch {
            throw HomeSyncError.unreachable("\(error)")
        }
    }
}

/// 同期の道具のうち、ノートとページだけを受信する形。
/// kv（単語帳・予定・秘書の命令など）は、このサーバーの係は受け取らない（ノートの編集に要らず、量も多い）。
struct NotesOnlyAPI: HomeSyncAPI {
    let base: any HomeSyncAPI

    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] {
        collection == "kv" ? [] : try await base.listSince(collection, since: since, sinceId: sinceId, perPage: perPage)
    }

    func get(_ collection: String, _ id: String) async throws -> JSONObject? { try await base.get(collection, id) }
    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws { try await base.upsert(collection, id, data) }
    /// 行・ファイルを消すことは、このサーバーの係はしない（ページの絵の片付けだけは ServerPageImages が直接する）。
    func delete(_ collection: String, _ id: String) async throws { throw HomeSyncError.server(status: 400, message: "サーバーの係は消しません") }
    func deleteBlob(_ key: String) async throws { throw HomeSyncError.server(status: 400, message: "サーバーの係は消しません") }
    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] {
        try await base.list(collection, filter: filter, sort: sort, limit: limit)
    }
    func listIds(_ collection: String) async throws -> Set<String> { try await base.listIds(collection) }
    func uploadBlob(_ key: String, _ data: Data) async throws { try await base.uploadBlob(key, data) }
    func downloadBlob(_ key: String) async throws -> Data? { try await base.downloadBlob(key) }
    func blobFilePaths(_ keys: [String]) async throws -> [String: String] { try await base.blobFilePaths(keys) }
}

/// 秘書の命令の結果・控えを、アプリと同じ kv の行に書く口。
final class ServerKVTransport: SecretaryTransport, @unchecked Sendable {
    /// kv の書き手。アプリは "server" の行を「ほかの端末の動き」に数えない（HomeSyncEngine.serverDevices）。
    static let writer = "server"
    let device: String
    private let api: any HomeSyncAPI
    private let now: @Sendable () -> Date

    init(api: any HomeSyncAPI, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.now = now
        device = Self.writer
    }

    func readKv(_ key: String) async throws -> SecretaryJSON? {
        guard let row = try await api.get("kv", HomeSyncRecordID.kv(key)), row["deleted"] != .bool(true) else { return nil }
        return row["data"].map { SecretaryJSONBridge.secretary($0) }
    }

    func writeKv(_ key: String, _ value: SecretaryJSON?) async throws {
        try await api.upsert("kv", HomeSyncRecordID.kv(key), [
            "key": .string(key), "data": value.map { SecretaryJSONBridge.value($0) } ?? .object([:]),
            "edited": .number((now().timeIntervalSince1970 * 1000).rounded()), "deleted": .bool(value == nil), "device": .string(device),
        ])
    }

    func listKv(prefix: String, limit: Int) async throws -> [SecretaryKVRow] {
        let safe = prefix.replacingOccurrences(of: "\"", with: "")
        // 範囲で絞る（kv の全部の行を読ませない）。
        guard let last = safe.unicodeScalars.last, let after = Unicode.Scalar(last.value + 1) else { return [] }
        let end = String(safe.unicodeScalars.dropLast()) + String(after)
        let rows = try await api.list("kv", filter: "key >= \"\(safe)\" && key < \"\(end)\" && deleted != true", sort: "-updated",
                                      limit: max(1, min(limit, 500)))
        return rows.compactMap { row in
            guard let key = SyncJSON.string(row["key"]), key.hasPrefix(prefix), let data = row["data"], SyncJSON.object(data) != nil else { return nil }
            return SecretaryKVRow(key: key, data: SecretaryJSONBridge.secretary(data))
        }
    }
}
