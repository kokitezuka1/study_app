import Foundation

// 今のアプリ（study_app/lib/data/recording_insights.dart）の文字起こし・要約の形。
// AI（家のサーバーの Claude による要約）は作らない。要約は、同期で届いた・前に作った値を見せるだけ。
//
// RecordingInsight のキー: segments（[{s, e, t}]）・summary・transcribedAt・summarizedAt（ミリ秒か null）。
// 家のサーバーの kv `recordingInsight:{id}` にもこの Map がそのまま入る。

/// 文字起こしの1まとまり（話した時刻つき、ミリ秒）。
struct TranscriptSegment: Equatable, Sendable {
    var startMilliseconds: Int
    var endMilliseconds: Int
    var text: String

    var start: TimeInterval { Double(startMilliseconds) / 1000 }
    var end: TimeInterval { Double(endMilliseconds) / 1000 }
}

extension TranscriptSegment: Codable {
    enum DecodeError: Error { case empty }

    /// Dart の fromMap: t か text（空なら読まない）、s か start、e か end。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        let raw = (try? c.decode(String.self, forKey: DynamicJSONKey("t")))
            ?? (try? c.decode(String.self, forKey: DynamicJSONKey("text")))
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { throw DecodeError.empty }
        text = trimmed
        startMilliseconds = Self.number(c, "s") ?? Self.number(c, "start") ?? 0
        endMilliseconds = Self.number(c, "e") ?? Self.number(c, "end") ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(startMilliseconds, forKey: DynamicJSONKey("s"))
        try c.encode(endMilliseconds, forKey: DynamicJSONKey("e"))
        try c.encode(text, forKey: DynamicJSONKey("t"))
    }

    /// Dart の `v is num ? v.toInt() : 0`（小数は0の方へ切る）。
    fileprivate static func number(_ c: KeyedDecodingContainer<DynamicJSONKey>, _ key: String) -> Int? {
        let k = DynamicJSONKey(key)
        if let value = try? c.decode(Int.self, forKey: k) { return value }
        if let value = try? c.decode(Double.self, forKey: k), value.isFinite { return Int(value) }
        return nil
    }
}

/// 読めない1まとまりを飛ばすための包み。
private struct LenientSegment: Decodable {
    let value: TranscriptSegment?
    init(from decoder: Decoder) throws { value = try? TranscriptSegment(from: decoder) }
}

/// 録音1件の文字起こしと要約。
struct RecordingInsight: Equatable, Sendable {
    var segments: [TranscriptSegment] = []
    var summary: String = ""
    var transcribedAt: Date?
    var summarizedAt: Date?

    var hasTranscript: Bool { transcribedAt != nil }
    var hasSummary: Bool { !summary.isEmpty }

    /// 最後に作り直した時刻（同期でどちらが新しいかを決める）。
    var editedAt: Date? {
        switch (transcribedAt, summarizedAt) {
        case (nil, let b): return b
        case (let a, nil): return a
        case (let a?, let b?): return a > b ? a : b
        }
    }

    /// 全文（まとまりごとに改行）。
    var plainText: String { segments.map(\.text).joined(separator: "\n") }

    /// 「[12:34] 話した内容」の行（Dart の timedText）。
    var timedText: String {
        segments.map { "[\(NoteRecording.format($0.start))] \($0.text)" }.joined(separator: "\n")
    }

    /// 他の端末の結果を取り込むか（Dart の putRemote: 手元の方が新しければ残す）。
    static func shouldAcceptRemote(local: RecordingInsight, remoteEditedMilliseconds: Int) -> Bool {
        let localMs = local.editedAt.map(NoteRecording.milliseconds) ?? 0
        return !(localMs > 0 && remoteEditedMilliseconds > 0 && localMs > remoteEditedMilliseconds)
    }
}

