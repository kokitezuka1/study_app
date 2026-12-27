import CryptoKit
import Foundation
import Security

/// kv の1行（キーと中身）。
struct SecretaryKVRow: Equatable, Sendable {
    var key: String
    var data: SecretaryJSON
}

enum SecretaryTransportError: Error, Equatable, LocalizedError {
    /// サーバーの場所・合言葉が入っていない。
    case notConfigured
    case badResponse(Int, String)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .notConfigured: HomeServerProblem.missing(["家のサーバーのアドレスか「合言葉」"]).currentMessage
        case .badResponse(let code, let message):
            // 合言葉の違い・サーバーのエラーは、ほかの機能と同じ言い方で（HomeServerProblem）。
            switch HomeServerProblem.from(status: code, passphrase: .serverKey) {
            case .wrongPassphrase(let passphrase)?: HomeServerProblem.wrongPassphrase(passphrase).currentMessage
            case .serverError(let status)?: HomeServerProblem.serverError(status).currentMessage
            default: "サーバーの返事が正しくありません（\(code)）\(message)"
            }
        case .invalidData: "サーバーの返事が読めません"
        }
    }
}

/// 秘書との通り道。今は家のサーバーの kv（同期と同じ表）だが、別のしくみへ移すときは
/// この約束を満たす型を作って差し替える（画面・命令の側は変えない）。
///
/// 決まり（今のアプリと同じ）:
/// - アプリが書くのは `secretary:chat:{日付}:user`・`secretary:decisions`・
///   `secretary:appActions`・`secretary:appres:*`・`secretary:appsnap:*`・`secretary:presence:*` だけ。
/// - 秘書側の kv（`:secretary` の会話・声かけ・承認待ち・status・命令）は読むだけ。
protocol SecretaryTransport: AnyObject, Sendable {
    /// この端末の id（命令の宛先・結果の書き手）。
    var device: String { get }
    /// 1件読む（無ければ nil）。つながらなければ例外。
    func readKv(_ key: String) async throws -> SecretaryJSON?
    /// 1件書く（nil は消す）。
    func writeKv(_ key: String, _ value: SecretaryJSON?) async throws
    /// まだ無いはずのキーに書く（あれば writeKv と同じ）。無いと分かっている時に、往復を1回減らすため。
    func createKv(_ key: String, _ value: SecretaryJSON) async throws
    /// キーの頭が `prefix` の行（新しい順）。
    func listKv(prefix: String, limit: Int) async throws -> [SecretaryKVRow]
    /// キーだけ（新しい順）。数秒おきの見張りで、中身まで毎回受け取らないため。
    func listKeys(prefix: String, limit: Int) async throws -> [String]
}

extension SecretaryTransport {
    func createKv(_ key: String, _ value: SecretaryJSON) async throws { try await writeKv(key, value) }

    func listKeys(prefix: String, limit: Int) async throws -> [String] {
        try await listKv(prefix: prefix, limit: limit).map(\.key)
    }
}

// MARK: - 端末の中だけ（サーバーなし・テスト）

/// 端末の中だけで持つ通り道。サーバーが設定されていない時と、テストで使う。
final class InMemorySecretaryTransport: SecretaryTransport, @unchecked Sendable {
    let device: String
    private let lock = NSLock()
    private var store: [String: SecretaryJSON] = [:]
    private var order: [String: Int] = [:]
    private var counter = 0
    private var _writes: [String] = []
    private var _failing = false

    init(device: String = "test-device", initial: [String: SecretaryJSON] = [:]) {
        self.device = device
        for (k, v) in initial.sorted(by: { $0.key < $1.key }) { put(k, v) }
    }

    /// 書いたキー（順番どおり）。テスト用。
    var writes: [String] { lock.withLock { _writes } }

    /// true の間、読み書きを失敗させる（つながらない状態のテスト）。
    var failing: Bool {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }

    /// サーバー側（秘書）が書いたことにする。テスト用。
    func put(_ key: String, _ value: SecretaryJSON?) {
        lock.withLock {
            counter += 1
            if let value {
                store[key] = value
                order[key] = counter
            } else {
                store[key] = nil
                order[key] = nil
            }
        }
    }

    func value(_ key: String) -> SecretaryJSON? { lock.withLock { store[key] } }

    func readKv(_ key: String) async throws -> SecretaryJSON? {
        try lock.withLock {
            if _failing { throw SecretaryTransportError.badResponse(0, "つながりません") }
            return store[key]
        }
    }

    func writeKv(_ key: String, _ value: SecretaryJSON?) async throws {
        try lock.withLock {
            if _failing { throw SecretaryTransportError.badResponse(0, "つながりません") }
            _writes.append(key)
        }
        put(key, value)
    }

