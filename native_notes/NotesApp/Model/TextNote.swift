import CoreGraphics
import Foundation

// 今のアプリ（models.dart の TextNote）と同じキーの JSON。
// rect は [左, 上, 幅, 高さ]（ページの画像座標・回転する前の枠）。
// 省略できる項目は、Dart と同じく既定値のときは書かない（rot・b・i・u・st・ff・al・bs・bc・ed）。

/// テキストボックス1つ。配列の後ろほど前面に出る。
struct TextNote: Equatable, Identifiable, Sendable {
    /// 箱の背景色の既定（Dart の 0xFFFFF59D。薄い黄色）。
    static let defaultBoxColor = 0xFFFF_F59D
    /// 文字の色の既定（Dart の 0xFF202124）。
    static let defaultColor = 0xFF20_2124

    var id: String
    /// 画像座標での枠（回転する前）。回転は枠の中心まわり。
    var rect: CGRect
    var text: String
    /// ARGB。
    var color: Int
    /// 文字の大きさ（画像座標）。
    var fontSize: Double
    /// 回転（度・時計回り）。段2dでは回転の操作は作らず、読んだ値をそのまま書き戻す。
    var rotation: Double = 0
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    /// フォント名（空なら標準）。
    var fontFamily = ""
    /// 0 左 / 1 中 / 2 右。
    var align = 0
    /// 0 なし / 1 背景色 / 2 枠線。
    var boxStyle = 0
    var boxColor = TextNote.defaultBoxColor
    /// 文字を最後に直した時刻（エポックミリ秒）。0 は記録なし。
    var editedAt = 0
    /// この形に無い項目。読んだ値をそのまま書き戻す。
    var extra: [String: JSONValue] = [:]
}

extension TextNote: Codable {
    private static let knownKeys: Set<String> = [
        "id", "rect", "text", "color", "fs", "rot", "b", "i", "u", "st", "ff", "al", "bs", "bc", "ed",
    ]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        func key(_ name: String) -> DynamicJSONKey { DynamicJSONKey(name) }
        func flag(_ name: String) throws -> Bool {
            switch try c.decodeIfPresent(JSONValue.self, forKey: key(name)) {
            case .bool(let value)?: value
            case .number(let value)?: value == 1
            default: false
            }
        }
        func int(_ name: String, default value: Int) throws -> Int {
            guard let n = try c.decodeIfPresent(Double.self, forKey: key(name)) else { return value }
            return Int(n)
        }

        id = try c.decode(String.self, forKey: key("id"))
        let r = try c.decode([Double].self, forKey: key("rect"))
        guard r.count == 4 else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "rect は4つの数（左・上・幅・高さ）が要る"
            ))
        }
        rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        text = try c.decodeIfPresent(String.self, forKey: key("text")) ?? ""
        color = try int("color", default: Self.defaultColor)
        fontSize = try c.decodeIfPresent(Double.self, forKey: key("fs")) ?? 24
        rotation = try c.decodeIfPresent(Double.self, forKey: key("rot")) ?? 0
        bold = try flag("b")
        italic = try flag("i")
        underline = try flag("u")
        strike = try flag("st")
        fontFamily = try c.decodeIfPresent(String.self, forKey: key("ff")) ?? ""
        align = try int("al", default: 0)
        boxStyle = try int("bs", default: 0)
        boxColor = try int("bc", default: Self.defaultBoxColor)
        editedAt = try int("ed", default: 0)
        extra = [:]
        for k in c.allKeys where !Self.knownKeys.contains(k.stringValue) {
            extra[k.stringValue] = try c.decode(JSONValue.self, forKey: k)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        func key(_ name: String) -> DynamicJSONKey { DynamicJSONKey(name) }
        try c.encode(id, forKey: key("id"))
        try c.encode([rect.minX, rect.minY, rect.width, rect.height].map(roundedTwoDecimals), forKey: key("rect"))
        try c.encode(text, forKey: key("text"))
        try c.encode(color, forKey: key("color"))
        try c.encode(roundedTwoDecimals(fontSize), forKey: key("fs"))
        if rotation != 0 { try c.encode(roundedTwoDecimals(rotation), forKey: key("rot")) }
        if bold { try c.encode(1, forKey: key("b")) }
        if italic { try c.encode(1, forKey: key("i")) }
        if underline { try c.encode(1, forKey: key("u")) }
        if strike { try c.encode(1, forKey: key("st")) }
        if !fontFamily.isEmpty { try c.encode(fontFamily, forKey: key("ff")) }
        if align != 0 { try c.encode(align, forKey: key("al")) }
        if boxStyle != 0 { try c.encode(boxStyle, forKey: key("bs")) }
        if boxStyle != 0 || boxColor != Self.defaultBoxColor { try c.encode(boxColor, forKey: key("bc")) }
        if editedAt != 0 { try c.encode(editedAt, forKey: key("ed")) }
        for (k, value) in extra where !Self.knownKeys.contains(k) {
            try c.encode(value, forKey: key(k))
        }
    }
}