extension RecordingInsight: Codable {
    init(from decoder: Decoder) throws {
        // 形が違う（Map でない）ときは空の結果（Dart の fromMap と同じ）。既定値のまま返す。
        guard let c = try? decoder.container(keyedBy: DynamicJSONKey.self) else { return }
        let raw = (try? c.decode([LenientSegment].self, forKey: DynamicJSONKey("segments"))) ?? []
        segments = raw.compactMap(\.value)
        summary = (try? c.decode(String.self, forKey: DynamicJSONKey("summary"))) ?? ""
        transcribedAt = Self.date(c, "transcribedAt")
        summarizedAt = Self.date(c, "summarizedAt")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(segments, forKey: DynamicJSONKey("segments"))
        try c.encode(summary, forKey: DynamicJSONKey("summary"))
        // Dart は null もキーごと書く。
        if let transcribedAt {
            try c.encode(NoteRecording.milliseconds(transcribedAt), forKey: DynamicJSONKey("transcribedAt"))
        } else {
            try c.encodeNil(forKey: DynamicJSONKey("transcribedAt"))
        }
        if let summarizedAt {
            try c.encode(NoteRecording.milliseconds(summarizedAt), forKey: DynamicJSONKey("summarizedAt"))
        } else {
            try c.encodeNil(forKey: DynamicJSONKey("summarizedAt"))
        }
    }

    /// Dart は `v is int` のときだけ読む。
    private static func date(_ c: KeyedDecodingContainer<DynamicJSONKey>, _ key: String) -> Date? {
        guard let ms = try? c.decode(Int.self, forKey: DynamicJSONKey(key)) else { return nil }
        return NoteRecording.date(milliseconds: ms)
    }
}

// MARK: - 時刻の計算

enum TranscriptTiming {
    /// 文の終わりの記号（Dart の `(?<=[。？！?!])` で区切る）。
    static let sentenceEnders: Set<Character> = ["。", "？", "！", "?", "!"]

    /// 長いまとまりを文に分け、時刻を文字数（UTF-16）の割合で割り振る（Dart の splitIntoSentences）。
    /// 文字起こしの行を押してその文から再生できるようにするため。
    static func splitIntoSentences(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for segment in segments {
            let sentences = splitSentences(segment.text)
            if sentences.count <= 1 {
                out.append(segment)
                continue
            }
            let total = sentences.reduce(0) { $0 + $1.utf16.count }
            // Dart の Duration は マイクロ秒。`span * (done / total)` はマイクロ秒に丸め、
            // 保存（inMilliseconds）でミリ秒に切り捨てる。
            let spanMicros = Double(segment.endMilliseconds - segment.startMilliseconds) * 1000
            let baseMicros = Int64(segment.startMilliseconds) * 1000
            func milliseconds(_ done: Int) -> Int {
                let offset = Int64((spanMicros * (Double(done) / Double(total))).rounded())
                return Int(floorDivide(baseMicros + offset, 1000))
            }
            var done = 0
            for sentence in sentences {
                let start = milliseconds(done)
                done += sentence.utf16.count
                out.append(TranscriptSegment(startMilliseconds: start, endMilliseconds: milliseconds(done), text: sentence))
            }
        }
        return out
    }

    /// 記号の直後で区切り、前後の空白を除き、空の文は捨てる。
    static func splitSentences(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if sentenceEnders.contains(character) {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// 再生位置（秒）が、どのまとまりの中か（Dart の詳しい画面の「今の行」と同じ判定）。
    /// まとまりは次のまとまりの始まりまで（最後のまとまりは終わりまで）。それが始まりより前なら、終わり＋1秒まで。
    static func currentIndex(in segments: [TranscriptSegment], at position: TimeInterval) -> Int? {
        let ms = Int((position * 1000).rounded(.down))
        for (i, s) in segments.enumerated() {
            let next = i + 1 < segments.count ? segments[i + 1].startMilliseconds : s.endMilliseconds
            let limit = next > s.startMilliseconds ? next : s.endMilliseconds + 1000
            if ms >= s.startMilliseconds && ms < limit { return i }
        }
        return nil
    }

    private static func floorDivide(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }
}

// MARK: - Markdown を外す（ノートに加える文章用）

/// Markdown の記号を外して、ページに書きやすい文章にする（Dart の plainFromMarkdown）。
/// 見出しは【】、箇条書きは「・」、強調・コードの記号は消す。
func plainFromMarkdown(_ markdown: String) -> String {
    var lines: [String] = []
    for raw in markdown.components(separatedBy: "\n") {
        var line = raw
        if let range = line.range(of: #"^\s*#{1,6}\s+"#, options: .regularExpression) {
            line = "【\(line[range.upperBound...].trimmingCharacters(in: .whitespaces))】"
        } else if let range = line.range(of: #"^(\s*)[-*+]\s+"#, options: .regularExpression) {
            let match = line[range]
            let indent = match.prefix { $0 == " " || $0 == "\t" }
            line = String(indent) + "・" + line[range.upperBound...]
        }
        line = line.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        lines.append(line)
    }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}
