import Foundation

enum ToolKind: String, Codable, Sendable, CaseIterable {
  case pen1, pen2, eraser

  var isPen: Bool { self != .eraser }
}

/// ペン1本ぶんの設定(色と太さを覚える)。
struct PenSettings: Codable, Equatable, Sendable {
  /// ARGB の整数。
  var color: Int
  /// ふつうの太さに対する倍率。
  var widthFactor: Double

  /// ページ座標での線の太さ。今のアプリのペン(ページ幅 × 0.0035)に合わせる。
  func strokeWidth(pageWidth: Double) -> Double {
    pageWidth * 0.0035 * widthFactor
  }
}

/// 今どの道具を持っているか。Pencil のダブルタップ／スクイーズでの切り替えもここで決める。
struct ToolSelection: Codable, Equatable, Sendable {
  var current: ToolKind = .pen1
  /// 一つ前に持っていた道具(「前の道具に戻る」設定のとき使う)。
  var previous: ToolKind = .eraser
  /// 最後に持っていたペン(消しゴムからペンに戻すとき使う)。
  var lastPen: ToolKind = .pen1
  var pen1 = PenSettings(color: 0xFF20_2124, widthFactor: 1.0)
  var pen2 = PenSettings(color: 0xFF1E_63D6, widthFactor: 1.0)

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
    case .eraser: return nil
    }
  }

  mutating func update(_ tool: ToolKind, _ change: (inout PenSettings) -> Void) {
    switch tool {
    case .pen1: change(&pen1)
    case .pen2: change(&pen2)
    case .eraser: break
    }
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
  static let widths: [(name: String, factor: Double)] = [
    ("細い", 0.6), ("ふつう", 1.0), ("太い", 1.6), ("とても太い", 2.4),
  ]
}
