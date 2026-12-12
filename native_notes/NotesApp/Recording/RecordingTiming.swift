import Foundation

/// 録音の経過時間。一時停止（自分で止めた・電話などで止まった）の間は数えない。
/// 音声ファイルの長さと同じになるので、保存する `ms` にもこれを使う。
struct RecordingClock: Equatable, Sendable {
    /// 録音を始めた時刻（保存する `at`）。
    private(set) var startedAt: Date?
    /// 一時停止までに録れた秒数の合計。
    private(set) var accumulated: TimeInterval = 0
    /// 今録っている区切りの始まり（一時停止中は nil）。
    private(set) var runningSince: Date?

    var isStarted: Bool { startedAt != nil }
    var isPaused: Bool { startedAt != nil && runningSince == nil }

    mutating func start(at now: Date) {
        startedAt = now
        accumulated = 0
        runningSince = now
    }

    mutating func pause(at now: Date) {
        guard let since = runningSince else { return }
        accumulated += max(0, now.timeIntervalSince(since))
        runningSince = nil
    }

    mutating func resume(at now: Date) {
        guard startedAt != nil, runningSince == nil else { return }
        runningSince = now
    }

    func elapsed(at now: Date) -> TimeInterval {
        guard let since = runningSince else { return accumulated }
        return accumulated + max(0, now.timeIntervalSince(since))
    }

    mutating func reset() {
        self = RecordingClock()
    }
}

/// 再生位置の計算（スライダー・前後へ飛ぶ・終わりまで行った時）。
enum PlaybackMath {
    /// 0〜長さの中に収める。長さが分からない（0以下）ときは0以上だけ。
    static func clamp(_ time: TimeInterval, duration: TimeInterval) -> TimeInterval {
        guard time.isFinite else { return 0 }
        if duration > 0 { return min(max(0, time), duration) }
        return max(0, time)
    }

    /// 今の位置から秒数だけ飛ぶ（-15・+15 など）。
    static func skip(from current: TimeInterval, by delta: TimeInterval, duration: TimeInterval) -> TimeInterval {
        clamp(current + delta, duration: duration)
    }

    /// 残り時間の表示（「-01:23」）。
    static func remainingLabel(current: TimeInterval, duration: TimeInterval) -> String {
        "-" + NoteRecording.format(max(0, duration - clamp(current, duration: duration)))
    }

    /// スライダーの値（0〜1）。
    static func fraction(current: TimeInterval, duration: TimeInterval) -> Float {
        guard duration > 0 else { return 0 }
        return Float(clamp(current, duration: duration) / duration)
    }

    /// 再生の速さの候補。
    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    static func rateLabel(_ rate: Float) -> String {
        let text = rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", Double(rate))
        return "\(text)×"
    }
}

/// マイクの音の大きさ（dB、-160〜0）を、表示用の 0〜1 にする。-50dB より小さい音は0。
enum RecordingLevel {
    static func normalized(decibels: Float, floor: Float = -50) -> Float {
        guard decibels.isFinite, decibels > floor else { return 0 }
        if decibels >= 0 { return 1 }
        return (decibels - floor) / -floor
    }
}

/// 書き出す音声ファイルの名前。
enum RecordingExportName {
    /// 「<ノートの題> 2026-12-11 9.05.m4a」（名前を付けた録音はその名前）。ファイル名に使えない文字は除く。
    static func fileName(for recording: NoteRecording, noteTitle: String, calendar: Calendar = .current) -> String {
        let ext = (recording.fileName as NSString).pathExtension.isEmpty
            ? "m4a" : (recording.fileName as NSString).pathExtension
        let base: String
        if let title = recording.title, !title.isEmpty {
            base = title
        } else {
            let p = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: recording.startedAt)
            let minute = p.minute ?? 0
            let stamp = String(format: "%04ld-%02ld-%02ld %ld.%02ld", p.year ?? 0, p.month ?? 0, p.day ?? 0, p.hour ?? 0, minute)
            let note = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            base = note.isEmpty ? "録音 \(stamp)" : "\(note) \(stamp)"
        }
        return "\(sanitized(base)).\(ext)"
    }

    static func sanitized(_ name: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = name.unicodeScalars.map { banned.contains($0) ? " " : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces)
        let trimmed = cleaned.hasPrefix(".") ? String(cleaned.drop { $0 == "." }) : cleaned
        let limited = String(trimmed.prefix(100))
        return limited.isEmpty ? "録音" : limited
    }
}
