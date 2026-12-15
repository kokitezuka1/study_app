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

/// 小数3桁の丸め（点ごとの太さの割合・時刻）。
func roundedThreeDecimals(_ value: Double) -> Double {
    (value * 1000).rounded() / 1000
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
    /// 点ごとの細かい値（太さ・濃さ・ペンの傾き・時刻）。PencilKit で描いた線を、開き直しても同じ見た目で描くため。
    /// 無い線（今のアプリの線・古い線）は、今までどおり一定の太さで描く（docs/INK-FORMAT.md）。
    var pointDetail: StrokePointDetail?
    /// この形に無い項目（今のアプリの ink など）。読んだ値をそのまま書き戻す。
    var extra: [String: FlutterJSON] = [:]
}

/// 線の点ごとの細かい値（PencilKit の PKStrokePoint の size・opacity・azimuth・altitude・timeOffset・secondaryScale）。
///
/// どれも省ける（nil）。並びの数が線の点の数と合わない値は使わない（点を足した・減らした線、図形の線）。
/// 太さは画像ピクセルではなく、線の基本の太さ（Stroke.width）に対する割合で持つ。
/// こうすると、太さを掛け直す操作（貼り付けの拡大縮小など）が width だけを直しても見た目が崩れない。
struct StrokePointDetail: Equatable, Sendable {
    /// 点ごとの横の太さ ÷ Stroke.width。nil は全部 1（一定の太さ）。
    var widthRatios: [Double]?
    /// 点ごとの縦の太さ ÷ Stroke.width（蛍光ペンなど、横と縦が違う時だけ）。nil は横と同じ。
    var heightRatios: [Double]?
    /// 点ごとの濃さ（0...1。鉛筆の傾きなど）。nil は全部 1。
    var opacities: [Double]?
    /// 点ごとのペンの向き（ラジアン。画像の座標で x 軸から時計回り）。nil は全部 0。
    var azimuths: [Double]?
    /// 点ごとのペンの傾き（ラジアン。π/2 が垂直）。nil は全部 π/2。
    var altitudes: [Double]?
    /// 点ごとの、描き始めからの時刻（秒）。nil は 0.01 秒ずつ。
    var timeOffsets: [Double]?
    /// 点ごとの副軸の倍率（iOS 17 の万年筆）。nil は全部 1。
    var secondaryScales: [Double]?

    var isEmpty: Bool {
        widthRatios == nil && heightRatios == nil && opacities == nil && azimuths == nil
            && altitudes == nil && timeOffsets == nil && secondaryScales == nil
    }

    /// 点の数が `count` の線で使える値だけを残したもの（全部合わなければ nil）。
    func usable(pointCount count: Int) -> StrokePointDetail? {
        func keep(_ values: [Double]?) -> [Double]? {
            guard let values, values.count == count else { return nil }
            return values
        }
        let out = StrokePointDetail(
            widthRatios: keep(widthRatios), heightRatios: keep(heightRatios), opacities: keep(opacities),
            azimuths: keep(azimuths), altitudes: keep(altitudes), timeOffsets: keep(timeOffsets),
            secondaryScales: keep(secondaryScales)
        )
        return out.isEmpty ? nil : out
    }

    /// ペンの向きを `angle`（ラジアン。時計回り）だけ回したもの（ページを回す時）。向きを持たない線はそのまま。
    func rotated(by angle: Double) -> StrokePointDetail {
        var out = self
        out.azimuths = azimuths?.map { Self.normalizedAngle($0 + angle) }
        return out
    }

    /// 0..<2π にそろえる。
    static func normalizedAngle(_ value: Double) -> Double {
        let full = 2 * Double.pi
        let r = value.truncatingRemainder(dividingBy: full)
        return r < 0 ? r + full : r
    }
}

extension Stroke {
    /// 描くのに使える点ごとの値（図形の線・点の数と合わない値は使わない）。
    var usablePointDetail: StrokePointDetail? {
        guard shape == nil else { return nil }
        return pointDetail?.usable(pointCount: points.count)
    }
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
    /// テキストボックス（後ろほど前面）。
    var textNotes: [TextNote] = []
    /// この形に無い項目（今のアプリの questions など）。読んだ値をそのまま書き戻す。
    var extra: [String: FlutterJSON] = [:]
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
    /// この形に無い項目（今のアプリの chat・reviews・outline など）。読んだ値をそのまま書き戻す。
    var extra: [String: FlutterJSON] = [:]
}

