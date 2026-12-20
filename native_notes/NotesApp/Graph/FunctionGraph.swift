import UIKit

// 関数のグラフの絵を作る（ページに画像として貼る）。印刷しても見えるよう、白地に黒で描く。
// 今のアプリ（function_graph_service.dart の render）と同じく、方眼・座標軸・式の題を入れる。

/// グラフに見せる範囲。
struct GraphRange: Equatable, Sendable {
    var xMin: Double
    var xMax: Double
    var yMin: Double
    var yMax: Double

    static let standard = GraphRange(xMin: -10, xMax: 10, yMin: -10, yMax: 10)

    /// 幅の上限・下限（大きすぎ・小さすぎると目盛りが作れない）。
    static let maxSpan = 1e6
    static let minSpan = 1e-6

    var isValid: Bool {
        [xMin, xMax, yMin, yMax].allSatisfy(\.isFinite)
            && xMax - xMin >= Self.minSpan && yMax - yMin >= Self.minSpan
            && xMax - xMin <= Self.maxSpan && yMax - yMin <= Self.maxSpan
    }
}

enum FunctionGraph {
    /// 細かく点を取り、途中で切れる所で分けた線（座標はグラフの x・y）。
    /// 定義されない所（NaN・∞）と、見える範囲を上下に飛び越える所（tan・1/x の漸近線）で切る。
    /// 見える範囲から大きく外れた点は、範囲の上下2つぶんの所に寄せる（描く線が大きくなりすぎないように）。
    static func segments(_ f: (Double) -> Double, range: GraphRange, samples: Int = 800) -> [[CGPoint]] {
        guard range.isValid, samples > 1 else { return [] }
        let span = range.yMax - range.yMin
        let low = range.yMin - span * 2
        let high = range.yMax + span * 2
        var result: [[CGPoint]] = []
        var current: [CGPoint] = []
        var previous: Double?
        for i in 0...samples {
            let x = range.xMin + (range.xMax - range.xMin) * Double(i) / Double(samples)
            let y = f(x)
            guard y.isFinite else {
                if current.count > 1 { result.append(current) }
                current = []
                previous = nil
                continue
            }
            if let p = previous, (p > range.yMax && y < range.yMin) || (p < range.yMin && y > range.yMax) {
                // 上の外から下の外へ（またはその逆）一気に飛んだ: 漸近線なのでつながない。
                if current.count > 1 { result.append(current) }
                current = []
            }
            current.append(CGPoint(x: x, y: min(max(y, low), high)))
            previous = y
        }
        if current.count > 1 { result.append(current) }
        return result
    }

    /// 目盛りの間隔（1・2・5 × 10 の累乗）。目盛りがおよそ target 本になるようにする。
    static func niceStep(span: Double, target: Int = 10) -> Double {
        guard span.isFinite, span > 0, target > 0 else { return 1 }
        let raw = span / Double(target)
        let magnitude = pow(10, floor(log10(raw)))
        let normalized = raw / magnitude
        let nice: Double = normalized < 1.5 ? 1 : normalized < 3 ? 2 : normalized < 7 ? 5 : 10
        return nice * magnitude
    }

    /// from〜to の中の、step の倍数（端も含む）。多すぎるときは空。
    static func ticks(from: Double, to: Double, step: Double) -> [Double] {
        guard step > 0, from.isFinite, to.isFinite, to >= from else { return [] }
        let first = (from / step).rounded(.up)
        let last = (to / step).rounded(.down)
        guard last >= first, last - first <= 200 else { return [] }
        return stride(from: first, through: last, by: 1).map { $0 * step }
    }

    /// 目盛りの数の書き方（間隔が1より小さいときは、要るだけ小数を出す）。
    static func label(_ value: Double, step: Double) -> String {
        let v = abs(value) < step * 1e-6 ? 0 : value
        let decimals = step >= 1 ? 0 : min(6, Int(ceil(-log10(step) - 1e-9)))
        if decimals == 0 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.\(decimals)f", v)
    }

    /// 範囲の端などの数（整数ならそのまま、そうでなければ小数4桁まで。後ろの 0 は付けない）。
    static func plain(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        if value == 0 { return "0" }
        if value == value.rounded(), abs(value) < 1e12 { return String(format: "%.0f", value) }
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    /// x の範囲で y の見えてほしい範囲（上下の外れた値は除き、少し余白を足す）。求められなければ nil。
    static func autoYRange(_ f: (Double) -> Double, xMin: Double, xMax: Double, samples: Int = 400) -> (Double, Double)? {
        guard xMin.isFinite, xMax.isFinite, xMax > xMin else { return nil }
        var values: [Double] = []
        for i in 0...samples {
            let y = f(xMin + (xMax - xMin) * Double(i) / Double(samples))
            if y.isFinite, abs(y) < GraphRange.maxSpan / 4 { values.append(y) }
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        // 漸近線の近くの大きな値に引っぱられないよう、両端の 5% は見ない。
        let cut = values.count >= 40 ? values.count / 20 : 0
        let lowValue = values[cut]
        let highValue = values[values.count - 1 - cut]
        if highValue - lowValue < 1e-9 {
            return (lowValue - 1, highValue + 1)
        }
        let pad = (highValue - lowValue) * 0.1
        return (lowValue - pad, highValue + pad)
    }

    // MARK: 絵

    /// 絵の大きさ（pt。scale 2 で 1800×1240 画素）。
    static let imageSize = CGSize(width: 900, height: 620)

    /// グラフの絵。白地・黒い線（印刷しても見える）。
    @MainActor
    static func render(_ expression: FunctionExpression, range: GraphRange, size: CGSize = imageSize, scale: CGFloat = 2) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            draw(expression, range: range, size: size, in: renderer.cgContext)
        }
    }

