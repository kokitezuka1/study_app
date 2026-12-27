import CryptoKit
import Foundation

// 家のサーバー（PocketBase）への読み書き。今のアプリの home_sync_api.dart と同じ道具・同じ行の形。
// アカウントは使わず、合言葉のヘッダー（X-Printnote-Key）で守る。
// 行の id はノート id やページ id から決めるので、同じものは常に同じ行になる。

/// 同期の失敗。
enum HomeSyncError: Error, LocalizedError, Equatable, Sendable {
    /// サーバーのアドレスか合言葉が入っていない。
    case notConfigured
    /// つながらない（別のアドレスを試す価値がある）。
    case unreachable(String)
    /// サーバーが答えた失敗（そのノート・その行だけの問題）。
    case server(status: Int, message: String)
    /// 証明書を確かめられない。
    case certificate
    /// 応答が無かった。
    case timeout

    var errorDescription: String? {
        switch self {
        // 家のサーバーの問題は HomeServerProblem の文（原因とすること。ネットの様子に合わせる）。
        case .notConfigured: HomeServerProblem.missing(["家のサーバーのアドレスか合言葉"]).currentMessage
        case .unreachable: HomeServerProblem.unreachable.currentMessage
        case .server(let status, let message):
            [401, 403].contains(status) ? HomeServerProblem.wrongPassphrase(.serverKey).currentMessage : message
        case .certificate: HomeServerProblem.certificate.currentMessage
        case .timeout: HomeServerProblem.timeout.currentMessage
        }
    }

    /// サーバーが答えた失敗か（そのノートだけの問題なら次へ進む。つながらないなら中断）。
    var isServerAnswer: Bool {
        if case .server = self { return true }
        return false
    }

    var statusCode: Int? {
        if case .server(let status, _) = self { return status }
        return nil
    }
}

// MARK: HTTP

struct HomeHTTPRequest: Sendable, Equatable {
    var method: String
    /// `/api/...`（クエリを含む）。
    var path: String
    var headers: [String: String] = [:]
    var body: Data?
    var contentType: String?
    var timeout: TimeInterval = 60
}

struct HomeHTTPResponse: Sendable {
    var status: Int
    var body: Data

    var ok: Bool { (200..<300).contains(status) }

    /// 本文の JSON（Map でなければ {"data": 値}、読めなければ {"error": 本文}）。
    var json: JSONObject {
        if let value = SyncJSON.decode(body) {
            if case .object(let o) = value { return o }
            return ["data": value]
        }
        return ["error": .string(String(decoding: body, as: UTF8.self))]
    }
}

/// HTTP の送り口（テストでは偽物に差し替える）。
protocol HomeHTTPTransport: Sendable {
    func send(_ request: HomeHTTPRequest) async throws -> HomeHTTPResponse
    /// 本文をファイルから送る（録音・PDF などの大きなファイル。メモリに読み込まない）。request.body は使わない。
    func send(_ request: HomeHTTPRequest, bodyFile: URL) async throws -> HomeHTTPResponse
    /// 応答の本文をファイルに受け取る。2xx のときだけ destination に置き、返す body は空。
    /// それ以外のときは destination に触らず、body に応答の本文（エラーの文）を入れて返す。
    func download(_ request: HomeHTTPRequest, to destination: URL) async throws -> HomeHTTPResponse
}

extension HomeHTTPTransport {
    /// 既定（テストの偽物など）: ファイルを読み込んでふつうに送る。
    func send(_ request: HomeHTTPRequest, bodyFile: URL) async throws -> HomeHTTPResponse {
        var withBody = request
        withBody.body = try Data(contentsOf: bodyFile)
        return try await send(withBody)
    }

    /// 既定（テストの偽物など）: ふつうに受け取ってからファイルに書く。
    func download(_ request: HomeHTTPRequest, to destination: URL) async throws -> HomeHTTPResponse {
        let response = try await send(request)
        guard response.ok else { return response }
        try response.body.write(to: destination, options: .atomic)
        return HomeHTTPResponse(status: response.status, body: Data())
    }
}

// MARK: 同期の API

