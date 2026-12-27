import CoreGraphics
import Foundation

// 図の置き場所を決める。グラフの x・y を絵の中の位置に直し、線・塗り・文字を描く順に並べる（描くのは FigureRenderer）。
// 単位は「ページの幅 = 1000」。図の大きさが違っても、線の太さと字の大きさがページの上でそろう。

/// 描くもの1つ。位置は図の左上が原点・y は下向き。
struct FigureStroke: Equatable, Sendable {
    var points: [CGPoint]
    var closed = false
    var color: FigureColor?
    var fill: FigureColor?
    /// 塗りの濃さ。
    var fillAlpha = 1.0
    var width = 0.0
    var dash = false
    /// グラフの範囲の外を切る。
    var clipped = false
}

struct FigureLabel: Equatable, Sendable {
    var text: FigureText
    /// 文字の枠（左上が origin）。
    var frame: CGRect
    var color: FigureColor
}

struct FigureDrawing: Equatable, Sendable {
    var size: CGSize
    /// グラフの範囲（軸の内側）。
    var plot: CGRect
    /// 下から描く順。
    var strokes: [FigureStroke]
    var labels: [FigureLabel]
    var background: FigureColor?
    var dark: Bool
}

struct FigureLayout {
    /// ページの幅をこの数とする。
    static let pageUnits = 1000.0
    static let textSize = 20.0
    static let tickTextSize = 17.0
    static let lineWidth = 2.4
    static let axisWidth = 1.6
    /// 軸が範囲の先へのびる長さ。
    static let axisTail = 16.0
    static let fillAlpha = 0.2
    /// 範囲（軸の内側）の幅・高さの下限。
    static let minPlot = 40.0

    let figure: Figure
    let range: GraphRange
    /// 文字の大きさを測る（アプリでは UIKit。テストではにせもの）。
    let measure: (FigureText) -> CGSize

    /// 図を並べる。width・height は図ぜんたいの大きさ（height が無ければ中身に合う高さ）。
    static func drawing(_ figure: Figure, width: Double, height: Double?, measure: @escaping (FigureText) -> CGSize) throws -> FigureDrawing {
        let layout = FigureLayout(figure: figure, range: try figure.resolvedRange(), measure: measure)
        return try layout.fitted(width: width, height: height)
    }

