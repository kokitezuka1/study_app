import Foundation

/// 筆圧で太さが変わるインクの設定(Dart の `InkStrokeStyle`、JSON のキー sen/gain/shp/pat/op/sp)。
struct InkStrokeStyle: Equatable, Sendable {
  var sensitivity: Double
  var pressureGain: Double
  var sharpness: Double
  var pattern: InkPattern
  var opacity: Double
  var spacing: Double

  init(sensitivity: Double, pressureGain: Double, sharpness: Double,
       pattern: InkPattern = .solid, opacity: Double = 1, spacing: Double = 1) {
    self.sensitivity = sensitivity
    self.pressureGain = pressureGain
    self.sharpness = sharpness
    self.pattern = pattern
    self.opacity = opacity
    self.spacing = spacing
  }

  /// Stroke.ink の JSON から読む。値が無いキーは Dart の fromJson と同じ既定値。
  init?(json: JSONValue?) {
    guard case .object(let o)? = json else { return nil }
    func num(_ k: String, _ def: Double) -> Double {
      switch o[k] {
      case .int(let i)?: return Double(i)
      case .double(let d)?: return d
      default: return def
      }
    }
    sensitivity = num("sen", 0)
    pressureGain = num("gain", 1)
    sharpness = num("shp", 0)
    if case .string(let s)? = o["pat"], let p = InkPattern(rawValue: s) {
      pattern = p
    } else {
      pattern = .solid
    }
    opacity = num("op", 1)
    spacing = num("sp", 1)
  }

  /// Dart の toJson と同じ形(小数第3位で丸め、solid のときは pat を書かない)。
  var json: JSONValue {
    func r3(_ v: Double) -> JSONValue { .double((v * 1000).rounded() / 1000) }
    var o: [String: JSONValue] = [
      "sen": r3(sensitivity), "gain": r3(pressureGain), "shp": r3(sharpness),
      "op": r3(opacity), "sp": r3(spacing),
    ]
    if pattern != .solid { o["pat"] = .string(pattern.rawValue) }
    return .object(o)
  }

  func outline(width: Double) -> InkOutlineStyle {
    InkOutlineStyle(
      width: width, sensitivity: sensitivity, pressureGain: pressureGain,
      sharpness: sharpness, pattern: pattern, spacing: spacing)
  }
}

extension Stroke {
  var inkStyle: InkStrokeStyle? { InkStrokeStyle(json: ink) }

  /// 中心線＋筆圧から輪郭を作って塗る線か(Dart の `usesInkOutline`)。
  var usesInkOutline: Bool {
    shape == nil && pressures?.count == points.count && inkStyle != nil
  }
}

/// 図形の線(Dart の StrokeShape)。points の最初と最後で外枠を決める。
enum StrokeShapeKind: String, Sendable {
  case line, rectangle, ellipse, arrow, triangle, axes, polygon, curve
}

enum StrokeShapeGeometry {
  /// 消しゴムの当たり判定に使う線分(document_controller.dart の `_shapeSegments`)。
  static func segments(for stroke: Stroke) -> [(CGPoint, CGPoint)]? {
    guard let raw = stroke.shape, let kind = StrokeShapeKind(rawValue: raw),
          let first = stroke.points.first, let last = stroke.points.last,
          stroke.points.count >= 2 else { return nil }
    let r = CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                   width: abs(last.x - first.x), height: abs(last.y - first.y))
    let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY)
    let bl = CGPoint(x: r.minX, y: r.maxY), br = CGPoint(x: r.maxX, y: r.maxY)
    let pts = stroke.points
    switch kind {
    case .line, .arrow:
      return [(first, last)]
    case .rectangle:
      return [(tl, tr), (tr, br), (br, bl), (bl, tl)]
    case .triangle:
      return [(bl, br), (br, tl), (tl, bl)]
    case .axes:
      return [(CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)),
              (CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.midX, y: r.minY))]
    case .polygon:
      return (0..<pts.count).map { (pts[$0], pts[($0 + 1) % pts.count]) }
    case .curve:
      return (1..<pts.count).map { (pts[$0 - 1], pts[$0]) }
    case .ellipse:
      var ring: [CGPoint] = []
      for i in 0...36 {
        let a = Double.pi * 2 * Double(i) / 36
        ring.append(CGPoint(x: r.midX + CGFloat(cos(a)) * r.width / 2,
                            y: r.midY + CGFloat(sin(a)) * r.height / 2))
      }
      return (1..<ring.count).map { (ring[$0 - 1], ring[$0]) }
    }
  }
}
