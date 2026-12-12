import CoreGraphics
import Foundation

// 今のアプリ（study_app/lib/models/models.dart）の Stroke / StudyPage / StudyDocument と
// 同じキー名・同じ形の JSON を読み書きする。段1で使う項目だけを持つ。
//
// 座標は、ページ画像の左上を原点とする「画像ピクセル座標」。
// 線の太さも画像ピクセル単位（Dart 版と同じ）。

/// Dart の `(v * 100).round() / 100` と同じ、小数2桁の丸め。
func roundedTwoDecimals(_ value: Double) -> Double {
    (value * 100).rounded() / 100
}

/// 手書きの1本の線。JSON では `pts` に x,y を平らに並べる（Dart の toJson と同じ）。
struct Stroke: Equatable, Identifiable, Sendable {
    var id: String
    /// ARGB（Dart の Color.value と同じ。例: 黒は 0xFF000000）。
    var color: Int
    /// 画像ピクセル単位の線の太さ。
    var width: Double
    /// 蛍光ペン（Dart の marker）。段1では作らない。読み書きだけ保つ。
    var isMarker: Bool
    var points: [CGPoint]
    /// 各点の筆圧(0...1)。保存だけして、段1の描き方には使わない。
    var pressures: [Double]?
    /// 図形の種類（段1では作らない。読み書きだけ保つ）。
    var shape: String?
    /// ペンの種類（"pencil" など。段1では作らない）。
    var kind: String?
}

/// 1ページ。段1では白紙のA4縦ページだけを作る（画像は持たない＝img は空文字）。
struct StudyPage: Equatable, Identifiable, Sendable {
    var id: String
    /// Dart の `img`（背景画像のキー）。白紙は空文字。
    var imageKey: String
    /// Dart の `w` / `h`（画像の論理サイズ＝座標の範囲）。
    var imageWidth: Double
    var imageHeight: Double
    var strokes: [Stroke] = []
    /// 貼った画像（後ろほど前面）。
    var imageNotes: [ImageNote] = []
    /// 暗記マーカーの付箋（帯と四角形。後ろほど前面）。
    var stickers: [MarkerSticker] = []
}

/// ノート1冊。段1では id・title・subject・group・sync・created・updated・pages だけを扱う。
struct StudyDocument: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var subject: String = ""
    var group: String = ""
    /// Dart の `sync`（クラウド同期のON/OFF）。段1では同期しないが、値は保つ。
    var syncEnabled: Bool = true
    var createdAt: Date
    var updatedAt: Date
    var pages: [StudyPage] = []
}

// MARK: - 作る時の既定値

extension StudyPage {
    /// A4縦（1240×1754 画像ピクセル。150dpi相当）の白紙ページ。
    static let blankWidth: Double = 1240
    static let blankHeight: Double = 1754

    static func blank(id: String = NoteID.make()) -> StudyPage {
        StudyPage(id: id, imageKey: "", imageWidth: blankWidth, imageHeight: blankHeight, strokes: [])
    }
}

extension StudyDocument {
    static func blank(title: String, now: Date = Date(), id: String = NoteID.make()) -> StudyDocument {
        StudyDocument(
            id: id,
            title: title,
            createdAt: now,
            updatedAt: now,
            pages: [StudyPage.blank()]
        )
    }
}

/// 新しいIDを作る。Dart の newId() と同じ「時刻(マイクロ秒)を36進数＋乱数」の形。
enum NoteID {
    static func make() -> String {
        let micros = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        return String(micros, radix: 36) + String(UInt32.random(in: 0..<0x7FFFF), radix: 36)
    }
}

/// ARGB の int を色成分に分ける。
enum ARGB {
    static func components(_ argb: Int) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        let value = UInt32(truncatingIfNeeded: argb)
        return (
            CGFloat((value >> 16) & 0xFF) / 255,
            CGFloat((value >> 8) & 0xFF) / 255,
            CGFloat(value & 0xFF) / 255,
            CGFloat((value >> 24) & 0xFF) / 255
        )
    }
}

// MARK: - JSON（Dart の toJson と同じ形）

extension Stroke: Codable {
    enum CodingKeys: String, CodingKey {
        case id, color, width, marker, pts, prs, shape, k
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        color = try c.decode(Int.self, forKey: .color)
        width = try c.decode(Double.self, forKey: .width)
        isMarker = try c.decodeIfPresent(Bool.self, forKey: .marker) ?? false
        let flat = try c.decode([Double].self, forKey: .pts)
        points = stride(from: 0, to: flat.count - 1, by: 2).map {
            CGPoint(x: flat[$0], y: flat[$0 + 1])
        }
        pressures = try c.decodeIfPresent([Double].self, forKey: .prs)
        shape = try c.decodeIfPresent(String.self, forKey: .shape)
        kind = try c.decodeIfPresent(String.self, forKey: .k)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(color, forKey: .color)
        try c.encode(roundedTwoDecimals(width), forKey: .width)
        try c.encode(isMarker, forKey: .marker)
        let flat = points.flatMap { [roundedTwoDecimals(Double($0.x)), roundedTwoDecimals(Double($0.y))] }
        try c.encode(flat, forKey: .pts)
        try c.encodeIfPresent(pressures.map { $0.map(roundedTwoDecimals) }, forKey: .prs)
        try c.encodeIfPresent(shape, forKey: .shape)
        try c.encodeIfPresent(kind, forKey: .k)
    }
}

extension StudyPage: Codable {
    enum CodingKeys: String, CodingKey {
        case id, img, w, h, strokes, imageNotes, stickers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        imageKey = try c.decode(String.self, forKey: .img)
        imageWidth = try c.decode(Double.self, forKey: .w)
        imageHeight = try c.decode(Double.self, forKey: .h)
        strokes = try c.decodeIfPresent([Stroke].self, forKey: .strokes) ?? []
        imageNotes = try c.decodeIfPresent([ImageNote].self, forKey: .imageNotes) ?? []
        stickers = try c.decodeIfPresent([MarkerSticker].self, forKey: .stickers) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(imageKey, forKey: .img)
        try c.encode(imageWidth, forKey: .w)
        try c.encode(imageHeight, forKey: .h)
        try c.encode(strokes, forKey: .strokes)
        try c.encode(imageNotes, forKey: .imageNotes)
        try c.encode(stickers, forKey: .stickers)
    }
}

extension StudyDocument: Codable {
    enum CodingKeys: String, CodingKey {
        case id, title, subject, group, sync, created, updated, pages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        syncEnabled = try c.decodeIfPresent(Bool.self, forKey: .sync) ?? true
        createdAt = try c.decode(Date.self, forKey: .created)
        updatedAt = try c.decode(Date.self, forKey: .updated)
        pages = try c.decodeIfPresent([StudyPage].self, forKey: .pages) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(subject, forKey: .subject)
        try c.encode(group, forKey: .group)
        try c.encode(syncEnabled, forKey: .sync)
        try c.encode(createdAt, forKey: .created)
        try c.encode(updatedAt, forKey: .updated)
        try c.encode(pages, forKey: .pages)
    }
}
