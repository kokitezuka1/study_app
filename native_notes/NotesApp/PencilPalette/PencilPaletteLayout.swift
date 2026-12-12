import CoreGraphics
import Foundation

// パレットの中身（エディタから受け取る値）と、置き場所の計算（純粋な計算。テストする）。

/// パレットに出すペン1本。
struct PencilPenItem: Equatable, Sendable {
    /// ペンケースの id。
    var id: String
    /// 名前（読み上げ用。例「ボールペン」）。
    var name: String
    /// インクの色（ARGB）。
    var color: Int
    /// ペンの種類の記号（SF Symbols）。
    var symbolName: String
}

/// 今のペンの太さ・濃さ（「インクの属性」の列）。太さは PenSettings と同じ単位（0.2〜20）。
struct PencilInkAttributes: Equatable, Sendable {
    var size: Double
    /// 0.1〜1。
    var opacity: Double
    /// 濃さを変えられるか（蛍光ペンは変えない）。
    var hasOpacity: Bool
    /// よく使う太さ（押すとその太さ）。
    var presetSizes: [Double]
    /// インクの色（ARGB。太さの見本の色）。
    var color: Int
}

enum PencilPalettePlacement {
    /// ペン先からパレットの端までのあき（ペン先と、ペンを持つ手にかからないように）。
    static let gap: CGFloat = 44
    /// 画面の端からのあき。
    static let margin: CGFloat = 12

    /// パレットの枠を決める。
    /// - anchor: ペン先（ホバーの位置）。
    /// - barrel: ペン先からペンのお尻へ向かう向き（UIPencilHoverPose.azimuthUnitVector。手がある側）。分からなければ nil。
    /// - bounds: 出してよい範囲（バーなどを除いた見えている所）。
    /// まずペン先の上に出す（ペンのお尻が上を向いている時は下）。入らなければ反対側、それも入らなければ範囲に収める。
    /// 横は、手と反対の側へ少しずらす（右手なら左へ）。どの場合も範囲からはみ出さない。
    nonisolated static func frame(size: CGSize, anchor: CGPoint, barrel: CGVector?, bounds: CGRect,
                                  gap: CGFloat = PencilPalettePlacement.gap,
                                  margin: CGFloat = PencilPalettePlacement.margin) -> CGRect {
        let area = bounds.insetBy(dx: margin, dy: margin)
        let width = min(size.width, max(area.width, 0))
        let height = min(size.height, max(area.height, 0))

        // 縦: 上か下か。
        let above = anchor.y - gap - height
        let below = anchor.y + gap
        let fitsAbove = above >= area.minY
        let fitsBelow = below + height <= area.maxY
        let prefersBelow = (barrel?.dy ?? 0) < -0.5
        var y: CGFloat
        if prefersBelow {
            y = fitsBelow ? below : (fitsAbove ? above : below)
        } else {
            y = fitsAbove ? above : (fitsBelow ? below : above)
        }
        y = clamp(y, area.minY, area.maxY - height)

        // 横: 手と反対の側へ、幅の4分の1までずらす。
        var centerX = anchor.x
        if let barrel {
            let length = (barrel.dx * barrel.dx + barrel.dy * barrel.dy).squareRoot()
            if length > 0.001 {
                centerX -= (barrel.dx / length) * width * 0.25
            }
        }
        let x = clamp(centerX - width / 2, area.minX, area.maxX - width)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 1列に並べた時の幅が入るか。入らなければ2列（上に道具、下にペン）にする。
    nonisolated static func needsTwoRows(singleRowWidth: CGFloat, bounds: CGRect,
                                         margin: CGFloat = PencilPalettePlacement.margin) -> Bool {
        singleRowWidth > bounds.width - margin * 2
    }

    /// ホバーの位置が無い時の場所: 最後にペンシルが触れた所（見えている範囲の中なら）、無ければ見えている範囲の真ん中。
    nonisolated static func fallbackAnchor(lastPencilTouch: CGPoint?, bounds: CGRect) -> CGPoint {
        if let point = lastPencilTouch, bounds.contains(point) { return point }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private nonisolated static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        guard high >= low else { return low }
        return min(max(value, low), high)
    }
}
