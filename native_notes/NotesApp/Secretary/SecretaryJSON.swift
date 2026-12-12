import CryptoKit
import Foundation

/// 秘書とのやりとりで使う JSON の値（kv の中身・命令の引数・控え）。
/// ほかの機能の JSON の型とぶつからないよう、秘書の中だけの型にしている。
enum SecretaryJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SecretaryJSON])
    case object([String: SecretaryJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([SecretaryJSON].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: SecretaryJSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    // MARK: 読み取り

    subscript(key: String) -> SecretaryJSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    /// 文字（前後の空白を除く）。文字でなければ空。
    var trimmedString: String {
        (string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var number: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    /// 整数（小数部が0の数だけ）。
    var integer: Int? {
        guard let n = number, n == n.rounded(), abs(n) < 9e15 else { return nil }
        return Int(n)
    }

    var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var array: [SecretaryJSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var object: [String: SecretaryJSON]? {
        if case .object(let o) = self { return o }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// 型の名前（引数の型が違うときの説明に使う）。
    var typeName: String {
        switch self {
        case .null: "null"
        case .bool: "boolean"
        case .number(let n): n == n.rounded() ? "integer" : "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    // MARK: 書き出し

    /// キーを並べた JSON の文字列（同じ中身なら同じ文字列）。
    var canonicalData: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data("null".utf8)
    }

    /// 中身の大きさ（UTF-8 のバイト数）。
    var byteCount: Int { canonicalData.count }

    /// 中身の指紋（一覧が変わったかを見るため）。
    var fingerprint: String {
        let digest = SHA256.hash(data: canonicalData)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func parse(_ data: Data) -> SecretaryJSON? {
        try? JSONDecoder().decode(SecretaryJSON.self, from: data)
    }

    /// Codable の値から作る（ノートの日付は今のアプリと同じ書き方）。
    static func from<T: Encodable>(_ value: T) -> SecretaryJSON? {
        guard let data = try? NoteJSON.encoder().encode(value) else { return nil }
        return parse(data)
    }

    /// Codable の値に戻す。
    func decoded<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? NoteJSON.encoder().encode(self) else { return nil }
        return try? NoteJSON.decoder().decode(type, from: data)
    }
}

extension SecretaryJSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: SecretaryJSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, SecretaryJSON)...) {
        var o: [String: SecretaryJSON] = [:]
        for (k, v) in elements { o[k] = v }
        self = .object(o)
    }
}

typealias SecretaryObject = [String: SecretaryJSON]

/// 秘書の時刻の決まり（日本時間の ISO 文字列・日付、エポックの秒/ミリ秒も読む）。
enum SecretaryTime {
    static let jst = TimeZone(secondsFromGMT: 9 * 3600)!

    private static func components(_ date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = jst
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    private static func two(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }

    /// `2026-11-09T21:30:00+09:00`。
    static func jstISO(_ date: Date) -> String {
        let c = components(date)
        return "\(String(format: "%04d", c.year ?? 0))-\(two(c.month))-\(two(c.day))"
            + "T\(two(c.hour)):\(two(c.minute)):\(two(c.second))+09:00"
    }

    /// `2026-11-09`（日本時間）。
    static func jstDate(_ date: Date) -> String {
        let c = components(date)
        return "\(String(format: "%04d", c.year ?? 0))-\(two(c.month))-\(two(c.day))"
    }

    /// 日本時間の `HH:MM`。
    static func jstHM(_ date: Date) -> String {
        let c = components(date)
        return "\(two(c.hour)):\(two(c.minute))"
    }

    /// ISO の文字列、またはエポックの秒・ミリ秒。読めなければ nil。
    static func parse(_ value: SecretaryJSON?) -> Date? {
        switch value {
        case .number(let n)?:
            return Date(timeIntervalSince1970: n < 100_000_000_000 ? n : n / 1000)
        case .string(let s)?:
            return parseString(s)
        default:
            return nil
        }
    }

    static func parseString(_ s: String) -> Date? {
        let text = s.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: text) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: text) { return d }
        // ノートの日付と同じ読み方（Z の無いローカル時刻・日付だけ）。
        if let d = NoteJSON.parseDate(text) { return d }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: text)
    }
}
