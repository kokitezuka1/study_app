import Foundation

// 同期で使う JSON の道具。今のアプリ（Dart）の Map / List と同じ考え方で JSONValue を扱う。
// - 文字の大小は Dart の compareTo と同じく UTF-16 の並び。
// - 指紋（jsonFingerprint）は Dart の `f1:` 形式と同じ値になるよう、同じ手順で混ぜる。

typealias JSONObject = [String: JSONValue]

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    /// JSON の null（Dart の null と同じ扱い）か。
    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

enum SyncJSON {
    /// Dart の `a.compareTo(b)`（UTF-16 の並び）。負・0・正。
    static func compare(_ a: String, _ b: String) -> Int {
        var ia = a.utf16.makeIterator()
        var ib = b.utf16.makeIterator()
        while true {
            let ca = ia.next()
            let cb = ib.next()
            switch (ca, cb) {
            case (nil, nil): return 0
            case (nil, _): return -1
            case (_, nil): return 1
            case let (x?, y?):
                if x != y { return x < y ? -1 : 1 }
            }
        }
    }

    static func less(_ a: String, _ b: String) -> Bool { compare(a, b) < 0 }

    /// Dart の `'${value}'`（文字列の埋め込み）。数は整数なら整数の形。
    static func dartString(_ value: JSONValue?) -> String {
        guard let value else { return "null" }
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .string(let s): return s
        case .number(let n):
            if n.isFinite, n == n.rounded(), abs(n) < 9e15 { return String(Int64(n)) }
            return String(n)
        case .array, .object:
            return jsonFingerprint(value)
        }
    }

    /// null でない値（Dart の `m[key] != null`）。
    static func nonNull(_ value: JSONValue?) -> JSONValue? {
        guard let value, !value.isNull else { return nil }
        return value
    }

    static func string(_ value: JSONValue?) -> String? {
        if case .string(let s)? = value { return s }
        return nil
    }

    static func number(_ value: JSONValue?) -> Double? {
        if case .number(let n)? = value { return n }
        return nil
    }

    static func int64(_ value: JSONValue?) -> Int64? {
        guard let n = number(value), n.isFinite, abs(n) < 9.2e18 else { return nil }
        return Int64(n)
    }

    static func object(_ value: JSONValue?) -> JSONObject? {
        if case .object(let o)? = value { return o }
        return nil
    }

    static func array(_ value: JSONValue?) -> [JSONValue]? {
        if case .array(let a)? = value { return a }
        return nil
    }

    /// 配列の中の Map だけ（Dart の `_maps`）。
    static func maps(_ value: JSONValue?) -> [JSONObject] {
        guard let list = array(value) else { return [] }
        return list.compactMap { if case .object(let o) = $0 { return o } else { return nil } }
    }

    /// Map ならそのまま、そうでなければ空（Dart の `_strMap`）。
    static func strMap(_ value: JSONValue?) -> JSONObject {
        object(value) ?? [:]
    }

    /// 値が文字列の項目だけ（墓石・版の表。Dart の `_goneOf`）。
    static func stringMap(_ value: JSONValue?) -> [String: String] {
        guard let o = object(value) else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in o { if case .string(let s) = v { out[k] = s } }
        return out
    }

    static func value(_ map: [String: String]) -> JSONValue {
        .object(map.mapValues { .string($0) })
    }

    static func list(_ maps: [JSONObject]) -> JSONValue {
        .array(maps.map { .object($0) })
    }

    // MARK: 読み書き

    static func decode(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func decodeObject(_ data: Data) -> JSONObject? {
        object(decode(data))
    }

    static func encode(_ value: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)) ?? Data("null".utf8)
    }

    static func encode(_ object: JSONObject) -> Data {
        encode(.object(object))
    }

    /// ISO 8601 の時刻（Dart の DateTime.tryParse と同じく、読めなければ 0）をミリ秒に。
    static func millis(ofISO value: JSONValue?) -> Int64 {
        guard let text = string(value), let date = NoteJSON.parseDate(text) else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func iso(millis: Int64) -> String {
        NoteJSON.formatUTC(Date(timeIntervalSince1970: Double(millis) / 1000))
    }
}

/// キーの並び順と 1.0 / 1 の書き方の違いに左右されない、JSON の指紋（Dart の jsonFingerprint と同じ値）。
func jsonFingerprint(_ value: JSONValue?) -> String {
    var hasher = JSONFingerprintHasher()
    hasher.add(value)
    return hasher.result()
}

func jsonFingerprint(_ object: JSONObject) -> String {
    jsonFingerprint(.object(object))
}

/// Dart の `_FingerprintHasher` と同じ手順（64bit で折り返す計算）。
struct JSONFingerprintHasher {
    private static let mul: UInt64 = 0x1F3D_5B79
    private static let tagMap: UInt64 = 1, tagList: UInt64 = 2, tagInt: UInt64 = 3, tagDouble: UInt64 = 4
    private static let tagString: UInt64 = 5, tagBool: UInt64 = 6, tagNull: UInt64 = 7

    private var a: UInt64 = 0x2545_F491
    private var b: UInt64 = 0x4F6C_DD1D

    init() {}

    private mutating func step(_ v: UInt64) {
        a = ((a ^ v) &* Self.mul) &+ 0x9E37_79B9
        a ^= a >> 29
        b = ((b &+ v) &* 0x2C1B_3C6D) ^ (b >> 17)
    }

    private mutating func step(int v: Int64) {
        step(UInt64(bitPattern: v))
    }

    mutating func add(_ value: JSONValue?) {
        guard let value else {
            step(Self.tagNull)
            return
        }
        switch value {
        case .object(let map):
            step(Self.tagMap)
            let keys = map.keys.sorted(by: SyncJSON.less)
            step(int: Int64(keys.count))
            for k in keys {
                addString(k)
                add(map[k])
            }
        case .array(let list):
            step(Self.tagList)
            step(int: Int64(list.count))
            for e in list { add(e) }
        case .number(let n):
            // Dart の JSON は整数を int で持つ。int と、整数の値の double は同じ扱い。
            if n.isFinite, n == n.rounded(.towardZero), abs(n) < 9.2e18 {
                step(Self.tagInt)
                step(int: Int64(n))
            } else {
                step(Self.tagDouble)
                step(n.bitPattern)
            }
        case .string(let s):
            step(Self.tagString)
            addString(s)
        case .bool(let flag):
            step(Self.tagBool)
            step(flag ? 1 : 0)
        case .null:
            step(Self.tagNull)
        }
    }

    private mutating func addString(_ s: String) {
        step(int: Int64(s.utf16.count))
        for unit in s.utf16 { step(UInt64(unit)) }
    }

    func result() -> String {
        func hex(_ v: UInt64) -> String {
            let low = String(v & 0xFFFF_FFFF, radix: 16)
            let high = String((v >> 32) & 0xFFFF_FFFF, radix: 16)
            return String(repeating: "0", count: 8 - low.count) + low
                + String(repeating: "0", count: 8 - high.count) + high
        }
        return "f1:" + hex(a) + hex(b)
    }
}
