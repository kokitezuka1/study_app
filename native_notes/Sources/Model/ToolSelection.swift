import Foundation

enum ToolKind: String, Codable, Sendable, CaseIterable {
  case pen1, pen2, marker, eraser

  var isPen: Bool { self != .eraser }
}

/// ペン1本ぶんの設定(色・太さ・書き味を覚える)。
struct PenSettings: Codable, Equatable, Sendable {
  /// ARGB の整数。
  var color: Int
  /// ふつうの太さに対する倍率。
  var widthFactor: Double
  var style: PenStyle

  /// ページ座標での線の太さ。今のアプリと同じく、ペンの種類ごとの「ページ幅 × 割合」に倍率をかける。
  func strokeWidth(pageWidth: Double) -> Double {
    pageWidth * style.kind.baseWidthRatio * widthFactor
  }

  func livePen(pageWidth: Double) -> LivePen {
    LivePen(color: color, width: strokeWidth(pageWidth: pageWidth), style: style)
  }
}

/// 今どの道具を持っているか。Pencil のダブルタップ／スクイーズでの切り替えもここで決める。
struct ToolSelection: Codable, Equatable, Sendable {
  var current: ToolKind = .pen1
  /// 一つ前に持っていた道具(「前の道具に戻る」設定のとき使う)。
  var previous: ToolKind = .eraser
  /// 最後に持っていたペン(消しゴムからペンに戻すとき使う)。
  var lastPen: ToolKind = .pen1
  var pen1 = PenSettings(color: 0xFF20_2124, widthFactor: 1.0, style: .defaults(.ball))
  var pen2 = PenSettings(color: 0xFF1E_63D6, widthFactor: 1.0, style: .defaults(.fountain))
  var marker = PenSettings(color: 0xFFFF_EB3B, widthFactor: 1.0, style: .defaults(.highlighter))

  /// 消しゴムの半径(ページ座標)。今のアプリと同じ「ページ幅 × 0.014」。
  static func eraserRadius(pageWidth: Double) -> Double { pageWidth * 0.014 }

  mutating func select(_ tool: ToolKind) {
    guard tool != current else { return }
    previous = current
    current = tool
    if tool.isPen { lastPen = tool }
  }

  /// 今のペン ⇔ 消しゴム。
  mutating func toggleEraser() {
    select(current == .eraser ? lastPen : .eraser)
  }

  /// 一つ前の道具へ。
  mutating func switchToPrevious() {
    select(previous)
  }

  func settings(for tool: ToolKind) -> PenSettings? {
    switch tool {
    case .pen1: return pen1
    case .pen2: return pen2
    case .marker: return marker
    case .eraser: return nil
    }
  }

  mutating func update(_ tool: ToolKind, _ change: (inout PenSettings) -> Void) {
    switch tool {
    case .pen1: change(&pen1)
    case .pen2: change(&pen2)
    case .marker: change(&marker)
    case .eraser: break
    }
  }

  /// ペンの種類を変える。書き味は、その種類の初めの設定に戻す。
  mutating func setKind(_ kind: PenKind, for tool: ToolKind) {
    update(tool) { $0.style = .defaults(kind) }
  }
}

/// ペンの色の候補(ARGB)。
enum PenPalette {
  static let colors: [(name: String, argb: Int)] = [
    ("黒", 0xFF20_2124),
    ("青", 0xFF1E_63D6),
    ("赤", 0xFFD9_3025),
    ("緑", 0xFF1E_8E3E),
    ("オレンジ", 0xFFE3_7400),
  ]
  /// 蛍光ペンの色(今のアプリの markerColors)。描くときに半透明になる。
  static let markerColors: [(name: String, argb: Int)] = [
    ("黄色", 0xFFFF_EB3B),
    ("ピンク", 0xFFFF_80AB),
    ("水色", 0xFF80_D8FF),
    ("黄緑", 0xFFB2_FF59),
  ]
  static let widths: [(name: String, factor: Double)] = [
    ("細い", 0.6), ("ふつう", 1.0), ("太い", 1.6), ("とても太い", 2.4),
  ]
  /// 蛍光ペン以外で選べる種類。
  static let penKinds: [PenKind] = [.ball, .fountain, .brush, .pencil]
  /// 手ぶれ補正の段階。
  static let stabilizations: [(name: String, value: Double)] = [
    ("弱い", 0.1), ("ふつう", 0.3), ("強い", 0.6),
  ]
}
