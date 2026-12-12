import Foundation
import Security

/// URLSession で家のサーバーへ送る。
/// - アドレスは複数（家の LAN と WireGuard など）。つながらなければ次を試し、最後につながったものを先に使う。
/// - 自己署名（Caddy の内部 CA）のときは、設定に貼り付けたルート証明書（PEM）で確かめる。
final class URLSessionHomeTransport: NSObject, HomeHTTPTransport, URLSessionDelegate, @unchecked Sendable {
    private let bases: [String]
    private let anchors: [SecCertificate]
    private let anchorHosts: Set<String>
    private let lock = NSLock()
    private var lastWorking: String?
    private var session: URLSession!

    /// - Parameters:
    ///   - addresses: 例 `https://<サーバー>:<ポート>`。空の行は捨てる。
    ///   - rootCertificatePEM: 端末に入れていないルート証明書（無ければ空）。
    init(addresses: [String], rootCertificatePEM: String = "") {
        bases = Self.cleanAddresses(addresses)
        anchors = Self.certificates(fromPEM: rootCertificatePEM)
        anchorHosts = Set(bases.compactMap { URL(string: $0)?.host?.lowercased() })
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    /// 末尾の / を取り、空と重複を捨てる。
    static func cleanAddresses(_ addresses: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for raw in addresses {
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while text.hasSuffix("/") { text.removeLast() }
            if text.isEmpty || !seen.insert(text).inserted { continue }
            out.append(text)
        }
        return out
    }

    /// PEM（BEGIN/END CERTIFICATE の塊。改行が無くても読む）から証明書を作る。
    static func certificates(fromPEM pem: String) -> [SecCertificate] {
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        var result: [SecCertificate] = []
        for block in pem.components(separatedBy: end) {
            guard let range = block.range(of: begin) else { continue }
            let body = block[range.upperBound...].filter { !$0.isWhitespace }
            guard let der = Data(base64Encoded: String(body)),
                  let cert = SecCertificateCreateWithData(nil, der as CFData) else { continue }
            result.append(cert)
        }
        return result
    }

    /// 今使うアドレスの順（最後につながったものを先に）。
    func orderedBases() -> [String] {
        let last = lock.withLock { lastWorking }
        guard let last, let i = bases.firstIndex(of: last), i > 0 else { return bases }
        var list = bases
        list.remove(at: i)
        list.insert(last, at: 0)
        return list
    }

    /// 今使うサーバーのアドレス。
    var preferredBase: String? { orderedBases().first }

    func send(_ request: HomeHTTPRequest) async throws -> HomeHTTPResponse {
        let list = orderedBases()
        guard !list.isEmpty else { throw HomeSyncError.notConfigured }
        var lastError: HomeSyncError = .notConfigured
        for (i, base) in list.enumerated() {
            guard let url = URL(string: base + request.path) else {
                lastError = .unreachable("\(base) のアドレスが正しくありません")
                continue
            }
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = request.method
            urlRequest.timeoutInterval = request.timeout
            for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
            if let body = request.body {
                urlRequest.httpBody = body
                if let type = request.contentType { urlRequest.setValue(type, forHTTPHeaderField: "Content-Type") }
            }
            do {
                let (data, response) = try await session.data(for: urlRequest)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                lock.withLock { lastWorking = base }
                return HomeHTTPResponse(status: status, body: data)
            } catch let error as URLError {
                switch error.code {
                case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                     .serverCertificateHasUnknownRoot, .secureConnectionFailed, .clientCertificateRejected:
                    throw HomeSyncError.certificate
                case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                     .notConnectedToInternet, .badURL, .unsupportedURL, .internationalRoamingOff,
                     .dataNotAllowed, .callIsActive:
                    lastError = .unreachable(error.localizedDescription)
                    if i == list.count - 1 { throw lastError }
                case .timedOut:
                    // まだ1つも答えていないなら、別のアドレスを試す。
                    lastError = .timeout
                    if i == list.count - 1 { throw lastError }
                case .cancelled:
                    throw CancellationError()
                default:
                    throw HomeSyncError.unreachable(error.localizedDescription)
                }
            }
        }
        throw lastError
    }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              !anchors.isEmpty,
              anchorHosts.contains(challenge.protectionSpace.host.lowercased()) else {
            return (.performDefaultHandling, nil)
        }
        // 貼り付けたルート証明書と、端末が信頼している証明書の両方で確かめる。
        SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, false)
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}
