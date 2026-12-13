import Foundation

// 「接続を確かめる」。機能ごとに、今までの通信の部分（同期の testConnection・AIClient の送り口・
// 秘書の kv の通り道・朝の音声の NotifyHomeServerClient）で1回だけ軽く問い合わせ、✓/✕ と短い理由を返す。
// どれもルート証明書でも確かめ、家の LAN と VPN のアドレスを順に試す（それぞれの機能と同じ）。
// 合言葉は送るだけで、答えにも記録にも出さない。

/// 1つの機能の確かめの結果。
struct ConnectionCheckResult: Equatable, Sendable {
    var ok: Bool
    /// 行に出す短い文。
    var message: String
    /// つながらない理由（分かるとき）。詳しい文（原因とすること）はここから作る。
    var problem: HomeServerProblem?

    static let connected = ConnectionCheckResult(ok: true, message: "つながりました")

    init(ok: Bool, message: String, problem: HomeServerProblem? = nil) {
        self.ok = ok
        self.message = message
        self.problem = problem
    }

    /// 理由から作る（行には短い文）。
    init(problem: HomeServerProblem) {
        self.init(ok: false, message: problem.shortMessage, problem: problem)
    }

    /// 詳しい文（原因とすること。ネットの様子に合わせる）。
    func detail(situation: HomeNetworkSituation) -> String {
        if ok { return message }
        return problem?.message(situation: situation) ?? message
    }
}

/// 返事の読み方（純粋な部分。テストする）。
enum ConnectionCheck {
    /// 問い合わせる前に、足りないものを言う（そろっていれば nil）。
    nonisolated static func precheck(_ values: ConnectionValues, service: ConnectionService) -> ConnectionCheckResult? {
        let v = values.limited(to: service)
        if let invalid = v.invalidAddress {
            return ConnectionCheckResult(ok: false, message: "アドレスの形が正しくありません（\(invalid)）", problem: .badAddress)
        }
        let missing = ConnectionSettings.missing(v, service: service)
        guard !missing.isEmpty else { return nil }
        return ConnectionCheckResult(problem: .missing(missing))
    }

    /// その機能の問い合わせで送る合言葉。
    nonisolated static func passphrase(for service: ConnectionService) -> HomeServerPassphrase {
        service == .ai ? .aiToken : .serverKey
    }

    /// HTTP の状態の番号を、短い理由にする。
    /// AI 中継には中身の無い依頼（`{}`）を送るので、400/405/422 は「届いて、合言葉も通った」とみなす。
    nonisolated static func describe(status: Int, service: ConnectionService) -> ConnectionCheckResult {
        if service == .ai, [400, 405, 422].contains(status) { return .connected }
        guard let problem = HomeServerProblem.from(status: status, passphrase: passphrase(for: service)) else {
            return .connected
        }
        return ConnectionCheckResult(problem: problem)
    }

    /// 通信の失敗を、短い理由にする。
    nonisolated static func describe(error: Error, service: ConnectionService = .sync) -> ConnectionCheckResult {
        ConnectionCheckResult(problem: HomeServerProblem.classify(error, passphrase: passphrase(for: service)) ?? .unreachable)
    }

    /// 2つの確かめ（朝の音声と Podcast）をまとめる。
    nonisolated static func combine(_ parts: [(label: String, result: ConnectionCheckResult)]) -> ConnectionCheckResult {
        guard !parts.isEmpty else { return ConnectionCheckResult(problem: .missing(["合言葉"])) }
        if parts.allSatisfy({ $0.result.ok }) { return .connected }
        if parts.count == 1 { return parts[0].result }
        // どちらも同じ理由（家のサーバーに届かない など）なら、1つにする。
        if let first = parts[0].result.problem, parts.allSatisfy({ !$0.result.ok && $0.result.problem == first }) {
            return parts[0].result
        }
        let text = parts.map { "\($0.label): \($0.result.ok ? "つながりました" : $0.result.message)" }
            .joined(separator: "／")
        return ConnectionCheckResult(ok: false, message: text, problem: parts.first { !$0.result.ok }?.result.problem)
    }

    /// 確かめた結果のうち、道（家の Wi-Fi・VPN・ネット）の同じ理由で全部だめなとき、その理由（まとめて1つ出す）。
    /// 足りない欄で確かめなかった機能は数えない。2つ以上がだめで、つながった機能が1つも無いときだけ。
    nonisolated static func commonNetworkProblem(_ results: [ConnectionCheckResult],
                                                 situation: HomeNetworkSituation) -> HomeServerProblem? {
        let tried = results.filter { result in
            if case .missing? = result.problem { return false }
            return true
        }
        guard tried.count >= 2, !tried.contains(where: \.ok) else { return nil }
        let groups = tried.map { $0.problem?.networkGroup(situation: situation) }
        guard let first = groups.first ?? nil, groups.allSatisfy({ $0 == first }) else { return nil }
        return first
    }
}

/// 本物の問い合わせ。
@MainActor
enum ConnectionChecker {
    /// kv を1行だけ読む道（同期の確かめと同じ）。
    static let kvProbePath = "/api/collections/kv/records?perPage=1&skipTotal=1"