/// 同期エンジンが使うサーバーの道具（テストではメモリの中の偽サーバーに差し替える）。
protocol HomeSyncAPI: Sendable {
    func get(_ collection: String, _ id: String) async throws -> JSONObject?
    /// 行を書き込む（なければ作る）。
    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws
    func delete(_ collection: String, _ id: String) async throws
    /// (updated, id) が (since, sinceId) より後の行を、古い順に perPage 件まで。
    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject]
    /// 条件に合う行（最大 limit 件）。
    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject]
    /// コレクションの全行の id。
    func listIds(_ collection: String) async throws -> Set<String>
    /// ファイル（画像・文字の配置など）を置く。すでにあれば何もしない。
    func uploadBlob(_ key: String, _ data: Data) async throws
    /// ファイルを取る（サーバーに無ければ nil）。
    func downloadBlob(_ key: String) async throws -> Data?
    /// ファイルの取り出し口（`/api/files/blobs/<id>/<file>`）を、まとめて調べる。無いキーは入らない。
    func blobFilePaths(_ keys: [String]) async throws -> [String: String]
    /// 取り出し口（blobFilePaths の答え）が分かっているファイルを取る（行を引き直さないので、1往復で済む）。
    func downloadBlob(_ key: String, path: String) async throws -> Data?
    func deleteBlob(_ key: String) async throws
    /// 大きなファイルを、メモリに読み込まずに置く（すでにあれば何もしない）。
    func uploadBlobFile(_ key: String, fileURL: URL) async throws
    /// ファイルを destination に取る（サーバーに無ければ false）。
    func downloadBlobFile(_ key: String, to destination: URL) async throws -> Bool
}

extension HomeSyncAPI {
    /// 既定（テストの偽サーバーなど）: キーで取る。
    func downloadBlob(_ key: String, path: String) async throws -> Data? {
        try await downloadBlob(key)
    }

    /// 既定（テストの偽サーバーなど）: 読み込んで uploadBlob に渡す。
    func uploadBlobFile(_ key: String, fileURL: URL) async throws {
        try await uploadBlob(key, Data(contentsOf: fileURL))
    }

    /// 既定（テストの偽サーバーなど）: downloadBlob で取ってファイルに書く。
    func downloadBlobFile(_ key: String, to destination: URL) async throws -> Bool {
        guard let data = try await downloadBlob(key) else { return false }
        try data.write(to: destination, options: .atomic)
        return true
    }
}

enum HomeSyncRecordID {
    /// PocketBase の行 id（sha1 の16進の先頭15文字）。
    static func make(_ name: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(name.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(15))
    }

    static func note(_ noteID: String) -> String { make("n:\(noteID)") }
    static func page(_ pageID: String) -> String { make("p:\(pageID)") }
    static func kv(_ key: String) -> String { make("k:\(key)") }
    static func blob(_ key: String) -> String { make("b:\(key)") }
}

/// 本物の API（HTTP の上に作る）。
struct HomeSyncClient: HomeSyncAPI {
    let transport: HomeHTTPTransport
    let key: String

    static let keyHeader = "X-Printnote-Key"

    init(transport: HomeHTTPTransport, key: String) {
        self.transport = transport
        self.key = key
    }

