import CoreGraphics
import Foundation

// 式と点から作る図（v-t グラフ・放物線・力の矢印など）の中身。座標はグラフの x・y。
// 送られてきた命令からここの形にし（SecretaryFigureActions）、FigureLayout が置き場所を決め、FigureRenderer が描く。

/// 図の色。名前か #RRGGBB。黒（ink）は、黒い紙の図（dark）では白になる。
enum FigureColor: Equatable, Sendable {
    case ink
    case rgb(Int)

    static let names: [(String, FigureColor)] = [
        ("black", .ink), ("red", .rgb(0xD93025)), ("blue", .rgb(0x1E63D6)), ("green", .rgb(0x1E8E3E)),
        ("orange", .rgb(0xE8710A)), ("purple", .rgb(0x8430CE)), ("gray", .rgb(0x70757A)), ("white", .rgb(0xFFFFFF)),
    ]

    init(_ text: String) throws {
        if let found = Self.names.first(where: { $0.0 == text.lowercased() }) {
            self = found.1
        } else if text.hasPrefix("#"), text.count == 7, let value = Int(text.dropFirst(), radix: 16) {
            self = .rgb(value)
        } else {
            throw FigureError("色「\(text)」は使えません（\(Self.names.map(\.0).joined(separator: " ")) か #RRGGBB）")
        }
    }
}

/// 文字を、点のどちら側に置くか（どちらも 0 なら真ん中）。
struct FigureSide: Equatable, Sendable {
    var dx = 0
    var dy = 0

    /// l r u d の組み合わせ（ul = 左上）。left right above below でもよい。
    init(_ text: String) throws {
        let words = ["left": "l", "right": "r", "above": "u", "below": "d", "center": "", "c": ""]
        for c in words[text.lowercased()] ?? text.lowercased() {
            switch c {
            case "l": dx = -1
            case "r": dx = 1
            case "u": dy = -1
            case "d": dy = 1
            default: throw FigureError("side「\(text)」は l r u d の組み合わせにしてください（ul = 左上）")
            }
        }
    }

    init(dx: Int, dy: Int) {
        self.dx = dx
        self.dy = dy
    }
}

/// 上付き・下付きのある短い文字（v_0・F_{AB}・x^2）。v₀・½gt² のような字はそのまま書ける。
struct FigureText: Equatable, Sendable {
    struct Run: Equatable, Sendable {
        var text: String
        /// 1 = 上付き、-1 = 下付き。
        var level = 0
    }

    var runs: [Run]
    /// 字の大きさ（図の単位）。
    var size: Double
    var bold = false

    init(_ raw: String, size: Double, bold: Bool = false) {
        self.size = size
        self.bold = bold
        runs = []
        let chars = Array(raw)
        var plain = ""
        var i = 0
        while i < chars.count {
            guard chars[i] == "_" || chars[i] == "^", i + 1 < chars.count, !plain.isEmpty || !runs.isEmpty else {
                plain.append(chars[i])
                i += 1
                continue
            }
            var body = String(chars[i + 1])
            var next = i + 2
            if chars[i + 1] == "{", let close = chars[(i + 1)...].firstIndex(of: "}") {
                body = String(chars[(i + 2)..<close])
                next = close + 1
            }
            if !plain.isEmpty { runs.append(Run(text: plain)) }
            plain = ""
            if !body.isEmpty { runs.append(Run(text: body, level: chars[i] == "^" ? 1 : -1)) }
            i = next
        }
        if !plain.isEmpty { runs.append(Run(text: plain)) }
    }
}

struct Figure: Equatable, Sendable {
    enum Shape: Equatable, Sendable {
        /// 曲線（from・to が無ければ図の端から端まで）。塗る時は base（無ければ横軸）との間。
        case curve(FunctionExpression, from: Double?, to: Double?, base: FunctionExpression?)
        case path([CGPoint], closed: Bool)
        case arrow(CGPoint, CGPoint, both: Bool)
        /// 円・弧（角は度、反時計回り）。
        case circle(CGPoint, radius: Double, from: Double, to: Double)
        case dot(CGPoint, open: Bool)
        case text(String, at: CGPoint, side: FigureSide, scale: Double, bold: Bool)
    }

