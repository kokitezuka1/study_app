import Foundation
import PencilKit

// ペンの設定（今のアプリの lib/ink/pen_case.dart の PenSlot、widgets/pen_preset_strip.dart の PenPresets、
// widgets/eraser_settings.dart の消しゴムの種類）を移したもの。
// 保存の形は Dart の PenSlot.toJson と同じキー（id・type・color・size・opacity・holdToShape・straightLine）。
// 線は PencilKit で描くので、ペンの種類は PencilKit のインクの種類に置き換える。

/// ペンの種類（Dart の PenType のうち、線を書くもの）。保存の名前も Dart と同じ。
enum PenType: String, Codable, CaseIterable, Sendable {
    case pen, ball, art, line, pencil, highlighter
    /// 水彩・クレヨン（フリーボードのパレットと同じ道具。PencilKit の watercolor / crayon）。
    case watercolor, crayon

    /// Dart の名前から。フローペン（flow）は普通のペンにまとめる（Dart と同じ）。線を書かない道具は nil。
    static func fromFlutterName(_ name: String?) -> PenType? {
        if name == "flow" { return .pen }
        return name.flatMap(PenType.init(rawValue:))
    }

    var label: String {
        switch self {
        case .pen: "ペン"
        case .ball: "ボールペン"
        case .art: "アートペン"
        case .line: "ラインペン"
        case .pencil: "鉛筆"
        case .highlighter: "蛍光ペン"
        case .watercolor: "水彩"
        case .crayon: "クレヨン"
        }
    }

    /// ツールバーとメニューの記号（SF Symbols）。
    var symbolName: String {
        switch self {
        case .pen: "pencil.tip"
        case .ball: "pencil.line"
        case .art: "paintbrush.pointed"
        case .line: "line.diagonal"
        case .pencil: "pencil"
        case .highlighter: "highlighter"
        case .watercolor: "paintbrush"
        case .crayon: "scribble.variable"
        }
    }

    /// PencilKit のインク。ボールペン・ラインペンは太さが変わらない線（monoline）、アートペンは万年筆。
    var inkType: PKInk.InkType {
        switch self {
        case .pen: .pen
        case .ball, .line: .monoline
        case .art: .fountainPen
        case .pencil: .pencil
        case .highlighter: .marker
        case .watercolor: .watercolor
        case .crayon: .crayon
        }
    }

    var isMarker: Bool { self == .highlighter }

    /// 濃さ（不透明度）を変えられるか。蛍光ペンは PencilKit のマーカーが半透明なので出さない。
    var hasOpacity: Bool { self != .highlighter }

    /// 種類ごとの既定（Dart の PenSlot.defaults と同じ太さ・色）。
    var defaultSize: Double {
        switch self {
        case .pen, .ball: 1.4
        case .art: 2.2
        case .line: 1.2
        case .pencil: 1.6
        case .highlighter: 8
        case .watercolor: 6
        case .crayon: 3
        }
    }

    var defaultColor: Int {
        switch self {
        case .pencil: 0xFF5F_6368
        case .highlighter: 0xFFFF_EB3B
        default: 0xFF20_2124
        }
    }

    /// 「よく使う」色・太さの初めの値（Dart の PenPresets.defaultColors / defaultWidths）。
    var defaultPresetColors: [Int] {
        switch self {
        case .highlighter: [0xFFFF_EB3B, 0xFFFF_80AB, 0xFF9C_CC65, 0xFF4F_C3F7]
        case .pencil: [0xFF5F_6368, 0xFF20_2124, 0xFF1A_73E8, 0xFFE5_3935]
        default: [0xFF20_2124, 0xFF1A_73E8, 0xFFE5_3935, 0xFF2E_7D32]
        }
    }

    var defaultPresetSizes: [Double] {
        switch self {
        case .highlighter: [5, 8, 14]
        case .art: [1.2, 2.2, 4]
        case .pencil: [0.8, 1.6, 3]
        default: [0.8, 1.4, 2.6]
        }
    }
}

// MARK: - 保存の線の `k`（Dart の strokeKindFor）と PencilKit のインク

enum InkKind {
    /// PencilKit のインク → 保存の `k`。普通のペンは nil（今までの線と同じ。Dart では一定の太さで描く）。
    nonisolated static func strokeKind(for inkType: PKInk.InkType) -> String? {
        switch inkType {
        case .pencil: "pencil"
        case .fountainPen: "brush"
        case .monoline: "ball"
        case .watercolor: "watercolor"
        case .crayon: "crayon"
        default: nil
        }
    }

    /// 保存の線 → PencilKit のインク。
    nonisolated static func inkType(kind: String?, isMarker: Bool) -> PKInk.InkType {
        if isMarker { return .marker }
        switch kind ?? "" {
        case "pencil": return .pencil
        case "brush": return .fountainPen
        case "ball": return .monoline
        case "watercolor": return .watercolor
        case "crayon": return .crayon
        default: return .pen
        }
    }
}

