import CryptoKit
import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

// AI の通信（今のアプリの claude_service.dart の `_ask` と home_server.dart の HomeServerClient と同じ働き）。
//
// 今のアプリは Claude の API を直接呼ばず、自宅サーバーの AI 中継（ai-bridge）の `POST /ai/generate` に
// 依頼文とページの画像（長辺1568px の JPEG を base64）を送る。認証は「合言葉」を `Authorization: Bearer` で付ける。
// 回答を書かれていく途中から受け取るときは `stream: true` を送り、Server-Sent Events（`data: {"delta": …}`、
// 最後に `{"done": true, "text": …}`、失敗は `{"error": …}`）を読む。サーバーが会話を覚えていないと 409。
//
// サーバーのアドレス・合言葉・ルート証明書は、本人が設定で入れる。合言葉はキーチェーンに置く。
// 入れていない欄は、「つなぐ先」の共通の設定・同じサーバーのほかの機能の値、それも無ければ
// アプリに組み込んだ値（HomeServerDefaults。無ければ空）を使う（Settings/HomeServerConnection.swift）。
// 単語帳・クイズ・暗記マーカーの候補・目次・予定づくり・採点などほかの AI の機能も、この AIClient を共有して使う。

// MARK: - 設定

/// 自宅サーバーの AI 中継への接続設定（端末ごと）。
struct AIServerSettings: Equatable, Sendable {
    /// 例: https://（自宅サーバーのアドレス）（本人が入れる。既定は空）。
    var baseURL = ""
    /// もう1つのアドレス（家の LAN と VPN など）。つながらなければこちらを試す。空なら使わない。
    var alternateURL = ""
    /// AI 中継の合言葉（キーチェーンに保存）。
    var token = ""
    /// 自己署名の証明書を確かめるルート証明書（PEM）。端末に入れていないときだけ使う。
    var rootCertificatePEM = ""
    /// 3つ目からのアドレス（組み込みのアドレスの一覧から足したもの。保存はしない）。
    var extraURLs: [String] = []

