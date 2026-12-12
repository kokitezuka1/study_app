import CoreGraphics
import UIKit

/// 描く準備のできた線(道筋と塗り方)。線を足したときに1回だけ作り、タイルを描くたびに使い回す。
/// 座標はページ座標。
struct RenderedStroke {
  let id: String
  let path: CGPath
  /// true なら塗る(インクの輪郭・点)、false なら線で描く。
  let isFill: Bool
  let lineWidth: CGFloat
  let lineCap: CGLineCap
  let color: CGColor
  let isMarker: Bool
  /// 描くとはみ出す範囲まで含めた外枠。
  let bounds: CGRect
}

/// 線を Core Graphics で描く。形は今のアプリ(page_painter.dart)と同じにする:
/// - ふつうの線: 点の中間を通る2次ベジェ、端は丸
/// - インクの線(筆圧あり): InkEngine の輪郭を非ゼロ規則で塗る
/// - 図形: 直線・四角・楕円・矢印・三角・座標軸・多角形・曲線
/// - マーカー: 半透明(0.40)で乗算、端は四角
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

  /// ARGB の色の濃さだけを入れ替える(Dart の `withValues(alpha:)`)。
  static func cgColor(argb: Int, alpha: CGFloat) -> CGColor {
    cgColor(argb: Int(UInt32(truncatingIfNeeded: argb) | 0xFF00_0000)).copy(alpha: alpha)
      ?? cgColor(argb: argb)
  }

  /// 表示に使う色(page_painter.dart と同じ)。
  /// インクの線は色の濃さ×設定の濃さ、マーカーは 0.40、鉛筆は 0.72。
  static func displayColor(for stroke: Stroke) -> CGColor {
    if stroke.usesInkOutline, let ink = stroke.inkStyle {
      return cgColor(argb: stroke.color, alphaMultiplier: CGFloat(ink.opacity))
    }
    if stroke.isMarker { return cgColor(argb: stroke.color, alpha: 0.40) }
    if stroke.isPencil { return cgColor(argb: stroke.color, alpha: 0.72) }
    return cgColor(argb: stroke.color)
  }

  // MARK: - 準備

  /// 線を描く準備をする。`pageWidth` は矢印の先の大きさの上限に使う(Dart と同じ)。
  static func render(_ s: Stroke, pageWidth: Double) -> RenderedStroke {
    let color = displayColor(for: s)
    let width = CGFloat(s.width)

    if s.shape != nil, s.points.count >= 2, let path = shapePath(s, pageWidth: pageWidth) {
      return RenderedStroke(
        id: s.id, path: path, isFill: false, lineWidth: width, lineCap: .round,
        color: color, isMarker: s.isMarker,
        bounds: path.boundingBoxOfPath.insetBy(dx: -width / 2 - 2, dy: -width / 2 - 2))
    }

    if s.usesInkOutline, let ink = s.inkStyle, let pressures = s.pressures {
      let samples = zip(s.points, pressures).map { InkSample(x: Double($0.x), y: Double($0.y), p: $1) }
      let polygons = inkOutline(samples, style: ink.outline(width: s.width), finished: true)
      let path = CGMutablePath()
      for polygon in polygons where polygon.count >= 3 {
        path.addLines(between: polygon.map { CGPoint(x: $0.x, y: $0.y) })
        path.closeSubpath()
      }
      return RenderedStroke(
        id: s.id, path: path, isFill: true, lineWidth: 0, lineCap: .round,
        color: color, isMarker: s.isMarker,
        bounds: path.boundingBoxOfPath.insetBy(dx: -2, dy: -2))
    }

    if s.points.count == 1 {
      let p = s.points[0]
      let r = width / 2
      let path = CGPath(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2), transform: nil)
      return RenderedStroke(
        id: s.id, path: path, isFill: true, lineWidth: 0, lineCap: .round,
        color: color, isMarker: s.isMarker, bounds: path.boundingBoxOfPath.insetBy(dx: -2, dy: -2))
    }

    let path = smoothPath(s.points)
    return RenderedStroke(
      id: s.id, path: path, isFill: false, lineWidth: width,
      lineCap: s.isMarker ? .square : .round, color: color, isMarker: s.isMarker,
      bounds: path.boundingBoxOfPath.insetBy(dx: -width / 2 - 2, dy: -width / 2 - 2))
  }

  /// 図形の道筋(page_painter.dart の `_drawShape`)。
  static func shapePath(_ s: Stroke, pageWidth: Double) -> CGPath? {
    guard let raw = s.shape, let kind = StrokeShapeKind(rawValue: raw),
          let first = s.points.first, let last = s.points.last else { return nil }
    let rect = CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                      width: abs(last.x - first.x), height: abs(last.y - first.y))
    let path = CGMutablePath()
    switch kind {
    case .line:
      path.move(to: first)
      path.addLine(to: last)
    case .rectangle:
      path.addRect(rect)
    case .ellipse:
      path.addEllipse(in: rect)
    case .arrow:
      addArrow(path, from: first, to: last, lineWidth: s.width, pageWidth: pageWidth)
    case .triangle:
      path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
      path.closeSubpath()
    case .polygon, .curve:
      path.addLines(between: s.points)
      if kind == .polygon { path.closeSubpath() }
    case .axes:
      addArrow(path, from: CGPoint(x: rect.minX, y: rect.midY), to: CGPoint(x: rect.maxX, y: rect.midY),
               lineWidth: s.width, pageWidth: pageWidth)
      addArrow(path, from: CGPoint(x: rect.midX, y: rect.maxY), to: CGPoint(x: rect.midX, y: rect.minY),
               lineWidth: s.width, pageWidth: pageWidth)
    }
    return path
  }

  /// 矢印(page_painter.dart の `_drawArrow`)。
  private static func addArrow(_ path: CGMutablePath, from: CGPoint, to: CGPoint, lineWidth: Double, pageWidth: Double) {
    path.move(to: from)
    path.addLine(to: to)
    let dx = Double(to.x - from.x), dy = Double(to.y - from.y)
    let length = (dx * dx + dy * dy).squareRoot()
    guard length > 0 else { return }
    let ux = dx / length, uy = dy / length
    let nx = -uy, ny = ux
    let maxHead = pageWidth * 0.045
    let minHead = min(lineWidth * 3, maxHead)
    let head = min(max(length * 0.14, minHead), maxHead)
    let tx = Double(to.x), ty = Double(to.y)
    path.move(to: to)
    path.addLine(to: CGPoint(x: tx - ux * head + nx * head * 0.48, y: ty - uy * head + ny * head * 0.48))
    path.move(to: to)
    path.addLine(to: CGPoint(x: tx - ux * head - nx * head * 0.48, y: ty - uy * head - ny * head * 0.48))
  }

  // MARK: - 描く

  /// 準備した線を描く(ctx はページ座標に合わせておく)。
  static func draw(_ r: RenderedStroke, in ctx: CGContext) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    // マーカーは下の線や紙と乗算で重ねる(今のアプリの既定)。
    if r.isMarker { ctx.setBlendMode(.multiply) }
    ctx.addPath(r.path)
    if r.isFill {
      ctx.setFillColor(r.color)
      ctx.fillPath(using: .winding)
    } else {
      ctx.setStrokeColor(r.color)
      ctx.setLineWidth(r.lineWidth)
      ctx.setLineCap(r.lineCap)
      ctx.setLineJoin(.round)
      ctx.strokePath()
    }
  }

  /// マーカーを先に、ペンを後に描く(今のアプリと同じ重なり順)。`clip` はページ座標。
  static func draw(_ strokes: [RenderedStroke], in ctx: CGContext, clip: CGRect?) {
    for pass in 0..<2 {
      let markers = pass == 0
      for r in strokes where r.isMarker == markers {
        if let clip, !r.bounds.intersects(clip) { continue }
        draw(r, in: ctx)
      }
    }
  }
}