// MARK: - ペン1本

/// ペンケースの1本（Dart の PenSlot）。太さ size は Dart と同じ単位（0.2〜20。ページ幅 ÷ 500 が 1）。
struct PenSettings: Codable, Equatable, Sendable {
    static let minSize = 0.2
    static let maxSize = 20.0
    static let minOpacity = 0.1

    var id: String
    var type: PenType
    /// ARGB。
    var color: Int
    var size: Double
    /// 濃さ（0.1〜1）。インクの色の透明度に掛ける。
    var opacity: Double
    /// 描いて止めると図形に直す（ペンごと。Goodnotes の「描いて止める」）。
    var holdToShape: Bool
    /// 蛍光ペンの「直線で引く」。描き終えた線を、始点と終点を結ぶ直線にする。
    var straightLine: Bool

    init(id: String = NoteID.make(), type: PenType, color: Int, size: Double, opacity: Double = 1,
         holdToShape: Bool = true, straightLine: Bool = false) {
        self.id = id
        self.type = type
        self.color = color
        self.size = min(max(size, Self.minSize), Self.maxSize)
        self.opacity = min(max(opacity, Self.minOpacity), 1)
        self.holdToShape = holdToShape
        self.straightLine = straightLine
    }

    /// 色と太さ（白紙の A4 ページの画像座標）だけで作る普通のペン（今までの形）。
    init(color: Int, width: Double) {
        self.init(id: "pen", type: .pen, color: color, size: width * 500 / StudyPage.blankWidth)
    }

    static func defaults(_ type: PenType, id: String = NoteID.make(), color: Int? = nil) -> PenSettings {
        PenSettings(id: id, type: type, color: color ?? type.defaultColor, size: type.defaultSize)
    }

    /// 白紙の A4 ページ（幅 1240）での線の太さ（画像座標）。
    var width: Double {
        get { width(onPageWidth: StudyPage.blankWidth) }
        set { size = min(max(newValue * 500 / StudyPage.blankWidth, Self.minSize), Self.maxSize) }
    }

    /// ページの画像の幅に対する線の太さ（Dart の widthOn と同じ。写真のページでも見た目の太さがそろう）。
    func width(onPageWidth pageWidth: Double) -> Double {
        pageWidth * size / 500
    }

    /// 描くインクの色（濃さを透明度に掛ける。蛍光ペンは掛けない）。
    var inkColor: Int {
        guard type.hasOpacity, opacity < 1 else { return color }
        let alpha = Double((UInt32(truncatingIfNeeded: color) >> 24) & 0xFF) * opacity
        let byte = Int(min(max(alpha.rounded(), 0), 255))
        return (byte << 24) | (color & 0x00FF_FFFF)
    }

    /// 図形に直すか（蛍光ペンの「直線で引く」がオンのときは、そちらを使う）。
    var snapsToShape: Bool { holdToShape && !(type == .highlighter && straightLine) }

    // MARK: JSON（Dart の PenSlot.toJson と同じキー。前の形 {color, width} も読む）

    private enum CodingKeys: String, CodingKey {
        case id, type, color, size, opacity, holdToShape, straightLine, width
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = PenType.fromFlutterName(try c.decodeIfPresent(String.self, forKey: .type)) ?? .pen
        let d = PenSettings.defaults(type, id: type.rawValue)
        let size: Double
        if let saved = try c.decodeIfPresent(Double.self, forKey: .size) {
            size = saved
        } else if let width = try c.decodeIfPresent(Double.self, forKey: .width) {
            size = width * 500 / StudyPage.blankWidth
        } else {
            size = d.size
        }
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? NoteID.make(),
            type: type,
            color: try c.decodeIfPresent(Int.self, forKey: .color) ?? d.color,
            size: size,
            opacity: try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1,
            holdToShape: try c.decodeIfPresent(Bool.self, forKey: .holdToShape) ?? true,
            straightLine: try c.decodeIfPresent(Bool.self, forKey: .straightLine) ?? false
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type.rawValue, forKey: .type)
        try c.encode(color, forKey: .color)
        try c.encode(size, forKey: .size)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(holdToShape, forKey: .holdToShape)
        try c.encode(straightLine, forKey: .straightLine)
    }
}

// MARK: - 色

enum PenPalette {
    /// ペン設定の色の並び（Dart の penCasePalette）。
    static let colors: [Int] = [
        0xFF00_0000, 0xFFE5_3935, 0xFF2F_7CF6, 0xFFFF_FFFF, 0xFFA8_CDF2,
        0xFFF4_B8CF, 0xFF8F_B89A, 0xFFC9_C0F5, 0xFFFF_EB3B, 0xFF5F_6368,
    ]

    /// 自分で作った色を覚えておく数。
    static let maxCustomColors = 12

