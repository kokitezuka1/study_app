import CoreGraphics
import Foundation

// 今のアプリ（study_app/lib/data/stroke_shape_recognizer.dart）の「描いて少し止める」図形判定を移したもの。
// ネットワークや画像認識を使わず、点列の幾何だけで直線・円弧・楕円（円）・四角・多角形（三角など）・矢印を判定する。
// 結果は Dart と同じ形の Stroke（`shape` に図形の名前、`points` に図形の点）。
// 画面に置くときは StrokeShapeGeometry.densePolyline で普通の線（点の並び）に直してから PencilKit に渡す。

/// Dart の StrokeShape と同じ名前（保存の `shape` の値）。
enum StrokeShapeKind: String, Sendable, CaseIterable {
    case line, rectangle, ellipse, arrow, triangle, axes, polygon, curve
}

struct StrokeShapeRecognizer: Sendable {
    init() {}

    /// 描いた線を図形に直す。図形と言えなければ nil。
    /// - minimumLength: 図形にする最小の大きさ（画像座標。Dart はページ幅 × 0.045）。
    func correct(_ source: Stroke, minimumLength: Double) -> Stroke? {
        let points = source.points.map(V.init)
        guard points.count >= 3 else { return nil }
        let bounds = Box(points)
        let diagonal = max(bounds.width, bounds.height)
        guard diagonal >= minimumLength else { return nil }

        var pathLength = 0.0
        for i in 1..<points.count {
            pathLength += (points[i] - points[i - 1]).length
        }
        let direct = (points[points.count - 1] - points[0]).length
        if pathLength > 0, direct / pathLength > 0.94 {
            return make(source, .line, [points[0], points[points.count - 1]])
        }

        let closed = direct < diagonal * 0.24
        if !closed {
            // 矢印（Dart には無い。軸のあとに矢じりを同じ線で描いたもの）を先に見る。
            if let arrow = arrow(points, diagonal: diagonal, minimumLength: minimumLength) {
                return make(source, .arrow, arrow)
            }
            return arc(source, points, minimumLength: minimumLength)
        }
        if bounds.width < minimumLength * 0.35 || bounds.height < minimumLength * 0.35 {
            return nil
        }

        // 角が3〜6個で、辺にきれいに沿っていれば多角形（四角ならそのまま四角）。
        let cornerPoints = corners(points, epsilon: diagonal * 0.035)
        if cornerPoints.count >= 3, cornerPoints.count <= 6 {
            let error = polygonError(points, cornerPoints) / diagonal
            if error < 0.045 {
                if cornerPoints.count == 4, let rect = rotatedRectangle(points) {
                    return rectangleShape(source, points, rect)
                }
                return make(source, .polygon, cornerPoints)
            }
        }

        let ellipseErr = ellipseError(points, bounds)
        let rectangleErr = rectangleError(points, bounds)
        if let tilted = rotatedEllipse(points), tilted.error < ellipseErr * 0.8 {
            if tilted.error < 0.24 {
                return make(source, .polygon, tilted.polyline)
            }
        } else if ellipseErr < 0.24, ellipseErr <= rectangleErr * 1.15 {
            return make(source, .ellipse, circleOrEllipse(bounds))
        }
        if rectangleErr < 0.12 {
            return make(source, .rectangle, [bounds.topLeft, bounds.bottomRight])
        }
        return nil
    }

    /// 蛍光ペンの「直線で引く」: 始点と終点を結ぶ直線にする。2点未満・始点と終点が同じ位置なら nil。
    static func straightLine(_ source: Stroke) -> Stroke? {
        guard source.points.count >= 2,
              let first = source.points.first, let last = source.points.last,
              hypot(last.x - first.x, last.y - first.y) >= 0.5 else { return nil }
        var result = source
        result.points = [first, last]
        result.pressures = nil
        result.shape = StrokeShapeKind.line.rawValue
        return result
    }

    // MARK: 円・楕円

    /// ほぼ丸い楕円（縦横の比が 0.85〜1.18）は真円にする（Dart には無い。止めて描いた丸が円になる）。
    private func circleOrEllipse(_ bounds: Box) -> [V] {
        let ratio = bounds.width / max(bounds.height, 0.0001)
        guard ratio > 0.85, ratio < 1 / 0.85 else { return [bounds.topLeft, bounds.bottomRight] }
        let r = (bounds.width + bounds.height) / 4
        let c = bounds.center
        return [V(c.x - r, c.y - r), V(c.x + r, c.y + r)]
    }

