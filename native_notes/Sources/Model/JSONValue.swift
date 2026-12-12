import Foundation

/// 中身を決めずに持つ JSON の値。
/// 段1で使わない項目(付箋・テキスト・AIの記録など)を、読んだまま書き戻すために使う。
/// こうしておくと、今のアプリのノートを読んで保存しても、知らない項目が消えない。
enum JSONValue: Codable, Equatable, Sendable {
  case null
  case bool(Bool)
  case int(Int)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let b = try? c.decode(Bool.self) {
      self = .bool(b)
    } else if let i = try? c.decode(Int.self) {
      self = .int(i)
    } else if let d = try? c.decode(Double.self) {
      self = .double(d)
    } else if let s = try? c.decode(String.self) {
      self = .string(s)
    } else if let a = try? c.decode([JSONValue].self) {
      self = .array(a)
    } else {
      self = .object(try c.decode([String: JSONValue].self))
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let b): try c.encode(b)
    case .int(let i): try c.encode(i)
    case .double(let d): try c.encode(d)
    case .string(let s): try c.encode(s)
    case .array(let a): try c.encode(a)
    case .object(let o): try c.encode(o)
    }
  }
}

/// 名前が決まっていないキー(残りの項目をまとめて読む・書くため)。
struct AnyKey: CodingKey {
  var stringValue: String
  var intValue: Int? { nil }

  init(_ string: String) { stringValue = string }
  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

extension KeyedDecodingContainer where Key == AnyKey {
  /// `known` に入っていないキーを全部、そのままの値で集める。
  func extras(excluding known: Set<String>) throws -> [String: JSONValue] {
    var out: [String: JSONValue] = [:]
    for key in allKeys where !known.contains(key.stringValue) {
      out[key.stringValue] = try decode(JSONValue.self, forKey: key)
    }
    return out
  }
}

extension KeyedEncodingContainer where Key == AnyKey {
  mutating func encodeExtras(_ extras: [String: JSONValue], excluding known: Set<String>) throws {
    for (k, v) in extras where !known.contains(k) {
      try encode(v, forKey: AnyKey(k))
    }
  }
}

/// Dart の `_r2`: 小数第2位で丸める(四捨五入は0から離れる向き。Dart の round と同じ)。
@inline(__always)
func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

/// Dart の `newId()` と同じ形の ID(マイクロ秒の36進 + 乱数の36進)。
func newId() -> String {
  let micros = Int(Date().timeIntervalSince1970 * 1_000_000)
  return String(micros, radix: 36) + String(Int.random(in: 0..<0x7FFFF), radix: 36)
}
