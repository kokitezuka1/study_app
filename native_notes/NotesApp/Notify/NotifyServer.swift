import CryptoKit
import Foundation
import Security

// 朝の音声・Podcast が使う、自宅サーバーへの接続（今のアプリの HomeServerConfig / HomeServerClient / HomeSyncApi の一部）。
//
// サーバーの URL・AI の合言葉・同期の合言葉は、どれも設定画面で本人が入れる値。
// URL は UserDefaults、合言葉は Keychain に置く。コードに URL や合言葉を書かない。
// 入れていない欄は、「つなぐ先」の共通の設定・同じサーバーのほかの機能（AI・同期・秘書）の値、
// それも無ければアプリに組み込んだ値（HomeServerDefaults）を使う（HomeServerSettingsResolver）。
// 通信は今のアプリの HomeServerClient と同じく、ルート証明書でも確かめ（HomeServerSession）、
// 家の LAN と VPN のアドレスを順に試す（HomeServerFallback。最後につながったものを先に）。

/// Keychain の汎用パスワードの読み書き（端末の中だけ・この端末を開けている時だけ読める）。
enum NotifyKeychain {
    static let service = "com.kokitezuka.printnote.homeServer"

    static func read(_ account: String, service: String = NotifyKeychain.service) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    /// 空文字なら消す。
    @discardableResult
    static func write(_ value: String, account: String, service: String = NotifyKeychain.service) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// 自宅サーバーの設定（本人が入れる。既定は空）。
struct NotifyServerSettings: Equatable, Sendable {
    static let baseURLKey = "homeServer.baseUrl"
    static let aiTokenAccount = "aiToken"
    static let syncKeyAccount = "syncKey"

    /// 例: https://（本人のサーバー）。末尾の / は無視する。
    var baseURL = ""
    /// AI の機能（Podcast）に使う合言葉（Authorization: Bearer）。
    var aiToken = ""
    /// 同期用の PocketBase に使う合言葉（X-Printnote-Key）。
    var syncKey = ""
    /// 同じサーバーのほかのアドレス（家の LAN と VPN など。保存はしない。load が決める）。
    var alternateURLs: [String] = []
    /// 確かめに使うルート証明書（PEM。保存はしない。load が決める）。
    var rootCertificatePEM = ""

    /// 試すアドレス（いつものアドレスが先。空・重複・末尾の / は外す）。
    var addresses: [String] { HomeServerDefaults.cleanList([baseURL] + alternateURLs) }

    var cleanBaseURL: String {
        var url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    /// Podcast を作れるか（URL と AI の合言葉）。
    var hasAI: Bool { !cleanBaseURL.isEmpty && !aiToken.trimmingCharacters(in: .whitespaces).isEmpty }
    /// 朝の音声を取れるか（URL と同期の合言葉）。
    var hasSync: Bool { !cleanBaseURL.isEmpty && !syncKey.trimmingCharacters(in: .whitespaces).isEmpty }

    /// 使う設定（保存した値。空の欄は共通の設定・同じサーバーのほかの機能の値・組み込みの値）。
    static func load(_ defaults: UserDefaults = .standard, builtIn: HomeServerDefaults = .bundled) -> NotifyServerSettings {
        HomeServerSettingsResolver(defaults: defaults, builtIn: builtIn).endpoint(for: .homeServer).notifySettings
    }

    /// 保存した値だけ（設定の画面が使う。組み込みの値は混ぜない）。
    static func loadStored(_ defaults: UserDefaults = .standard) -> NotifyServerSettings {
        NotifyServerSettings(
            baseURL: defaults.string(forKey: baseURLKey) ?? "",
            aiToken: NotifyKeychain.read(aiTokenAccount),
            syncKey: NotifyKeychain.read(syncKeyAccount)
        )
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.baseURLKey)
        NotifyKeychain.write(aiToken.trimmingCharacters(in: .whitespacesAndNewlines), account: Self.aiTokenAccount)
        NotifyKeychain.write(syncKey.trimmingCharacters(in: .whitespacesAndNewlines), account: Self.syncKeyAccount)
    }
}

/// 通信の差し替え口（テストでは偽物を入れる）。
protocol NotifyHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: NotifyHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request)
    }
}

struct NotifyServerError: LocalizedError, Equatable, Sendable {
    var message: String
    var statusCode: Int?
    /// 家のサーバーにつながらない理由（分かるとき）。
    var problem: HomeServerProblem?

    var errorDescription: String? { message }

    /// 理由から作る（文は HomeServerProblem の、原因とすること）。
    init(problem: HomeServerProblem, statusCode: Int? = nil) {
        self.message = problem.currentMessage
        self.statusCode = statusCode
        self.problem = problem
    }

    init(message: String, statusCode: Int? = nil, problem: HomeServerProblem? = nil) {
        self.message = message
        self.statusCode = statusCode
        self.problem = problem
    }