    func listKv(prefix: String, limit: Int) async throws -> [SecretaryKVRow] {
        try lock.withLock {
            if _failing { throw SecretaryTransportError.badResponse(0, "つながりません") }
            let keys = store.keys.filter { $0.hasPrefix(prefix) }
                .sorted { (order[$0] ?? 0) > (order[$1] ?? 0) }
            return keys.prefix(max(0, limit)).compactMap { k in store[k].map { SecretaryKVRow(key: k, data: $0) } }
        }
    }
}

// MARK: - 家のサーバーの kv（今のアプリと同じ表）

/// 家のサーバー（PocketBase の `kv` 表）に、今のアプリの同期と同じ形で読み書きする。
/// サーバーの場所と合言葉は本人が設定で入れる（既定は空。空なら使わない）。
/// 今のアプリと同じく、ルート証明書でも確かめ（HomeServerSession）、家の LAN と VPN のアドレスを順に試す。
final class HomeKVSecretaryTransport: SecretaryTransport, @unchecked Sendable {
    let device: String
    /// 試すアドレス（いつものアドレスが先）。
    let baseURLs: [URL]
    private let passphrase: String
    private let transport: any NotifyHTTPTransport

    /// いつものアドレス。
    var baseURL: URL { baseURLs[0] }

    /// baseURLs は1つ以上。transport を省くと、rootCertificatePEM でも確かめる自宅サーバー用の URLSession。
    init(baseURLs: [URL], passphrase: String, device: String, rootCertificatePEM: String = "",
         transport: (any NotifyHTTPTransport)? = nil) {
        precondition(!baseURLs.isEmpty, "アドレスが1つも無い")
        self.baseURLs = baseURLs
        self.passphrase = passphrase
        self.device = device
        self.transport = transport ?? HomeServerSession.shared(rootCertificatePEM: rootCertificatePEM)
    }

    convenience init(baseURL: URL, passphrase: String, device: String, rootCertificatePEM: String = "",
                     transport: (any NotifyHTTPTransport)? = nil) {
        self.init(baseURLs: [baseURL], passphrase: passphrase, device: device,
                  rootCertificatePEM: rootCertificatePEM, transport: transport)
    }

    /// 行の id（キーから決まる英小文字と数字15文字。今のアプリの recordId と同じ）。
    nonisolated static func recordID(forKey key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data("k:\(key)".utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(15))
    }

    fileprivate func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: SecretaryJSON? = nil) async throws -> (Int, SecretaryJSON?) {
        // アドレスごとの URL（文字の形で覚える。最後につながったアドレスは、ほかの機能と共通）。
        var urls: [String: URL] = [:]
        for base in baseURLs {
            var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
            if !query.isEmpty { components?.queryItems = query }
            if let url = components?.url { urls[Self.addressKey(base)] = url }
        }
        guard !urls.isEmpty else { throw SecretaryTransportError.notConfigured }
        let order = baseURLs.map(Self.addressKey).filter { urls[$0] != nil }
        let passphrase = self.passphrase
        let transport = self.transport
        let bodyData = body?.canonicalData
        let found = urls
        return try await HomeServerFallback.run(addresses: order) { (key: String) -> (Int, SecretaryJSON?) in
            guard let url = found[key] else { throw URLError(.badURL) }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = method
            req.setValue(passphrase, forHTTPHeaderField: "X-Printnote-Key")
            if let bodyData {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = bodyData
            }
            let (data, response) = try await transport.send(req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (code, data.isEmpty ? nil : SecretaryJSON.parse(data))
        }
    }

    /// アドレスの文字の形（末尾の / なし。HomeServerFallback が覚える形と同じ）。
    nonisolated static func addressKey(_ url: URL) -> String {
        HomeServerDefaults.cleanList([url.absoluteString]).first ?? url.absoluteString
    }

    fileprivate static func message(_ json: SecretaryJSON?) -> String {
        json?["message"]?.string ?? json?["error"]?.string ?? ""
    }

    func readKv(_ key: String) async throws -> SecretaryJSON? {
        let (code, json) = try await request("GET", "api/collections/kv/records/\(Self.recordID(forKey: key))")
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw SecretaryTransportError.badResponse(code, Self.message(json)) }
        if json?["deleted"]?.bool == true { return nil }
        return json?["data"]
    }

    private func row(_ key: String, _ value: SecretaryJSON?) -> SecretaryJSON {
        [
            "key": .string(key),
            "data": value ?? .object([:]),
            "edited": .number((Date().timeIntervalSince1970 * 1000).rounded()),
            "deleted": .bool(value == nil),
            "device": .string(device),
        ]
    }

    /// 先に「作る」を試す（ふつうの writeKv は「直す」を先に試すので、新しいキーでは2往復になる）。
    func createKv(_ key: String, _ value: SecretaryJSON) async throws {
        var created = row(key, value).object ?? [:]
        created["id"] = .string(Self.recordID(forKey: key))
        let (made, _) = try await request("POST", "api/collections/kv/records", body: .object(created))
        if !(200..<300).contains(made) { try await writeKv(key, value) }
    }

    func writeKv(_ key: String, _ value: SecretaryJSON?) async throws {
        let id = Self.recordID(forKey: key)
        let body = row(key, value)
        let path = "api/collections/kv/records"
        let (patched, pj) = try await request("PATCH", "\(path)/\(id)", body: body)
        if (200..<300).contains(patched) { return }
        guard patched == 404 else { throw SecretaryTransportError.badResponse(patched, Self.message(pj)) }
        var created = body.object ?? [:]
        created["id"] = .string(id)
        let (made, mj) = try await request("POST", path, body: .object(created))
        if (200..<300).contains(made) { return }
        // 同時に作られていたら、もう一度更新する。
        let (retry, _) = try await request("PATCH", "\(path)/\(id)", body: body)
        if !(200..<300).contains(retry) { throw SecretaryTransportError.badResponse(made, Self.message(mj)) }
    }

    func listKv(prefix: String, limit: Int) async throws -> [SecretaryKVRow] {
        let safe = prefix.replacingOccurrences(of: "\"", with: "")
        let (code, json) = try await request("GET", "api/collections/kv/records", query: [
            URLQueryItem(name: "perPage", value: "\(max(1, min(limit, 500)))"),
            URLQueryItem(name: "sort", value: "-updated"),
            URLQueryItem(name: "skipTotal", value: "1"),
            URLQueryItem(name: "filter", value: "key ~ \"\(safe)\" && deleted != true"),
        ])
        guard (200..<300).contains(code) else { throw SecretaryTransportError.badResponse(code, Self.message(json)) }
        return (json?["items"]?.array ?? []).compactMap { row in
            guard let key = row["key"]?.string, key.hasPrefix(prefix), let data = row["data"], data.object != nil else { return nil }
            return SecretaryKVRow(key: key, data: data)
        }
    }
}

