import Foundation
import Security

/// URLSession で家のサーバーへ送る。
/// - アドレスは複数（家の LAN と WireGuard など）。つながらない・証明書を確かめられないときは次を試し、
///   最後につながったものを先に使う。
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
        let session = self.session!
        let (data, status) = try await perform(request) { urlRequest in
            try await session.data(for: urlRequest)
        }
        return HomeHTTPResponse(status: status, body: data)
    }

    /// 本文をファイルから送る（URLSession がファイルから少しずつ読むので、メモリに全部は載せない）。
    func send(_ request: HomeHTTPRequest, bodyFile: URL) async throws -> HomeHTTPResponse {
        let session = self.session!
        var withoutBody = request
        withoutBody.body = nil
        let (data, status) = try await perform(withoutBody) { urlRequest in
            try await session.upload(for: urlRequest, fromFile: bodyFile)
        }
        return HomeHTTPResponse(status: status, body: data)
    }

    /// 応答をファイルに受け取る（URLSession が一時ファイルに書く）。2xx なら destination へ移す。
    func download(_ request: HomeHTTPRequest, to destination: URL) async throws -> HomeHTTPResponse {
        let session = self.session!
        let (temporary, status) = try await perform(request) { urlRequest in
            try await session.download(for: urlRequest)
        }
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temporary) }
        guard (200..<300).contains(status) else {
            // エラーの文は小さいので読む。
            return HomeHTTPResponse(status: status, body: (try? Data(contentsOf: temporary)) ?? Data())
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
        }
        return HomeHTTPResponse(status: status, body: Data())
    }

    /// アドレスを順に試して1回送る（つながらなければ次のアドレスへ）。operation の結果と HTTP の状態を返す。
    private func perform<T>(_ request: HomeHTTPRequest,
                            _ operation: (URLRequest) async throws -> (T, URLResponse)) async throws -> (T, Int) {
        let list = orderedBases()
        guard !list.isEmpty else { throw HomeSyncError.notConfigured }
        var lastError: HomeSyncError = .notConfigured
        // 証明書を確かめられないアドレスがあったか（全部だめなら、これを知らせる）。
        var certificateFailed = false
        for (i, base) in list.enumerated() {
            guard let url = URL(string: base + request.path) else {
                lastError = .unreachable("\(base) のアドレスが正しくありません")
                continue
            }
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = request.method
            urlRequest.timeoutInterval = request.timeout
            for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
            if let body = request.body { urlRequest.httpBody = body }
            if let type = request.contentType { urlRequest.setValue(type, forHTTPHeaderField: "Content-Type") }
            do {
                let (value, response) = try await operation(urlRequest)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                lock.withLock { lastWorking = base }
                return (value, status)
            } catch let error as URLError {
                switch error.code {
                case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                     .serverCertificateHasUnknownRoot, .secureConnectionFailed, .clientCertificateRejected,
                     .cancelled:
                    // 下の確かめで証明書を断ったときも .cancelled になる。本当の取り消しと見分ける。
                    if Task.isCancelled { throw CancellationError() }
                    // 外の Wi-Fi で、家の LAN のアドレスに別の機械が答えたときなど。次のアドレスを試す
                    // （断った相手には、合言葉も本文も送られていない）。
                    certificateFailed = true
                    if i == list.count - 1 { throw HomeSyncError.certificate }
                case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                     .notConnectedToInternet, .badURL, .unsupportedURL, .internationalRoamingOff,
                     .dataNotAllowed, .callIsActive:
                    lastError = .unreachable(error.localizedDescription)
                    if i == list.count - 1 { throw certificateFailed ? HomeSyncError.certificate : lastError }
                case .timedOut:
                    // まだ1つも答えていないなら、別のアドレスを試す。
                    lastError = .timeout
                    if i == list.count - 1 { throw certificateFailed ? HomeSyncError.certificate : lastError }
                default:
                    throw certificateFailed ? HomeSyncError.certificate : HomeSyncError.unreachable(error.localizedDescription)
                }
            }
        }
        throw certificateFailed ? HomeSyncError.certificate : lastError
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

// MARK: 変わったらすぐ知らせる（SSE。Sync/HomeRealtime.swift）

extension URLSessionHomeTransport: HomeEventStreamTransport {
    /// GET の応答を SSE として少しずつ読み、知らせを順に流す。
    /// アドレスの試し方・証明書の確かめ方は、ふつうの送受信と同じ。request.timeout は「何も届かない間」の上限。
    func eventStream(_ request: HomeHTTPRequest) -> AsyncThrowingStream<SSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let session = self.session!
                    let (bytes, status) = try await self.perform(request) { urlRequest in
                        try await session.bytes(for: urlRequest)
                    }
                    guard (200..<300).contains(status) else {
                        throw HomeSyncError.server(status: status, message: "realtime につなげませんでした(\(status))")
                    }
                    var parser = SSEParser()
                    for try await byte in bytes {
                        if let event = parser.feed(byte) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
