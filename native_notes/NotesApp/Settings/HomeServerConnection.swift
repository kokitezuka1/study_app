import Foundation
import Security

// 自宅サーバーへのつなぎ方を1か所にまとめる（今のアプリの HomeServerConfig.load と HomeServerClient と同じ働き）。
//
// 今のアプリは、AI・Podcast・予定づくり・採点・秘書・朝の音声のどれもが、同じ1つの設定（アドレス・AI の合言葉・
// ルート証明書。同期の合言葉）と同じ HomeServerClient（証明書の確かめ・2つのアドレスを順に試す）を使う。
// Swift 版は機能ごとに設定の置き場所が分かれているので、ここで次のように1つにまとめる。
//
// - 値の決め方（HomeServerSettingsResolver・HomeServerResolution）:
//   その機能の保存した値 → 「つなぐ先」の共通の設定 → 同じサーバーのほかの機能の保存した値 → 組み込みの値（HomeServerDefaults）。
//   アドレスは最初に見つかった置き場所のもの（組み込みの一覧にあれば、一覧のほかのアドレスも後ろに足す）。
//   合言葉は、アドレスが無いか同じサーバー（アドレスが重なる）の置き場所から。ルート証明書は同じサーバーの分を全部と組み込みの分。
//   だから「AI の設定」だけを入れても、Podcast・秘書・AI の学習などがつながる（どこにも入れていなくても組み込みの値で）。
// - 通信（HomeServerTrust・HomeServerSession・HomeServerFallback）:
//   ルート証明書でも確かめる URLSession（AIClient の送り口と同じ確かめ方）と、アドレスを順に試して
//   最後につながったアドレスを先に使う決まり（全部の機能で1つを覚える）。
// 値そのもの（アドレス・合言葉・証明書）は、ここにも記録にも書かない。

// MARK: - 証明書

/// 自宅サーバー（Caddy の内部 CA）の証明書を、貼り付けた・組み込んだルート証明書でも確かめる。
/// 端末に入っているルート証明書も使い続ける（AIClient の送り口・同期の送り口と同じ確かめ方）。
struct HomeServerTrust: @unchecked Sendable {
    let anchors: [SecCertificate]

    init(rootCertificatePEM: String) {
        anchors = Self.certificates(fromPEM: rootCertificatePEM)
    }

    /// PEM（1つ以上の証明書）を読む。
    nonisolated static func certificates(fromPEM pem: String) -> [SecCertificate] {
        var result: [SecCertificate] = []
        let begin = "-----BEGIN CERTIFICATE-----", end = "-----END CERTIFICATE-----"
        var rest = Substring(pem)
        while let start = rest.range(of: begin), let stop = rest.range(of: end, range: start.upperBound..<rest.endIndex) {
            let body = rest[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }
            if let data = Data(base64Encoded: String(body)),
               let certificate = SecCertificateCreateWithData(nil, data as CFData) {
                result.append(certificate)
            }
            rest = rest[stop.upperBound...]
        }
        return result
    }

    /// サーバーの証明書の確かめ（ルート証明書が無ければ、端末の決まりどおり）。
    func evaluate(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              !anchors.isEmpty else { return (.performDefaultHandling, nil) }
        SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        // 端末に入っているルート証明書も使い続ける。
        SecTrustSetAnchorCertificatesOnly(trust, false)
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}

/// 証明書ごとに1つだけ作って使い回す入れ物（URLSession は delegate を持ち続けるので、毎回作ると残り続ける）。
final class HomeServerSessionCache<Value: AnyObject & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Value] = [:]

    func value(for key: String, make: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let value = values[key] { return value }
        let value = make()
        values[key] = value
        return value
    }
}

/// 自宅サーバー用の URLSession（ルート証明書でも確かめる）。朝の音声・Podcast・秘書が使う。
final class HomeServerSession: NSObject, URLSessionDelegate, NotifyHTTPTransport, @unchecked Sendable {
    private static let cache = HomeServerSessionCache<HomeServerSession>()