extension HomeKVSecretaryTransport {
    /// キーだけを受け取る（`fields`）。範囲で絞るので、サーバーは kv の全部の行を読まずに済む。
    func listKeys(prefix: String, limit: Int) async throws -> [String] {
        let safe = prefix.replacingOccurrences(of: "\"", with: "")
        guard let last = safe.unicodeScalars.last, let after = Unicode.Scalar(last.value + 1) else { return [] }
        let end = String(safe.dropLast()) + String(after)
        let (code, json) = try await request("GET", "api/collections/kv/records", query: [
            URLQueryItem(name: "perPage", value: "\(max(1, min(limit, 100)))"),
            URLQueryItem(name: "sort", value: "-updated"),
            URLQueryItem(name: "skipTotal", value: "1"),
            URLQueryItem(name: "fields", value: "key"),
            URLQueryItem(name: "filter", value: "key >= \"\(safe)\" && key < \"\(end)\" && deleted != true"),
        ])
        guard (200..<300).contains(code) else { throw SecretaryTransportError.badResponse(code, Self.message(json)) }
        return (json?["items"]?.array ?? []).compactMap { $0["key"]?.string }.filter { $0.hasPrefix(prefix) }
    }
}

// MARK: - 設定（本人が入れる。既定は空）

/// 秘書のサーバーの場所（端末の設定）と合言葉（キーチェーン）。どちらも既定は空。
enum SecretaryConnectionSettings {
    static let urlKey = "secretary.serverURL"
    private static let deviceKey = "secretary.deviceID"
    static let keychainService = "com.kokitezuka.printnote.secretary"
    static let keychainAccount = "kvPassphrase"

    static var serverURL: String {
        get { UserDefaults.standard.string(forKey: urlKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: urlKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: urlKey)
            }
        }
    }

    /// この端末の id（`swift-` で始まる。1度だけ作る）。
    static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: deviceKey), !id.isEmpty { return id }
        let id = "swift-" + String(UUID().uuidString.lowercased().prefix(8))
        UserDefaults.standard.set(id, forKey: deviceKey)
        return id
    }

    static var passphrase: String {
        get {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
        set {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
            ]
            SecItemDelete(base as CFDictionary)
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            var add = base
            add[kSecValueData as String] = Data(value.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// 設定から通り道を作る。場所か合言葉が無い・場所が https/http でなければ nil（端末の中だけで動く）。
    /// 秘書の欄が空なら、今のアプリと同じく同期と同じサーバー・合言葉を使う
    /// （共通の設定 → 同期 → 朝の音声 → AI の設定 → 組み込みの値。HomeServerSettingsResolver）。
    static func makeTransport(resolver: HomeServerSettingsResolver = HomeServerSettingsResolver()) -> SecretaryTransport? {
        let endpoint = resolver.endpoint(for: .secretary)
        let urls = endpoint.addresses.compactMap(validURL)
        guard !urls.isEmpty, endpoint.hasServerKey else { return nil }
        return HomeKVSecretaryTransport(baseURLs: urls, passphrase: endpoint.serverKey, device: deviceID,
                                        rootCertificatePEM: endpoint.rootCertificatePEM)
    }

    /// http(s) で、ホストのある URL だけ。
    static func validURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