/// 「モデルに無い項目」（extra）を、JSON の読み書きで扱う共通の部品。
enum ExtraJSON {
    static func decode(_ c: KeyedDecodingContainer<DynamicJSONKey>, known: Set<String>) throws -> [String: FlutterJSON] {
        var result: [String: FlutterJSON] = [:]
        for key in c.allKeys where !known.contains(key.stringValue) {
            result[key.stringValue] = try c.decode(FlutterJSON.self, forKey: key)
        }
        return result
    }

    static func encode(_ extra: [String: FlutterJSON], into c: inout KeyedEncodingContainer<DynamicJSONKey>, known: Set<String>) throws {
        for (key, value) in extra.sorted(by: { $0.key < $1.key }) where !known.contains(key) {
            try c.encode(value, forKey: DynamicJSONKey(key))
        }
    }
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
    private static let knownKeys: Set<String> = [
        "id", "color", "width", "marker", "pts", "prs", "shape", "k",
        // 点ごとの細かい値（Swift 版だけが書く。今のアプリは読まずに捨てる。docs/INK-FORMAT.md）
        "ws", "hs", "op", "az", "al", "ts", "ss",
    ]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        id = try c.decode(String.self, forKey: DynamicJSONKey("id"))
        color = try c.decode(Int.self, forKey: DynamicJSONKey("color"))
        width = try c.decode(Double.self, forKey: DynamicJSONKey("width"))
        isMarker = try c.decodeIfPresent(Bool.self, forKey: DynamicJSONKey("marker")) ?? false
        let flat = try c.decode([Double].self, forKey: DynamicJSONKey("pts"))
        points = stride(from: 0, to: flat.count - 1, by: 2).map {
            CGPoint(x: flat[$0], y: flat[$0 + 1])
        }
        pressures = try c.decodeIfPresent([Double].self, forKey: DynamicJSONKey("prs"))
        shape = try c.decodeIfPresent(String.self, forKey: DynamicJSONKey("shape"))
        kind = try c.decodeIfPresent(String.self, forKey: DynamicJSONKey("k"))
        // 点ごとの値は、壊れていても線そのものは読めるように、読めない値は無いものとして扱う。
        func values(_ key: String) -> [Double]? {
            // try? は Optional を重ねない（読めなければ nil）。
            try? c.decodeIfPresent([Double].self, forKey: DynamicJSONKey(key))
        }
        let detail = StrokePointDetail(
            widthRatios: values("ws"), heightRatios: values("hs"), opacities: values("op"),
            azimuths: values("az"), altitudes: values("al"), timeOffsets: values("ts"), secondaryScales: values("ss")
        )
        pointDetail = detail.isEmpty ? nil : detail
        extra = try ExtraJSON.decode(c, known: Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(id, forKey: DynamicJSONKey("id"))
        try c.encode(color, forKey: DynamicJSONKey("color"))
        try c.encode(roundedTwoDecimals(width), forKey: DynamicJSONKey("width"))
        try c.encode(isMarker, forKey: DynamicJSONKey("marker"))
        let flat = points.flatMap { [roundedTwoDecimals(Double($0.x)), roundedTwoDecimals(Double($0.y))] }
        try c.encode(flat, forKey: DynamicJSONKey("pts"))
        try c.encodeIfPresent(pressures.map { $0.map(roundedTwoDecimals) }, forKey: DynamicJSONKey("prs"))
        try c.encodeIfPresent(shape, forKey: DynamicJSONKey("shape"))
        try c.encodeIfPresent(kind, forKey: DynamicJSONKey("k"))
        // 点ごとの値は、描くのに使える時だけ書く（図形の線・点の数と合わない値は書かない）。
        if let detail = usablePointDetail {
            try c.encodeIfPresent(detail.widthRatios?.map(roundedThreeDecimals), forKey: DynamicJSONKey("ws"))
            try c.encodeIfPresent(detail.heightRatios?.map(roundedThreeDecimals), forKey: DynamicJSONKey("hs"))
            try c.encodeIfPresent(detail.opacities?.map(roundedTwoDecimals), forKey: DynamicJSONKey("op"))
            try c.encodeIfPresent(detail.azimuths?.map(roundedTwoDecimals), forKey: DynamicJSONKey("az"))
            try c.encodeIfPresent(detail.altitudes?.map(roundedTwoDecimals), forKey: DynamicJSONKey("al"))
            try c.encodeIfPresent(detail.timeOffsets?.map(roundedThreeDecimals), forKey: DynamicJSONKey("ts"))
            try c.encodeIfPresent(detail.secondaryScales?.map(roundedTwoDecimals), forKey: DynamicJSONKey("ss"))
        }
        try ExtraJSON.encode(extra, into: &c, known: Self.knownKeys)
    }
}