    // MARK: 矢印

    /// 軸（いちばん長い最初の辺）のあとに、先端から2本の矢じりを描いた線なら [根元, 先端]。
    /// 描き方は「軸→片方の矢じり→先端へ戻る→もう片方」と「軸→片方→もう片方（三角の頭）」の2通り。
    private func arrow(_ points: [V], diagonal: Double, minimumLength: Double) -> [V]? {
        let simplified = rdp(points, epsilon: diagonal * 0.05)
        guard simplified.count == 4 || simplified.count == 5 else { return nil }
        let tail = simplified[0]
        let tip = simplified[1]
        let shaft = tip - tail
        let shaftLength = shaft.length
        guard shaftLength >= minimumLength else { return nil }
        let direction = shaft / shaftLength
        let normal = V(-direction.y, direction.x)

        let barbs: [V]
        if simplified.count == 5 {
            // 2本目の矢じりは、先端の近くから出る。
            guard (simplified[3] - tip).length < shaftLength * 0.2 else { return nil }
            barbs = [simplified[2], simplified[4]]
        } else {
            barbs = [simplified[2], simplified[3]]
        }
        var sides: [Double] = []
        for barb in barbs {
            let d = barb - tip
            let length = d.length
            // 矢じりは軸より十分短く、先端から根元の方へ戻る向き（軸と 15〜70 度）。
            guard length > shaftLength * 0.06, length < shaftLength * 0.6 else { return nil }
            let back = -(d.x * direction.x + d.y * direction.y) / length
            guard back > cos(70 * Double.pi / 180), back < cos(15 * Double.pi / 180) else { return nil }
            sides.append(d.x * normal.x + d.y * normal.y)
        }
        // 2本は軸の両側に分かれる。
        guard sides.count == 2, sides[0] * sides[1] < 0 else { return nil }
        return [tail, tip]
    }

    // MARK: 開いた曲線（円弧）

    private func arc(_ source: Stroke, _ points: [V], minimumLength: Double) -> Stroke? {
        guard let fit = fitCircle(points) else { return nil }
        let center = fit.0
        let radius = fit.1
        if radius < minimumLength * 0.3 || radius > minimumLength * 400 { return nil }
        var error = 0.0
        for p in points {
            error += abs((p - center).length - radius)
        }
        if error / Double(points.count) / radius > 0.05 { return nil }
        // 始点から終点まで、進んだ向きに偏角を足し上げる。
        var sweep = 0.0
        var previous = atan2(points[0].y - center.y, points[0].x - center.x)
        let startAngle = previous
        for i in 1..<points.count {
            let angle = atan2(points[i].y - center.y, points[i].x - center.x)
            var delta = angle - previous
            while delta > .pi { delta -= .pi * 2 }
            while delta < -.pi { delta += .pi * 2 }
            sweep += delta
            previous = angle
        }
        if abs(sweep) < 0.6 || abs(sweep) > 5.4 { return nil }
        let steps = max(8, Int((abs(sweep) / (Double.pi / 60)).rounded(.up)))
        let arcPoints = (0...steps).map { i -> V in
            let a = startAngle + sweep * Double(i) / Double(steps)
            return center + V(cos(a), sin(a)) * radius
        }
        return make(source, .curve, arcPoints)
    }

    /// 最小二乗の円あてはめ。点が一直線に近いと nil。
    private func fitCircle(_ points: [V]) -> (V, Double)? {
        let n = Double(points.count)
        var mx = 0.0, my = 0.0
        for p in points { mx += p.x; my += p.y }
        mx /= n
        my /= n
        var suu = 0.0, svv = 0.0, suv = 0.0, suuu = 0.0, svvv = 0.0, suvv = 0.0, svuu = 0.0
        for p in points {
            let u = p.x - mx, v = p.y - my
            suu += u * u
            svv += v * v
            suv += u * v
            suuu += u * u * u
            svvv += v * v * v
            suvv += u * v * v
            svuu += v * u * u
        }
        let det = suu * svv - suv * suv
        if abs(det) < 1e-9 { return nil }
        let rhs1 = (suuu + suvv) / 2
        let rhs2 = (svvv + svuu) / 2
        let uc = (rhs1 * svv - rhs2 * suv) / det
        let vc = (suu * rhs2 - suv * rhs1) / det
        let radius = (uc * uc + vc * vc + (suu + svv) / n).squareRoot()
        guard radius.isFinite else { return nil }
        return (V(mx + uc, my + vc), radius)
    }