    /// 同じ証明書なら同じ URLSession を使う。
    static func shared(rootCertificatePEM: String) -> HomeServerSession {
        let key = rootCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines)
        return cache.value(for: key) { HomeServerSession(rootCertificatePEM: key) }
    }

    private let trust: HomeServerTrust
    private var session: URLSession!

    init(rootCertificatePEM: String) {
        trust = HomeServerTrust(rootCertificatePEM: rootCertificatePEM)
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    deinit {
        session?.finishTasksAndInvalidate()
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        trust.evaluate(challenge)
    }
}

// MARK: - アドレスの順

/// 試すアドレスの順（最後につながったものを先に）。
enum HomeServerAddresses {
    /// 最後につながったアドレス（家の LAN と VPN のどちらか）。全部の機能で1つを覚える（アプリを開いている間だけ）。
    static let lastWorking = AILockedValue<String?>(nil)

    /// 整えて（空・重複・末尾の / を外す）、最後につながったアドレスを先にした順。
    nonisolated static func ordered(_ addresses: [String], lastWorking: String?) -> [String] {
        var list = HomeServerDefaults.cleanList(addresses)
        guard let lastWorking, let index = list.firstIndex(of: lastWorking), index > 0 else { return list }
        list.remove(at: index)
        list.insert(lastWorking, at: 0)
        return list
    }
}

/// アドレスを順に試す（今のアプリの HomeServerClient.request と同じく、つながらないときだけ次のアドレスへ）。
enum HomeServerFallback {
    /// サーバーの証明書を確かめられなかった失敗か（`.cancelled` は HomeServerTrust が断ったとき。
    /// 利用者の取り消しは、呼ぶ側が先に Task.isCancelled で見る）。
    nonisolated static func isCertificateFailure(_ error: URLError) -> Bool {
        HomeServerProblem.from(urlErrorCode: error.code) == .certificate
    }

    /// 次のアドレスを試す価値がある失敗か（つながらない・見つからない・時間切れ・アドレスの形・証明書）。
    /// 外の Wi-Fi では、家の LAN のアドレスに別の機械が答えて証明書の失敗になることがある。VPN のアドレスなら
    /// 家のサーバーに届くので、次も試す。証明書を確かめられなかった相手には、合言葉も本文も送られない
    /// （TLS の途中で断るため）。次のアドレスでも、同じように証明書を確かめる。
    nonisolated static func shouldTryNext(_ error: URLError) -> Bool {
        if isCertificateFailure(error) { return true }
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
             .notConnectedToInternet, .timedOut, .badURL, .unsupportedURL, .internationalRoamingOff,
             .dataNotAllowed, .callIsActive:
            return true
        default:
            return false
        }
    }

    /// addresses を順に（最後につながったものを先に）試し、つながったアドレスを覚える。
    /// call はアドレス（末尾の / なし）を受け取って1回送る。URLError のほかの失敗はそのまま投げる。
    /// 全部だめで、証明書の失敗が混ざっていれば、それを投げる。
    static func run<T: Sendable>(
        addresses: [String],
        memory: AILockedValue<String?> = HomeServerAddresses.lastWorking,
        _ call: @Sendable (String) async throws -> T
    ) async throws -> T {
        let list = HomeServerAddresses.ordered(addresses, lastWorking: memory.value)
        guard !list.isEmpty else { throw URLError(.badURL) }
        var lastError = URLError(.cannotConnectToHost)
        var certificateError: URLError?
        for (index, base) in list.enumerated() {
            do {
                let value = try await call(base)
                memory.value = base
                return value
            } catch let error as URLError {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
                if certificateError == nil, isCertificateFailure(error) { certificateError = error }
                if index < list.count - 1, shouldTryNext(error) { continue }
                throw certificateError ?? error
            }
        }
        throw lastError
    }
}

// MARK: - 1つの機能が使う値

/// 1つの機能が実際に使う、自宅サーバーへのつなぎ方。
struct HomeServerEndpoint: Equatable, Sendable {
    /// 試すアドレス（整えたもの。いつものアドレスが先）。
    var addresses: [String] = []
    /// 確かめに使うルート証明書（PEM。いくつかつないだもの）。
    var rootCertificatePEM = ""
    /// AI 中継の合言葉（Authorization: Bearer）。
    var aiToken = ""
    /// 同期・kv の合言葉（X-Printnote-Key）。
    var serverKey = ""

