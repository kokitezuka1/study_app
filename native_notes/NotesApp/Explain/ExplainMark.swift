import CoreGraphics
import Foundation

// 解説の書き込み（ページの画像座標）。ノートのデータとは別に持ち、本人の手書き・保存には入らない。
// 「ノートに残す」を本人が押した時だけ、今ある形（手書きの線・テキストボックス）にして足す（ExplainKeep）。

/// ページに出す書き込み1つ。
struct ExplainMark: Equatable, Identifiable, Sendable {
    enum Shape: Equatable, Sendable {
        /// 点をつないだ線（丸・四角・下線・矢印も点の並びにしてある）。
        case path([CGPoint], width: Double)
        /// 蛍光の帯（横線と太さ）。
        case band([CGPoint], width: Double)
        /// 文字（枠の左上から。枠の幅で折り返す）。
        case text(String, rect: CGRect, fontSize: Double, handwritten: Bool)
    }

    var id: Int
    var pageID: String
    var shape: Shape
    var argb: Int
    /// 書けた割合（0〜1）。
    var progress: Double = 0
    /// 何番目の手順で書いたか（「もう一度」で戻す時に使う）。
    var step: Int

    /// 線の書き始め・文字の左。
    var start: CGPoint {
        switch shape {
        case .path(let points, _), .band(let points, _): points.first ?? .zero
        case .text(_, let rect, let fontSize, _): CGPoint(x: rect.minX, y: rect.minY + fontSize)
        }
    }

    /// 書けた割合の所のペン先。
    func tip(at progress: Double) -> CGPoint {
        switch shape {
        case .path(let points, _), .band(let points, _): return ExplainGeometry.point(along: points, at: progress)
        case .text(let text, let rect, let fontSize, _): return ExplainGeometry.textTip(text, rect: rect, fontSize: fontSize, at: progress)
        }
    }

    var bounds: CGRect {
        switch shape {
        case .path(let points, let width), .band(let points, let width):
            guard let first = points.first else { return .null }
            let box = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            return box.insetBy(dx: -width / 2, dy: -width / 2)
        case .text(_, let rect, _, _): return rect
        }
    }
}

enum ExplainGeometry {
    /// 手で囲んだような、少しずれて閉じる丸。
    static func ellipse(around rect: CGRect) -> [CGPoint] {
        let r = CGRect(x: rect.midX - rect.width * 0.62, y: rect.midY - rect.height * 0.72, width: rect.width * 1.24, height: rect.height * 1.44)
        let count = 48
        let start = -Double.pi * 0.6
        return (0...count + 3).map { i in
            let t = Double(i) / Double(count)
            let angle = start + t * 2 * .pi
            let grow = 1 + 0.03 * t
            let dx: Double = cos(angle) * Double(r.width) * 0.5 * grow
            let dy: Double = sin(angle) * Double(r.height) * 0.5 * grow
            return CGPoint(x: Double(r.midX) + dx, y: Double(r.midY) + dy)
        }
    }

