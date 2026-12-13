import CoreGraphics
import Foundation

// 定規の決まり（画面を出さずに確かめる部分）。画面に置く定規と指の操作は RulerOverlay.swift。
// 今のアプリの定規（角度定規・三角定規・定規の単位）に当たる:
// - 定規（目盛りつき）・三角定規（45°・30°/60°）・分度器を、ページの上に置く。指1本で動かし、2本指で回す（15°ごとに吸い付く）。
// - ペンで定規の辺に沿って描くと、描き終えた線を辺にぴったり沿わせる（分度器の丸い辺なら円の弧に）。
// - 目盛りの単位は cm・mm・インチ（設定の「定規の単位」）。ページの幅（短い辺）を A4 の 210mm とみなして測る（今のアプリと同じ）。
// - 「Apple の定規」を選ぶと、前と同じ PencilKit の定規を使う。

/// 定規の種類。
enum RulerKind: String, CaseIterable, Sendable {
    case straight
    case setSquare45
    case setSquare60
    case protractor
    case apple

    var label: String {
        switch self {
        case .straight: "定規"
        case .setSquare45: "三角定規（45°）"
        case .setSquare60: "三角定規（30°・60°）"
        case .protractor: "分度器"
        case .apple: "Apple の定規"
        }
    }

    var symbolName: String {
        switch self {
        case .straight: "ruler"
        case .setSquare45, .setSquare60: "triangle"
        case .protractor: "angle"
        case .apple: "applepencil"
        }
    }
}

/// 目盛りの単位（今のアプリの rulerUnit は metric / inch の2つ。こちらは cm と mm を分ける）。
enum RulerUnit: String, CaseIterable, Sendable {
    case cm
    case mm
    case inch

    var label: String {
        switch self {
        case .cm: "センチメートル（cm）"
        case .mm: "ミリメートル（mm）"
        case .inch: "インチ（in）"
        }
    }

    var shortLabel: String {
        switch self {
        case .cm: "cm"
        case .mm: "mm"
        case .inch: "インチ"
        }
    }

    static let millimetersPerInch: Double = 25.4

    /// 長さの文字（今のアプリの _rulerLabel と同じ形。cm は小数1桁、mm は整数、インチは小数2桁）。
    func format(millimeters mm: Double) -> String {
        switch self {
        case .cm: String(format: "%.1f cm", mm / 10)
        case .mm: String(format: "%.0f mm", mm)
        case .inch: String(format: "%.2f in", mm / Self.millimetersPerInch)
        }
    }

    /// 0 から `length`（pt）までの目盛り。`pointsPerMillimeter` は画面の 1mm の長さ（pt）。
    /// 目盛りが詰まりすぎる時は、細かい目盛りを間引く。
    func ticks(length: CGFloat, pointsPerMillimeter ppm: CGFloat) -> [RulerTick] {
        guard length > 0, ppm > 0 else { return [] }
        var result: [RulerTick] = []
        switch self {
        case .cm, .mm:
            // 1mm ごと（詰まる時は 5mm ごと）。10mm ごとに数字（詰まる時は 50mm ごと）。
            let step = ppm >= 2.5 ? 1 : 5
            let labelEvery = ppm * 10 >= 24 ? 10 : 50
            var mm = 0
            while CGFloat(mm) * ppm <= length + 0.001, result.count < 4000 {
                let level = mm % 10 == 0 ? 2 : (mm % 5 == 0 ? 1 : 0)
                var label: String?
                if mm % labelEvery == 0 {
                    label = self == .cm ? "\(mm / 10)" : "\(mm)"
                }
                result.append(RulerTick(offset: CGFloat(mm) * ppm, level: level, label: label))
                mm += step
            }
        case .inch:
            // 1/16 インチごと（詰まる時は 1/8・1/4）。1インチごとに数字。
            let inch = CGFloat(Self.millimetersPerInch) * ppm
            var divisions = 16
            while divisions > 4, inch / CGFloat(divisions) < 3 { divisions /= 2 }
            var i = 0
            while CGFloat(i) * inch / CGFloat(divisions) <= length + 0.001, result.count < 4000 {
                let level = i % divisions == 0 ? 2 : (i % (divisions / 2) == 0 ? 1 : 0)
                let label: String? = i % divisions == 0 ? "\(i / divisions)" : nil
                result.append(RulerTick(offset: CGFloat(i) * inch / CGFloat(divisions), level: level, label: label))
                i += 1
            }
        }
        return result
    }
}

