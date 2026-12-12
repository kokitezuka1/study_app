import CoreGraphics
import Foundation

// 今のアプリ（models.dart の Sticker）と同じキー（id, rect, color, mask, mw）の JSON。
// 暗記マーカーでなぞった帯（mask＝中心線、mw＝太さ）と、四角形の付箋（mask が無い）の両方を持つ。
// mask の点は rect の左上からの相対座標。rect・mask・mw は画像ピクセル座標（ページの画像の座標）。
// 復習の記録（ok・ng・lw・at・ss・due・cs・reps・lapses）、ラベル（label）、ヒント（hints）は
// この形では使わないので、読んだ値をそのまま `extra` に持って書き戻す。

/// 暗記マーカーの色（Dart の stickerColors。くすんだビンテージ調の5色）。
enum MarkerPalette {
    static let colors: [(name: String, argb: Int)] = [
        ("マスタード", 0xFFD4A84B), ("テラコッタ", 0xFFC4704F), ("ダスティブルー", 0xFF6E8FA6),
        ("セージ", 0xFF8E9B6A), ("ダスティローズ", 0xFFC98B8B),
    ]
    static var defaultColor: Int { colors[0].argb }

    /// 前の鮮やかな付箋の色を、今のビンテージ調の色に置き換える（Dart の vintageStickerColor と同じ）。
    static func vintage(_ argb: Int) -> Int {
        switch argb {
        case 0xFFFFC107: 0xFFD4A84B
        case 0xFFFF8A65: 0xFFC4704F
        case 0xFF4FC3F7: 0xFF6E8FA6
        case 0xFF9CCC65: 0xFF8E9B6A
        case 0xFFF48FB1: 0xFFC98B8B
        default: argb
        }
    }
}

/// 暗記マーカーの付箋1枚（帯または四角形）。
struct MarkerSticker: Equatable, Identifiable, Sendable {
    var id: String
    /// 画像座標の枠（左上・幅・高さ）。帯のときは、なぞった線の周りの外側の枠。
    var rect: CGRect
    /// ARGB（Dart の Color.value）。
    var color: Int
    /// 帯の中心線（rect の左上からの相対座標）。nil なら四角形の付箋。
    var mask: [CGPoint]?
    /// 帯の太さ（画像座標）。
    var maskWidth: Double?
    /// この形に無い項目（復習の記録・ラベル・ヒントなど）。読んだ値をそのまま書き戻す。
    var extra: [String: JSONValue] = [:]

    var isBand: Bool { mask != nil && maskWidth != nil }

    /// 画像座標の点 p が、この付箋の上にあるか（tolerance は画像座標での余白）。
    func contains(_ p: CGPoint, tolerance: CGFloat = 0) -> Bool {
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return false }
        guard let mask, let maskWidth else { return true }
        let local = CGPoint(x: p.x - rect.minX, y: p.y - rect.minY)
        let limit = CGFloat(maskWidth) / 2 + tolerance
        if mask.count == 1 {
            return MarkerSticker.distanceSquared(local, mask[0]) <= limit * limit
        }
        for i in 0..<(mask.count - 1) where MarkerSticker.segmentDistanceSquared(local, mask[i], mask[i + 1]) <= limit * limit {
            return true
        }
        return false
    }

    /// 帯の中心線を、画像座標に直した点（描くとき用）。帯でなければ空。
    func centerline() -> [CGPoint] {
        guard let mask else { return [] }
        return mask.map { CGPoint(x: $0.x + rect.minX, y: $0.y + rect.minY) }
    }

    /// なぞった点から帯を作る（Dart の addMarkerSticker と同じ。枠は点の範囲を太さの半分だけ広げたもの）。
    static func band(points: [CGPoint], width: Double, color: Int, id: String = NoteID.make()) -> MarkerSticker {
        let bounds = pointsBounds(points).insetBy(dx: -CGFloat(width) / 2, dy: -CGFloat(width) / 2)
        return MarkerSticker(
            id: id,
            rect: bounds,
            color: color,
            mask: points.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) },
            maskWidth: width,
            extra: newRecordFields
        )
    }

    /// 新しく作った付箋に持たせる、復習の記録の既定値（Dart の toJson と同じ項目）。
    static var newRecordFields: [String: JSONValue] {
        [
            "label": .string(""), "ok": .number(0), "ng": .number(0), "lw": .bool(false),
            "at": .null, "ss": .number(0), "due": .null, "cs": .string("newCard"),
            "reps": .number(0), "lapses": .number(0),
        ]
    }

    static func pointsBounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func distanceSquared(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return dx * dx + dy * dy
    }

    /// 点 p と線分 a–b の距離の2乗（Dart の _segmentDistanceSquared と同じ）。
    private static func segmentDistanceSquared(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x, aby = b.y - a.y
        let len2 = abx * abx + aby * aby
        guard len2 > 0 else { return distanceSquared(p, a) }
        var t = ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2
        t = min(max(t, 0), 1)
        return distanceSquared(p, CGPoint(x: a.x + abx * t, y: a.y + aby * t))
    }
}

extension MarkerSticker: Codable {
    private static let knownKeys: Set<String> = ["id", "rect", "color", "mask", "mw"]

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
        color = MarkerPalette.vintage(try c.decode(Int.self, forKey: DynamicJSONKey("color")))
        if let flat = try c.decodeIfPresent([Double].self, forKey: DynamicJSONKey("mask")) {
            mask = stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }
        } else {
            mask = nil
        }
        maskWidth = try c.decodeIfPresent(Double.self, forKey: DynamicJSONKey("mw"))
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
        try c.encode(color, forKey: DynamicJSONKey("color"))
        if let mask {
            try c.encode(
                mask.flatMap { [roundedTwoDecimals(Double($0.x)), roundedTwoDecimals(Double($0.y))] },
                forKey: DynamicJSONKey("mask")
            )
        }
        if let maskWidth {
            try c.encode(roundedTwoDecimals(maskWidth), forKey: DynamicJSONKey("mw"))
        }
        for (key, value) in extra where !Self.knownKeys.contains(key) {
            try c.encode(value, forKey: DynamicJSONKey(key))
        }
    }
}
