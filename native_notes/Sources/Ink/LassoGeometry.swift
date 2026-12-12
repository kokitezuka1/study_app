import CoreGraphics
import Foundation

/// 投げ縄で選ぶ・選んだものを動かすための計算。
enum LassoGeometry {
  /// 点が多角形の中にあるか(レイキャスティング。今のアプリの `_inPolygon` と同じ)。
  static func contains(_ polygon: [CGPoint], _ p: CGPoint) -> Bool {
    guard polygon.count >= 3 else { return false }
    var inside = false
    var j = polygon.count - 1
    for i in 0..<polygon.count {
      let a = polygon[i], b = polygon[j]
      if (a.y > p.y) != (b.y > p.y),
         p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
        inside.toggle()
      }
      j = i
    }
    return inside
  }

  /// 変換の拡大率(線の太さにかける)。
  static func scale(of t: CGAffineTransform) -> Double {
    Double(sqrt(abs(t.a * t.d - t.b * t.c)))
  }

  /// 選んだ線の外枠(点の外接矩形。今のアプリの選択枠と同じく点で決める)。
  static func bounds(of strokes: [Stroke]) -> CGRect {
    strokes.reduce(CGRect.null) { $0.union(StrokeGeometry.bounds(of: $1.points)) }
  }

  /// 中心 `center` のまわりに `scale` 倍・`angle` ラジアン回してから、`offset` だけ動かす。
  static func transform(center c: CGPoint, offset: CGPoint, scale: CGFloat, angle: CGFloat) -> CGAffineTransform {
    CGAffineTransform(translationX: -c.x, y: -c.y)
      .concatenating(CGAffineTransform(scaleX: scale, y: scale))
      .concatenating(CGAffineTransform(rotationAngle: angle))
      .concatenating(CGAffineTransform(translationX: c.x + offset.x, y: c.y + offset.y))
  }
}

/// 選んだものの枠をつかんだ場所。
enum SelectionHandle: Equatable, Sendable {
  /// 枠の中: 動かす。
  case move
  /// 右下の角: 縦横同じ比率で大きさを変える。
  case scale
  /// 上のつまみ: 回す。
  case rotate
}

/// 枠をドラッグしている間の状態。ページ座標。
struct SelectionDrag: Sendable {
  var handle: SelectionHandle
  /// 枠(ドラッグを始めたとき)。
  var frame: CGRect
  var start: CGPoint
  var current: CGPoint

  var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

  /// 今の位置までの変換。
  var transform: CGAffineTransform {
    let c = center
    switch handle {
    case .move:
      return CGAffineTransform(translationX: current.x - start.x, y: current.y - start.y)
    case .scale:
      let d0 = hypot(start.x - c.x, start.y - c.y)
      let d1 = hypot(current.x - c.x, current.y - c.y)
      // 小さくしすぎて消えないように、元の 5% までにする。
      let s = d0 > 1e-6 ? max(d1 / d0, 0.05) : 1
      return LassoGeometry.transform(center: c, offset: .zero, scale: s, angle: 0)
    case .rotate:
      let a0 = atan2(start.y - c.y, start.x - c.x)
      let a1 = atan2(current.y - c.y, current.x - c.x)
      return LassoGeometry.transform(center: c, offset: .zero, scale: 1, angle: a1 - a0)
    }
  }
}
