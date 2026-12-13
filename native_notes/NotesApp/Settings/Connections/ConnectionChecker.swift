import Foundation

// 「接続を確かめる」。機能ごとに、今までの通信の部分（同期の testConnection・AIClient の送り口・
// 秘書の kv の通り道・朝の音声の NotifyHomeServerClient）で1回だけ軽く問い合わせ、✓/✕ と短い理由を返す。
// どれもルート証明書でも確かめ、家の LAN と VPN のアドレスを順に試す（それぞれの機能と同じ）。
// 合言葉は送るだけで、答えにも記録にも出さない。

/// 1つの機能の確かめの結果。
struct ConnectionCheckResult: Equatable, Sendable {
    var ok: Bool
    var message: String

    static let connected = ConnectionCheckResult(ok: true, message: "つながりました")
}

/// 返事の読み方（純粋な部分。テストする）。
enum ConnectionCheck {
    /// 問い合わせる前に、足りないものを言う（そろっていれば nil）。
    nonisolated static func precheck(_ values: ConnectionValues, service: ConnectionService) -> ConnectionCheckResult? {
        let v = values.limited(to: service)
        if let invalid = v.invalidAddress {
            return ConnectionCheckResult(ok: false, message: "アドレスの形が正しくありません（\(invalid)）")
        }
        let missing = ConnectionSettings.missing(v, service: service)
        guard !missing.isEmpty else { return nil }
        return ConnectionCheckResult(ok: false, message: missing.joined(separator: "と") + "が入っていません")
    }

    /// HTTP の状態の番号を、短い理由にする。
    /// AI 中継には中身の無い依頼（`{}`）を送るので、400/405/422 は「届いて、合言葉も通った」とみなす。
    nonisolated static func describe(status: Int, service: ConnectionService) -> ConnectionCheckResult {
        if service == .ai, [400, 405, 422].contains(status) { return .connected }
        switch status {
        case 200..<300:
            return .connected
        case 401, 403:
            return ConnectionCheckResult(ok: false, message: "サーバーにはつながりましたが、合言葉が違います")
        case 404:
            return ConnectionCheckResult(ok: false, message: "サーバーにはつながりましたが、置き場が見つかりません（アドレスとポートを確認）")
        case 500..<600:
            return ConnectionCheckResult(ok: false, message: "サーバーのエラーです（\(status)）")
        case 0:
            return ConnectionCheckResult(ok: false, message: "サーバーから返事がありません")
        default:
            return ConnectionCheckResult(ok: false, message: "思わぬ返事です（\(status)）")
        }
    }

    /// 通信の失敗を、短い理由にする。
    nonisolated static func describe(error: Error) -> ConnectionCheckResult {
        if let url = error as? URLError {
            switch url.code {
            case .timedOut:
                return ConnectionCheckResult(ok: false, message: "時間内に返事がありません")
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected:
                return ConnectionCheckResult(ok: false, message: "サーバーの証明書を確かめられません（ルート証明書を確認）")
            case .notConnectedToInternet:
                return ConnectionCheckResult(ok: false, message: "この端末がネットにつながっていません")
            case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed:
                return ConnectionCheckResult(ok: false, message: "サーバーにつながりません（家のWi-FiかVPNを確認）")
            case .badURL, .unsupportedURL:
                return ConnectionCheckResult(ok: false, message: "アドレスの形が正しくありません")
            default:
                return ConnectionCheckResult(ok: false, message: "サーバーにつながりません")
            }
        }
        if let secretary = error as? SecretaryTransportError, case .badResponse(let code, _) = secretary {
            return describe(status: code, service: .secretary)
        }
        if let ai = error as? AIError {
            switch ai {
            case .certificate: return describe(error: URLError(.serverCertificateUntrusted))
            case .timeout: return describe(error: URLError(.timedOut))
            default: break
            }
        }
        return ConnectionCheckResult(ok: false, message: "サーバーにつながりません")
    }

    /// 2つの確かめ（朝の音声と Podcast）をまとめる。
    nonisolated static func combine(_ parts: [(label: String, result: ConnectionCheckResult)]) -> ConnectionCheckResult {
        guard !parts.isEmpty else { return ConnectionCheckResult(ok: false, message: "合言葉が入っていません") }
        if parts.allSatisfy({ $0.result.ok }) { return .connected }
        if parts.count == 1 { return parts[0].result }
        let text = parts.map { "\($0.label): \($0.result.ok ? "つながりました" : $0.result.message)" }
            .joined(separator: "／")
        return ConnectionCheckResult(ok: false, message: text)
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
        let result = await HomeSyncController.testConnection(
            addresses: [v.address] + v.backupList, rootCertificatePEM: v.rootCertificatePEM, syncKey: v.serverKey)
        return ConnectionCheckResult(ok: result.ok, message: result.message)
    }

    private static func checkAI(_ v: ConnectionValues) async -> ConnectionCheckResult {
        let settings = AIServerSettings(baseURL: v.address, alternateURL: v.backupAddress, token: v.aiToken,
                                        rootCertificatePEM: v.rootCertificatePEM)
        let client = AIClient(settings: settings)
        var last = ConnectionCheckResult(ok: false, message: "サーバーにつながりません")
        for base in settings.bases(lastWorking: nil) {
            guard var request = client.urlRequest(base: base, body: Data("{}".utf8), stream: false, timeout: 0) else { continue }
            request.timeoutInterval = 15
            do {
                let response = try await client.transport.send(request)
                return ConnectionCheck.describe(status: response.statusCode, service: .ai)
            } catch {
                last = ConnectionCheck.describe(error: error)
            }
        }
        return last
    }

    private static func checkSecretary(_ v: ConnectionValues,
                                       route: (addresses: [String], rootCertificatePEM: String)) async -> ConnectionCheckResult {
        let urls = route.addresses.compactMap(SecretaryConnectionSettings.validURL)
        guard !urls.isEmpty else {
            return ConnectionCheckResult(ok: false, message: "アドレスの形が正しくありません")
        }
        let transport = HomeKVSecretaryTransport(baseURLs: urls, passphrase: v.serverKey,
                                                 device: SecretaryConnectionSettings.deviceID,
                                                 rootCertificatePEM: route.rootCertificatePEM)
        do {
            _ = try await transport.listKv(prefix: SecretaryService.prefix, limit: 1)
            return .connected
        } catch {
            return ConnectionCheck.describe(error: error)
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
            return ConnectionCheckResult(ok: false, message: error.message)
        } catch {
            return ConnectionCheck.describe(error: error)
        }
    }
}