    /// 文字と矢印がはみ出さないように、まわりの余白を広げながら置き直す。
    private func fitted(width: Double, height: Double?) throws -> FigureDrawing {
        let ratio = (range.yMax - range.yMin) / (range.xMax - range.xMin)
        var left = 3.0, top = 3.0, right = 3.0, bottom = 3.0
        for _ in 0..<24 {
            let plotWidth = width - left - right
            let plotHeight = figure.equal ? plotWidth * ratio : height.map { $0 - top - bottom } ?? width * 0.6 - top - bottom
            guard plotWidth >= Self.minPlot, plotHeight >= Self.minPlot else {
                throw FigureError("図が小さすぎて、文字と線が入りません（at の幅・高さを大きくするか、文字を短くしてください）")
            }
            guard plotHeight <= 4 * Self.pageUnits else { throw FigureError("図が縦に長すぎます（x と y の範囲を見直してください）") }
            let plot = CGRect(x: left, y: top, width: plotWidth, height: plotHeight)
            let size = CGSize(width: width, height: top + plotHeight + bottom)
            let (strokes, labels) = place(in: plot)
            var box = plot
            for s in strokes where !s.clipped {
                for p in s.points { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -s.width / 2, dy: -s.width / 2)) }
            }
            for l in labels { box = box.union(l.frame) }
            let over = (left: 3 - box.minX, top: 3 - box.minY, right: box.maxX - size.width + 3, bottom: box.maxY - size.height + 3)
            if max(over.left, over.top, over.right, over.bottom) <= 0.5 {
                return FigureDrawing(size: size, plot: plot, strokes: strokes, labels: labels, background: figure.background, dark: figure.dark)
            }
            left += max(0, over.left)
            top += max(0, over.top)
            right += max(0, over.right)
            bottom += max(0, over.bottom)
        }
        throw FigureError("文字が図の外に出すぎて、置けません（text の at を範囲の中にしてください）")
    }

    // MARK: 1回ぶんの置き方

    private func place(in plot: CGRect) -> (strokes: [FigureStroke], labels: [FigureLabel]) {
        let xScale = plot.width / (range.xMax - range.xMin), yScale = plot.height / (range.yMax - range.yMin)
        func at(_ p: CGPoint) -> CGPoint {
            CGPoint(x: plot.minX + (p.x - range.xMin) * xScale, y: plot.maxY - (p.y - range.yMin) * yScale)
        }
        // 下から: 方眼 → 塗り → 軸 → 線 → 点。文字はいちばん上。
        var fills: [FigureStroke] = [], lines: [FigureStroke] = [], dots: [FigureStroke] = [], labels: [FigureLabel] = []

        for element in figure.elements {
            let color = element.color
            let width = Self.lineWidth * element.width
            func add(_ points: [CGPoint], closed: Bool = false, clipped: Bool = true) {
                guard points.count > 1 else { return }
                if let fill = element.fill {
                    fills.append(FigureStroke(points: points, closed: true, fill: fill, fillAlpha: Self.fillAlpha, clipped: clipped))
                }
                if let color {
                    lines.append(FigureStroke(points: points, closed: closed, color: color, width: width, dash: element.dash, clipped: clipped))
                }
            }
            switch element.shape {
            case .curve(let f, let from, let to, let base):
                let low = max(from ?? range.xMin, range.xMin), high = min(to ?? range.xMax, range.xMax)
                guard high > low else { continue }
                let part = GraphRange(xMin: low, xMax: high, yMin: range.yMin, yMax: range.yMax)
                for segment in FunctionGraph.segments(f.evaluate, range: part, samples: 400) {
                    let curve = segment.map(at)
                    if let fill = element.fill {
                        // 境目（base）の値の無い所は、横軸までにする。
                        let back = segment.reversed().map { p -> CGPoint in
                            let y = base?.evaluate(Double(p.x)) ?? 0
                            let span = range.yMax - range.yMin
                            return at(CGPoint(x: Double(p.x), y: y.isFinite ? min(max(y, range.yMin - span), range.yMax + span) : 0))
                        }
                        fills.append(FigureStroke(points: curve + back, closed: true, fill: fill, fillAlpha: Self.fillAlpha, clipped: true))
                    }
                    if let color {
                        lines.append(FigureStroke(points: curve, color: color, width: width, dash: element.dash, clipped: true))
                    }
                }
            case .path(let points, let closed):
                add(points.map(at), closed: closed)
            case .arrow(let a, let b, let both):
                let p = at(a), q = at(b)
                add([p, q], clipped: false)
                if let color {
                    lines.append(Self.head(at: q, from: p, size: 5 + width * 1.8, color: color, width: width))
                    if both { lines.append(Self.head(at: p, from: q, size: 5 + width * 1.8, color: color, width: width)) }
                }
            case .circle(let c, let r, let from, let to):
                let full = abs(to - from) >= 360
                let n = max(8, Int(abs(to - from) / 4))
                let points = (0...n).map { i -> CGPoint in
                    let angle = (from + (to - from) * Double(i) / Double(n)) * .pi / 180
                    return at(CGPoint(x: Double(c.x) + r * cos(angle), y: Double(c.y) + r * sin(angle)))
                }
                // 弧を塗る時は、おうぎ形にする。
                if let fill = element.fill {
                    fills.append(FigureStroke(points: full ? points : points + [at(c)], closed: true, fill: fill, fillAlpha: Self.fillAlpha, clipped: true))
                }
                if let color {
                    lines.append(FigureStroke(points: points, closed: full, color: color, width: width, dash: element.dash, clipped: true))
                }
            case .dot(let p, let open):
                let center = at(p), r = 2.4 + width
                let ring = (0..<24).map { i in
                    CGPoint(x: center.x + r * cos(Double(i) * .pi / 12), y: center.y + r * sin(Double(i) * .pi / 12))
                }
                let main = color ?? .ink
                dots.append(FigureStroke(points: ring, closed: true, color: main, fill: open ? .rgb(figure.dark ? 0x1C1C1E : 0xFFFFFF) : main, width: 1.6))
            case .text(let raw, let p, let side, let scale, let bold):
                let text = FigureText(raw, size: Self.textSize * figure.textScale * scale, bold: bold)
                labels.append(label(text, at: at(p), side: side, gap: 6, color: color ?? .ink))
            }
        }

        var back: [FigureStroke] = [], axes: [FigureStroke] = []
        axisParts(plot, at: at, back: &back, axes: &axes, labels: &labels)
        return (back + fills + axes + lines + dots, labels)
    }

    /// 方眼・軸・目盛り・軸の名前。
    private func axisParts(_ plot: CGRect, at: (CGPoint) -> CGPoint, back: inout [FigureStroke], axes: inout [FigureStroke],
                           labels: inout [FigureLabel]) {
        let xList = ticks(figure.xTicks, from: range.xMin, to: range.xMax, target: 8)
        let yList = ticks(figure.yTicks, from: range.yMin, to: range.yMax, target: 6)
        if figure.grid {
            for t in ticks(.auto, from: range.xMin, to: range.xMax, target: 8) {
                let x = at(CGPoint(x: t.value, y: 0)).x
                back.append(FigureStroke(points: [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)], color: .rgb(0xD5DAE1), width: 0.8))
            }
            for t in ticks(.auto, from: range.yMin, to: range.yMax, target: 6) {
                let y = at(CGPoint(x: 0, y: t.value)).y
                back.append(FigureStroke(points: [CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)], color: .rgb(0xD5DAE1), width: 0.8))
            }
        }
        guard let names = figure.axisNames else { return }

        // 軸は 0 の所。0 が範囲に無ければ、左の端・下の端。
        let origin = at(CGPoint(x: (range.xMin...range.xMax).contains(0) ? 0 : range.xMin, y: (range.yMin...range.yMax).contains(0) ? 0 : range.yMin))
        let xEnd = CGPoint(x: plot.maxX + Self.axisTail, y: origin.y), yEnd = CGPoint(x: origin.x, y: plot.minY - Self.axisTail)
        axes.append(FigureStroke(points: [CGPoint(x: plot.minX, y: origin.y), xEnd], color: .ink, width: Self.axisWidth))
        axes.append(FigureStroke(points: [CGPoint(x: origin.x, y: plot.maxY), yEnd], color: .ink, width: Self.axisWidth))
        axes.append(Self.head(at: xEnd, from: origin, size: 8, color: .ink, width: Self.axisWidth))
        axes.append(Self.head(at: yEnd, from: CGPoint(x: origin.x, y: plot.maxY), size: 8, color: .ink, width: Self.axisWidth))
        let size = Self.textSize * figure.textScale
        if let x = names.first, !x.isEmpty {
            labels.append(label(FigureText(x, size: size), at: xEnd, side: FigureSide(dx: 1, dy: 0), gap: 6, color: .ink))
        }
        if names.count > 1, !names[1].isEmpty {
            labels.append(label(FigureText(names[1], size: size), at: CGPoint(x: yEnd.x, y: yEnd.y + 4), side: FigureSide(dx: -1, dy: 0), gap: 8, color: .ink))
        }

        let small = Self.tickTextSize * figure.textScale
        for t in xList where (range.xMin...range.xMax).contains(t.value) {
            // 数の目盛りの 0 は、下の O が代わりをする。
            if t.value == 0, figure.xTicks == .auto { continue }
            let p = CGPoint(x: at(CGPoint(x: t.value, y: 0)).x, y: origin.y)
            axes.append(FigureStroke(points: [CGPoint(x: p.x, y: p.y - 4), CGPoint(x: p.x, y: p.y + 4)], color: .ink, width: Self.axisWidth))
            labels.append(label(FigureText(t.label, size: small), at: p, side: FigureSide(dx: 0, dy: 1), gap: 6, color: .ink))
        }
        for t in yList where (range.yMin...range.yMax).contains(t.value) {
            if t.value == 0, figure.yTicks == .auto { continue }
            let p = CGPoint(x: origin.x, y: at(CGPoint(x: 0, y: t.value)).y)
            axes.append(FigureStroke(points: [CGPoint(x: p.x - 4, y: p.y), CGPoint(x: p.x + 4, y: p.y)], color: .ink, width: Self.axisWidth))
            labels.append(label(FigureText(t.label, size: small), at: p, side: FigureSide(dx: -1, dy: 0), gap: 8, color: .ink))
        }
        if figure.xTicks == .auto || figure.yTicks == .auto, (range.xMin...range.xMax).contains(0), (range.yMin...range.yMax).contains(0) {
            labels.append(label(FigureText("O", size: small), at: origin, side: FigureSide(dx: -1, dy: 1), gap: 4, color: .ink))
        }
    }

    private func ticks(_ ticks: Figure.Ticks, from: Double, to: Double, target: Int) -> [Figure.Tick] {
        switch ticks {
        case .none: return []
        case .list(let list): return list
        case .auto:
            let step = FunctionGraph.niceStep(span: to - from, target: target)
            return FunctionGraph.ticks(from: from, to: to, step: step).map {
                Figure.Tick(value: $0, label: FunctionGraph.label($0, step: step).replacingOccurrences(of: "-", with: "−"))
            }
        }
    }

    /// 文字を、点のとなりに置く。
    private func label(_ text: FigureText, at p: CGPoint, side: FigureSide, gap: Double, color: FigureColor) -> FigureLabel {
        let size = measure(text)
        // 斜めに置く時は、離れすぎないように近づける。
        let g = side.dx != 0 && side.dy != 0 ? gap * 0.6 : gap
        let x = side.dx < 0 ? p.x - g - size.width : side.dx > 0 ? p.x + g : p.x - size.width / 2
        let y = side.dy < 0 ? p.y - g * 0.5 - size.height : side.dy > 0 ? p.y + g * 0.5 : p.y - size.height / 2
        return FigureLabel(text: text, frame: CGRect(origin: CGPoint(x: x, y: y), size: size), color: color)
    }

    /// 矢印の先（開いた形）。
    private static func head(at tip: CGPoint, from tail: CGPoint, size: Double, color: FigureColor, width: Double) -> FigureStroke {
        let back = atan2(Double(tail.y - tip.y), Double(tail.x - tip.x))
        let points = [back - 0.45, back + 0.45].map { (angle: Double) in
            CGPoint(x: Double(tip.x) + size * cos(angle), y: Double(tip.y) + size * sin(angle))
        }
        return FigureStroke(points: [points[0], tip, points[1]], color: color, width: width)
    }
}