    // MARK: 角の検出

    /// 閉じた線の角（頂点）。Ramer-Douglas-Peucker で折れ線にし、ほぼ真っすぐに続く頂点は取り除く。
    private func corners(_ points: [V], epsilon: Double) -> [V] {
        var simplified = rdp(points + [points[0]], epsilon: epsilon)
        simplified.removeLast()
        var changed = true
        while changed, simplified.count > 3 {
            changed = false
            let n = simplified.count
            for i in 0..<n {
                let prev = simplified[(i + n - 1) % n]
                let cur = simplified[i]
                let next = simplified[(i + 1) % n]
                let a = cur - prev
                let b = next - cur
                if a.length == 0 || b.length == 0 {
                    simplified.remove(at: i)
                    changed = true
                    break
                }
                let cross = a.x * b.y - a.y * b.x
                let dot = a.x * b.x + a.y * b.y
                if abs(atan2(cross, dot)) < 0.44 {
                    simplified.remove(at: i)
                    changed = true
                    break
                }
            }
        }
        return simplified
    }

    private func rdp(_ pts: [V], epsilon: Double) -> [V] {
        guard pts.count >= 3 else { return pts }
        var maxDistance = 0.0
        var index = 0
        for i in 1..<(pts.count - 1) {
            let d = distanceToSegment(pts[i], pts[0], pts[pts.count - 1])
            if d > maxDistance {
                maxDistance = d
                index = i
            }
        }
        if maxDistance <= epsilon { return [pts[0], pts[pts.count - 1]] }
        let left = rdp(Array(pts[0...index]), epsilon: epsilon)
        let right = rdp(Array(pts[index...]), epsilon: epsilon)
        return Array(left.dropLast()) + right
    }