    static func rectangle(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY)]
    }

    /// 矢印（線の先に、折り返して頭を書く）。
    static func arrow(_ points: [CGPoint], head: Double) -> [CGPoint] {
        guard points.count >= 2, let tip = points.last else { return points }
        // 頭の向きは、先から少し離れた点で決める（最後の点が近すぎても暴れない）。
        let back = points.reversed().first { hypot($0.x - tip.x, $0.y - tip.y) > head * 0.5 } ?? points[0]
        let angle = atan2(tip.y - back.y, tip.x - back.x)
        func wing(_ turn: Double) -> CGPoint {
            CGPoint(x: tip.x - cos(angle + turn) * head, y: tip.y - sin(angle + turn) * head)
        }
        return points + [wing(0.5), tip, wing(-0.5)]
    }

    static func length(_ points: [CGPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// 線の長さの割合 t（0〜1）の所の点。
    static func point(along points: [CGPoint], at t: Double) -> CGPoint {
        guard let first = points.first else { return .zero }
        var rest = length(points) * min(max(t, 0), 1)
        for (a, b) in zip(points, points.dropFirst()) {
            let d = hypot(b.x - a.x, b.y - a.y)
            if d > 0, rest <= d { return CGPoint(x: a.x + (b.x - a.x) * rest / d, y: a.y + (b.y - a.y) * rest / d) }
            rest -= d
        }
        return points.last ?? first
    }

    /// 文字1つの幅のめやす（文字の大きさに対する割合）。
    static func advance(_ character: Character) -> Double { character.isASCII ? 0.58 : 1 }

    /// 文字の枠（幅で折り返した高さまで）。maxWidth はページの右端までに収める。
    static func textRect(_ text: String, at origin: CGPoint, fontSize: Double, area: CGRect) -> CGRect {
        let natural = (text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.reduce(0) { $0 + advance($1) } }.max() ?? 1) * fontSize + fontSize * 0.5
        let width = min(natural, max(area.width * 0.45, fontSize * 4), area.width)
        let x = min(max(origin.x, area.minX), area.maxX - width)
        var lines = 0.0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let length = line.reduce(0) { $0 + advance($1) } * fontSize
            lines += max(1, (length / max(width - fontSize * 0.3, 1)).rounded(.up))
        }
        let height = min(lines * fontSize * 1.35, area.height)
        let y = min(max(origin.y, area.minY), area.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func textTip(_ text: String, rect: CGRect, fontSize: Double, at progress: Double) -> CGPoint {
        let count = Int((Double(text.count) * min(max(progress, 0), 1)).rounded(.down))
        var x = 0.0, line = 0.0
        for character in text.prefix(count) {
            if character == "\n" { x = 0; line += 1; continue }
            let w = advance(character) * fontSize
            if x + w > rect.width { x = 0; line += 1 }
            x += w
        }
        return CGPoint(x: rect.minX + x, y: min(rect.minY + fontSize * (1.1 + 1.35 * line), rect.maxY))
    }
}

// MARK: - 台本の場所を、ページの画像座標に直す

/// 動く準備のできた動き1つ。
struct ExplainMove: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case move(CGPoint)
        case draw(ExplainMark.Shape, argb: Int)
        case wait(Double)
        case clear
    }
    var kind: Kind
    /// 話す文のこの位置（UTF-16）まで来たら始める。
    var startsAt: Int?
    /// 見える所に入れておきたい枠（画像座標）。
    var focus: CGRect?

    /// かかる時間（秒）。カーソルが書き始めの所へ行く時間は含まない。
    func duration(page: CGSize) -> Double {
        switch kind {
        case .move: return 0
        case .wait(let seconds): return seconds
        case .clear: return 0.2
        case .draw(.path(let points, _), _), .draw(.band(let points, _), _):
            let ratio = ExplainGeometry.length(points) / max(page.width, 1)
            return min(max(0.35 + ratio * 1.1, 0.4), 1.6)
        case .draw(.text(let text, _, _, let handwritten), _):
            return min(max(Double(text.count) * (handwritten ? 0.12 : 0.05), 0.3), 5)
        }
    }
}

/// 動く準備のできた手順1つ。
struct ExplainReadyStep: Equatable, Sendable {
    var pageID: String
    var pageSize: CGSize
    var say: String
    var moves: [ExplainMove]
    var pause: Double

    /// およその長さ（秒）。
    var estimatedSeconds: Double {
        let moving = moves.reduce(0) { $0 + $1.duration(page: pageSize) + 0.35 }
        return max(ExplainSpeech.seconds(say), moving) + pause
    }
}

enum ExplainResolver {
    /// find に当てはまる所が、書いてある割合からこれより遠ければ、別の所の同じ語とみて割合の方を使う（ページの幅に対する割合）。
    static let maxDrift = 0.15

    /// 台本をページの座標に直す。`matches` は、文字に当てはまる所すべて（読む順・画像座標）。
    /// 場所の決まらない動きがあれば、全部まとめて断る（「ここ」と言うのに何も指さない解説を流さないため）。
    static func resolve(_ steps: [ExplainStep], page: StudyPage, matches: [String: [CGRect]]) throws -> [ExplainReadyStep] {
        let area = PageExportArea.rect(for: page)
        var missing: [String] = []
        let ready = steps.map { step -> ExplainReadyStep in
            let moves = step.actions.compactMap { action -> ExplainMove? in
                let rect = locate(action.target, area: area, matches: matches)
                if rect == nil, let find = action.target.find, !missing.contains(find) { missing.append(find) }
                if rect == nil, action.verb.needsTarget || action.verb == .write { return nil }
                var move = make(action, rect: rect, area: area, pageWidth: page.imageWidth)
                if let on = action.on, let found = step.say.range(of: on, options: [.caseInsensitive, .widthInsensitive]) {
                    move.startsAt = step.say.utf16.distance(from: step.say.startIndex, to: found.lowerBound)
                }
                return move
            }
            return ExplainReadyStep(pageID: page.id, pageSize: CGSize(width: page.imageWidth, height: page.imageHeight),
                                    say: step.say, moves: moves, pause: step.pause)
        }
        if !missing.isEmpty {
            let names = missing.prefix(5).map { "「\($0)」" }.joined(separator: "・")
            throw SecretaryActionError("ページの中に \(names) が見つかりません（box でおよその場所も書いてください）")
        }
        return ready
    }