    /// 色の名前（メニュー・読み上げ用）。知らない色は 16 進。
    static func name(of argb: Int) -> String {
        switch argb & 0x00FF_FFFF {
        case 0x000000, 0x202124: "黒"
        case 0xE53935, 0xD93025: "赤"
        case 0x2F7CF6, 0x1A73E8, 0x1E63D6: "青"
        case 0xFFFFFF: "白"
        case 0xA8CDF2, 0x4FC3F7: "水色"
        case 0xF4B8CF, 0xFF80AB: "ピンク"
        case 0x8FB89A, 0x2E7D32, 0x9CCC65: "緑"
        case 0xC9C0F5: "薄紫"
        case 0xFFEB3B: "黄"
        case 0x5F6368: "灰色"
        default: "#" + String(format: "%06X", argb & 0x00FF_FFFF)
        }
    }

    /// 自分で作った色を足す（同じ色は前のを消して後ろへ。多すぎたら古いものから消す。Dart の addCustomColor）。
    static func adding(_ color: Int, to colors: [Int]) -> [Int] {
        var result = colors.filter { $0 != color }
        result.append(color)
        if result.count > maxCustomColors {
            result.removeFirst(result.count - maxCustomColors)
        }
        return result
    }
}

// MARK: - よく使う色・太さ（ペンの種類ごと）

/// Dart の PenPresets（`penPresets`: {種類: {colors: [4色], widths: [3つ]}}）。
struct PenPresets: Codable, Equatable, Sendable {
    static let colorCount = 4
    static let sizeCount = 3

    struct Entry: Codable, Equatable, Sendable {
        var colors: [Int]
        var widths: [Double]
    }

    var entries: [String: Entry] = [:]

    func colors(for type: PenType) -> [Int] {
        if let saved = entries[type.rawValue]?.colors, saved.count == Self.colorCount { return saved }
        return type.defaultPresetColors
    }

    func sizes(for type: PenType) -> [Double] {
        if let saved = entries[type.rawValue]?.widths, saved.count == Self.sizeCount { return saved }
        return type.defaultPresetSizes
    }

    mutating func setColor(_ color: Int, at index: Int, for type: PenType) {
        guard (0..<Self.colorCount).contains(index) else { return }
        var list = colors(for: type)
        list[index] = color
        entries[type.rawValue] = Entry(colors: list, widths: sizes(for: type))
    }

    mutating func setSize(_ size: Double, at index: Int, for type: PenType) {
        guard (0..<Self.sizeCount).contains(index) else { return }
        var list = sizes(for: type)
        list[index] = min(max(size, PenSettings.minSize), PenSettings.maxSize)
        entries[type.rawValue] = Entry(colors: colors(for: type), widths: list)
    }

    mutating func reset(_ type: PenType) {
        entries[type.rawValue] = nil
    }

    init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    init(from decoder: Decoder) throws {
        entries = try decoder.singleValueContainer().decode([String: Entry].self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(entries)
    }
}

// MARK: - 消しゴム

/// 消しゴムの種類（Dart の EraserType と同じ名前）。
enum EraserType: String, Codable, CaseIterable, Sendable {
    /// 円の中だけを、縁でぴったり切って消す。
    case precise
    /// 触れた部分を取り除く。
    case standard
    /// 触れた線をまるごと消す。
    case stroke

    var label: String {
        switch self {
        case .precise: "精密"
        case .standard: "標準"
        case .stroke: "ストローク"
        }
    }

    var help: String {
        switch self {
        case .precise: "消しゴムの円の中だけを、縁でぴったり切って消します"
        case .standard: "消しゴムに触れた部分を取り除きます"
        case .stroke: "触れた線をまるごと消します"
        }
    }

    /// PencilKit の消しゴム。精密は太さが一定のピクセル消し、標準は（筆圧で太さの変わる）ピクセル消し。
    var pencilKitType: PKEraserTool.EraserType {
        switch self {
        case .precise: .fixedWidthBitmap
        case .standard: .bitmap
        case .stroke: .vector
        }
    }
}

struct EraserSettings: Codable, Equatable, Sendable {
    /// 大きさの選び方（画像座標の太さ）。
    static let sizePresets: [(name: String, width: Double)] = [("小", 10), ("中", 20), ("大", 40)]

    var type: EraserType = .stroke
    /// 白紙の A4 ページの画像座標での太さ（ピクセル消しのとき）。
    var width: Double = 20
    /// 消し終えたら前のペンに戻る（Dart の eraserAutoDeselect）。
    var autoDeselect = false

    init(type: EraserType = .stroke, width: Double = 20, autoDeselect: Bool = false) {
        self.type = type
        self.width = width
        self.autoDeselect = autoDeselect
    }

    private enum CodingKeys: String, CodingKey { case type, width, autoDeselect }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decodeIfPresent(EraserType.self, forKey: .type)) ?? .stroke
        width = min(max(try c.decodeIfPresent(Double.self, forKey: .width) ?? 20, 2), 200)
        autoDeselect = try c.decodeIfPresent(Bool.self, forKey: .autoDeselect) ?? false
    }
}
