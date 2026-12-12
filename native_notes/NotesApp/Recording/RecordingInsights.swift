import Foundation

/// 録音の文字起こし（端末の中）を進める係。今のアプリの RecordingInsights の、AI を使わない部分。
/// 録音を止めたら自動で文字起こしする（設定 `recordingAutoInsights`、既定はオン。今のアプリと同じキー）。
/// 要約（家のサーバーの Claude）はまだ作らない。同期で届いた要約は見せる。
@MainActor
final class RecordingInsights {
    static let shared = RecordingInsights()

    /// 進み具合・失敗が変わった（結果そのものの変化は RecordingStore.didChange）。
    static let didChange = Notification.Name("RecordingInsightsDidChange")

    static let autoKey = "recordingAutoInsights"

    enum Stage: Equatable {
        case idle
        case transcribing
    }

    var store: RecordingStore { storeOverride ?? RecordingStore.shared }
    var storeOverride: RecordingStore?
    /// 文字起こしの仕方（テストで差し替える）。
    var transcriber: @Sendable (URL) async throws -> [TranscriptSegment] = { url in
        try await RecordingTranscriber.transcribe(url: url)
    }

    private var stages: [String: Stage] = [:]
    private var errors: [String: String] = [:]

    /// 録音を止めたら自動で文字起こしするか。
    var auto: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoKey)
            post()
        }
    }

    func stage(of id: String) -> Stage { stages[id] ?? .idle }
    func error(of id: String) -> String? { errors[id] }

    /// 一覧に出す状態の文（何もなければ nil）。
    func statusLabel(for recording: NoteRecording) -> String? {
        if stage(of: recording.id) == .transcribing { return "文字起こし中…" }
        if errors[recording.id] != nil { return "文字起こしできませんでした" }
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
        Task { await transcribe(recording) }
    }

    /// 端末の中で文字起こしする。やり直すと、古い要約は合わなくなるので消す。
    func transcribe(_ recording: NoteRecording) async {
        let id = recording.id
        guard stage(of: id) == .idle else { return }
        errors[id] = nil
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
