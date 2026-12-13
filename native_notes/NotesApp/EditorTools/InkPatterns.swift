import CoreGraphics
import Foundation
import PencilKit

// 線の種類（実線・破線・点線。今のアプリの ink_geometry.dart の InkPattern と同じ長さ）。
//
// PencilKit の線には破線・点線が無いので、描き終えた線を長さに沿って短い線（破線は短い線、点線は点）に分け、
// 普通の線として置き換える。保存・同期・書き出しは普通の線のまま動く（今のアプリでも見た目だけが変わる）。
// 線の種類はペンごと（ペンの id）にこの端末に覚える（ペンケースの保存の形は変えない）。

/// 線の種類（保存の名前は今のアプリの pattern と同じ）。
enum InkPattern: String, CaseIterable, Sendable {
    case solid, dashed, dotted

    var label: String {
        switch self {
        case .solid: "実線"
        case .dashed: "破線"
        case .dotted: "点線"
        }
    }
}

/// ペンごとの線の種類（この端末だけ）。
enum InkPatternStore {
    static let key = "notes.pen.patterns"
    static let didChange = Notification.Name("InkPatternStore.didChange")

    static func pattern(forPen id: String, _ defaults: UserDefaults = .standard) -> InkPattern {
        let saved = defaults.dictionary(forKey: key) as? [String: String]
        return saved?[id].flatMap(InkPattern.init(rawValue:)) ?? .solid
    }

    static func set(_ pattern: InkPattern, forPen id: String, _ defaults: UserDefaults = .standard) {
        var saved = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        saved[id] = pattern == .solid ? nil : pattern.rawValue
        defaults.set(saved, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// 線を分ける長さの計算（決まりだけ。テストで確かめる）。
enum InkPatternGeometry {
    /// 破線の1本の長さ（太さの3倍。今のアプリと同じ）。
    static func dashLength(width: CGFloat) -> CGFloat { max(3 * width, 2) }
    /// 破線のすき間（太さの2.2倍）。
    static func gapLength(width: CGFloat) -> CGFloat { max(2.2 * width, 2) }
    /// 点線の点の間隔（太さの2.2倍。点の大きさは線の太さ）。
    static func dotPeriod(width: CGFloat) -> CGFloat { max(2.2 * width, 2) }

    /// 線の長さに沿って描く区間（線の始まりからの長さ）。点線は長さ0の区間（点）。
    /// 実線、または分けるほどの長さが無い線は、全体の1区間だけ。
    static func intervals(totalLength: CGFloat, pattern: InkPattern, width: CGFloat) -> [ClosedRange<CGFloat>] {
        let total = max(totalLength, 0)
        switch pattern {
        case .solid:
            return [0...total]
        case .dashed:
            let on = dashLength(width: width)
            let period = on + gapLength(width: width)
            guard total > on else { return [0...total] }
            var result: [ClosedRange<CGFloat>] = []
            var start: CGFloat = 0
            while start <= total {
                let end = min(start + on, total)
                // 終わりの短すぎるかけらは足さない（点のように見えるため）。
                if result.isEmpty || end - start >= on * 0.25 {
                    result.append(start...end)
                }
                start += period
            }
            return result
        case .dotted:
            let period = dotPeriod(width: width)
            guard total > period else { return [0...total] }
            var result: [ClosedRange<CGFloat>] = []
            var center: CGFloat = 0
            while center <= total {
                result.append(center...center)
                center += period
            }
            return result
        }
    }

    /// 折れ線の各点までの長さ（最初の点は0）。
    static func arcLengths(_ points: [CGPoint]) -> [CGFloat] {
        var result: [CGFloat] = []
        result.reserveCapacity(points.count)
        var length: CGFloat = 0
        for (index, point) in points.enumerated() {
            if index > 0 {
                let previous = points[index - 1]
                length += hypot(point.x - previous.x, point.y - previous.y)
            }
            result.append(length)
        }
        return result
    }

    /// 区間ごとに、その中に入る点の番号の範囲（点が1つも入らない区間は、すぐ後の点1つ）。区間は前から順に並んでいること。
    static func sampleRanges(arcLengths: [CGFloat], intervals: [ClosedRange<CGFloat>]) -> [ClosedRange<Int>] {
        let eps: CGFloat = 1e-6
        var result: [ClosedRange<Int>] = []
        var i = 0
        for interval in intervals {
            while i < arcLengths.count, arcLengths[i] < interval.lowerBound - eps { i += 1 }
            guard i < arcLengths.count else { break }
            var j = i
            while j + 1 < arcLengths.count, arcLengths[j + 1] <= interval.upperBound + eps { j += 1 }
            result.append(i...j)
        }
        return result
    }
}

/// PencilKit の線を、線の種類に合わせて短い線に分ける。
enum InkPatternSplitter {
    /// 分けた線（実線・分けるほどの長さが無い線は、元の線1本のまま）。
    /// どのかけらも元の線と同じインク・transform・作った時刻（丸で囲んで選ぶで、同じ線のかけらと分かるように）。
    static func split(_ stroke: PKStroke, pattern: InkPattern) -> [PKStroke] {
        guard pattern != .solid else { return [stroke] }
        let path = stroke.path
        let widths = path.map(\.size.width).sorted()
        let width = max(widths.isEmpty ? 1 : widths[widths.count / 2], 0.5)
        // 細かく点を取り直してから、長さで分ける（点は描いた線の上に並ぶ）。
        let samples = Array(path.interpolatedPoints(by: .distance(max(width * 0.35, 0.25))))
        guard samples.count >= 2 else { return [stroke] }
        let arcs = InkPatternGeometry.arcLengths(samples.map(\.location))
        let total = arcs.last ?? 0
        let intervals = InkPatternGeometry.intervals(totalLength: total, pattern: pattern, width: width)
        // 全体の1区間だけ（短い線）なら、そのまま。
        guard intervals.count > 1 || intervals.first != 0...total else { return [stroke] }
        let ranges = InkPatternGeometry.sampleRanges(arcLengths: arcs, intervals: intervals)
        return ranges.map { range in
            var points = Array(samples[range])
            if points.count == 1, let p = points.first {
                // 点は、ほんの少しずらした2点の線にする（1点だけの線は描かれないことがある）。
                points.append(PKStrokePoint(
                    location: CGPoint(x: p.location.x + width * 0.05, y: p.location.y),
                    timeOffset: p.timeOffset + 0.001,
                    size: p.size, opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude
                ))
            }
            let piece = PKStrokePath(controlPoints: points, creationDate: path.creationDate)
            return PKStroke(ink: stroke.ink, path: piece, transform: stroke.transform, mask: nil)
        }
    }
}