    static func scale(_ r: CGRect, _ area: CGRect) -> CGRect {
        CGRect(x: area.minX + r.minX * area.width, y: area.minY + r.minY * area.height,
               width: r.width * area.width, height: r.height * area.height)
    }

    static func locate(_ target: ExplainTarget, area: CGRect, matches: [String: [CGRect]]) -> CGRect? {
        let hint = target.box.map { scale($0, area) }
        guard let find = target.find, let found = matches[find], !found.isEmpty else { return hint }
        if let nth = target.nth { return nth <= found.count ? found[nth - 1] : hint }
        guard let hint else { return found[0] }
        // 書いてある場所に近い所の文字に合わせる。
        func distance(_ r: CGRect) -> Double { hypot(r.midX - hint.midX, r.midY - hint.midY) }
        guard let best = found.min(by: { distance($0) < distance($1) }) else { return hint }
        return distance(best) <= maxDrift * area.width || best.intersects(hint) ? best : hint
    }

    private static func make(_ action: ExplainAction, rect: CGRect?, area: CGRect, pageWidth: Double) -> ExplainMove {
        let pen = max(pageWidth * 0.0035, 1.5)
        let argb = action.color.argb
        // at だけ（大きさ0）で囲む・引く時は、指の先ほどの枠にする。
        func filled(_ r: CGRect) -> CGRect {
            guard r.width < 1 || r.height < 1 else { return r }
            let w = max(r.width, pageWidth * 0.05), h = max(r.height, pageWidth * 0.025)
            return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
        }
        func draw(_ shape: ExplainMark.Shape, _ focus: CGRect) -> ExplainMove {
            ExplainMove(kind: .draw(shape, argb: argb), focus: focus)
        }
        switch action.verb {
        case .move:
            let r = rect ?? .zero
            // 文字を指す時は、字を隠さないように右下の角の近くを指す。
            let tip = r.width > 0 ? CGPoint(x: r.midX, y: r.maxY - r.height * 0.15) : r.origin
            return ExplainMove(kind: .move(tip), focus: r)
        case .circle:
            let r = filled(rect ?? .zero)
            return draw(.path(ExplainGeometry.ellipse(around: r), width: pen), r)
        case .box:
            let r = filled(rect ?? .zero).insetBy(dx: -pen * 2, dy: -pen * 2)
            return draw(.path(ExplainGeometry.rectangle(r), width: pen), r)
        case .underline:
            let r = filled(rect ?? .zero)
            let y = r.maxY + pen
            return draw(.path([CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y)], width: pen), r)
        case .highlight:
            let r = filled(rect ?? .zero)
            return draw(.band([CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)], width: r.height), r)
        case .line, .arrow:
            var points = action.points.map { scale(CGRect(origin: $0, size: .zero), area).origin }
            if action.verb == .arrow { points = ExplainGeometry.arrow(points, head: pageWidth * 0.018) }
            let box = points.reduce(CGRect(origin: points[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            return draw(.path(points, width: pen), box)
        case .write:
            let fontSize = action.size.ratio * pageWidth
            let r = rect ?? .zero
            var origin = r.origin
            if r.height > 0 {
                // 文字・枠を指した時は、そのすぐ下。入らなければすぐ上。
                let size = ExplainGeometry.textRect(action.text, at: r.origin, fontSize: fontSize, area: area).size
                origin.y = r.maxY + fontSize * 0.3
                if origin.y + size.height > area.maxY { origin.y = r.minY - size.height - fontSize * 0.3 }
            }
            let box = ExplainGeometry.textRect(action.text, at: origin, fontSize: fontSize, area: area)
            return draw(.text(action.text, rect: box, fontSize: fontSize, handwritten: action.handwritten), box)
        case .wait:
            return ExplainMove(kind: .wait(action.seconds))
        case .clear:
            return ExplainMove(kind: .clear)
        }
    }
}