    /// 1つの機能を確かめる（足りないものがあれば、問い合わせずに ✕）。
    /// 空の欄は、それぞれの機能が使うのと同じく組み込みの値（HomeServerDefaults）で確かめる。
    static func check(_ service: ConnectionService, values: ConnectionValues,
                      builtIn: HomeServerDefaults = .bundled) async -> ConnectionCheckResult {
        let v = builtIn.applied(to: values, for: service)
        if let problem = ConnectionCheck.precheck(v, service: service) { return problem }
        switch service {
        case .sync: return await checkSync(v)
        case .ai: return await checkAI(v)
        case .secretary: return await checkSecretary(v, route: route(values, service: service, builtIn: builtIn))
        case .homeServer: return await checkHomeServer(v, route: route(values, service: service, builtIn: builtIn))
        }
    }

    /// 秘書・朝の音声の確かめに使うアドレスとルート証明書（それぞれの機能が使うのと同じく、
    /// 組み込みのアドレスも試し、入れた証明書・同じサーバーのほかの機能の証明書・組み込みの証明書で確かめる）。
    static func route(_ values: ConnectionValues, service: ConnectionService,
                      builtIn: HomeServerDefaults) -> (addresses: [String], rootCertificatePEM: String) {
        let typed = values.normalized
        let addresses = builtIn.addresses(saved: [typed.address] + typed.backupList)
        let saved = HomeServerSettingsResolver(builtIn: builtIn).endpoint(for: service).rootCertificatePEM
        let pem = [typed.rootCertificatePEM, saved].filter { !$0.isEmpty }.joined(separator: "\n")
        return (addresses, builtIn.certificates(saved: pem))
    }

    private static func checkSync(_ v: ConnectionValues) async -> ConnectionCheckResult {
        let problem = await HomeSyncController.testConnectionProblem(
            addresses: [v.address] + v.backupList, rootCertificatePEM: v.rootCertificatePEM, syncKey: v.serverKey)
        return problem.map { ConnectionCheckResult(problem: $0) } ?? .connected
    }

    private static func checkAI(_ v: ConnectionValues) async -> ConnectionCheckResult {
        let settings = AIServerSettings(baseURL: v.address, alternateURL: v.backupAddress, token: v.aiToken,
                                        rootCertificatePEM: v.rootCertificatePEM)
        let client = AIClient(settings: settings)
        var last = ConnectionCheckResult(problem: .unreachable)
        for base in settings.bases(lastWorking: nil) {
            guard var request = client.urlRequest(base: base, body: Data("{}".utf8), stream: false, timeout: 0) else { continue }
            request.timeoutInterval = 15
            do {
                let response = try await client.transport.send(request)
                return ConnectionCheck.describe(status: response.statusCode, service: .ai)
            } catch {
                last = ConnectionCheck.describe(error: error, service: .ai)
            }
        }
        return last
    }

    private static func checkSecretary(_ v: ConnectionValues,
                                       route: (addresses: [String], rootCertificatePEM: String)) async -> ConnectionCheckResult {
        let urls = route.addresses.compactMap(SecretaryConnectionSettings.validURL)
        guard !urls.isEmpty else {
            return ConnectionCheckResult(problem: .badAddress)
        }
        let transport = HomeKVSecretaryTransport(baseURLs: urls, passphrase: v.serverKey,
                                                 device: SecretaryConnectionSettings.deviceID,
                                                 rootCertificatePEM: route.rootCertificatePEM)
        do {
            _ = try await transport.listKv(prefix: SecretaryService.prefix, limit: 1)
            return .connected
        } catch {
            return ConnectionCheck.describe(error: error, service: .secretary)
        }
    }

    private static func checkHomeServer(_ v: ConnectionValues,
                                        route: (addresses: [String], rootCertificatePEM: String)) async -> ConnectionCheckResult {
        let client = NotifyHomeServerClient(settings: NotifyServerSettings(
            baseURL: route.addresses.first ?? v.address, aiToken: v.aiToken, syncKey: v.serverKey,
            alternateURLs: Array(route.addresses.dropFirst()), rootCertificatePEM: route.rootCertificatePEM))
        let serverKey = v.serverKey
        var parts: [(label: String, result: ConnectionCheckResult)] = []
        if !serverKey.isEmpty {
            let morning = await homeServerProbe(service: .sync) {
                try await client.request("GET", ConnectionChecker.kvProbePath, headers: ["X-Printnote-Key": serverKey],
                                         timeout: 15, bearer: false)
            }
            parts.append((label: "朝の音声", result: morning))
        }
        if !v.aiToken.isEmpty {
            let podcast = await homeServerProbe(service: .ai) {
                try await client.request("POST", AIClient.generatePath, body: Data("{}".utf8),
                                         contentType: "application/json", timeout: 15, bearer: true)
            }
            parts.append((label: "Podcast", result: podcast))
        }
        return ConnectionCheck.combine(parts)
    }

    private static func homeServerProbe(
        service: ConnectionService,
        _ call: () async throws -> NotifyServerResponse
    ) async -> ConnectionCheckResult {
        do {
            let response = try await call()
            return ConnectionCheck.describe(status: response.statusCode, service: service)
        } catch let error as NotifyServerError {
            if let problem = error.problem { return ConnectionCheckResult(problem: problem) }
            return ConnectionCheckResult(ok: false, message: error.message)
        } catch {
            return ConnectionCheck.describe(error: error, service: service)
        }
    }
}
