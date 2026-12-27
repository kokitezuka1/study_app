import AVFoundation

/// 解説の音の設定（自然な声と端末の読み上げで、1つを一緒に使う）。
/// ほかのアプリの音（Duet の通話など）を止めないように、いつも混ぜて鳴らす。
@MainActor
final class ExplainAudioSession {
    static let shared = ExplainAudioSession()

    /// 音の設定を自分で入れたか（入れていないのに切って、ほかの再生を止めないように）。
    private var owned = false

    func activate() -> Bool {
        // 録音中は、録音の設定のまま鳴らす。
        if NoteRecorder.shared.isRecording { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
            try session.setActive(true)
            owned = true
            return true
        } catch {
            return false
        }
    }

    /// 解説が終わった・閉じた時。
    func release() {
        guard owned else { return }
        owned = false
        guard !NoteRecorder.shared.isRecording else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// 作ってもらった声（WAV）を鳴らす。
@MainActor
final class ExplainAudioPlayer: NSObject, ExplainAudioOutput, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private(set) var ended = false

    func play(_ data: Data, rate: Double) -> Bool {
        stop()
        guard ExplainAudioSession.shared.activate(), let player = try? AVAudioPlayer(data: data) else { return false }
        player.enableRate = true
        player.rate = Float(min(max(rate, 0.5), 2))
        player.delegate = self
        guard player.play() else { return false }
        self.player = player
        return true
    }

    func pause() { player?.pause() }

    func resume() {
        guard let player, !ended else { return }
        _ = ExplainAudioSession.shared.activate()
        // もう鳴らせないなら、ここで話し終わったことにする（待ち続けない）。
        if !player.play() { ended = true }
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        ended = false
    }

    /// 鳴らしてから耳に届くまでの遅れ（Bluetooth では大きい）を引く。
    var time: Double {
        guard let player else { return 0 }
        return max(0, player.currentTime - AVAudioSession.sharedInstance().outputLatency * Double(player.rate))
    }

    // MARK: AVAudioPlayerDelegate（どのスレッドで呼ばれてもよいように、番号だけを表へ渡す）

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id) }
    }

    private func finished(_ id: ObjectIdentifier) {
        if let player, ObjectIdentifier(player) == id { ended = true }
    }
}

/// 家のサーバーの AI 中継に、声を作ってもらう（`POST /ai/tts`。アドレス・合言葉は AI と同じ）。
enum ExplainVoiceServer {
    static let path = "/ai/tts"

    static func load(_ text: String, voice: String?) async throws -> Data {
        var body = ["text": text]
        if let voice { body["voice"] = voice }
        let response: AIHTTPResponse
        do {
            response = try await AIClient().send(path: path, body: try JSONSerialization.data(withJSONObject: body), timeoutInterval: 25)
        } catch let error as AIError {
            throw ExplainVoiceError(message: error.errorDescription ?? "家のサーバーにつながりませんでした")
        }
        return try ExplainVoiceReply.audio(status: response.statusCode, contentType: response.contentType, body: response.body)
    }
}
