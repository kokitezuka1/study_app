import Foundation

/// 目次を AI で章にまとめる口（今のアプリの ClaudeService.generateToc と同じ依頼の形）。
/// 家のサーバーの AI 中継（`/ai/generate`）に、TocBuilder が作った依頼文を JSON の答えで頼む。
/// AI の設定（URL と合言葉）が無ければ nil を返し、目次は規則の見出しだけで作る（今のアプリで AI が使えない時と同じ）。
enum TocAI {
    /// 今のアプリと同じ JSON の形の例。
    static let schema = "{\"chapters\": [{\"title\": \"章の題\", \"level\": 1, \"page\": 1, \"summary\": \"1行の要約\"}]}"

    /// 依頼1回分（速いモデル・JSON・4分まで）。
    static func request(_ prompt: String) -> AIStudyRequest {
        AIStudyRequest(prompt: prompt, json: true, schema: schema, model: .fast, timeout: 240)
    }

    /// 送り口から `TocAsk` を作る。送り口の設定が済んでいなければ nil。
    static func makeAsk(transport: any AIStudyTransport) -> TocAsk? {
        guard transport.isConfigured else { return nil }
        return { prompt in try await transport.generate(request(prompt)) }
    }

    /// アプリの AI の設定（設定 › AI、つなぐ先）を使う口。設定が無ければ nil。
    @MainActor
    static func defaultAsk() -> TocAsk? {
        let transport = HomeServerAIStudyTransport {
            let settings = AISettingsStore.load()
            return AIStudyServerConfig(baseURL: settings.baseURL, token: settings.token)
        }
        return makeAsk(transport: transport)
    }
}
