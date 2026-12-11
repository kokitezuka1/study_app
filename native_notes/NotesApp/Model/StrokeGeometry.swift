import CoreGraphics

/// 線の当たり判定と範囲（画像ピクセル座標）。
enum StrokeGeometry {
    /// 点 p から線分 a-b までの距離。
    static func distance(from p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else {
            return ((p.x - a.x) * (p.x - a.x) + (p.y - a.y) * (p.y - a.y)).squareRoot()
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        let nearX = a.x + t * dx
        let nearY = a.y + t * dy
        return ((p.x - nearX) * (p.x - nearX) + (p.y - nearY) * (p.y - nearY)).squareRoot()
    }

    /// 点 point が線に触れているか。線の太さの半分と、消しゴムの半径の分だけ広く判定する。
    static func isHit(_ stroke: Stroke, at point: CGPoint, radius: CGFloat) -> Bool {
        guard let first = stroke.points.first else { return false }
        let reach = radius + CGFloat(stroke.width) / 2
        if stroke.points.count == 1 {
            return distance(from: point, toSegmentFrom: first, to: first) <= reach
        }
        for (a, b) in zip(stroke.points, stroke.points.dropFirst())
        where distance(from: point, toSegmentFrom: a, to: b) <= reach {
            return true
        }
        return false
    }

    /// 線を囲む範囲（線の太さの半分ずつ広げる）。点がなければ空の範囲。
    static func bounds(of stroke: Stroke) -> CGRect {
        guard let first = stroke.points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in stroke.points {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        let half = CGFloat(stroke.width) / 2
        return CGRect(x: minX - half, y: minY - half, width: maxX - minX + 2 * half, height: maxY - minY + 2 * half)
    }

    /// 消しゴムで触れた線を、線ごと取り除いた残り（触れていない線だけ）。
    static func erasing(at point: CGPoint, radius: CGFloat, from strokes: [Stroke]) -> [Stroke] {
        strokes.filter { !isHit($0, at: point, radius: radius) }
    }
}