/// 目盛り1本（辺の始まりからの長さ・太さの段・数字）。段は 0 が短い、2 が長い（数字つき）。
struct RulerTick: Equatable, Sendable {
    var offset: CGFloat
    var level: Int
    var label: String?
}

/// 定規の設定（この端末だけで覚える）。
enum RulerSettings {
    static let kindKey = "notes.ruler.kind"
    static let unitKey = "notes.ruler.unit"
    static let didChange = Notification.Name("RulerSettingsDidChange")

    static func kind(_ defaults: UserDefaults = .standard) -> RulerKind {
        defaults.string(forKey: kindKey).flatMap(RulerKind.init(rawValue:)) ?? .straight
    }

    static func setKind(_ kind: RulerKind, _ defaults: UserDefaults = .standard) {
        defaults.set(kind.rawValue, forKey: kindKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func unit(_ defaults: UserDefaults = .standard) -> RulerUnit {
        defaults.string(forKey: unitKey).flatMap(RulerUnit.init(rawValue:)) ?? .cm
    }

    static func setUnit(_ unit: RulerUnit, _ defaults: UserDefaults = .standard) {
        defaults.set(unit.rawValue, forKey: unitKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// 画面の長さと mm の換算。
enum RulerScale {
    /// ページの短い辺を A4 の幅（210mm）とみなす（今のアプリと同じ）。
    static let pageShortSideMillimeters: CGFloat = 210

    /// 画面に見えているページの大きさ（pt）から、画面の 1mm の長さ（pt）。
    static func pointsPerMillimeter(pageSizeOnScreen size: CGSize) -> CGFloat {
        let side = min(abs(size.width), abs(size.height))
        guard side > 0 else { return 0 }
        return side / pageShortSideMillimeters
    }
}

/// 角度を、決まった刻みの近くでは刻みにそろえる（定規と図形の回転で使う）。
enum AngleSnap {
    /// 刻み（15°）。
    static let step: CGFloat = .pi / 12
    /// これより近ければそろえる（2°）。
    static let tolerance: CGFloat = .pi / 90

    static func snapped(_ angle: CGFloat, step: CGFloat = AngleSnap.step, tolerance: CGFloat = AngleSnap.tolerance) -> CGFloat {
        guard step > 0 else { return angle }
        let nearest = (angle / step).rounded() * step
        return abs(angle - nearest) <= tolerance ? nearest : angle
    }

    /// 度に直して、0〜359 の整数（表示用）。`halfTurn` なら 0〜179（向きの無い定規）。
    static func degrees(_ angle: CGFloat, halfTurn: Bool = false) -> Int {
        let full: Double = halfTurn ? 180 : 360
        var degrees = Double(angle) * 180 / .pi
        degrees = degrees.truncatingRemainder(dividingBy: full)
        if degrees < 0 { degrees += full }
        let rounded = Int(degrees.rounded())
        return rounded >= Int(full) ? 0 : rounded
    }
}

/// 定規の辺（定規の中の座標。外接矩形の真ん中が原点、y は下向き）。
enum RulerEdge: Equatable, Sendable {
    /// まっすぐな辺。
    case segment(CGPoint, CGPoint)
    /// 円の弧（分度器）。角度はラジアン（x 軸から y 軸の向きへ。画面では時計回り）、start < end。
    case arc(center: CGPoint, radius: CGFloat, start: CGFloat, end: CGFloat)
}

/// 辺に沿わせた線（画面の座標）。
struct RulerSnap: Equatable, Sendable {
    /// 描いた向きのままの点の並び（まっすぐな辺なら2点、弧なら細かい点）。
    var points: [CGPoint]
    /// 沿わせた長さ（pt）。
    var length: CGFloat
    /// 弧に沿わせたか。
    var isArc: Bool
}

/// 置いた定規（種類・位置・向き・大きさ）。座標は定規を載せる画面（編集画面の view）の pt。
struct RulerPlacement: Equatable, Sendable {
    var kind: RulerKind
    /// 外接矩形の真ん中（回す時の中心）。
    var center: CGPoint
    /// 向き（ラジアン。画面で時計回りが正）。
    var angle: CGFloat
    /// 大きさ。定規は長さ、三角定規は長い直角の辺、分度器は半径。
    var size: CGFloat
    /// 定規の幅（まっすぐな定規だけ）。
    var thickness: CGFloat

    /// 目盛りの始まりを辺の端から離す長さ（pt）。
    static let tickMargin: CGFloat = 12

    /// 画面の大きさに合わせて、真ん中に置く。
    static func initial(kind: RulerKind, in bounds: CGRect) -> RulerPlacement {
        let long = max(bounds.width, bounds.height)
        let short = min(bounds.width, bounds.height)
        func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(max(v, lo), hi) }
        let size: CGFloat = switch kind {
        case .straight, .apple: clamp(long * 0.9, 480, 1600)
        case .setSquare45: clamp(short * 0.5, 240, 480)
        case .setSquare60: clamp(short * 0.6, 280, 560)
        case .protractor: clamp(short * 0.3, 140, 300)
        }
        return RulerPlacement(kind: kind, center: CGPoint(x: bounds.midX, y: bounds.midY), angle: 0, size: size, thickness: 76)
    }

    /// 30°・60° の三角定規の短い直角の辺。
    private var shortLeg: CGFloat { size * tan(CGFloat.pi / 6) }

    /// 定規の中の座標での外接矩形（真ん中が原点）。
    var localBounds: CGRect {
        switch kind {
        case .straight, .apple: CGRect(x: -size / 2, y: -thickness / 2, width: size, height: thickness)
        case .setSquare45: CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
        case .setSquare60: CGRect(x: -size / 2, y: -shortLeg / 2, width: size, height: shortLeg)
        case .protractor: CGRect(x: -size, y: -size / 2, width: size * 2, height: size)
        }
    }

    /// 三角定規の角（直角・横の辺の先・縦の辺の先）。
    var triangleCorners: (right: CGPoint, horizontal: CGPoint, vertical: CGPoint)? {
        let b = localBounds
        switch kind {
        case .setSquare45, .setSquare60:
            return (CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.minY))
        default:
            return nil
        }
    }

    /// 分度器の円の中心（直径の真ん中）。
    var protractorCenter: CGPoint { CGPoint(x: 0, y: size / 2) }

    /// 定規の形（中の座標の多角形。分度器は弧を細かく折れ線にする）。
    var localOutline: [CGPoint] {
        let b = localBounds
        switch kind {
        case .straight, .apple:
            return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY),
                    CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)]
        case .setSquare45, .setSquare60:
            guard let t = triangleCorners else { return [] }
            return [t.right, t.horizontal, t.vertical]
        case .protractor:
            let c = protractorCenter
            return (0...64).map { i in
                let a = CGFloat.pi + CGFloat.pi * CGFloat(i) / 64
                return CGPoint(x: c.x + size * cos(a), y: c.y + size * sin(a))
            }
        }
    }