    struct Element: Equatable, Sendable {
        var shape: Shape
        /// 線（文字・点では、その色）。nil なら線なし。
        var color: FigureColor?
        var fill: FigureColor?
        /// 太さ（1 = ふつう）。
        var width = 1.0
        var dash = false
    }

    enum Ticks: Equatable, Sendable {
        case none
        case auto
        case list([Tick])
    }

    struct Tick: Equatable, Sendable {
        var value: Double
        var label: String
    }

    var elements: [Element] = []
    /// 見せる範囲（無ければ中身から決める）。
    var xRange: ClosedRange<Double>?
    var yRange: ClosedRange<Double>?
    /// 軸の名前（nil なら軸なし）。
    var axisNames: [String]? = ["x", "y"]
    var xTicks = Ticks.none
    var yTicks = Ticks.none
    var grid = false
    /// x と y の1目盛りを同じ長さにする。
    var equal = false
    /// 文字の大きさ（1 = ふつう）。
    var textScale = 1.0
    /// 下地（無ければ透明）。
    var background: FigureColor?
    /// 黒い紙に置く図（黒の代わりに白で描く）。
    var dark = false
}

// MARK: - 見せる範囲

extension Figure {
    /// 図に見せる範囲。書いてなければ、線・点・文字がすべて入るように決める。
    func resolvedRange() throws -> GraphRange {
        var xs: [Double] = [], ys: [Double] = []
        var openCurve = false
        for element in elements {
            switch element.shape {
            case .curve(_, let from, let to, _):
                if from == nil || to == nil { openCurve = true }
                xs += [from, to].compactMap { $0 }
            case .path(let points, _):
                xs += points.map { Double($0.x) }
                ys += points.map { Double($0.y) }
            case .arrow(let a, let b, _):
                xs += [Double(a.x), Double(b.x)]
                ys += [Double(a.y), Double(b.y)]
            case .circle(let c, let r, _, _):
                xs += [Double(c.x) - r, Double(c.x) + r]
                ys += [Double(c.y) - r, Double(c.y) + r]
            case .dot(let p, _), .text(_, let p, _, _, _):
                xs.append(Double(p.x))
                ys.append(Double(p.y))
            }
        }
        if case .list(let list) = xTicks { xs += list.map(\.value) }
        if case .list(let list) = yTicks { ys += list.map(\.value) }
        if axisNames != nil {
            xs.append(0)
            ys.append(0)
        }

        let x = try xRange ?? Self.padded(openCurve ? xs + [-5, 5] : xs)
        if yRange == nil {
            for element in elements {
                guard case .curve(let f, let from, let to, let base) = element.shape else { continue }
                let low = max(from ?? x.lowerBound, x.lowerBound), high = min(to ?? x.upperBound, x.upperBound)
                for g in [f, base].compactMap({ $0 }) {
                    guard let (a, b) = FunctionGraph.autoYRange(g.evaluate, xMin: low, xMax: high) else { continue }
                    ys += g.usesX ? [a, b] : [g.evaluate(0)]
                }
            }
        }
        let y = try yRange ?? Self.padded(ys)
        let range = GraphRange(xMin: x.lowerBound, xMax: x.upperBound, yMin: y.lowerBound, yMax: y.upperBound)
        guard range.isValid else { throw FigureError("見せる範囲が広すぎるか、狭すぎます") }
        return range
    }

    /// 少し余白を足す（0 で終わる側には足さない。v-t グラフの左端が軸に付くように）。
    private static func padded(_ values: [Double]) throws -> ClosedRange<Double> {
        guard let low = values.min(), let high = values.max(), low.isFinite, high.isFinite else {
            throw FigureError("描くもの（draw）がありません")
        }
        if high - low < 1e-9 { return (low - 1)...(high + 1) }
        let pad = (high - low) * 0.08
        return (low == 0 ? 0 : low - pad)...(high == 0 ? 0 : high + pad)
    }
}
