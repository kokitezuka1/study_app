import CoreGraphics
import Foundation

// 今のアプリ（models.dart の ImageNote）と同じキー（id, rect, imageKey, rotation）の JSON。
// rect は [左, 上, 幅, 高さ]（ページの画像座標）。画像のファイルは JSON に入れず、参照（imageKey）だけ持つ。

/// 貼った画像1枚。配列の後ろほど前面に出る。
struct ImageNote: Equatable, Identifiable, Sendable {
    var id: String
    /// 画像座標での枠（回転する前）。
    var rect: CGRect
    /// 画像ファイルの名前（Documents/notes/images/ の中）。
    var imageKey: String
    /// 回転（度・時計回り）。段2bでは回転の操作は作らず、読んだ値をそのまま書き戻す。
    var rotation: Double = 0
    /// この形に無い項目（今のアプリで増えた項目など）。読んだ値をそのまま書き戻す。
    var extra: [String: JSONValue] = [:]
}

/// 任意の JSON の値（知らない項目を、中身を変えずに持つため）。
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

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
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// キー名が決まっていない項目を読むための鍵。
struct DynamicJSONKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension ImageNote: Codable {
    private static let knownKeys: Set<String> = ["id", "rect", "imageKey", "rotation"]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        id = try c.decode(String.self, forKey: DynamicJSONKey("id"))
        let r = try c.decode([Double].self, forKey: DynamicJSONKey("rect"))
        guard r.count == 4 else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "rect は4つの数（左・上・幅・高さ）が要る"
            ))
        }
        rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        imageKey = try c.decode(String.self, forKey: DynamicJSONKey("imageKey"))
        rotation = try c.decodeIfPresent(Double.self, forKey: DynamicJSONKey("rotation")) ?? 0
        extra = [:]
        for key in c.allKeys where !Self.knownKeys.contains(key.stringValue) {
            extra[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(id, forKey: DynamicJSONKey("id"))
        try c.encode(
            [rect.minX, rect.minY, rect.width, rect.height].map(roundedTwoDecimals),
            forKey: DynamicJSONKey("rect")
        )
        try c.encode(imageKey, forKey: DynamicJSONKey("imageKey"))
        if rotation != 0 {
            try c.encode(roundedTwoDecimals(rotation), forKey: DynamicJSONKey("rotation"))
        }
        for (key, value) in extra where !Self.knownKeys.contains(key) {
            try c.encode(value, forKey: DynamicJSONKey(key))
        }
    }
}

// MARK: - 位置・大きさの計算（画像座標で行う。純粋な関数なので単体テストする）

enum ImageGeometry {
    enum Corner: CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight

        /// この角の反対側の角（大きさを変えるときに動かさない角）。
        var opposite: Corner {
            switch self {
            case .topLeft: .bottomRight
            case .topRight: .bottomLeft
            case .bottomLeft: .topRight
            case .bottomRight: .topLeft
            }
        }

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: isLeft ? rect.minX : rect.maxX, y: isTop ? rect.minY : rect.maxY)
        }
    }

    /// 自然な大きさの画像を、箱の中に縦横比を保ったまま入る大きさにする（拡大はしない）。
    static func fitted(natural: CGSize, within box: CGSize) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return box }
        let scale = min(1, box.width / natural.width, box.height / natural.height)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    /// 角をつかんで動かした結果。反対側の角は動かさず、縦横比を保つ。
    /// 幅が minWidth より小さくならないように止める。
    static func resized(_ rect: CGRect, dragging corner: Corner, to point: CGPoint, minWidth: CGFloat) -> CGRect {
        let anchor = corner.opposite.point(in: rect)
        let aspect = rect.height > 0 ? rect.width / rect.height : 1
        let width = max(minWidth, abs(point.x - anchor.x))
        let height = aspect > 0 ? width / aspect : width
        let x = corner.isLeft ? anchor.x - width : anchor.x
        let y = corner.isTop ? anchor.y - height : anchor.y
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 枠の角のうち、点から半径以内で一番近いもの（無ければ nil）。
    static func corner(of rect: CGRect, near point: CGPoint, radius: CGFloat) -> Corner? {
        var best: (Corner, CGFloat)?
        for corner in Corner.allCases {
            let c = corner.point(in: rect)
            let d = hypot(c.x - point.x, c.y - point.y)
            if d <= radius, best == nil || d < best!.1 {
                best = (corner, d)
            }
        }
        return best?.0
    }
}
