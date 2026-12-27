import CoreShims

/// JSON の読み書き（SyncJSON.decode / encode の代わり）。
/// Linux の JSONDecoder は、何でも入る形（JSONValue）を読むのがとても遅い。中身は同じ結果になるように書いてある（FastJSONTests）。
enum FastJSON {
    // MARK: 読む

    static func decode(_ data: Data) -> JSONValue? {
        data.withUnsafeBytes { raw -> JSONValue? in
            var p = Parser(bytes: raw.bindMemory(to: UInt8.self))
            guard let value = p.value(0) else { return nil }
            p.space()
            return p.at == p.bytes.count ? value : nil
        }
    }

    private struct Parser {
        let bytes: UnsafeBufferPointer<UInt8>
        var at = 0

        init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

        mutating func space() {
            while at < bytes.count, bytes[at] == 0x20 || bytes[at] == 0x0A || bytes[at] == 0x0D || bytes[at] == 0x09 { at += 1 }
        }

        mutating func value(_ depth: Int) -> JSONValue? {
            space()
            guard depth < 400, at < bytes.count else { return nil }
            switch bytes[at] {
            case UInt8(ascii: "{"):
                at += 1
                var out: JSONObject = [:]
                space()
                if at < bytes.count, bytes[at] == UInt8(ascii: "}") { at += 1; return .object(out) }
                while true {
                    space()
                    guard let key = string() else { return nil }
                    space()
                    guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { return nil }
                    at += 1
                    guard let item = value(depth + 1) else { return nil }
                    out[key] = item
                    space()
                    guard at < bytes.count else { return nil }
                    at += 1
                    if bytes[at - 1] == UInt8(ascii: ",") { continue }
                    return bytes[at - 1] == UInt8(ascii: "}") ? .object(out) : nil
                }
            case UInt8(ascii: "["):
                at += 1
                var out: [JSONValue] = []
                space()
                if at < bytes.count, bytes[at] == UInt8(ascii: "]") { at += 1; return .array(out) }
                while true {
                    guard let item = value(depth + 1) else { return nil }
                    out.append(item)
                    space()
                    guard at < bytes.count else { return nil }
                    at += 1
                    if bytes[at - 1] == UInt8(ascii: ",") { continue }
                    return bytes[at - 1] == UInt8(ascii: "]") ? .array(out) : nil
                }
            case UInt8(ascii: "\""): return string().map { .string($0) }
            case UInt8(ascii: "t"): return word("true") ? .bool(true) : nil
            case UInt8(ascii: "f"): return word("false") ? .bool(false) : nil
            case UInt8(ascii: "n"): return word("null") ? .null : nil
            default: return number()
            }
        }

        private mutating func word(_ text: StaticString) -> Bool {
            let n = text.utf8CodeUnitCount
            guard at + n <= bytes.count, memcmp(bytes.baseAddress! + at, text.utf8Start, n) == 0 else { return false }
            at += n
            return true
        }

        private static let powers: [Double] = (0...22).map { pow(10, Double($0)) }

        private mutating func number() -> JSONValue? {
            let start = at
            var negative = false, digits: UInt64 = 0, count = 0, fraction = 0, simple = true
            if at < bytes.count, bytes[at] == UInt8(ascii: "-") { negative = true; at += 1 }
            let first = at
            while at < bytes.count, bytes[at] &- 48 < 10 {
                if count < 19 { digits = digits * 10 + UInt64(bytes[at] - 48) }
                count += 1; at += 1
            }
            guard at > first, !(bytes[first] == 48 && at - first > 1) else { return nil }
            if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
                at += 1
                let from = at
                while at < bytes.count, bytes[at] &- 48 < 10 {
                    if count < 19 { digits = digits * 10 + UInt64(bytes[at] - 48) }
                    count += 1; at += 1
                }
                fraction = at - from
                guard fraction > 0 else { return nil }
            }
            if at < bytes.count, bytes[at] | 0x20 == UInt8(ascii: "e") {
                simple = false
                at += 1
                if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
                let from = at
                while at < bytes.count, bytes[at] &- 48 < 10 { at += 1 }
                guard at > from else { return nil }
            }
            // 15桁までで 10^22 までなら、割り算1回で正しく丸まる（それ以外は標準の読み方に任せる）。
            if simple, count <= 15, fraction <= 22 {
                let n = Double(digits) / Self.powers[fraction]
                return .number(negative ? -n : n)
            }
            guard let n = Double(String(decoding: bytes[start..<at], as: UTF8.self)), n.isFinite else { return nil }
            return .number(n)
        }

        private mutating func string() -> String? {
            guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { return nil }
            at += 1
            let start = at
            while at < bytes.count, bytes[at] != UInt8(ascii: "\""), bytes[at] != UInt8(ascii: "\\") {
                if bytes[at] < 0x20 { return nil }
                at += 1
            }
            guard at < bytes.count else { return nil }
            if bytes[at] == UInt8(ascii: "\"") {
                at += 1
                return String(validating: bytes[start..<(at - 1)], as: UTF8.self)
            }
            var out = Array(bytes[start..<at])
            while at < bytes.count {
                let c = bytes[at]
                at += 1
                if c == UInt8(ascii: "\"") { return String(validating: out, as: UTF8.self) }
                if c < 0x20 { return nil }
                guard c == UInt8(ascii: "\\") else { out.append(c); continue }
                guard at < bytes.count else { return nil }
                let e = bytes[at]
                at += 1
                switch e {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(e)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    guard var code = hex() else { return nil }
                    if (0xD800..<0xDC00).contains(code) {
                        guard at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else { return nil }
                        at += 2
                        guard let low = hex(), (0xDC00..<0xE000).contains(low) else { return nil }
                        code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { return nil }
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                default: return nil
                }
            }
            return nil
        }

        private mutating func hex() -> UInt32? {
            guard at + 4 <= bytes.count, let n = UInt32(String(decoding: bytes[at..<(at + 4)], as: UTF8.self), radix: 16) else { return nil }
            at += 4
            return n
        }
    }

    // MARK: 書く（項目は名前の順）

    static func encode(_ value: JSONValue) -> Data {
        var out: [UInt8] = []
        write(value, &out)
        return Data(out)
    }

    private static func write(_ value: JSONValue, _ out: inout [UInt8]) {
        switch value {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case .number(let n):
            if !n.isFinite {
                out.append(contentsOf: "null".utf8)
            } else if n == n.rounded(), abs(n) < 9e15 {
                n == 0 && n.sign == .minus ? out.append(contentsOf: "-0".utf8) : out.append(contentsOf: String(Int64(n)).utf8)
            } else {
                out.append(contentsOf: n.description.utf8)
            }
        case .string(let s): write(s, &out)
        case .array(let list):
            out.append(UInt8(ascii: "["))
            for (i, item) in list.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                write(item, &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let map):
            out.append(UInt8(ascii: "{"))
            for (i, key) in map.keys.sorted().enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                write(key, &out)
                out.append(UInt8(ascii: ":"))
                write(map[key]!, &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func write(_ text: String, _ out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for c in text.utf8 {
            switch c {
            case UInt8(ascii: "\""): out.append(contentsOf: [0x5C, 0x22])
            case UInt8(ascii: "\\"): out.append(contentsOf: [0x5C, 0x5C])
            case 0x0A: out.append(contentsOf: [0x5C, 0x6E])
            case 0x0D: out.append(contentsOf: [0x5C, 0x72])
            case 0x09: out.append(contentsOf: [0x5C, 0x74])
            case 0..<0x20: out.append(contentsOf: String(format: "\\u%04x", Int(c)).utf8)
            default: out.append(c)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}