    var hasAI: Bool { !Self.clean(baseURL).isEmpty && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// 試す順のアドレス（末尾の / は外す）。最後につながったものを先にする。
    func bases(lastWorking: String?) -> [String] {
        var result: [String] = []
        for url in [baseURL, alternateURL] + extraURLs {
            let c = Self.clean(url)
            if !c.isEmpty, !result.contains(c) { result.append(c) }
        }
        if let lastWorking, let index = result.firstIndex(of: lastWorking), index > 0 {
            result.remove(at: index)
            result.insert(lastWorking, at: 0)
        }
        return result
    }

    nonisolated static func clean(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

/// 合言葉などの秘密を置く場所（本物はキーチェーン。テストでは差し替える）。
protocol AISecretStore: Sendable {
    func string(for account: String) -> String?
    func set(_ value: String?, for account: String)
}

/// キーチェーン（汎用パスワード）。
struct KeychainSecretStore: AISecretStore {
    let service: String

    static let standard = KeychainSecretStore(service: "PrintNoteNotes.ai")

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func string(for account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String?, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// 設定の保存（アドレスと証明書は UserDefaults、合言葉はキーチェーン）。
enum AISettingsStore {
    static let baseURLKey = "notes.ai.baseURL"
    static let alternateURLKey = "notes.ai.alternateURL"
    static let certificateKey = "notes.ai.rootCertificatePEM"
    static let tokenAccount = "aiToken"

    /// 保存したら知らせる（開いたままの画面が「未設定」の表示を読み直すため）。
    static let didChange = Notification.Name("AISettingsStore.didChange")

    /// 使う設定。AI の設定に入れた値が先。空の欄は「つなぐ先」の共通の設定・同じサーバーのほかの機能
    /// （朝の音声・Podcast・同期・秘書）の値、それも無ければ組み込みの値（HomeServerSettingsResolver）。
    /// だから AI を使う機能はどれも、この1つを読めば同じ値になる。
    static func load(defaults: UserDefaults = .standard, secrets: any AISecretStore = KeychainSecretStore.standard,
                     builtIn: HomeServerDefaults = .bundled) -> AIServerSettings {
        HomeServerSettingsResolver(defaults: defaults, secrets: connectionSecrets(for: secrets),
                                   aiSecrets: secrets, builtIn: builtIn)
            .endpoint(for: .ai).aiSettings
    }

    /// ほかの置き場所の合言葉を読む口。本物のキーチェーンのときだけ（テストの偽物を渡したときは読まない）。
    static func connectionSecrets(for secrets: any AISecretStore) -> (any ConnectionSecretStore)? {
        if let wrapped = secrets as? ConnectionAISecrets { return wrapped.store }
        if secrets is KeychainSecretStore { return KeychainConnectionSecretStore() }
        return nil
    }

    /// 保存した値だけ（設定の画面と「つなぐ先」が使う。組み込みの値は混ぜない）。
    static func loadStored(defaults: UserDefaults = .standard, secrets: any AISecretStore = KeychainSecretStore.standard) -> AIServerSettings {
        AIServerSettings(
            baseURL: defaults.string(forKey: baseURLKey) ?? "",
            alternateURL: defaults.string(forKey: alternateURLKey) ?? "",
            token: secrets.string(for: tokenAccount) ?? "",
            rootCertificatePEM: defaults.string(forKey: certificateKey) ?? ""
        )
    }

    static func save(_ settings: AIServerSettings, defaults: UserDefaults = .standard, secrets: any AISecretStore = KeychainSecretStore.standard) {
        defaults.set(AIServerSettings.clean(settings.baseURL), forKey: baseURLKey)
        defaults.set(AIServerSettings.clean(settings.alternateURL), forKey: alternateURLKey)
        defaults.set(settings.rootCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines), forKey: certificateKey)
        secrets.set(settings.token.trimmingCharacters(in: .whitespacesAndNewlines), for: tokenAccount)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

// MARK: - 失敗

enum AIError: LocalizedError, Equatable {
    /// URL か合言葉が入っていない。
    case notConfigured
    case unreachable(String)
    /// サーバーは見つかったが受け付けない（止まっている・ポート番号が違う。家の外なら届いていないことも）。
    case refused
    case certificate
    case timeout
    case server(status: Int, message: String?)
    /// サーバーが会話を覚えていない（409）。画像と履歴をつけて送り直す。
    case sessionExpired
    case unreadableAnswer
    /// AI 中継が `{"error": …}` を返した。
    case failed(String)

    // 家のサーバーの問題は HomeServerProblem の文（原因とすること。ネットの様子に合わせる）。
    var errorDescription: String? {
        switch self {
        case .notConfigured:
            "AIを使うには、家のサーバーのアドレスと「AIの合言葉」が要ります。設定の「つなぐ先」で入れてください。"
        case .unreachable(let detail):
            detail == Self.badURLDetail ? HomeServerProblem.badAddress.currentMessage : HomeServerProblem.unreachable.currentMessage
        case .refused: HomeServerProblem.refused.currentMessage
        case .certificate: HomeServerProblem.certificate.currentMessage
        case .timeout: HomeServerProblem.timeout.currentMessage
        case .server(let status, let message):
            switch status {
            case 401, 403: HomeServerProblem.wrongPassphrase(.aiToken).currentMessage
            case 503: "サーバーが別の提案を処理中です。少し待ってからもう一度試してください"
            case 504: "Claudeの応答が時間内に返りませんでした"
            default: "AIの呼び出しに失敗しました（\(status)）" + (message.map { ": \($0)" } ?? "")
            }
        case .sessionExpired: "会話の続きが見つかりませんでした"
        case .unreadableAnswer: "Claudeの回答を読み取れませんでした"
        case .failed(let message): message
        }
    }

    /// アドレスの形が正しくないとき（.unreachable の中身）。
    static let badURLDetail = "URLが正しくありません"

    /// 次のアドレス（家の LAN と VPN）を試す価値がある失敗か。
    /// 証明書の失敗も試す（外の Wi-Fi で、家の LAN のアドレスに別の機械が答えたとき。HomeServerFallback と同じ）。
    var triesNextAddress: Bool {
        switch self {
        case .unreachable, .refused, .certificate: true
        default: false
        }
    }
}

// MARK: - 依頼

/// 会話の1件（サーバーに渡す形。role は "user" か "model"）。
struct AIHistoryTurn: Equatable, Sendable {
    var role: String
    var text: String
}

/// `POST /ai/generate` に送る中身。キーは今のアプリと同じ。
struct AIGenerateRequest: Sendable {
    enum Model: String, Sendable {
        /// 軽いモデル（翻訳・文字の書き出しなど）。
        case haiku
        /// 速いモデル（問題づくり・学習ガイド・編集など）。
        case sonnet
    }

    var prompt: String
    /// 長辺1568px 以内の JPEG。
    var images: [Data] = []
    var history: [AIHistoryTurn] = []
    var json = false
    var schema = ""
    var model: Model?
    /// サーバー側の時間の上限（秒）。
    var timeout: TimeInterval = 180
    // 書かれていく途中から受け取るとき（チャット・編集）。
    var stream = false
    /// 2問目から（サーバーが会話を覚えているとき）に使う依頼文。
    var followup: String?
    /// 会話の鍵（同じノートの会話を続けるため）。
    var session: String?
    /// 短いシステム指示・道具なしで呼ぶ。
    var lean = false
    /// 会話を新しく始める（画像と履歴をつけて送り直すとき）。
    var fresh = false

    /// 送る JSON（今のアプリの `_ask`・`askAboutDocument`・`NoteAiEditor.ask` と同じキーの並び）。
    func jsonObject() -> [String: Any] {
        var body: [String: Any] = [
            "prompt": prompt,
            "images": images.map { ["mediaType": "image/jpeg", "data": $0.base64EncodedString()] },
            "timeout": Int(timeout),
        ]
        if !history.isEmpty { body["history"] = history.map { ["role": $0.role, "text": $0.text] } }
        if json { body["json"] = true }
        if !schema.isEmpty { body["schema"] = schema }
        if let model { body["model"] = model.rawValue }
        if stream { body["stream"] = true }
        if let followup { body["followup"] = followup }
        if let session { body["session"] = session }
        if lean { body["lean"] = true }
        if fresh { body["fresh"] = true }
        return body
    }

    func bodyData() throws -> Data {
        try JSONSerialization.data(withJSONObject: jsonObject(), options: [])
    }
}

/// Server-Sent Events の1件（`data: {...}`）。
struct AIStreamEvent: Equatable, Sendable {
    var delta: String?
    var done = false
    var text: String?
    var error: String?

    /// `data:` で始まる行を読む。それ以外の行・途中で切れた行は nil。
    nonisolated static func parse(line: String) -> AIStreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return AIStreamEvent(
            delta: object["delta"] as? String,
            done: (object["done"] as? Bool) ?? false,
            text: object["text"] as? String,
            error: object["error"] as? String
        )
    }
}

// MARK: - 通信の口（テストでは差し替える）

struct AIHTTPResponse: Sendable {
    var statusCode: Int
    var contentType: String
    var body: Data
}

protocol AITransport: Sendable {
    /// ふつうの問い合わせ（中身を全部受け取る）。
    func send(_ request: URLRequest) async throws -> AIHTTPResponse
    /// 応答が text/event-stream なら、届いた行ごとに onLine を呼び、body は空で返す。
    /// そうでなければ（409 など）、中身を body に入れて返す。
    func stream(_ request: URLRequest, onLine: @Sendable (String) -> Void) async throws -> AIHTTPResponse
    /// このアドレスに家のサーバーがいるか（合言葉も本文も付けずに軽く確かめる）。
    func answers(_ base: String) async -> Bool
}

extension AITransport {
    /// 既定（テストの偽物など）: 確かめずに、そのまま送る。
    func answers(_ base: String) async -> Bool { true }
}

/// URLSession を使う本物。ルート証明書（PEM）があれば、それでもサーバーの証明書を確かめる（HomeServerTrust）。
final class URLSessionAITransport: NSObject, AITransport, URLSessionDelegate, @unchecked Sendable {
    private static let cache = HomeServerSessionCache<URLSessionAITransport>()

    /// 同じ証明書なら同じ送り口を使い回す（URLSession は delegate を持ち続けるので、毎回作ると残り続ける）。
    static func shared(rootCertificatePEM: String) -> URLSessionAITransport {
        let key = rootCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines)
        return cache.value(for: key) { URLSessionAITransport(rootCertificatePEM: key) }
    }

    private let trust: HomeServerTrust
    private var session: URLSession!

    init(rootCertificatePEM: String) {
        trust = HomeServerTrust(rootCertificatePEM: rootCertificatePEM)
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    deinit {
        session?.finishTasksAndInvalidate()
    }

    func send(_ request: URLRequest) async throws -> AIHTTPResponse {
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        return AIHTTPResponse(
            statusCode: http?.statusCode ?? 0,
            contentType: (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased(),
            body: data
        )
    }

    func stream(_ request: URLRequest, onLine: @Sendable (String) -> Void) async throws -> AIHTTPResponse {
        let (bytes, response) = try await session.bytes(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let type = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.hasPrefix("text/event-stream") {
            for try await line in bytes.lines {
                onLine(line)
            }
            return AIHTTPResponse(statusCode: status, contentType: type, body: Data())
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
        }
        return AIHTTPResponse(statusCode: status, contentType: type, body: data)
    }

    /// 確かめを待つ秒数。
    static let answerTimeout: TimeInterval = 5

    /// 証明書を確かめられて、何か返事があれば true（状態の番号は見ない）。
    func answers(_ base: String) async -> Bool {
        guard let url = URL(string: base + "/api/health") else { return false }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.answerTimeout)
        return (try? await session.data(for: request)) != nil
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // 端末に入っているルート証明書も使い続ける（確かめ方は HomeServerTrust。前と同じ）。
        trust.evaluate(challenge)
    }

    /// PEM（1つ以上の証明書）を読む。
    nonisolated static func certificates(fromPEM pem: String) -> [SecCertificate] {
        HomeServerTrust.certificates(fromPEM: pem)
    }
}

// MARK: - 依頼する人

/// 自宅サーバーの AI 中継に依頼する（今のアプリの ClaudeService の通信部分）。
final class AIClient: Sendable {
    static let generatePath = "/ai/generate"

    let settings: AIServerSettings
    let transport: any AITransport

    /// 最後につながったアドレス（家の LAN と VPN のどちらか。アプリを開いている間だけ覚える）。
    /// ほかの機能（朝の音声・秘書など）と1つを共有する（HomeServerAddresses）。
    private static var lastWorkingBase: AILockedValue<String?> { HomeServerAddresses.lastWorking }

    init(settings: AIServerSettings = AISettingsStore.load(), transport: (any AITransport)? = nil) {
        self.settings = settings
        self.transport = transport ?? URLSessionAITransport.shared(rootCertificatePEM: settings.rootCertificatePEM)
    }

    /// サーバーへの1回の問い合わせ（URL・合言葉・JSON の形）。
    func urlRequest(base: String, body: Data, stream: Bool, timeout: TimeInterval) -> URLRequest? {
        guard let url = URL(string: base + Self.generatePath) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = timeout + 30
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        let token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// `/ai/generate` 以外の道（`/ai/marker-suggestions`・`/ai/agenda` など）への1回の問い合わせ。
    /// 合言葉は generate と同じ `Authorization: Bearer`。本文があれば JSON として送る。
    func urlRequest(base: String, method: String, path: String, body: Data?, timeoutInterval: TimeInterval) -> URLRequest? {
        guard let url = URL(string: base + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeoutInterval
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// AI 中継のほかの道へ1回送る（アドレスの選び方・証明書・合言葉は generate と同じ）。
    /// 4xx/5xx も例外にせず、そのまま返す（読み方は呼ぶ側が決める）。timeoutInterval は1回の問い合わせの待ち時間。
    func send(method: String = "POST", path: String, body: Data?, timeoutInterval: TimeInterval) async throws -> AIHTTPResponse {
        guard settings.hasAI else { throw AIError.notConfigured }
        return try await perform(makeRequest: { base in
            self.urlRequest(base: base, method: method, path: path, body: body, timeoutInterval: timeoutInterval)
        }) { [transport] urlRequest in
            try await transport.send(urlRequest)
        }
    }

    /// 返事の文章を全部受け取る（`_ask` と同じ）。
    func generate(_ request: AIGenerateRequest) async throws -> String {
        guard settings.hasAI else { throw AIError.notConfigured }
        let body = try request.bodyData()
        let timeout = request.timeout
        let response = try await perform(makeRequest: { base in
            self.urlRequest(base: base, body: body, stream: false, timeout: timeout)
        }) { [transport] urlRequest in
            try await transport.send(urlRequest)
        }
        guard response.statusCode < 400 else {
            throw AIError.server(status: response.statusCode, message: Self.errorMessage(response.body))
        }
        return Self.jsonObject(response.body)?["text"] as? String ?? ""
    }

    /// 返事を書かれていく途中から受け取る。onDelta にはそれまでの全文を渡す（裏のスレッドから呼ぶ）。
    /// サーバーが会話を覚えていなければ `AIError.sessionExpired`。
    func generateStream(_ request: AIGenerateRequest, onDelta: @escaping @Sendable (String) -> Void) async throws -> String {
        guard settings.hasAI else { throw AIError.notConfigured }
        var streaming = request
        streaming.stream = true
        let body = try streaming.bodyData()
        let collector = AIStreamCollector()
        let timeout = request.timeout
        let response = try await perform(makeRequest: { base in
            self.urlRequest(base: base, body: body, stream: true, timeout: timeout)
        }) { [transport] urlRequest in
            collector.reset()
            return try await transport.stream(urlRequest) { line in
                guard let event = AIStreamEvent.parse(line: line) else { return }
                if let partial = collector.handle(event) { onDelta(partial) }
            }
        }
        if response.statusCode == 409 { throw AIError.sessionExpired }
        if response.statusCode >= 400 {
            throw AIError.server(status: response.statusCode, message: Self.errorMessage(response.body))
        }
        if let error = collector.error { throw AIError.failed(error) }
        if response.contentType.hasPrefix("application/json"), collector.isEmpty {
            // ストリームでなく JSON で答えたとき。
            return (Self.jsonObject(response.body)?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return collector.result
    }

    /// 送る順。アドレスが2つ以上あるときは、先に軽く確かめて、最初に答えたものを先頭にする。
    /// AI の返事は何分もかかるので、時間切れでは次のアドレスを試せない（同じ依頼を二重に送るため）。
    /// 確かめずに送ると、外で家の LAN のアドレスに何も答えないとき、長く待ったあとそこで終わってしまう。
    /// どれも答えなければ、順は変えない。
    private func basesToTry() async -> [String] {
        let bases = settings.bases(lastWorking: Self.lastWorkingBase.value)
        guard bases.count > 1 else { return bases }
        for base in bases {
            if await transport.answers(base) { return [base] + bases.filter { $0 != base } }
        }
        return bases
    }

    /// アドレスを順に試す（つながらないとき・証明書を確かめられないときだけ次へ）。makeRequest はアドレスごとの
    /// 問い合わせを作る。全部だめで、証明書の失敗が混ざっていれば、それを投げる。
    private func perform<T: Sendable>(
        makeRequest: (String) -> URLRequest?,
        _ call: (URLRequest) async throws -> T
    ) async throws -> T {
        let bases = await basesToTry()
        guard !bases.isEmpty else { throw AIError.notConfigured }
        var certificateFailed = false
        for (index, base) in bases.enumerated() {
            guard let request = makeRequest(base) else {
                if index == bases.count - 1 {
                    throw certificateFailed ? AIError.certificate : AIError.unreachable(AIError.badURLDetail)
                }
                continue
            }
            do {
                let result = try await call(request)
                Self.lastWorkingBase.value = base
                return result
            } catch let error as URLError {
                if Task.isCancelled { throw CancellationError() }
                let mapped = Self.map(error)
                if mapped == .certificate { certificateFailed = true }
                if mapped.triesNextAddress, index < bases.count - 1 { continue }
                throw certificateFailed ? AIError.certificate : mapped
            }
        }
        throw AIError.notConfigured
    }

    nonisolated static func map(_ error: URLError) -> AIError {
        switch error.code {
        case .timedOut:
            return .timeout
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected, .cancelled:
            return .certificate
        case .cannotConnectToHost:
            return .refused
        default:
            return .unreachable(error.localizedDescription)
        }
    }

    nonisolated static func jsonObject(_ data: Data) -> [String: Any]? {
        guard !data.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    nonisolated static func errorMessage(_ data: Data) -> String? {
        if let error = jsonObject(data)?["error"] {
            return "\(error)"
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(200))
    }

    /// 回答の中から JSON のオブジェクトを取り出す（前後の文章やコードブロックは無視。今のアプリと同じ）。
    nonisolated static func parseJSONObject(_ text: String) throws -> [String: Any] {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw AIError.unreadableAnswer }
        return object
    }

    /// 文字列の短い指紋（会話の鍵に使う。今のアプリの sha1Short と同じ）。
    nonisolated static func sha1Short(_ text: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(12))
    }
}

/// ストリームの中身を集める（届いた差分・最後の全文・失敗）。
final class AIStreamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private var finalText: String?
    private var failure: String?

    func reset() {
        lock.lock(); defer { lock.unlock() }
        buffer = ""
        finalText = nil
        failure = nil
    }

    /// 1件を受け取る。差分が届いたら、それまでの全文を返す。
    func handle(_ event: AIStreamEvent) -> String? {
        lock.lock(); defer { lock.unlock() }
        if event.done { finalText = event.text }
        if let error = event.error { failure = error }
        guard let delta = event.delta, !delta.isEmpty else { return nil }
        buffer += delta
        return buffer
    }

    var error: String? {
        lock.lock(); defer { lock.unlock() }
        return failure
    }

    var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return buffer.isEmpty && finalText == nil && failure == nil
    }

    /// 最後の全文（無ければ届いた差分をつないだもの）。
    var result: String {
        lock.lock(); defer { lock.unlock() }
        return (finalText ?? buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 鍵つきの値（どのスレッドからでも読み書きできる）。
final class AILockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

// MARK: - 画像

/// AI に送る画像（長辺1568px 以内の JPEG）を作る（今のアプリの AiImageCache.prepare と同じ大きさ・画質）。
enum AIImagePreparer {
    static let maxSide = 1568
    static let quality = 0.82

    /// 画像のファイルの中身から作る。小さい JPEG はそのまま使う。
    nonisolated static func jpeg(fromImageData data: Data, maxSide: Int = maxSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let isJPEG = data.count > 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
        if isJPEG, data.count < 1500 * 1024,
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
           max(w, h) <= maxSide, (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1 {
            return data
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpeg(from: image)
    }

    /// 白地に重ねて（透明な所を黒くしない）JPEG にする。大きければ縮める。
    nonisolated static func jpeg(from image: CGImage, maxSide: Int = maxSide) -> Data? {
        let longest = max(image.width, image.height)
        guard longest > 0 else { return nil }
        let scale = min(1, Double(maxSide) / Double(longest))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flat = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}
