import Foundation

// AI の学習機能（問題づくり・採点・カードづくり・暗記マーカーの候補）が AI を呼ぶ口。
//
// 今のアプリ（study_app/lib/data/claude_service.dart・marker_suggestion_service.dart）は、
// 家のサーバーの `/ai/generate` と `/ai/marker-suggestions` に JSON を POST している。
// ここでは呼び方だけを決める（AIStudyTransport）。中身はコーディネーターが、ほかの手伝い（ai-chat）の
// AI の口につなぐ。つなぐ前でも使えるよう、同じ形で家のサーバーへ送る HomeServerAIStudyTransport も置く。
// サーバーの住所と合言葉は、本人が設定で入れる値（既定は空）。ここには何も書かない。

/// どのモデルで答えさせるか（今のアプリの fast / light と同じ）。
enum AIStudyModelTier: String, Sendable, Equatable {
    /// 指定なし（サーバーの既定。採点など）。
    case standard
    /// 速いモデル（sonnet）。問題づくり。
    case fast
    /// 軽いモデル（haiku）。文字の書き出し・翻訳。
    case light

    /// `/ai/generate` に送る `model` の値（standard は送らない）。
    var serverModel: String? {
        switch self {
        case .standard: nil
        case .fast: "sonnet"
        case .light: "haiku"
        }
    }
}

/// 1回の依頼（`/ai/generate` の本文と同じ中身）。
struct AIStudyRequest: Sendable, Equatable {
    var prompt: String
    /// 長辺1568px以内の JPEG。
    var images: [Data] = []
    /// JSON で返させる。
    var json = false
    /// JSON の形の例（今のアプリの schema と同じ文字）。
    var schema = ""
    var model: AIStudyModelTier = .standard
    /// サーバーに渡す待ち時間（秒）。
    var timeout: TimeInterval = 180

    /// 1回で送る画像の上限（今のアプリの _maxImages と同じ。サーバーも40枚まで）。
    static let maxImages = 30

    /// `/ai/generate` に送る JSON の本文（今のアプリの _ask と同じキー）。
    func serverBody() -> [String: Any] {
        var body: [String: Any] = [
            "prompt": prompt,
            "images": images.prefix(Self.maxImages).map {
                ["mediaType": "image/jpeg", "data": $0.base64EncodedString()]
            },
            "timeout": Int(timeout),
        ]
        if json { body["json"] = true }
        if !schema.isEmpty { body["schema"] = schema }
        if let model = model.serverModel { body["model"] = model }
        return body
    }
}

/// 暗記マーカーの候補の依頼（`/ai/marker-suggestions` の本文と同じ中身）。
struct AIMarkerSuggestionRequest: Sendable, Equatable {
    struct Line: Sendable, Equatable {
        var id: Int
        var text: String
        /// ページの大きさで割った [左, 上, 幅, 高さ]（0〜1、小数4桁）。
        var box: [Double]
    }

    /// 長辺1568px以内の JPEG（手書きも重ねたページの絵）。
    var image: Data
    var title: String
    var max = 12
    var lines: [Line] = []
    /// 今ある付箋の枠（0〜1）。
    var existing: [[Double]] = []

    func serverBody() -> [String: Any] {
        [
            "image": image.base64EncodedString(),
            "mediaType": "image/jpeg",
            "title": title,
            "max": max,
            "lines": lines.map { ["id": $0.id, "text": $0.text, "box": $0.box] as [String: Any] },
            "existing": existing,
        ]
    }
}

enum AIStudyError: LocalizedError, Equatable {
    /// サーバーの住所・合言葉（AI の設定）がまだ無い。
    case notConfigured
    /// AI の答えを読めなかった（JSON が無い・壊れている）。
    case unreadableAnswer
    /// サーバーが失敗を返した。
    case server(String)
    /// 問題を作る材料が無い（苦手な付箋も、間違えたAI問題も無い）。
    case nothingToGenerate
    /// ページの絵を作れなかった。
    case noImages

    var errorDescription: String? {
        switch self {
        case .notConfigured: "AI の設定（サーバーの URL と合言葉）を入れてください"
        case .unreadableAnswer: "AI の答えを読み取れませんでした"
        case .server(let message): message
        case .nothingToGenerate: "生成できる苦手ポイントがありません"
        case .noImages: "ページの絵を作れませんでした"
        }
    }
}

/// AI を呼ぶ口。コーディネーターがほかの AI の口（ai-chat）につなぐ。
protocol AIStudyTransport: Sendable {
    /// AI の設定が済んでいるか（今のアプリの config.hasAi）。
    var isConfigured: Bool { get }
    /// `/ai/generate` と同じ依頼をして、答えの文字（`text`）を返す。
    func generate(_ request: AIStudyRequest) async throws -> String
    /// `/ai/marker-suggestions` と同じ依頼をして、返った JSON を返す（`{"suggestions": [...]}`）。
    func markerSuggestions(_ request: AIMarkerSuggestionRequest) async throws -> JSONValue
}

/// 家のサーバーの住所と合言葉（本人が設定で入れる。既定は空）。
struct AIStudyServerConfig: Sendable, Equatable {
    var baseURL: String = ""
    var token: String = ""

    var isComplete: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 今のアプリと同じ形で家のサーバーへ送る口（URLSession は差し替えられる。テストでは使わない）。
/// 設定は呼ぶたびに `config()` で読む（設定画面で変えたらすぐ効く）。
final class HomeServerAIStudyTransport: AIStudyTransport, @unchecked Sendable {
    private let config: @Sendable () -> AIStudyServerConfig
    private let session: URLSession

    init(session: URLSession = .shared, config: @escaping @Sendable () -> AIStudyServerConfig) {
        self.session = session
        self.config = config
    }

    var isConfigured: Bool { config().isComplete }

    func generate(_ request: AIStudyRequest) async throws -> String {
        let json = try await post("/ai/generate", body: request.serverBody(), timeout: request.timeout + 30)
        return json["text"]?.stringValue ?? ""
    }

    func markerSuggestions(_ request: AIMarkerSuggestionRequest) async throws -> JSONValue {
        .object(try await post("/ai/marker-suggestions", body: request.serverBody(), timeout: 300))
    }

    private func post(_ path: String, body: [String: Any], timeout: TimeInterval) async throws -> [String: JSONValue] {
        let current = config()
        guard current.isComplete else { throw AIStudyError.notConfigured }
        var base = current.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + path) else { throw AIStudyError.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + current.token.trimmingCharacters(in: .whitespacesAndNewlines),
                         forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let decoded = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue ?? [:]
        if status >= 400 {
            let message = decoded["error"]?.stringValue ?? "AIの呼び出しに失敗しました(\(status))"
            throw AIStudyError.server(message)
        }
        return decoded
    }
}