    private func distanceToSegment(_ p: V, _ a: V, _ b: V) -> Double {
        let ab = b - a
        let len2 = ab.x * ab.x + ab.y * ab.y
        if len2 == 0 { return (p - a).length }
        let t = min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2, 0), 1)
        return (p - (a + ab * t)).length
    }

    /// 点から、閉じた多角形の辺までの距離の平均。
    private func polygonError(_ points: [V], _ polygon: [V]) -> Double {
        var total = 0.0
        for p in points {
            var best = Double.infinity
            for i in polygon.indices {
                best = min(best, distanceToSegment(p, polygon[i], polygon[(i + 1) % polygon.count]))
            }
            total += best
        }
        return total / Double(points.count)
    }

    // MARK: 回転した四角・楕円

    /// 点を角度 angle だけ戻した座標系での範囲。
    private func frameBounds(_ points: [V], angle: Double) -> Box {
        let c = cos(-angle), s = sin(-angle)
        return Box(points.map { V($0.x * c - $0.y * s, $0.x * s + $0.y * c) })
    }

    private func fromFrame(_ q: V, angle: Double) -> V {
        V(q.x * cos(angle) - q.y * sin(angle), q.x * sin(angle) + q.y * cos(angle))
    }

    /// 面積が最小になる向きの外接四角形（各辺の向きを試す）。四角らしくなければ nil。
    private func rotatedRectangle(_ points: [V]) -> (angle: Double, frame: Box)? {
        var best: (angle: Double, frame: Box)?
        var bestArea = Double.infinity
        let b = Box(points)
        let hull = corners(points, epsilon: 0.0001 + max(b.width, b.height) * 0.035)
        for i in hull.indices {
            let edge = hull[(i + 1) % hull.count] - hull[i]
            if edge.length == 0 { continue }
            let angle = atan2(edge.y, edge.x)
            let frame = frameBounds(points, angle: angle)
            let area = frame.width * frame.height
            if area < bestArea {
                bestArea = area
                best = (angle: angle, frame: frame)
            }
        }
        guard let best else { return nil }
        let frame = best.frame
        let normalizer = max(1, min(frame.width, frame.height))
        let c = cos(-best.angle), s = sin(-best.angle)
        var error = 0.0
        for p in points {
            let x = p.x * c - p.y * s
            let y = p.x * s + p.y * c
            error += min(
                min(abs(x - frame.left), abs(x - frame.right)),
                min(abs(y - frame.top), abs(y - frame.bottom))
            ) / normalizer
        }
        return error / Double(points.count) < 0.12 ? best : nil
    }

    private func rectangleShape(_ source: Stroke, _ points: [V], _ rect: (angle: Double, frame: Box)) -> Stroke {
        // 辺の向きを90度ずつに丸めた傾き。ほぼ水平・垂直なら傾きなしの四角にする。
        var tilt = rect.angle.truncatingRemainder(dividingBy: .pi / 2)
        if tilt < 0 { tilt += .pi / 2 }
        if tilt > .pi / 4 { tilt -= .pi / 2 }
        if abs(tilt) < 0.09 {
            let b = Box(points)
            return make(source, .rectangle, [b.topLeft, b.bottomRight])
        }
        let f = rect.frame
        let cornersInFrame = [V(f.left, f.top), V(f.right, f.top), V(f.right, f.bottom), V(f.left, f.bottom)]
        return make(source, .polygon, cornersInFrame.map { fromFrame($0, angle: rect.angle) })
    }

    /// 主軸に沿った楕円のあてはめ。結果は72点の閉じた折れ線。
    private func rotatedEllipse(_ points: [V]) -> (error: Double, polyline: [V])? {
        let n = Double(points.count)
        var mx = 0.0, my = 0.0
        for p in points { mx += p.x; my += p.y }
        mx /= n
        my /= n
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for p in points {
            let dx = p.x - mx, dy = p.y - my
            sxx += dx * dx
            syy += dy * dy
            sxy += dx * dy
        }
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)
        let frame = frameBounds(points, angle: angle)
        let rx = frame.width / 2, ry = frame.height / 2
        guard rx > 0, ry > 0 else { return nil }
        let center = frame.center
        let c = cos(-angle), s = sin(-angle)
        var error = 0.0
        for p in points {
            let x = (p.x * c - p.y * s - center.x) / rx
            let y = (p.x * s + p.y * c - center.y) / ry
            error += abs((x * x + y * y) - 1)
        }
        let polyline = (0..<72).map { i -> V in
            let a = Double(i) * Double.pi / 36
            return fromFrame(center + V(rx * cos(a), ry * sin(a)), angle: angle)
        }
        return (error: error / n, polyline: polyline)
    }

    private func ellipseError(_ points: [V], _ bounds: Box) -> Double {
        let rx = bounds.width / 2, ry = bounds.height / 2
        guard rx > 0, ry > 0 else { return .infinity }
        let center = bounds.center
        var error = 0.0
        for p in points {
            let x = (p.x - center.x) / rx
            let y = (p.y - center.y) / ry
            error += abs((x * x + y * y) - 1)
        }
        return error / Double(points.count)
    }

    private func rectangleError(_ points: [V], _ bounds: Box) -> Double {
        let normalizer = max(1, min(bounds.width, bounds.height))
        var error = 0.0
        for p in points {
            let edge = min(
                min(abs(p.x - bounds.left), abs(p.x - bounds.right)),
                min(abs(p.y - bounds.top), abs(p.y - bounds.bottom))
            )
            error += edge / normalizer
        }
        return error / Double(points.count)
    }

    private func make(_ source: Stroke, _ kind: StrokeShapeKind, _ points: [V]) -> Stroke {
        var result = source
        result.points = points.map(\.cgPoint)
        result.pressures = nil
        result.shape = kind.rawValue
        return result
    }
}

// MARK: - 図形の輪郭（Dart の StrokeShapeGeometry と、ページの描き方 page_painter の図形）

