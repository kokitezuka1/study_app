import AVFoundation
import Foundation
import Speech

/// 秘書の入力欄の「声で入力」。マイクの声を端末の中だけで文字にする（音声は外へ送らない）。
/// 録音の文字起こし（`RecordingTranscriber`）と同じ SFSpeechRecognizer の方式で、話している間も途中の文字を返す。
///
/// - 文字にするだけで、送らない（入力欄に入れて、本人が確かめてから送る）。
/// - 録音中（授業の録音）は使わない（マイクの設定を取り合わないため）。
/// - 止めるのは、もう一度ボタンを押す・認識が終わる（無音が続く・1分ほど）・画面を閉じる、のどれか。
@MainActor
final class SecretaryDictation {
    enum StartError: LocalizedError {
        case recording
        case micDenied
        case speechDenied
        case unavailable
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .recording: return "録音している間は、声で入力できません"
            case .micDenied: return "マイクを使えません。設定アプリでマイクの使用を許可してください"
            case .speechDenied: return "音声認識が許可されていません。設定アプリで許可してください"
            case .unavailable: return "いまは音声認識を使えません"
            case .failed(let reason): return "声の入力を始められませんでした（\(reason)）"
            }
        }
    }

    /// 聞いているか。
    private(set) var isListening = false
    /// 認識した文字（途中も。話し始めからの全部）。
    var onText: ((String) -> Void)?
    /// 止まった（聞くのをやめた）。
    var onStop: (() -> Void)?

    private let localeID: String
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    /// 今回の聞き取りの番号（前の聞き取りの遅れて届いた結果を捨てるため）。
    private var session = 0

    init(localeID: String = "ja-JP") {
        self.localeID = localeID
    }

    // MARK: 始める・止める

    /// 聞き始める。許可が無ければ尋ね、使えなければ理由の例外。
    func start() async throws {
        guard !isListening else { return }
        if NoteRecorder.shared.isRecording { throw StartError.recording }
        guard await NoteRecorder.requestPermission() else { throw StartError.micDenied }
        guard await SecretaryDictationBridge.requestSpeechAuthorization() == .authorized else { throw StartError.speechDenied }
        // 尋ねている間に、録音が始まっていたり、もう聞いていたりしたら、やめる。
        if NoteRecorder.shared.isRecording { throw StartError.recording }
        guard !isListening else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            throw StartError.unavailable
        }

        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            throw StartError.failed(error.localizedDescription)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // 端末の中で認識できるなら、端末の中だけで（声を外へ出さない）。
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            deactivateSession()
            throw StartError.failed("マイクが見つかりません")
        }
        SecretaryDictationBridge.installTap(on: input, format: format, sink: SecretaryDictationSink(request))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            deactivateSession()
            throw StartError.failed(error.localizedDescription)
        }

        session += 1
        let current = session
        let handler: @Sendable (String?, Bool, Bool) -> Void = { [weak self] text, isFinal, failed in
            Task { @MainActor in self?.received(text: text, isFinal: isFinal, failed: failed, session: current) }
        }
        self.engine = engine
        self.request = request
        self.recognizer = recognizer
        self.task = SecretaryDictationBridge.startTask(recognizer, request: request, handler: handler)
        isListening = true
    }

    /// 聞くのをやめる（それまでに話した分の最後の文字は、少しあとで `onText` に届くことがある）。
    func stop() {
        guard isListening else { return }
        request?.endAudio()
        finish(cancel: false)
    }

    /// すぐにやめる（画面を閉じる時など。あとから文字は届かない）。
    func cancel() {
        guard isListening || task != nil else { return }
        session += 1
        finish(cancel: true)
    }

    // MARK: 中の処理

    private func received(text: String?, isFinal: Bool, failed: Bool, session: Int) {
        guard session == self.session else { return }
        if let text, !text.isEmpty { onText?(text) }
        if isFinal || failed {
            finish(cancel: false)
            task = nil
            request = nil
            recognizer = nil
        }
    }

    private func finish(cancel: Bool) {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        if cancel {
            task?.cancel()
            task = nil
            request = nil
            recognizer = nil
        }
        let was = isListening
        isListening = false
        deactivateSession()
        if was { onStop?() }
    }

    private func deactivateSession() {
        // 録音が始まっていたら、そちらの設定を触らない。
        guard !NoteRecorder.shared.isRecording else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// マイクの音を認識の依頼へ流す受け口（音のスレッドから呼ばれる）。
final class SecretaryDictationSink: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest

    init(_ request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }
}

/// 音のスレッド・認識のスレッドから呼ばれる部分（画面の側の決まりに縛られないよう、ここに分ける）。
enum SecretaryDictationBridge {
    static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    static func installTap(on input: AVAudioInputNode, format: AVAudioFormat, sink: SecretaryDictationSink) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink.append(buffer)
        }
    }

    /// 認識を始める。`handler` は（ここまでの文字, 終わったか, 失敗したか）で、どのスレッドからも呼ばれる。
    static func startTask(_ recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest,
                          handler: @escaping @Sendable (String?, Bool, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            handler(text, isFinal, error != nil)
        }
    }
}