    /// 線を沿わせる辺（中の座標）。
    var localEdges: [RulerEdge] {
        let b = localBounds
        switch kind {
        case .straight, .apple:
            return [.segment(CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY)),
                    .segment(CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY))]
        case .setSquare45, .setSquare60:
            guard let t = triangleCorners else { return [] }
            return [.segment(t.right, t.horizontal), .segment(t.right, t.vertical), .segment(t.horizontal, t.vertical)]
        case .protractor:
            let c = protractorCenter
            return [.segment(CGPoint(x: c.x - size, y: c.y), CGPoint(x: c.x + size, y: c.y)),
                    .arc(center: c, radius: size, start: .pi, end: 2 * .pi)]
        }
    }

    // MARK: 座標

    /// 中の座標 → 画面の座標。
    func toWorld(_ p: CGPoint) -> CGPoint {
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: center.x + p.x * c - p.y * s, y: center.y + p.x * s + p.y * c)
    }

    /// 画面の座標 → 中の座標。
    func toLocal(_ p: CGPoint) -> CGPoint {
        let c = cos(angle), s = sin(angle)
        let dx = p.x - center.x, dy = p.y - center.y
        return CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
    }

    /// 画面の点が定規の上か。
    func contains(_ world: CGPoint) -> Bool {
        Self.polygon(localOutline, contains: toLocal(world))
    }

    static func polygon(_ polygon: [CGPoint], contains p: CGPoint) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    // MARK: 線を沿わせる

    /// 描いた線（画面の座標）が定規の辺に沿っていれば、辺にぴったり沿わせた線を返す。
    /// - tolerance: 辺からどれだけ離れていても沿っているとみなすか（pt）。
    /// - offset: 線を辺から外へ離す長さ（線の太さの半分。線が定規に重ならないように）。
    /// - minimumLength: これより短い線は沿わせない（点・小さな文字）。
    /// 8割以上の点が辺の近くにあり、辺の外側（か辺の上）を描いていれば沿わせる。辺が2つ以上当たる時は、近いほう。
    func snap(_ worldPoints: [CGPoint], tolerance: CGFloat, offset: CGFloat = 0, minimumLength: CGFloat = 12) -> RulerSnap? {
        guard worldPoints.count >= 2 else { return nil }
        let local = worldPoints.map(toLocal)
        let outline = localOutline
        guard !outline.isEmpty else { return nil }
        let centroid = CGPoint(x: outline.map(\.x).reduce(0, +) / CGFloat(outline.count),
                               y: outline.map(\.y).reduce(0, +) / CGFloat(outline.count))
        let count = CGFloat(local.count)
        var best: (score: CGFloat, snap: RulerSnap)?

        for edge in localEdges {
            switch edge {
            case .segment(let a, let b):
                let length = hypot(b.x - a.x, b.y - a.y)
                guard length > 0 else { continue }
                let u = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
                var n = CGPoint(x: -u.y, y: u.x)
                // 外向きにする（定規の真ん中と反対の向き）。
                if n.x * (centroid.x - a.x) + n.y * (centroid.y - a.y) > 0 { n = CGPoint(x: -n.x, y: -n.y) }
                var near: CGFloat = 0, error: CGFloat = 0
                var sMin = CGFloat.infinity, sMax = -CGFloat.infinity
                for p in local {
                    let s = (p.x - a.x) * u.x + (p.y - a.y) * u.y
                    let d = (p.x - a.x) * n.x + (p.y - a.y) * n.y
                    if abs(d - offset) <= tolerance, s >= -tolerance, s <= length + tolerance { near += 1 }
                    error += abs(d - offset)
                    sMin = min(sMin, s)
                    sMax = max(sMax, s)
                }
                guard near >= count * 0.8, sMax - sMin >= minimumLength else { continue }
                let score = error / count
                guard best == nil || score < best!.score else { continue }
                let sFirst = (local[0].x - a.x) * u.x + (local[0].y - a.y) * u.y
                let sLast = (local[local.count - 1].x - a.x) * u.x + (local[local.count - 1].y - a.y) * u.y
                let (s0, s1) = sFirst <= sLast ? (sMin, sMax) : (sMax, sMin)
                let p0 = CGPoint(x: a.x + u.x * s0 + n.x * offset, y: a.y + u.y * s0 + n.y * offset)
                let p1 = CGPoint(x: a.x + u.x * s1 + n.x * offset, y: a.y + u.y * s1 + n.y * offset)
                best = (score, RulerSnap(points: [toWorld(p0), toWorld(p1)], length: sMax - sMin, isArc: false))

            case .arc(let c, let r, let start, let end):
                guard r > 0 else { continue }
                let angularTolerance = tolerance / r
                var near: CGFloat = 0, error: CGFloat = 0
                var tMin = CGFloat.infinity, tMax = -CGFloat.infinity
                var thetas: [CGFloat] = []
                thetas.reserveCapacity(local.count)
                for p in local {
                    let dx = p.x - c.x, dy = p.y - c.y
                    let d = hypot(dx, dy) - r
                    var t = atan2(dy, dx)
                    while t < start - .pi / 2 { t += 2 * .pi }
                    while t > end + .pi / 2 { t -= 2 * .pi }
                    thetas.append(t)
                    if abs(d - offset) <= tolerance, t >= start - angularTolerance, t <= end + angularTolerance { near += 1 }
                    error += abs(d - offset)
                    tMin = min(tMin, t)
                    tMax = max(tMax, t)
                }
                let radius = r + offset
                guard near >= count * 0.8, (tMax - tMin) * radius >= minimumLength else { continue }
                let score = error / count
                guard best == nil || score < best!.score else { continue }
                let forward = thetas[0] <= thetas[thetas.count - 1]
                let steps = max(2, Int(((tMax - tMin) / (.pi / 90)).rounded(.up)))
                let points = (0...steps).map { i -> CGPoint in
                    let f = CGFloat(i) / CGFloat(steps)
                    let t = forward ? tMin + (tMax - tMin) * f : tMax - (tMax - tMin) * f
                    return toWorld(CGPoint(x: c.x + radius * cos(t), y: c.y + radius * sin(t)))
                }
                best = (score, RulerSnap(points: points, length: (tMax - tMin) * radius, isArc: true))
            }
        }
        return best?.snap
    }
}