    var hasAddress: Bool { !addresses.isEmpty }
    var hasAI: Bool { hasAddress && !aiToken.isEmpty }
    var hasServerKey: Bool { hasAddress && !serverKey.isEmpty }

    /// AIClient に渡す形（3つ目からのアドレスは extraURLs）。
    var aiSettings: AIServerSettings {
        AIServerSettings(
            baseURL: addresses.first ?? "",
            alternateURL: addresses.count > 1 ? addresses[1] : "",
            token: aiToken,
            rootCertificatePEM: rootCertificatePEM,
            extraURLs: Array(addresses.dropFirst(2))
        )
    }

    /// 朝の音声・Podcast の形。
    var notifySettings: NotifyServerSettings {
        NotifyServerSettings(
            baseURL: addresses.first ?? "",
            aiToken: aiToken,
            syncKey: serverKey,
            alternateURLs: Array(addresses.dropFirst()),
            rootCertificatePEM: rootCertificatePEM
        )
    }
}

/// 値の決め方（純粋な部分。テストする）。
enum HomeServerResolution {
    /// 置き場所1つのアドレス（主と予備。整えたもの）。
    nonisolated static func addresses(of values: ConnectionValues) -> [String] {
        HomeServerDefaults.cleanList([values.address] + values.backupList)
    }