enum StrokeShapeGeometry {
    /// 図形の輪郭の折れ線と、閉じているか。矢印・座標軸は矢じりも含めた一筆の折れ線
    /// （先端で折り返す）。形の無い線は点の並びのまま。
    /// - imageWidth: ページ画像の幅（矢じりの大きさの上限に使う。Dart と同じ ×0.045）。
    static func polyline(_ stroke: Stroke, imageWidth: Double = StudyPage.blankWidth) -> (points: [CGPoint], closed: Bool) {
        let pts = stroke.points
        guard pts.count >= 2, let first = pts.first, let last = pts.last,
              let kind = stroke.shape.flatMap(StrokeShapeKind.init(rawValue:)) else {
            return (pts, false)
        }
        let rect = CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                          width: abs(last.x - first.x), height: abs(last.y - first.y))
        switch kind {
        case .line:
            return ([first, last], false)
        case .rectangle:
            return ([CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                     CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)], true)
        case .ellipse:
            let points = (0..<72).map { i -> CGPoint in
                let a = Double(i) * Double.pi / 36
                return CGPoint(x: rect.midX + rect.width / 2 * cos(a), y: rect.midY + rect.height / 2 * sin(a))
            }
            return (points, true)
        case .triangle:
            return ([CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
                     CGPoint(x: rect.minX, y: rect.minY)], true)
        case .polygon:
            return (pts, true)
        case .curve:
            return (pts, false)
        case .arrow:
            return (arrowPolyline(from: first, to: last, width: stroke.width, imageWidth: imageWidth), false)
        case .axes:
            let horizontal = arrowPolyline(from: CGPoint(x: rect.minX, y: rect.midY), to: CGPoint(x: rect.maxX, y: rect.midY),
                                           width: stroke.width, imageWidth: imageWidth)
            let vertical = arrowPolyline(from: CGPoint(x: rect.midX, y: rect.maxY), to: CGPoint(x: rect.midX, y: rect.minY),
                                         width: stroke.width, imageWidth: imageWidth)
            // 横の矢印の先から戻って、縦の矢印へ（一筆にする）。
            return (horizontal + [CGPoint(x: rect.midX, y: rect.midY)] + vertical, false)
        }
    }

    /// 軸 → 片方の矢じり → 先端 → もう片方の矢じり。矢じりの大きさは page_painter の _drawArrow と同じ。
    static func arrowPolyline(from: CGPoint, to: CGPoint, width: Double, imageWidth: Double) -> [CGPoint] {
        let dx = Double(to.x - from.x), dy = Double(to.y - from.y)
        let length = hypot(dx, dy)
        guard length > 0 else { return [from, to] }
        let ux = dx / length, uy = dy / length
        let nx = -uy, ny = ux
        let maxHead = imageWidth * 0.045
        let minHead = min(width * 3, maxHead)
        let head = min(max(length * 0.14, minHead), maxHead)
        let left = CGPoint(x: Double(to.x) - ux * head + nx * head * 0.48, y: Double(to.y) - uy * head + ny * head * 0.48)
        let right = CGPoint(x: Double(to.x) - ux * head - nx * head * 0.48, y: Double(to.y) - uy * head - ny * head * 0.48)
        return [from, to, left, to, right]
    }

    /// PencilKit に渡す点の並び。PencilKit は点を曲線でなめらかにつなぐので、
    /// 角が丸まらないよう辺の上に spacing ごとに点を足す（角の点はそのまま入れる）。閉じた図形は始点に戻る。
    static func densePolyline(_ stroke: Stroke, imageWidth: Double = StudyPage.blankWidth, spacing: Double = 4) -> [CGPoint] {
        let (outline, closed) = polyline(stroke, imageWidth: imageWidth)
        return densify(closed ? outline + outline.prefix(1) : outline, spacing: spacing)
    }

    static func densify(_ points: [CGPoint], spacing: Double) -> [CGPoint] {
        guard let first = points.first else { return [] }
        let step = max(spacing, 0.5)
        var result = [first]
        for (a, b) in zip(points, points.dropFirst()) {
            let length = hypot(Double(b.x - a.x), Double(b.y - a.y))
            let count = max(1, Int((length / step).rounded(.up)))
            for i in 1...count {
                let t = CGFloat(Double(i) / Double(count))
                result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return result
    }
}

// MARK: - 小さな幾何の部品（Double で計算する）

private struct V {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    init(_ p: CGPoint) {
        x = Double(p.x)
        y = Double(p.y)
    }

    var length: Double { (x * x + y * y).squareRoot() }
    var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    static func + (a: V, b: V) -> V { V(a.x + b.x, a.y + b.y) }
    static func - (a: V, b: V) -> V { V(a.x - b.x, a.y - b.y) }
    static func * (a: V, k: Double) -> V { V(a.x * k, a.y * k) }
    static func / (a: V, k: Double) -> V { V(a.x / k, a.y / k) }
    static prefix func - (a: V) -> V { V(-a.x, -a.y) }
}

private struct Box {
    var left: Double
    var top: Double
    var right: Double
    var bottom: Double

    init(_ points: [V]) {
        left = .infinity
        top = .infinity
        right = -.infinity
        bottom = -.infinity
        for p in points {
            left = min(left, p.x)
            top = min(top, p.y)
            right = max(right, p.x)
            bottom = max(bottom, p.y)
        }
    }

    init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    var width: Double { right - left }
    var height: Double { bottom - top }
    var center: V { V((left + right) / 2, (top + bottom) / 2) }
    var topLeft: V { V(left, top) }
    var bottomRight: V { V(right, bottom) }
}