    @MainActor
    private static func draw(_ expression: FunctionExpression, range: GraphRange, size: CGSize, in context: CGContext) {
        UIColor.white.setFill()
        context.fill(CGRect(origin: .zero, size: size))
        guard range.isValid else { return }

        let plot = CGRect(x: 72, y: 78, width: size.width - 72 - 28, height: size.height - 78 - 58)
        func sx(_ x: Double) -> CGFloat { plot.minX + CGFloat((x - range.xMin) / (range.xMax - range.xMin)) * plot.width }
        func sy(_ y: Double) -> CGFloat { plot.maxY - CGFloat((y - range.yMin) / (range.yMax - range.yMin)) * plot.height }

        let xStep = niceStep(span: range.xMax - range.xMin)
        let yStep = niceStep(span: range.yMax - range.yMin, target: 8)
        let xTicks = ticks(from: range.xMin, to: range.xMax, step: xStep)
        let yTicks = ticks(from: range.yMin, to: range.yMax, step: yStep)

        // 方眼（薄い灰色）。
        context.setStrokeColor(UIColor(white: 0.86, alpha: 1).cgColor)
        context.setLineWidth(1)
        for x in xTicks {
            context.move(to: CGPoint(x: sx(x), y: plot.minY))
            context.addLine(to: CGPoint(x: sx(x), y: plot.maxY))
        }
        for y in yTicks {
            context.move(to: CGPoint(x: plot.minX, y: sy(y)))
            context.addLine(to: CGPoint(x: plot.maxX, y: sy(y)))
        }
        context.strokePath()

        // 枠。
        context.setStrokeColor(UIColor(white: 0.55, alpha: 1).cgColor)
        context.setLineWidth(1.2)
        context.stroke(plot)

        // 座標軸（見える範囲に 0 があるとき）。目盛りの数は軸の横、軸が外なら枠の外側に書く。
        let axisX = range.xMin <= 0 && range.xMax >= 0
        let axisY = range.yMin <= 0 && range.yMax >= 0
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(2)
        if axisY {
            context.move(to: CGPoint(x: plot.minX, y: sy(0)))
            context.addLine(to: CGPoint(x: plot.maxX, y: sy(0)))
        }
        if axisX {
            context.move(to: CGPoint(x: sx(0), y: plot.minY))
            context.addLine(to: CGPoint(x: sx(0), y: plot.maxY))
        }
        context.strokePath()

        let tickFont = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        let tickAttributes: [NSAttributedString.Key: Any] = [.font: tickFont, .foregroundColor: UIColor(white: 0.25, alpha: 1)]
        let labelY = axisY ? min(max(sy(0) + 4, plot.minY), plot.maxY - 18) : plot.maxY + 6
        for x in xTicks where !(axisX && abs(x) < xStep * 1e-6) {
            let text = label(x, step: xStep) as NSString
            let w = text.size(withAttributes: tickAttributes).width
            text.draw(at: CGPoint(x: sx(x) - w / 2, y: labelY), withAttributes: tickAttributes)
        }
        let labelX = axisX ? sx(0) - 6 : plot.minX - 6
        for y in yTicks where !(axisY && abs(y) < yStep * 1e-6) {
            let text = label(y, step: yStep) as NSString
            let s = text.size(withAttributes: tickAttributes)
            let left = max(labelX - s.width, 2)
            text.draw(at: CGPoint(x: left, y: sy(y) - s.height / 2), withAttributes: tickAttributes)
        }
        if axisX, axisY {
            let origin = "O" as NSString
            origin.draw(at: CGPoint(x: sx(0) - 16, y: sy(0) + 2), withAttributes: tickAttributes)
        }

        // グラフの線（黒・太め。枠の外は切る）。
        context.saveGState()
        context.clip(to: plot)
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(3.5)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for segment in segments(expression.evaluate, range: range) {
            guard let first = segment.first else { continue }
            context.move(to: CGPoint(x: sx(Double(first.x)), y: sy(Double(first.y))))
            for p in segment.dropFirst() {
                context.addLine(to: CGPoint(x: sx(Double(p.x)), y: sy(Double(p.y))))
            }
        }
        context.strokePath()
        context.restoreGState()

        // 題（式）と範囲。
        let summary = expression.parameterSummary
        let title = (summary.isEmpty ? expression.displayText : "\(expression.displayText)　（\(summary)）") as NSString
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 32, weight: .bold), .foregroundColor: UIColor.black,
        ]
        title.draw(in: CGRect(x: plot.minX, y: 22, width: plot.width, height: 44), withAttributes: titleAttributes)
        let rangeText = "x: \(plain(range.xMin)) 〜 \(plain(range.xMax))    y: \(plain(range.yMin)) 〜 \(plain(range.yMax))" as NSString
        let rangeAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor(white: 0.45, alpha: 1),
        ]
        let rangeWidth = rangeText.size(withAttributes: rangeAttributes).width
        rangeText.draw(at: CGPoint(x: plot.maxX - rangeWidth, y: size.height - 34), withAttributes: rangeAttributes)
    }
}