extension StudyPage: Codable {
    private static let knownKeys: Set<String> = ["id", "img", "w", "h", "strokes", "imageNotes", "stickers", "textNotes"]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        id = try c.decode(String.self, forKey: DynamicJSONKey("id"))
        imageKey = try c.decode(String.self, forKey: DynamicJSONKey("img"))
        imageWidth = try c.decode(Double.self, forKey: DynamicJSONKey("w"))
        imageHeight = try c.decode(Double.self, forKey: DynamicJSONKey("h"))
        strokes = try c.decodeIfPresent([Stroke].self, forKey: DynamicJSONKey("strokes")) ?? []
        imageNotes = try c.decodeIfPresent([ImageNote].self, forKey: DynamicJSONKey("imageNotes")) ?? []
        stickers = try c.decodeIfPresent([MarkerSticker].self, forKey: DynamicJSONKey("stickers")) ?? []
        textNotes = try c.decodeIfPresent([TextNote].self, forKey: DynamicJSONKey("textNotes")) ?? []
        extra = try ExtraJSON.decode(c, known: Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(id, forKey: DynamicJSONKey("id"))
        try c.encode(imageKey, forKey: DynamicJSONKey("img"))
        try c.encode(imageWidth, forKey: DynamicJSONKey("w"))
        try c.encode(imageHeight, forKey: DynamicJSONKey("h"))
        try c.encode(strokes, forKey: DynamicJSONKey("strokes"))
        // Dart の toJson と同じく、画像・付箋・テキストの一覧は空でも書く。
        try c.encode(imageNotes, forKey: DynamicJSONKey("imageNotes"))
        try c.encode(stickers, forKey: DynamicJSONKey("stickers"))
        try c.encode(textNotes, forKey: DynamicJSONKey("textNotes"))
        try ExtraJSON.encode(extra, into: &c, known: Self.knownKeys)
    }
}

extension StudyDocument: Codable {
    private static let knownKeys: Set<String> = ["id", "title", "subject", "group", "sync", "created", "updated", "pages"]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicJSONKey.self)
        id = try c.decode(String.self, forKey: DynamicJSONKey("id"))
        title = try c.decode(String.self, forKey: DynamicJSONKey("title"))
        subject = try c.decodeIfPresent(String.self, forKey: DynamicJSONKey("subject")) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: DynamicJSONKey("group")) ?? ""
        syncEnabled = try c.decodeIfPresent(Bool.self, forKey: DynamicJSONKey("sync")) ?? true
        createdAt = try c.decode(Date.self, forKey: DynamicJSONKey("created"))
        updatedAt = try c.decode(Date.self, forKey: DynamicJSONKey("updated"))
        pages = try c.decodeIfPresent([StudyPage].self, forKey: DynamicJSONKey("pages")) ?? []
        extra = try ExtraJSON.decode(c, known: Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicJSONKey.self)
        try c.encode(id, forKey: DynamicJSONKey("id"))
        try c.encode(title, forKey: DynamicJSONKey("title"))
        try c.encode(subject, forKey: DynamicJSONKey("subject"))
        try c.encode(group, forKey: DynamicJSONKey("group"))
        try c.encode(syncEnabled, forKey: DynamicJSONKey("sync"))
        try c.encode(createdAt, forKey: DynamicJSONKey("created"))
        try c.encode(updatedAt, forKey: DynamicJSONKey("updated"))
        try c.encode(pages, forKey: DynamicJSONKey("pages"))
        try ExtraJSON.encode(extra, into: &c, known: Self.knownKeys)
    }
}
