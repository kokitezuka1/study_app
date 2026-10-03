// 録音ファイルの文字起こし(端末内、音声を外へ送らない)。
//
// iOS 26・macOS 26以降は SpeechAnalyzer(長い授業の録音でも速い)、
// それより前や対応していない言語では SFSpeechRecognizer を使う。
// このファイルは ios/Runner と macos/Runner に同じものを置く(テストで一致を確かめる)。
import AVFoundation
import CoreMedia
import Foundation
import Speech

#if os(iOS)
  import Flutter
#else
  import FlutterMacOS
#endif

final class SpeechTranscriptionBridge {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "study_app/speech", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "transcribe" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
      let path = args["path"] as? String
    else {
      result(FlutterError(code: "bad_args", message: "path がありません", details: nil))
      return
    }
    let id = args["id"] as? String ?? ""
    let localeId = args["locale"] as? String ?? "ja-JP"
    let channel = self.channel
    Task {
      do {
        let (segments, engine) = try await Self.transcribe(
          url: URL(fileURLWithPath: path), localeId: localeId
        ) { value in
          DispatchQueue.main.async {
            channel.invokeMethod("progress", arguments: ["id": id, "value": value])
          }
        }
        let payload: [String: Any] = [
          "engine": engine,
          "segments": segments.map {
            ["start": Int($0.start * 1000), "end": Int($0.end * 1000), "text": $0.text]
          },
        ]
        DispatchQueue.main.async { result(payload) }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "transcribe_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  struct Segment {
    let start: Double
    let end: Double
    let text: String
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

  static func transcribe(
    url: URL, localeId: String, progress: @escaping (Double) -> Void
  ) async throws -> ([Segment], String) {
    if #available(iOS 26.0, macOS 26.0, *) {
      do {
        return (
          try await analyzerTranscribe(url: url, localeId: localeId, progress: progress),
          "speechAnalyzer"
        )
      } catch TranscriptionError.unsupportedLocale {
        // 古い方式で試す。
      }
    }
    return (try await legacyTranscribe(url: url, localeId: localeId), "sfSpeech")
  }

  @available(iOS 26.0, macOS 26.0, *)
  private static func analyzerTranscribe(
    url: URL, localeId: String, progress: @escaping (Double) -> Void
  ) async throws -> [Segment] {
    guard
      let locale = await SpeechTranscriber.supportedLocale(
        equivalentTo: Locale(identifier: localeId))
    else { throw TranscriptionError.unsupportedLocale }
    let transcriber = SpeechTranscriber(
      locale: locale,
      transcriptionOptions: [],
      reportingOptions: [],
      attributeOptions: [.audioTimeRange]
    )
    // 初回は、その言語の認識モデルを端末に入れる(OSが管理する)。
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
      try await request.downloadAndInstall()
    }
    let file = try AVAudioFile(forReading: url)
    let duration = Double(file.length) / file.processingFormat.sampleRate
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let collector = Task { () -> [Segment] in
      var segments: [Segment] = []
      for try await piece in transcriber.results {
        let text = String(piece.text.characters)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let start = piece.range.start.seconds
        let end = piece.range.end.seconds
        if !text.isEmpty {
          segments.append(
            Segment(
              start: start.isFinite ? start : 0,
              end: end.isFinite ? end : (start.isFinite ? start : 0),
              text: text))
        }
        if duration > 0, end.isFinite { progress(min(1, max(0, end / duration))) }
      }
      return segments
    }
    if let last = try await analyzer.analyzeSequence(from: file) {
      try await analyzer.finalizeAndFinish(through: last)
    } else {
      await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
  }

  private static func legacyTranscribe(url: URL, localeId: String) async throws -> [Segment] {
    let status = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
    guard status == .authorized else { throw TranscriptionError.notAuthorized }
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)) else {
      throw TranscriptionError.unsupportedLocale
    }
    guard recognizer.isAvailable else { throw TranscriptionError.unavailable }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
    request.shouldReportPartialResults = false
    if #available(iOS 16.0, macOS 13.0, *) { request.addsPunctuation = true }
    return try await withCheckedThrowingContinuation { continuation in
      var finished = false
      recognizer.recognitionTask(with: request) { result, error in
        if finished { return }
        if let error {
          finished = true
          continuation.resume(throwing: error)
          return
        }
        guard let result, result.isFinal else { return }
        finished = true
        continuation.resume(returning: groupWords(result.bestTranscription.segments))
      }
    }
  }

  /// 単語ごとの結果を、間(0.8秒以上)や句点で区切った文のまとまりにする。
  private static func groupWords(_ words: [SFTranscriptionSegment]) -> [Segment] {
    var out: [Segment] = []
    var text = ""
    var start = 0.0
    var end = 0.0
    for word in words {
      if !text.isEmpty, word.timestamp - end > 0.8 {
        out.append(Segment(start: start, end: end, text: text))
        text = ""
      }
      if text.isEmpty { start = word.timestamp }
      text += word.substring
      end = word.timestamp + word.duration
      if let last = word.substring.last, "。？！?!".contains(last) {
        out.append(Segment(start: start, end: end, text: text))
        text = ""
      }
    }
    if !text.isEmpty { out.append(Segment(start: start, end: end, text: text)) }
    return out
  }
}