    /// 失敗した返事から（401/403 は合言葉、5xx はサーバーのエラー。ほかは what の文）。
    static func status(_ status: Int, passphrase: HomeServerPassphrase, what: String) -> NotifyServerError {
        if let problem = HomeServerProblem.from(status: status, passphrase: passphrase) {
            switch problem {
            case .wrongPassphrase, .busy, .serverError:
                return NotifyServerError(problem: problem, statusCode: status)
            default:
                break
            }
        }
        return NotifyServerError(message: "\(what)（\(status)）", statusCode: status)
    }
}

/// サーバーの返事（JSON は呼んだ側で読む。Data のまま運ぶので actor をまたげる）。
struct NotifyServerResponse: Sendable {
    var statusCode: Int
    var data: Data

    var ok: Bool { (200..<300).contains(statusCode) }

    /// 本文を JSON のオブジェクトとして読む（読めなければ空）。
    func json() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// 自宅サーバーへの要求。
struct NotifyHomeServerClient: Sendable {
    var settings: NotifyServerSettings
    var transport: any NotifyHTTPTransport

    /// transport を省くと、設定のルート証明書でも確かめる自宅サーバー用の URLSession（HomeServerSession）を使う。
    init(settings: NotifyServerSettings = .load(), transport: (any NotifyHTTPTransport)? = nil) {
        self.settings = settings
        self.transport = transport ?? HomeServerSession.shared(rootCertificatePEM: settings.rootCertificatePEM)
    }

    /// PocketBase の行 ID（名前の SHA-1 の16進の先頭15文字。今のアプリの HomeSyncApi.recordId と同じ）。
    static func recordId(_ name: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(name.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(15))
    }

    /// 1回の要求。`bearer` なら AI の合言葉を Authorization に付ける。
    func request(
        _ method: String,
        _ path: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval = 30,
        bearer: Bool = true
    ) async throws -> NotifyServerResponse {
        let all = settings.addresses
        guard !all.isEmpty else { throw NotifyServerError(problem: .missing(["家のサーバーのアドレス"])) }
        let bases = all.filter { Self.isHTTPURL($0 + path) }
        guard !bases.isEmpty else { throw NotifyServerError(problem: .badAddress) }
        let token = settings.aiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let transport = self.transport
        do {
            return try await HomeServerFallback.run(addresses: bases) { (base: String) -> NotifyServerResponse in
                guard let url = URL(string: base + path) else { throw URLError(.badURL) }
                var request = URLRequest(url: url, timeoutInterval: timeout)
                request.httpMethod = method
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                if bearer, !token.isEmpty {
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                }
                if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
                request.httpBody = body
                let (data, response) = try await transport.send(request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                return NotifyServerResponse(statusCode: status, data: data)
            }
        } catch let error as NotifyServerError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            // 証明書・時間切れ・届かない・止まっているを、ほかの機能と同じ言い方で（HomeServerProblem）。
            throw NotifyServerError(problem: HomeServerProblem.from(urlErrorCode: error.code))
        } catch {
            throw NotifyServerError(problem: HomeServerProblem.classify(error) ?? .unreachable)
        }
    }

    /// http(s) で、ホストのある URL か。
    static func isHTTPURL(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return false }
        return true
    }

    private var syncHeaders: [String: String] {
        ["X-Printnote-Key": settings.syncKey.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// PocketBase の行を読む（無ければ nil）。本文は JSON のまま返す。
    func recordData(collection: String, id: String) async throws -> Data? {
        let r = try await request("GET", "/api/collections/\(collection)/records/\(id)", headers: syncHeaders, bearer: false)
        if r.statusCode == 404 { return nil }
        guard r.ok else { throw NotifyServerError.status(r.statusCode, passphrase: .serverKey, what: "読み込みに失敗しました") }
        return r.data
    }

    /// kv の行（`k:<name>`）を読む。中身の取り出しは `NotifyHomeServerClient.kvValue(from:)`。
    func kvRecordData(_ name: String) async throws -> Data? {
        try await recordData(collection: "kv", id: Self.recordId("k:\(name)"))
    }

    /// kv の行の `data` の値。
    static func kvValue(from recordData: Data?) -> Any? {
        guard let recordData,
              let record = (try? JSONSerialization.jsonObject(with: recordData)) as? [String: Any] else { return nil }
        return record["data"]
    }

    /// blobs に置かれたファイルを取ってくる（無ければ nil）。
    func downloadBlob(_ blobKey: String) async throws -> Data? {
        let id = Self.recordId("b:\(blobKey)")
        guard let recordData = try await recordData(collection: "blobs", id: id),
              let record = (try? JSONSerialization.jsonObject(with: recordData)) as? [String: Any],
              let file = record["file"] as? String, !file.isEmpty else { return nil }
        let r = try await request("GET", "/api/files/blobs/\(id)/\(file)", headers: syncHeaders, timeout: 15 * 60, bearer: false)
        guard r.ok else { throw NotifyServerError.status(r.statusCode, passphrase: .serverKey, what: "ファイルの取得に失敗しました") }
        return r.data
    }
}
