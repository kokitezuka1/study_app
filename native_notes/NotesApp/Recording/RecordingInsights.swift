import Foundation

/// 録音の文字起こし（端末の中）と要約（家のサーバーの Claude）を進める係。今のアプリの RecordingInsights。
/// 録音を止めたら自動で文字起こしし、AI の設定があれば続けて要約する
/// （設定 `recordingAutoInsights`、既定はオン。今のアプリと同じキー）。同期で届いた要約も見せる。
@MainActor
final class RecordingInsights {
    static let shared = RecordingInsights()

    /// 進み具合・失敗が変わった（結果そのものの変化は RecordingStore.didChange）。
    static let didChange = Notification.Name("RecordingInsightsDidChange")

    static let autoKey = "recordingAutoInsights"

    enum Stage: Equatable {
        case idle
        case transcribing
        case summarizing
    }

    var store: RecordingStore { storeOverride ?? RecordingStore.shared }
    var storeOverride: RecordingStore?
    /// 文字起こしの仕方（テストで差し替える）。
    var transcriber: @Sendable (URL) async throws -> [TranscriptSegment] = { url in
        try await RecordingTranscriber.transcribe(url: url)
    }

    /// 要約の作り方（テストで差し替える）。文字起こし（時刻つき）とノートの題名から Markdown を返す。
    var summarizer: @Sendable (_ transcript: String, _ noteTitle: String) async throws -> String = { transcript, noteTitle in
        try await AIClient().generate(RecordingInsights.summaryRequest(transcript: transcript, noteTitle: noteTitle))
    }
    /// 要約できるか（AI の設定があるか。テストで差し替える）。
    var canSummarize: () -> Bool = { AISettingsStore.load().hasAI }
    /// 録音したノートの題名（要約の頼み方に入れる）。
    var noteTitle: @MainActor (NoteRecording) -> String = { recording in
        guard let store = AppServices.shared?.store, store.exists(id: recording.docID) else { return "" }
        return (try? store.load(id: recording.docID).title) ?? ""
    }

    private var stages: [String: Stage] = [:]
    private var errors: [String: String] = [:]
    /// 要約の失敗（文字起こしの失敗と分けて出す）。
    private var summaryErrors: [String: String] = [:]

    /// 録音を止めたら自動で文字起こしするか。
    var auto: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoKey)
            post()
        }
    }

    func stage(of id: String) -> Stage { stages[id] ?? .idle }
    func error(of id: String) -> String? { errors[id] ?? summaryErrors[id] }

    /// 一覧に出す状態の文（何もなければ nil）。
    func statusLabel(for recording: NoteRecording) -> String? {
        if stage(of: recording.id) == .transcribing { return "文字起こし中…" }
        if stage(of: recording.id) == .summarizing { return "要約中…" }
        if errors[recording.id] != nil { return "文字起こしできませんでした" }
        if summaryErrors[recording.id] != nil { return "要約できませんでした" }
        let insight = store.insight(id: recording.id)
        if insight.hasSummary { return "要約あり" }
        if insight.hasTranscript { return "文字起こしあり" }
        return nil
    }

    /// 録音を止めた直後（NoteRecorder が呼ぶ）。
    func recordingSaved(_ recording: NoteRecording) {
        guard auto else { return }
        startTranscription(recording)
    }

    /// 文字起こしを裏で始める（もう進めていれば何もしない）。
    func startTranscription(_ recording: NoteRecording) {
        Task {
            await transcribe(recording)
            // 自動のときは、続けて要約する（AI の設定があり、話し声が取れたとき）。
            if auto, canSummarize(), store.insight(id: recording.id).segments.isEmpty == false {
                await summarize(recording)
            }
        }
    }

    /// 要約を裏で始める（もう進めていれば何もしない）。
    func startSummary(_ recording: NoteRecording) {
        Task { await summarize(recording) }
    }

    /// 文字起こしを家のサーバーの Claude に渡して要約する（今のアプリの summarizeRecording。最大10分）。
    func summarize(_ recording: NoteRecording) async {
        let id = recording.id
        guard stage(of: id) == .idle else { return }
        let before = store.insight(id: id)
        guard before.hasTranscript, !before.segments.isEmpty else {
            summaryErrors[id] = "先に文字起こししてください"
            post()
            return
        }
        guard canSummarize() else {
            summaryErrors[id] = "要約には、設定で AI（家のサーバー）をつないでください"
            post()
            return
        }
        summaryErrors[id] = nil
        stages[id] = .summarizing
        post()
        defer {
            stages[id] = nil
            post()
        }
        do {
            let run = summarizer
            let summary = try await run(before.timedText, noteTitle(recording)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else {
                summaryErrors[id] = "要約が空でした"
                return
            }
            // 要約している間に文字起こしし直していたら、その文字起こしに合わないので入れない。
            var latest = store.insight(id: id)
            guard latest.transcribedAt == before.transcribedAt else { return }
            latest.summary = summary
            latest.summarizedAt = Date()
            store.storeInsight(id: id, latest)
        } catch {
            summaryErrors[id] = "要約できませんでした: " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// 要約の頼み方（今のアプリの claude_service.dart の summarizeRecording と同じ文）。
    nonisolated static func summaryRequest(transcript: String, noteTitle: String) -> AIGenerateRequest {
        let subject = noteTitle.isEmpty ? "授業" : "「\(noteTitle)」の授業"
        let lines: [String] = [
            "次は\(subject)を録音して、端末で自動的に",
            "文字起こししたものです。音声認識の誤り(同音異義語・聞き取りミス)を含むので、",
            "文脈から明らかなものは正しく直して読んでください。話されていないことは足さないでください。\n",
            "生徒が復習に使えるよう、次の見出しのMarkdownで日本語でまとめてください。前置きは不要です。\n",
            "## 要点\n大事なことを3〜7個の箇条書きで。\n",
            "## くわしいまとめ\n話の流れに沿って小見出しを付け、各小見出しの後ろに話された時刻を",
            "[12:34] の形で添える。\n",
            "## 大事な用語\n用語と短い説明。\n",
            "## 先生が強調したこと\n「テストに出る」「大事」などと言っていた点。なければこの見出しは省く。\n",
            "## 確認問題\n3問。それぞれの下に答えを書く。\n\n",
            "文字起こし:\n\(transcript)",
        ]
        let prompt = lines.joined()
        return AIGenerateRequest(prompt: prompt, timeout: 600)
    }

    /// 端末の中で文字起こしする。やり直すと、古い要約は合わなくなるので消す。
    func transcribe(_ recording: NoteRecording) async {
        let id = recording.id
        guard stage(of: id) == .idle else { return }
        errors[id] = nil
        summaryErrors[id] = nil
        stages[id] = .transcribing
        post()
        defer {
            stages[id] = nil
            post()
        }
        do {
            let url = try await store.ensureLocalFile(recording)
            let run = transcriber
            let segments = try await run(url)
            store.storeInsight(id: id, RecordingInsight(
                segments: segments,
                summary: "",
                transcribedAt: Date(),
                summarizedAt: nil
            ))
            if segments.isEmpty { errors[id] = "話し声を聞き取れませんでした" }
        } catch {
            errors[id] = (error as? LocalizedError)?.errorDescription ?? "文字起こしできませんでした: \(error.localizedDescription)"
        }
    }

    private func post() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