// MARK: - 新しい箱の見た目（ツールバーで選ぶ。ノートを開いている間だけ覚える）

/// 次に作る箱（と、選んでいる箱）に使う見た目。
struct TextStyleSettings: Equatable, Sendable {
    var fontSize: Double = TextStyleSettings.sizePresets[1].size
    var color: Int = TextNote.defaultColor
    var bold = false
    var align = 0
    var boxStyle = 0

    /// 文字の大きさの候補（画像座標。A4 縦 1240px の幅に対して）。
    static let sizePresets: [(name: String, size: Double)] = [("小", 24), ("中", 36), ("大", 54), ("特大", 80)]
    static let colorPresets: [(name: String, argb: Int)] = [
        ("黒", TextNote.defaultColor), ("青", 0xFF1E_63D6), ("赤", 0xFFE5_3935), ("緑", 0xFF2E_7D32),
    ]
    static let alignNames = ["左揃え", "中央揃え", "右揃え"]
    static let alignSymbols = ["text.alignleft", "text.aligncenter", "text.alignright"]
    static let boxNames = ["なし", "背景色", "枠線"]

    /// この見た目を箱に当てる（文字と位置はそのまま）。
    func apply(to note: inout TextNote) {
        note.fontSize = fontSize
        note.color = color
        note.bold = bold
        note.align = align
        note.boxStyle = boxStyle
    }

    /// 箱の見た目を読み取る（選んだ箱のメニューに今の値を出すため）。
    init(from note: TextNote) {
        fontSize = note.fontSize
        color = note.color
        bold = note.bold
        align = note.align
        boxStyle = note.boxStyle
    }

    init() {}
}

// MARK: - 位置と大きさ（画像座標。純粋な関数なので単体テストする）

enum TextNoteGeometry {
    /// 行の高さ（文字の大きさに対する倍率。Dart の height: 1.25 と同じ）。
    static let lineHeightRatio = 1.25
    /// 新しい箱の幅（ページの幅に対する割合）。
    static let newBoxWidthRatio = 0.4
    /// 箱の幅の最小（文字の大きさに対する倍率）。
    static let minWidthRatio = 2.0

    /// 箱の中の余白（Dart の padding = fontSize * 0.15）。
    static func padding(fontSize: Double) -> Double { fontSize * 0.15 }

    /// 1行だけの箱の高さ。
    static func singleLineHeight(fontSize: Double) -> Double {
        fontSize * lineHeightRatio + padding(fontSize: fontSize) * 2
    }

    static func minWidth(fontSize: Double) -> Double { fontSize * minWidthRatio }

    /// タップした所に作る新しい箱。左上をタップした点に置き、ページからはみ出さないよう左へ寄せる。
    static func newBox(at point: CGPoint, pageSize: CGSize, fontSize: Double, area: CGRect? = nil) -> CGRect {
        let width = max(minWidth(fontSize: fontSize), min(pageSize.width * newBoxWidthRatio, pageSize.width))
        let height = singleLineHeight(fontSize: fontSize)
        // 置ける範囲: ふつうはページの中。フリーボードで広げたページは、広げた所まで（area）。
        let bounds = area ?? CGRect(origin: .zero, size: pageSize)
        let x = min(max(bounds.minX, point.x), max(bounds.minX, bounds.maxX - width))
        let y = min(max(bounds.minY, point.y - height / 2), max(bounds.minY, bounds.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 右の辺をつかんで幅を変えた結果（左の辺は動かさない）。
    static func resizedWidth(_ rect: CGRect, by dx: CGFloat, fontSize: Double) -> CGRect {
        var r = rect
        r.size.width = max(CGFloat(minWidth(fontSize: fontSize)), rect.width + dx)
        return r
    }

    /// 文字の高さ（測った値）から、箱の高さを決める（1行より低くしない）。
    static func boxHeight(textHeight: Double, fontSize: Double) -> Double {
        max(singleLineHeight(fontSize: fontSize), textHeight + padding(fontSize: fontSize) * 2)
    }

    /// 点（画像座標）が、回転した箱の上にあるか（Dart の contains と同じ式）。
    static func contains(_ note: TextNote, _ point: CGPoint) -> Bool {
        note.rect.contains(toLocal(note, point))
    }

    /// 回転した箱の上の点を、回転する前の枠の座標へ戻す。
    static func toLocal(_ note: TextNote, _ point: CGPoint) -> CGPoint {
        guard note.rotation != 0 else { return point }
        let c = CGPoint(x: note.rect.midX, y: note.rect.midY)
        let a = -note.rotation * .pi / 180
        let dx = point.x - c.x, dy = point.y - c.y
        return CGPoint(x: c.x + dx * cos(a) - dy * sin(a), y: c.y + dx * sin(a) + dy * cos(a))
    }
}