    /// クエリの1つの値を符号化する（英数字と -._~ 以外は %XX）。
    static func encodeQuery(_ value: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func call(_ method: String, _ path: String, json: JSONObject? = nil, body: Data? = nil,
                      contentType: String? = nil, timeout: TimeInterval = 60) async throws -> HomeHTTPResponse {
        var request = HomeHTTPRequest(method: method, path: path, headers: [Self.keyHeader: self.key], timeout: timeout)
        if let json {
            request.body = SyncJSON.encode(json)
            request.contentType = "application/json"
        } else {
            request.body = body
            request.contentType = contentType
        }
        return try await transport.send(request)
    }

    private static func failure(_ what: String, _ r: HomeHTTPResponse) -> HomeSyncError {
        let json = r.json
        let message = SyncJSON.dartString(SyncJSON.nonNull(json["message"]) ?? SyncJSON.nonNull(json["error"]) ?? .string(""))
        // ファイルが断られた時は、なぜか（大きさの上限など）が中に入っている。
        let detail = SyncJSON.object(SyncJSON.object(json["data"])?["file"]).flatMap { SyncJSON.string($0["message"]) }
            .map { " " + $0 } ?? ""
        return .server(status: r.status, message: "\(what) に失敗しました(\(r.status)): \(message)\(detail)")
    }

    private static func items(_ r: HomeHTTPResponse) -> [JSONObject] {
        SyncJSON.maps(r.json["items"])
    }

    func get(_ collection: String, _ id: String) async throws -> JSONObject? {
        let r = try await call("GET", "/api/collections/\(collection)/records/\(id)")
        if r.status == 404 { return nil }
        guard r.ok else { throw Self.failure("読み込み", r) }
        return r.json
    }

    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws {
        let path = "/api/collections/\(collection)/records"
        let patched = try await call("PATCH", "\(path)/\(id)", json: data)
        if patched.ok { return }
        guard patched.status == 404 else { throw Self.failure("書き込み", patched) }
        var created = data
        created["id"] = .string(id)
        let made = try await call("POST", path, json: created)
        if made.ok { return }
        // 同時に作られていたら、もう一度更新する。
        let retry = try await call("PATCH", "\(path)/\(id)", json: data)
        if !retry.ok { throw Self.failure("書き込み", made) }
    }

    func delete(_ collection: String, _ id: String) async throws {
        let r = try await call("DELETE", "/api/collections/\(collection)/records/\(id)")
        if !r.ok && r.status != 404 { throw Self.failure("削除", r) }
    }

    /// 続きの取り方の条件（今のアプリと同じ文）。
    static func sinceFilter(since: String, sinceId: String) -> String {
        if since.isEmpty { return "" }
        if sinceId.isEmpty { return "updated > \"\(since)\"" }
        return "(updated > \"\(since)\" || (updated = \"\(since)\" && id > \"\(sinceId)\"))"
    }

    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] {
        let filter = Self.sinceFilter(since: since, sinceId: sinceId)
        var query = ["page=1", "perPage=\(perPage)", "sort=updated,id", "skipTotal=1"]
        if !filter.isEmpty { query.append("filter=\(Self.encodeQuery(filter))") }
        let r = try await call("GET", "/api/collections/\(collection)/records?\(query.joined(separator: "&"))", timeout: 180)
        guard r.ok else { throw Self.failure("一覧の取得", r) }
        return Self.items(r)
    }

    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] {
        var query = ["perPage=\(limit)", "sort=\(Self.encodeQuery(sort))", "skipTotal=1"]
        if !filter.isEmpty { query.append("filter=\(Self.encodeQuery(filter))") }
        // 何百ページもまとめて頼むと、サーバーが答え始めるまで時間がかかることがある。
        let r = try await call("GET", "/api/collections/\(collection)/records?\(query.joined(separator: "&"))", timeout: 180)
        guard r.ok else { throw Self.failure("一覧の取得", r) }
        return Self.items(r)
    }

    func listIds(_ collection: String) async throws -> Set<String> {
        var ids: Set<String> = []
        var page = 1
        while true {
            let r = try await call("GET", "/api/collections/\(collection)/records?page=\(page)&perPage=500&sort=id&skipTotal=1&fields=id")
            guard r.ok else { throw Self.failure("一覧の取得", r) }
            let list = Self.items(r)
            for e in list { ids.insert(SyncJSON.dartString(e["id"])) }
            if list.count < 500 { return ids }
            page += 1
        }
    }

    /// multipart/form-data の本文（今のアプリと同じ欄: id・key・file）。
    static func multipartBody(id: String, key: String, data: Data, boundary: String) -> Data {
        var body = multipartHead(id: id, key: key, boundary: boundary)
        body.append(data)
        body.append(multipartTail(boundary: boundary))
        return body
    }

    /// multipart の本文のうち、ファイルの中身より前（id・key の欄と、file の欄の頭）。
    static func multipartHead(id: String, key: String, boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("id", id)
        field("key", key)
        body.append(Data(("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(id).bin\"\r\n"
            + "Content-Type: application/octet-stream\r\n\r\n").utf8))
        return body
    }

    /// multipart の本文のうち、ファイルの中身より後。
    static func multipartTail(boundary: String) -> Data {
        Data("\r\n--\(boundary)--\r\n".utf8)
    }

    /// multipart の本文を一時ファイルに書く（ファイルの中身は 1MB ずつ写すので、メモリに全部は載せない）。
    /// 書いたファイルの場所を返す（使い終わったら消す）。
    static func writeMultipartFile(id: String, key: String, source: URL, boundary: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("home-sync-upload-\(UUID().uuidString).multipart")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            try output.write(contentsOf: multipartHead(id: id, key: key, boundary: boundary))
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.write(contentsOf: multipartTail(boundary: boundary))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    /// ファイルの大きさ（バイト。読めなければ 0）。
    static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    func uploadBlob(_ key: String, _ data: Data) async throws {
        let id = HomeSyncRecordID.blob(key)
        if try await get("blobs", id) != nil { return }
        let boundary = "printnote\(UInt32.random(in: 0...UInt32.max))"
        let body = Self.multipartBody(id: id, key: key, data: data, boundary: boundary)
        // 大きなファイルは、遅い回線（VPN）でも送り切れるよう長く待つ。
        let r = try await call("POST", "/api/collections/blobs/records", body: body,
                               contentType: "multipart/form-data; boundary=\(boundary)",
                               timeout: TimeInterval(180 + data.count / (64 * 1024)))
        if r.ok { return }
        if try await get("blobs", id) != nil { return }
        throw Self.failure("ファイルの送信", r)
    }

    func downloadBlob(_ key: String) async throws -> Data? {
        let id = HomeSyncRecordID.blob(key)
        guard let record = try await get("blobs", id),
              let file = SyncJSON.string(record["file"]), !file.isEmpty else { return nil }
        let r = try await call("GET", "/api/files/blobs/\(id)/\(file)", timeout: 15 * 60)
        guard r.ok else { throw Self.failure("ファイルの取得", r) }
        return r.body
    }

    func downloadBlob(_ key: String, path: String) async throws -> Data? {
        let r = try await call("GET", path, timeout: 5 * 60)
        if r.status == 404 { return nil }
        guard r.ok else { throw Self.failure("ファイルの取得", r) }
        return r.body
    }

    func blobFilePaths(_ keys: [String]) async throws -> [String: String] {
        var result: [String: String] = [:]
        var start = 0
        while start < keys.count {
            let chunk = Array(keys[start..<min(start + 80, keys.count)])
            start += 80
            var byID: [String: String] = [:]
            for k in chunk { byID[HomeSyncRecordID.blob(k)] = k }
            let filter = "(" + byID.keys.sorted().map { "id='\($0)'" }.joined(separator: "||") + ")"
            let r = try await call("GET", "/api/collections/blobs/records?perPage=\(byID.count)&skipTotal=1&fields=id,file&filter=\(Self.encodeQuery(filter))")
            guard r.ok else { throw Self.failure("ファイルの一覧", r) }
            for item in Self.items(r) {
                guard let id = SyncJSON.string(item["id"]), let key = byID[id],
                      let file = SyncJSON.string(item["file"]), !file.isEmpty else { continue }
                result[key] = "/api/files/blobs/\(id)/\(file)"
            }
        }
        return result
    }

    func deleteBlob(_ key: String) async throws {
        try await delete("blobs", HomeSyncRecordID.blob(key))
    }

    func uploadBlobFile(_ key: String, fileURL: URL) async throws {
        let id = HomeSyncRecordID.blob(key)
        if try await get("blobs", id) != nil { return }
        let boundary = "printnote\(UInt32.random(in: 0...UInt32.max))"
        let bodyURL = try Self.writeMultipartFile(id: id, key: key, source: fileURL, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        // 大きなファイルは、遅い回線（VPN）でも送り切れるよう長く待つ（uploadBlob と同じ目安）。
        let request = HomeHTTPRequest(method: "POST", path: "/api/collections/blobs/records",
                                      headers: [Self.keyHeader: self.key],
                                      contentType: "multipart/form-data; boundary=\(boundary)",
                                      timeout: TimeInterval(180 + Self.fileSize(fileURL) / (64 * 1024)))
        let r = try await transport.send(request, bodyFile: bodyURL)
        if r.ok { return }
        if try await get("blobs", id) != nil { return }
        throw Self.failure("ファイルの送信", r)
    }

    func downloadBlobFile(_ key: String, to destination: URL) async throws -> Bool {
        let id = HomeSyncRecordID.blob(key)
        guard let record = try await get("blobs", id),
              let file = SyncJSON.string(record["file"]), !file.isEmpty else { return false }
        let request = HomeHTTPRequest(method: "GET", path: "/api/files/blobs/\(id)/\(file)",
                                      headers: [Self.keyHeader: self.key], timeout: 15 * 60)
        let r = try await transport.download(request, to: destination)
        guard r.ok else { throw Self.failure("ファイルの取得", r) }
        return true
    }
}