    /// sources: 先頭がその機能の保存した値、あとは順に共通の設定・ほかの機能の保存した値。
    nonisolated static func resolve(_ sources: [ConnectionValues], builtIn: HomeServerDefaults) -> HomeServerEndpoint {
        let chosen = sources.map { addresses(of: $0) }.first(where: { !$0.isEmpty }) ?? []
        var list = builtIn.addresses(saved: chosen)
        // 同じサーバーのほかの置き場所のアドレスも後ろに足す（家の LAN と VPN を別の機能の欄に入れていても両方試す）。
        for values in sources {
            let mine = addresses(of: values)
            if mine.contains(where: { list.contains($0) }) { list = HomeServerDefaults.cleanList(list + mine) }
        }
        // 同じサーバーの置き場所（アドレスが無いか、試すアドレスと重なる）。別のサーバーの合言葉は使わない。
        let same = sources.filter { values in
            let mine = addresses(of: values)
            return mine.isEmpty || list.isEmpty || mine.contains(where: { list.contains($0) })
        }
        func first(_ pick: (ConnectionValues) -> String) -> String {
            for values in same {
                let text = pick(values).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
            return ""
        }
        var pems: [String] = []
        for values in same {
            let pem = values.rootCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pem.isEmpty, !pems.contains(where: { $0.contains(pem) }) { pems.append(pem) }
        }
        return HomeServerEndpoint(
            addresses: list,
            rootCertificatePEM: builtIn.certificates(saved: pems.joined(separator: "\n")),
            aiToken: HomeServerDefaults.pick(first { $0.aiToken }, builtIn.aiToken)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            serverKey: HomeServerDefaults.pick(first { $0.serverKey }, builtIn.syncKey)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

// MARK: - 保存した値を読む

/// 保存してある値（機能ごとの置き場所・共通の設定）と組み込みの値から、機能ごとのつなぎ方を決める。
/// 合言葉（キーチェーン）は、その機能の合言葉が空のときだけほかの置き場所を読む（毎回たくさん読まないため）。
struct HomeServerSettingsResolver {
    /// 値の置き場所。
    enum Place: CaseIterable, Sendable {
        /// AI の設定（AISettingsStore）。
        case ai
        /// 同期の設定（HomeSyncConfig と同期の合言葉）。
        case sync
        /// 秘書の設定（SecretaryConnectionSettings）。
        case secretary
        /// 朝の音声・Podcast の設定（NotifyServerSettings）。
        case homeServer
        /// 「つなぐ先」の共通の設定（一度でも保存したときだけ）。
        case shared
    }

    var defaults: UserDefaults = .standard
    /// キーチェーン（nil なら、ほかの置き場所の合言葉は読まない。テスト用）。
    var secrets: (any ConnectionSecretStore)? = KeychainConnectionSecretStore()
    /// AI の合言葉の置き場所（AISettingsStore.load に渡されたもの。nil なら secrets から読む）。
    var aiSecrets: (any AISecretStore)?
    var builtIn: HomeServerDefaults = .bundled

    /// 機能ごとの、読む置き場所の順（先頭がその機能の置き場所）。
    nonisolated static func order(for service: ConnectionService) -> [Place] {
        switch service {
        case .ai: [.ai, .shared, .homeServer, .sync, .secretary]
        case .homeServer: [.homeServer, .shared, .ai, .sync, .secretary]
        case .sync: [.sync, .shared, .ai, .homeServer, .secretary]
        case .secretary: [.secretary, .shared, .sync, .homeServer, .ai]
        }
    }

    /// その機能が使う値。
    func endpoint(for service: ConnectionService) -> HomeServerEndpoint {
        HomeServerResolution.resolve(sources(for: service), builtIn: builtIn)
    }

    /// 読む置き場所の値（先頭がその機能の値）。
    func sources(for service: ConnectionService) -> [ConnectionValues] {
        let places = Self.order(for: service)
        let needsAI = service.usesAIToken
        let needsKey = service.usesServerKey
        let own = read(places[0], wantAI: needsAI, wantKey: needsKey)
        let wantAI = needsAI && own.aiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let wantKey = needsKey && own.serverKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return [own] + places.dropFirst().map { read($0, wantAI: wantAI, wantKey: wantKey) }
    }

    /// 1つの置き場所を読む（合言葉は要るときだけ）。
    func read(_ place: Place, wantAI: Bool, wantKey: Bool) -> ConnectionValues {
        func secret(_ service: String, _ account: String, _ want: Bool) -> String {
            guard want, let secrets else { return "" }
            return secrets.read(service: service, account: account)
        }
        switch place {
        case .ai:
            var token = ""
            if wantAI {
                if let aiSecrets {
                    token = aiSecrets.string(for: AISettingsStore.tokenAccount) ?? ""
                } else {
                    token = secret(KeychainSecretStore.standard.service, AISettingsStore.tokenAccount, true)
                }
            }
            return ConnectionValues(
                address: defaults.string(forKey: AISettingsStore.baseURLKey) ?? "",
                backupAddress: defaults.string(forKey: AISettingsStore.alternateURLKey) ?? "",
                aiToken: token,
                rootCertificatePEM: defaults.string(forKey: AISettingsStore.certificateKey) ?? ""
            )
        case .sync:
            let config = HomeSyncConfig.load(defaults)
            return ConnectionValues(
                address: config.cleanAddresses.first ?? "",
                backupAddress: config.cleanAddresses.dropFirst().joined(separator: ", "),
                serverKey: secret(HomeSyncKeychain.service, HomeSyncKeychain.syncKeyAccount, wantKey),
                rootCertificatePEM: config.rootCertificatePEM
            )
        case .secretary:
            return ConnectionValues(
                address: defaults.string(forKey: SecretaryConnectionSettings.urlKey) ?? "",
                serverKey: secret(SecretaryConnectionSettings.keychainService, SecretaryConnectionSettings.keychainAccount, wantKey)
            )
        case .homeServer:
            return ConnectionValues(
                address: defaults.string(forKey: NotifyServerSettings.baseURLKey) ?? "",
                serverKey: secret(NotifyKeychain.service, NotifyServerSettings.syncKeyAccount, wantKey),
                aiToken: secret(NotifyKeychain.service, NotifyServerSettings.aiTokenAccount, wantAI)
            )
        case .shared:
            guard defaults.object(forKey: ConnectionSettingsStore.versionKey) != nil else { return ConnectionValues() }
            return ConnectionValues(
                address: defaults.string(forKey: ConnectionSettingsStore.sharedAddressKey) ?? "",
                backupAddress: defaults.string(forKey: ConnectionSettingsStore.sharedBackupKey) ?? "",
                serverKey: secret(ConnectionSettingsStore.keychainService, ConnectionSettingsStore.serverKeyAccount, wantKey),
                aiToken: secret(ConnectionSettingsStore.keychainService, ConnectionSettingsStore.aiTokenAccount, wantAI),
                rootCertificatePEM: defaults.string(forKey: ConnectionSettingsStore.sharedCertificateKey) ?? ""
            )
        }
    }
}
