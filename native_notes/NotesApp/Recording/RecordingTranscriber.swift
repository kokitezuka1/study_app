import Foundation
import Speech

/// 録音ファイルの文字起こし（端末の中だけ。音声は外へ送らない）。
/// 今のアプリの SpeechTranscriptionBridge.swift の SFSpeechRecognizer の方式と同じ
/// （iOS 26 の SpeechAnalyzer の方式は、まだ移していない）。
enum RecordingTranscriber {
    /// 認識した1語（秒）。
    struct Word: Equatable, Sendable {
        var text: String
        var timestamp: TimeInterval
        var duration: TimeInterval
    }

    enum TranscriptionError: LocalizedError {
        case unsupportedLocale
        case notAuthorized
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unsupportedLocale: return "この言語の文字起こしに対応していません"
            case .notAuthorized: return "音声認識が許可されていません。設定アプリで許可してください"
            case .unavailable: return "いまは音声認識を使えません"
            }
        }
    }

    /// 文字起こしして、文ごとのまとまりにする（Dart の splitIntoSentences まで済ませる）。
    static func transcribe(url: URL, localeID: String = "ja-JP") async throws -> [TranscriptSegment] {
        let words = try await recognizeWords(url: url, localeID: localeID)
        return TranscriptTiming.splitIntoSentences(groupWords(words))
    }

    /// 1語ずつの結果を、間（0.8秒以上）や句点で区切ったまとまりにする（ネイティブ側の groupWords と同じ）。
    /// 時刻はミリ秒に切り捨てる（`Int(start * 1000)`）。
    static func groupWords(_ words: [Word]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var text = ""
        var start = 0.0
        var end = 0.0
        func flush() {
            out.append(TranscriptSegment(
                startMilliseconds: Int(start * 1000),
                endMilliseconds: Int(end * 1000),
                text: text
            ))
            text = ""
        }
        for word in words {
            if !text.isEmpty, word.timestamp - end > 0.8 { flush() }
            if text.isEmpty { start = word.timestamp }
            text += word.text
            end = word.timestamp + word.duration
            if let last = word.text.last, TranscriptTiming.sentenceEnders.contains(last) { flush() }
        }
        if !text.isEmpty { flush() }
        // Dart の fromMap と同じく、前後の空白を除いて空のまとまりは捨てる。
        return out.compactMap { segment in
            let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            var copy = segment
            copy.text = trimmed
            return copy
        }
    }

    private static func recognizeWords(url: URL, localeID: String) async throws -> [Word] {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw TranscriptionError.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)) else {
            throw TranscriptionError.unsupportedLocale
        }
        guard recognizer.isAvailable else { throw TranscriptionError.unavailable }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let once = ResumeOnce()
        let words: [Word] = try await withCheckedThrowingContinuation { continuation in
            _ = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    if once.claim() { continuation.resume(throwing: error) }
                    return
                }
                guard let result, result.isFinal else { return }
                let words = result.bestTranscription.segments.map {
                    Word(text: $0.substring, timestamp: $0.timestamp, duration: $0.duration)
                }
                if once.claim() { continuation.resume(returning: words) }
            }
        }
        withExtendedLifetime(recognizer) {}
        return words
    }
}

/// 続き（continuation）を1回だけ呼ぶための印。
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
