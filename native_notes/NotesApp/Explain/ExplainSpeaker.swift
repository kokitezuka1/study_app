import AVFoundation

/// 端末の読み上げ（AVSpeechSynthesizer）で解説を話す。日本語の中の英語は、英語（イギリス）の声に替えて読む。
@MainActor
final class ExplainSpeaker: NSObject, ExplainVoice, AVSpeechSynthesizerDelegate {
    /// 話す速さ（1 がふつう）。
    var speed = 1.0

    private let synthesizer = AVSpeechSynthesizer()
    /// 話している発話 → 元の文の中の位置。
    private var offsets: [ObjectIdentifier: Int] = [:]
    private var last: ObjectIdentifier?
    /// 発話は、話し終わるまで持っておく（ObjectIdentifier が使い回されないように）。
    private var utterances: [AVSpeechUtterance] = []
    private var onProgress: (@MainActor (Int) -> Void)?
    private var onFinish: (@MainActor () -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, onProgress: @escaping @MainActor (Int) -> Void, onFinish: @escaping @MainActor () -> Void) -> Bool {
        let runs = ExplainSpeech.runs(text)
        guard !runs.isEmpty, ExplainAudioSession.shared.activate() else { return false }
        stop()
        self.onProgress = onProgress
        self.onFinish = onFinish
        for run in runs {
            let utterance = AVSpeechUtterance(string: run.text)
            utterance.voice = AVSpeechSynthesisVoice(language: run.english ? "en-GB" : "ja-JP")
            // 0.5 がふつう。0〜1 の中で、少しの差で大きく変わるので控えめに動かす。
            utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(0.55 + 0.45 * speed), AVSpeechUtteranceMinimumSpeechRate),
                                 AVSpeechUtteranceMaximumSpeechRate)
            utterances.append(utterance)
            offsets[ObjectIdentifier(utterance)] = run.offset
            last = ObjectIdentifier(utterance)
        }
        for utterance in utterances { synthesizer.speak(utterance) }
        return true
    }

    func pause() { synthesizer.pauseSpeaking(at: .word) }
    func resume() { synthesizer.continueSpeaking() }

    func stop() {
        onProgress = nil
        onFinish = nil
        offsets = [:]
        last = nil
        utterances = []
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
    }

    // MARK: AVSpeechSynthesizerDelegate（どのスレッドで呼ばれてもよいように、番号だけを表へ渡す）

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance), location = characterRange.location
        Task { @MainActor in
            guard let offset = self.offsets[id] else { return }
            self.onProgress?(offset + location)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.last == id else { return }
            let finish = self.onFinish
            self.onProgress = nil
            self.onFinish = nil
            self.offsets = [:]
            self.last = nil
            self.utterances = []
            finish?()
        }
    }
}
