import CoreGraphics
import Foundation

// 図形の道具（直線・四角・円・矢印・座標軸）。今のアプリの EditorTool.shape と同じく、ドラッグの始点と終点の2点で決める。
// 図形は今のアプリと同じ形の Stroke（`shape` に図形の名前、`points` に2点）で作り、
// 画面に置くときは StrokeShapeGeometry.densePolyline で普通の線に直して PencilKit に渡す（「描いて止める」と同じ）。
// 置いた直後の図形は、つまみで大きさ・向きを変え、真ん中の上のつまみで動かせる（ShapeEditGeometry）。

/// 図形の道具の種類（保存の `shape` の値は StrokeShapeKind と同じ）。
enum ShapeToolKind: String, CaseIterable, Sendable {
    case line, rectangle, ellipse, arrow, axes

    var shapeKind: StrokeShapeKind {
        switch self {
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .arrow: .arrow
        case .axes: .axes
        }
    }

    var label: String {
        switch self {
        case .line: "直線"
        case .rectangle: "四角"
        case .ellipse: "円"
        case .arrow: "矢印"
        case .axes: "座標軸"
        }
    }

    var symbolName: String {
        switch self {
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .axes: "chart.xyaxis.line"
        }
    }

    /// 端の2点で決まる線（直線・矢印）か。そうでなければ外接矩形で決まる図形。
    var isSegment: Bool { self == .line || self == .arrow }

    /// 前に選んだ図形（この端末だけで覚える）。
    static let defaultsKey = "notes.editor.shapeTool"

    static func load(from defaults: UserDefaults = .standard) -> ShapeToolKind {
        defaults.string(forKey: defaultsKey).flatMap(ShapeToolKind.init(rawValue:)) ?? .line
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// 図形の道具で作る線（画像座標）。
enum ShapeToolGeometry {
    /// 図形と言えない（短すぎる）ドラッグの長さ（画像座標。ページの幅に対する割合）。
    static let minimumSizeRatio = 0.01

    /// ドラッグの始点と終点から、今のアプリの形の図形の線を作る。短すぎるときは nil。
    static func stroke(kind: ShapeToolKind, from start: CGPoint, to end: CGPoint, color: Int, width: Double,
                       isMarker: Bool, inkKind: String?, pageWidth: Double, id: String = "") -> Stroke? {
        let size = max(abs(end.x - start.x), abs(end.y - start.y))
        guard Double(size) >= pageWidth * minimumSizeRatio else { return nil }
        return Stroke(id: id, color: color, width: width, isMarker: isMarker, points: [start, end],
                      pressures: nil, shape: kind.shapeKind.rawValue, kind: inkKind)
    }

    /// 点をページの中に収める。
    static func clamped(_ p: CGPoint, pageSize: CGSize) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), pageSize.width), y: min(max(p.y, 0), pageSize.height))
    }
}

/// 置いた図形の、つまみの位置と動かし方（画像座標）。
struct ShapeEditGeometry: Equatable, Sendable {
    var kind: ShapeToolKind
    var start: CGPoint
    var end: CGPoint

    /// つかんだもの。
    enum Grab: Equatable, Sendable {
        /// 大きさのつまみ（handles の番号）。
        case handle(Int)
        /// 動かすつまみ・図形の上。
        case move
    }

    /// 図形の外接矩形。
    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    /// 大きさ・向きのつまみ。直線・矢印は両端、ほかは四隅（左上・右上・右下・左下）。
    var handles: [CGPoint] {
        if kind.isSegment { return [start, end] }
        let r = rect
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    /// 動かすつまみ（外接矩形の上の真ん中から、画面で `offset` だけ上。中に書いた文字の邪魔をしない）。
    func moveHandle(offset: CGFloat) -> CGPoint {
        let r = rect
        return CGPoint(x: r.midX, y: r.minY - offset)
    }

    /// 点（画像座標）の近くのつまみ。`radius`・`moveOffset` も画像座標。
    func grab(at p: CGPoint, radius: CGFloat, moveOffset: CGFloat) -> Grab? {
        func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) <= radius }
        if let index = handles.firstIndex(where: near) { return .handle(index) }
        if near(moveHandle(offset: moveOffset)) { return .move }
        return nil
    }

    /// つかんだものを、ドラッグの量（画像座標）だけ動かした後の形。
    func dragged(_ grab: Grab, by delta: CGPoint, pageSize: CGSize) -> ShapeEditGeometry {
        var out = self
        switch grab {
        case .move:
            // ページの外へ出ないよう、動かす量を抑える。
            let r = rect
            let dx = min(max(delta.x, -r.minX), pageSize.width - r.maxX)
            let dy = min(max(delta.y, -r.minY), pageSize.height - r.maxY)
            out.start = CGPoint(x: start.x + dx, y: start.y + dy)
            out.end = CGPoint(x: end.x + dx, y: end.y + dy)
        case .handle(let index):
            let corners = handles
            guard corners.indices.contains(index) else { return self }
            let moved = ShapeToolGeometry.clamped(
                CGPoint(x: corners[index].x + delta.x, y: corners[index].y + delta.y), pageSize: pageSize)
            if kind.isSegment {
                if index == 0 { out.start = moved } else { out.end = moved }
            } else {
                // 反対の角を止めて、つかんだ角を動かす。
                out.start = corners[(index + 2) % 4]
                out.end = moved
            }
        }
        return out
    }

    /// この形の図形の線（今のアプリの形）。色・太さは `like` から。
    func stroke(like base: Stroke) -> Stroke {
        var stroke = base
        stroke.points = [start, end]
        stroke.shape = kind.shapeKind.rawValue
        stroke.pressures = nil
        return stroke
    }
}
