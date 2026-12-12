import Foundation

/// 線の当たり判定と外枠。今のアプリ(document_controller.dart の `_strokeHit`)と同じ考え方。
enum StrokeGeometry {
  /// 点の外枠(太さは含まない)。
  static func bounds(of points: [CGPoint]) -> CGRect {
    guard var minX = points.first?.x, var minY = points.first?.y else { return .null }
    var maxX = minX, maxY = minY
    for p in points.dropFirst() {
      if p.x < minX { minX = p.x }
      if p.x > maxX { maxX = p.x }
      if p.y < minY { minY = p.y }
      if p.y > maxY { maxY = p.y }
    }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  /// 描くときにはみ出す範囲まで含めた外枠(ページ座標)。
  static func drawBounds(of stroke: Stroke) -> CGRect {
    let b = bounds(of: stroke.points)
    if b.isNull { return b }
    var pad = stroke.width / 2 + 2
    // 筆圧で太くなる線は、そのぶん広げる(太さの倍率は最大 1 + 感度×倍率×0.65)。
    if let ink = stroke.inkStyle {
      pad = stroke.width / 2 * max(1, 1 + ink.sensitivity * ink.pressureGain * 0.65) + 2
    }
    // 矢印の先は2点の外へ出ることがある。
    if stroke.shape == "arrow" || stroke.shape == "axes" {
      pad += 40
    }
    return b.insetBy(dx: -CGFloat(pad), dy: -CGFloat(pad))
  }

  /// 消しゴム(中心 `p`、半径 `radius`)がこの線に触れているか。
  /// 線の中心線から「半径 + 線の太さの半分」以内なら当たり。
  static func hit(_ stroke: Stroke, point p: CGPoint, radius: Double) -> Bool {
    let threshold = radius + stroke.width / 2
    let t2 = threshold * threshold
    let pts = stroke.points
    guard !pts.isEmpty else { return false }
    // 図形は、描いた形の辺で判定する(楕円は36分割した線分)。
    if let segments = StrokeShapeGeometry.segments(for: stroke) {
      return segments.contains { segmentDistanceSquared(p, $0.0, $0.1) <= t2 }
    }
    // 先に外枠で大まかにふるい落とす。
    let b = bounds(of: pts).insetBy(dx: -CGFloat(threshold), dy: -CGFloat(threshold))
    if !b.contains(p) { return false }
    for i in 0..<pts.count {
      if distanceSquared(pts[i], p) <= t2 { return true }
      if i + 1 < pts.count, segmentDistanceSquared(p, pts[i], pts[i + 1]) <= t2 { return true }
    }
    return false
  }

  static func distanceSquared(_ a: CGPoint, _ b: CGPoint) -> Double {
    let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
    return dx * dx + dy * dy
  }

  /// 点 p から線分 ab までの距離の2乗。
  static func segmentDistanceSquared(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
    let abx = Double(b.x - a.x), aby = Double(b.y - a.y)
    let apx = Double(p.x - a.x), apy = Double(p.y - a.y)
    let len2 = abx * abx + aby * aby
    if len2 == 0 { return apx * apx + apy * apy }
    let t = max(0, min(1, (apx * abx + apy * aby) / len2))
    let cx = Double(a.x) + abx * t - Double(p.x)
    let cy = Double(a.y) + aby * t - Double(p.y)
    return cx * cx + cy * cy
  }
}
