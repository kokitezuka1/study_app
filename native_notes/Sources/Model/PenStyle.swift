import Foundation

/// ペンの種類(今のアプリの `PenKind`、lib/ink/pen_style.dart)。
enum PenKind: String, Codable, Sendable, CaseIterable {
  /// 筆圧で太さが変わらない、均一な線。
  case ball
  /// 筆圧で太さが変わり、書き始め・終わりが細くなる。
  case fountain
  /// 筆圧による太さ変化が大きい。
  case brush
  /// 少し薄い、鉛筆の質感。
  case pencil
  /// 半透明の蛍光ペン。
  case highlighter

  var title: String {
    switch self {
    case .ball: return "ボールペン"
    case .fountain: return "万年筆"
    case .brush: return "筆ペン"
    case .pencil: return "鉛筆"
    case .highlighter: return "蛍光ペン"
    }
  }

  /// 線に保存する種類の文字列(Dart の `strokeKindFor`)。
  var strokeKind: String? {
    switch self {
    case .ball, .highlighter: return nil
    case .fountain: return "fountain"
    case .pencil: return "pencil"
    case .brush: return "brush"
    }
  }

  /// ふつうの太さ(ページ幅に対する割合、Dart の `strokeWidth`)。
  var baseWidthRatio: Double {
    switch self {
    case .highlighter: return 0.016
    // 鉛筆は傾けたとき太くなる余地を持たせるため、やや太め。
    case .pencil: return 0.0050
    default: return 0.0035
    }
  }
}

/// ペン1本の書き味の設定。値はすべて 0...1(Dart の `PenStyle`)。
struct PenStyle: Codable, Equatable, Sendable {
  var kind: PenKind
  /// 筆圧感度。0 なら太さ一定。
  var sensitivity: Double
  /// ペン先の鋭さ。書き始め・書き終わりの細くなり方。
  var sharpness: Double
  /// 手ぶれ補正の強さ。大きいほど線が滑らか。
  var stabilization: Double
  /// 不透明度。
  var opacity: Double

  static func defaults(_ kind: PenKind) -> PenStyle {
    switch kind {
    case .ball: return PenStyle(kind: .ball, sensitivity: 0, sharpness: 0, stabilization: 0.1, opacity: 1)
    case .fountain: return PenStyle(kind: .fountain, sensitivity: 0.6, sharpness: 0.5, stabilization: 0.2, opacity: 1)
    case .brush: return PenStyle(kind: .brush, sensitivity: 0.9, sharpness: 0.4, stabilization: 0.15, opacity: 1)
    case .pencil: return PenStyle(kind: .pencil, sensitivity: 0.5, sharpness: 0.2, stabilization: 0.1, opacity: 0.72)
    case .highlighter: return PenStyle(kind: .highlighter, sensitivity: 0, sharpness: 0, stabilization: 0.3, opacity: 0.4)
    }
  }

  /// 筆ペンは太さの変化幅を大きくする。
  var pressureGain: Double { kind == .brush ? 1.5 : 1.0 }

  var isHighlighter: Bool { kind == .highlighter }

  /// 線に保存する設定。`spacing` は中心線の点の間隔(ページ座標)。
  func strokeStyle(spacing: Double) -> InkStrokeStyle {
    InkStrokeStyle(
      sensitivity: sensitivity, pressureGain: pressureGain, sharpness: sharpness,
      pattern: .solid, opacity: opacity, spacing: spacing)
  }

  /// 手ぶれ補正の強さ(ページ座標)。今のアプリと同じく、画面上の長さで決める。
  /// `screenScale` はページ座標 1 あたりの画面 pt。
  func stabilizerSigma(screenScale: Double) -> Double {
    stabilization * 12 / max(screenScale, 1e-6)
  }

  /// 中心線の点の間隔(ページ座標)。画面上 0.75pt ごと。
  static func spacing(screenScale: Double) -> Double {
    0.75 / max(screenScale, 1e-6)
  }
}

/// 今書いているペンの設定(ページの画面へ渡す)。
struct LivePen: Sendable {
  var color: Int
  /// ページ座標での基準の太さ。
  var width: Double
  var style: PenStyle

  var isMarker: Bool { style.isHighlighter }
}
