import Foundation

// 今のアプリ（study_app/lib/data/note_recorder.dart）の NoteRecording と同じ形。
// Flutter は Hive の箱 `note_recordings` に「ノートの id → 録音の Map の並び」で持ち、
// 音声は Documents/recordings/<ファイル名> に置く。ここでも同じキー・同じ場所を使う
// （家のサーバーの kv `recording:{id}` にもこの Map がそのまま入る）。
//
// キー: id・doc・file・at（ミリ秒）・ms（長さのミリ秒）・page（0始まり）・title（任意）。

/// ノートに付けた録音1件。
struct NoteRecording: Equatable, Identifiable, Sendable {
    var id: String
    /// 録音したノートの id（Dart の `doc`）。
    var docID: String
    /// 音声ファイルの名前（Dart の `file`）。Documents/recordings/ の中。
    var fileName: String
    /// 録音を始めた時刻（Dart の `at`、ミリ秒で保存）。
    var startedAt: Date
    /// 長さのミリ秒（Dart の `ms`）。
    var durationMilliseconds: Int
    /// 録音を始めたときに開いていたページ（0始まり、Dart の `page`）。
    var pageIndex: Int
    /// 名前（Dart の `title`）。Flutter では Podcast など外で作った音声だけが持つ。
    /// このアプリでは「名前を変更」でも付ける。無ければ日付で表す。
    var title: String?
    /// この形に無い項目。読んだ値をそのまま書き戻す。
    var extra: [String: FlutterJSON] = [:]

    var duration: TimeInterval { Double(durationMilliseconds) / 1000 }

    /// Dart の `startedAt.millisecondsSinceEpoch`。
    var startedAtMilliseconds: Int { Self.milliseconds(startedAt) }

    static func milliseconds(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    /// 録音の id（Dart の `'${startedAt.microsecondsSinceEpoch}'`）。
    static func makeID(startedAt: Date) -> String {
        String(Int64((startedAt.timeIntervalSince1970 * 1_000_000).rounded()))
    }

    /// 音声ファイルの名前（Dart の `'${docId}_${now.millisecondsSinceEpoch}.m4a'`）。
    static func makeFileName(docID: String, startedAt: Date, fileExtension: String = "m4a") -> String {
        "\(docID)_\(milliseconds(startedAt)).\(fileExtension)"
    }
}

// MARK: - JSON（Dart の toMap / fromMap と同じ）

extension NoteRecording: Codable {
    private static let knownKeys: Set<String> = ["id", "doc", "file", "at", "ms", "page", "title"]

    enum DecodeError: Error {
        /// Dart の fromMap が null を返す場合（file が文字でない・at が整数でない）。
        case invalid
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        guard let file = try? c.decode(String.self, forKey: DynamicJSONKey("file")),
              let at = Self.integer(c, "at") else {
            throw DecodeError.invalid
        }
        fileName = file
        startedAt = Self.date(milliseconds: at)
        id = (try? c.decode(String.self, forKey: DynamicJSONKey("id"))) ?? file
        docID = (try? c.decode(String.self, forKey: DynamicJSONKey("doc"))) ?? ""
        durationMilliseconds = Self.integer(c, "ms") ?? 0
        pageIndex = Self.integer(c, "page") ?? 0
        title = try? c.decode(String.self, forKey: DynamicJSONKey("title"))
        extra = (try? ExtraJSON.decode(c, known: Self.knownKeys)) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(id, forKey: DynamicJSONKey("id"))
        try c.encode(docID, forKey: DynamicJSONKey("doc"))
        try c.encode(fileName, forKey: DynamicJSONKey("file"))
        try c.encode(startedAtMilliseconds, forKey: DynamicJSONKey("at"))
        try c.encode(durationMilliseconds, forKey: DynamicJSONKey("ms"))
        try c.encode(pageIndex, forKey: DynamicJSONKey("page"))
        if let title {
            try c.encode(title, forKey: DynamicJSONKey("title"))
        }
        try ExtraJSON.encode(extra, into: &c, known: Self.knownKeys)
    }

    /// 整数（JSON の数が小数で書かれていても、整数の値なら読む）。
    private static func integer(_ c: KeyedDecodingContainer<DynamicJSONKey>, _ key: String) -> Int? {
        let k = DynamicJSONKey(key)
        if let value = try? c.decode(Int.self, forKey: k) { return value }
        if let value = try? c.decode(Double.self, forKey: k), value.isFinite, value.rounded() == value {
            return Int(value)
        }
        return nil
    }
}

/// 録音の並びを読むとき、読めない1件を飛ばすための包み（Dart の `whereType<NoteRecording>()`）。
struct LenientRecording: Decodable {
    let value: NoteRecording?

    init(from decoder: Decoder) throws {
        value = try? NoteRecording(from: decoder)
    }
}

// MARK: - 表示

extension NoteRecording {
    /// 一覧の題（名前が無ければ「12/11 9:05」）。
    func displayTitle(calendar: Calendar = .current) -> String {
        if let title, !title.isEmpty { return title }
        return Self.shortDate(startedAt, calendar: calendar)
    }

    /// 詳しい画面の題（名前が無ければ「12/11 の録音」）。
    func detailTitle(calendar: Calendar = .current) -> String {
        if let title, !title.isEmpty { return title }
        let parts = calendar.dateComponents([.month, .day], from: startedAt)
        return "\(parts.month ?? 0)/\(parts.day ?? 0) の録音"
    }

    /// Dart の `'${d.month}/${d.day} ${d.hour}:${mm}'`。
    static func shortDate(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let minute = parts.minute ?? 0
        return "\(parts.month ?? 0)/\(parts.day ?? 0) \(parts.hour ?? 0):\(minute < 10 ? "0" : "")\(minute)"
    }

    /// Dart の `NoteRecorder.format`: 1時間以上は「1:02:03」、それ未満は「02:03」。秒は切り捨て。
    static func format(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.towardZero))) : 0
        let h = total / 3600
        let m = (total / 60) % 60
        let s = total % 60
        let mm = m < 10 ? "0\(m)" : "\(m)"
        let ss = s < 10 ? "0\(s)" : "\(s)"
        return h > 0 ? "\(h):\(mm):\(ss)" : "\(mm):\(ss)"
    }
}
