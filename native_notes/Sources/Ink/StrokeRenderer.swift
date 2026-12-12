import CoreGraphics
import UIKit

/// 線を Core Graphics で描く。形は今のアプリ(page_painter.dart)と同じにする:
/// 点の中間を通る2次ベジェで滑らかにし、端は丸、マーカーは半透明で乗算。
enum StrokeRenderer {
  /// 点の中間を通る2次ベジェの道筋(page_painter.dart の `_smoothPath` と同じ)。
  static func smoothPath(_ points: [CGPoint], transform: CGAffineTransform = .identity) -> CGPath {
    let path = CGMutablePath()
    guard let first = points.first else { return path }
    path.move(to: first, transform: transform)
    if points.count == 1 {
      path.addLine(to: first, transform: transform)
      return path
    }
    for i in 1..<points.count {
      let prev = points[i - 1]
      let curr = points[i]
      let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
      path.addQuadCurve(to: mid, control: prev, transform: transform)
    }
    path.addLine(to: points[points.count - 1], transform: transform)
    return path
  }

  /// ARGB の整数から色を作る。
  static func cgColor(argb: Int, alphaMultiplier: CGFloat = 1) -> CGColor {
    let v = UInt32(truncatingIfNeeded: argb)
    let a = CGFloat((v >> 24) & 0xFF) / 255
    let r = CGFloat((v >> 16) & 0xFF) / 255
    let g = CGFloat((v >> 8) & 0xFF) / 255
    let b = CGFloat(v & 0xFF) / 255
    return CGColor(srgbRed: r, green: g, blue: b, alpha: a * alphaMultiplier)
  }

  static func uiColor(argb: Int) -> UIColor {
    UIColor(cgColor: cgColor(argb: argb))
  }

  /// 表示に使う色。マーカーは 0.40、鉛筆は 0.72 の濃さ(page_painter.dart と同じ)。
  static func displayColor(for stroke: Stroke) -> CGColor {
    if stroke.isMarker { return cgColor(argb: stroke.color, alphaMultiplier: 0.40) }
    if stroke.isPencil { return cgColor(argb: stroke.color, alphaMultiplier: 0.72) }
    return cgColor(argb: stroke.color)
  }

  /// ページ座標のまま描く(呼ぶ側で ctx をページ座標に合わせておく)。
  /// マーカーを先に、ペンを後に描く(今のアプリと同じ重なり順)。
  static func draw(_ strokes: [Stroke], in ctx: CGContext, clip: CGRect? = nil) {
    for pass in 0..<2 {
      let markers = pass == 0
      for s in strokes where s.isMarker == markers {
        if let clip, !StrokeGeometry.drawBounds(of: s).intersects(clip) { continue }
        draw(s, in: ctx)
      }
    }
  }

  static func draw(_ s: Stroke, in ctx: CGContext) {
    guard !s.points.isEmpty else { return }
    ctx.saveGState()
    defer { ctx.restoreGState() }
    let color = displayColor(for: s)
    if s.isMarker { ctx.setBlendMode(.multiply) }
    if s.points.count == 1 {
      let p = s.points[0]
      let r = CGFloat(s.width) / 2
      ctx.setFillColor(color)
      ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
      return
    }
    ctx.setStrokeColor(color)
    ctx.setLineWidth(CGFloat(s.width))
    ctx.setLineCap(s.isMarker ? .square : .round)
    ctx.setLineJoin(.round)
    ctx.addPath(smoothPath(s.points))
    ctx.strokePath()
  }
}
