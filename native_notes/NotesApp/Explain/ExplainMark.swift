import CoreGraphics
import Foundation

// 解説の書き込み（ページの画像座標）。書いている間だけ画面に重ねて動かし、書き終わったものから、
// 本人がペンで書いた線と同じ手書き（Stroke）としてノートに入れる（ExplainKeep・ExplainWriter）。

/// ページに出す書き込み1つ。
struct ExplainMark: Equatable, Identifiable, Sendable {
    enum Shape: Equatable, Sendable {
        /// ペンの線（丸・四角・下線・矢印は1本、文字は何本か）。
        case ink([[CGPoint]], width: Double)
        /// 蛍光の帯（横線と太さ）。
        case band([CGPoint], width: Double)

        var lines: [[CGPoint]] {
            switch self {
            case .ink(let lines, _): lines
            case .band(let points, _): [points]
            }
        }
    }

    var id: Int
    var pageID: String
    var shape: Shape
    var argb: Int
    /// 書けた割合（0〜1）。
    var progress: Double = 0
    /// 何番目の手順で書いたか（「もう一度」で戻す時に使う）。
    var step: Int
    /// 台本のどの動きか（「もう一度」で書き直しても同じ値）。同じものを2回ノートに入れないために使う。
    var key = ""

    /// 線の書き始め。
    var start: CGPoint { shape.lines.first?.first ?? .zero }

    /// 書けた割合の所のペン先。
    func tip(at progress: Double) -> CGPoint { ExplainGeometry.point(along: shape.lines, at: progress) }
}

enum ExplainGeometry {
    /// 手で囲んだような丸。言葉の形に沿わせる（1語はふつうの丸、長い語句は角の丸い平たい輪）。
    /// 字に線がかからないように、すきまは字の高さで決め、書き終わりは書き始めを少し通り過ぎる。
    /// `unit` は字1行の高さのめやす（大きい所を囲む時に、すきまを広げすぎないため）。
    static func circle(around rect: CGRect, unit: Double) -> [CGPoint] {
        let halfW = Double(rect.width) / 2, halfH = Double(rect.height) / 2
        let base = min(Double(rect.height), unit)
        // 横は隣の語にかからない幅（空白の幅くらい）、縦は少しふくらませる。
        var padX = max(base * 0.2, halfW * 0.02, unit * 0.09), padY = max(base * 0.2, halfH * 0.08, unit * 0.07)
        // 角の字まで中に入る形（n が大きいほど四角に近い）を、丸い方から探す。
        func cornerInside(_ n: Double) -> Bool {
            pow(halfW / (halfW + padX * 0.88), n) + pow(halfH / (halfH + padY * 0.88), n) <= 0.99
        }
        var n = 2.0
        while n < 3.6, !cornerInside(n) { n += 0.2 }
        while padY < base * 0.34, !cornerInside(n) { padY *= 1.08 }
        while n < 7, !cornerInside(n) { n += 0.2 }
        while !cornerInside(n) { padX *= 1.1; padY *= 1.1 }
        // 囲む所ごとに、ゆらぎ方を少し変える（同じ所はいつも同じ形）。
        let turn = (Double(rect.minX) * 0.37 + Double(rect.minY) * 0.61).truncatingRemainder(dividingBy: 2 * .pi)
        let start = Double.pi * 0.78, sweep = 2 * Double.pi + 0.3
        func power(_ v: Double) -> Double { (v < 0 ? -1 : 1) * pow(abs(v), 2 / n) }
        let count = 360
        let raw = (0...count).map { i -> CGPoint in
            let t = Double(i) / Double(count)
            let a = start + t * sweep
            // すきまだけをゆらす（字にはかからない）。書き終わりは少し外へ。
            let grow = 1 + 0.12 * sin(a * 2 + turn) + 0.45 * max(0, t - 0.8) / 0.2
            return CGPoint(x: Double(rect.midX) + power(cos(a)) * (halfW + padX * grow),
                           y: Double(rect.midY) + power(sin(a)) * (halfH + padY * grow))
        }
        // 低い枠では角が急になるので、点を細かくする。
        return even(raw, count: min(max(Int(length(raw) / max(base / 5, 2)), 72), 240))
    }

    /// 長さが同じくらいになるように、点を置き直す。
    static func even(_ points: [CGPoint], count: Int) -> [CGPoint] {
        let total = length(points)
        guard points.count > 2, total > 0, count > 1 else { return points }
        let step = total / Double(count)
        var out = [points[0]]
        var walked = 0.0, next = step
        for (a, b) in zip(points, points.dropFirst()) {
            let d = Double(hypot(b.x - a.x, b.y - a.y))
            while d > 0, next <= walked + d, out.count < count {
                let t = (next - walked) / d
                out.append(CGPoint(x: Double(a.x) + Double(b.x - a.x) * t, y: Double(a.y) + Double(b.y - a.y) * t))
                next += step
            }
            walked += d
        }
        out.append(points[points.count - 1])
        return out
    }

    /// 言葉のすぐ下に引く線（定規ほどまっすぐにしない）。
    static func underline(_ rect: CGRect, pen: Double) -> [CGPoint] {
        let y = Double(rect.maxY) + max(pen, Double(rect.height) * 0.04)
        let bend = [0.0, 0.3, 0.45, 0.35, 0.1, -0.1, 0.0]
        return bend.enumerated().map { i, b in
            CGPoint(x: Double(rect.minX) + Double(rect.width) * Double(i) / Double(bend.count - 1), y: y + b * pen)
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

    /// 何本かの線を順に書いた時の、長さの割合 t（0〜1）の所の点。
    static func point(along lines: [[CGPoint]], at t: Double) -> CGPoint {
        var rest = lines.reduce(0) { $0 + length($1) } * min(max(t, 0), 1)
        var last = lines.first?.first ?? .zero
        for line in lines {
            for (a, b) in zip(line, line.dropFirst()) {
                let d = Double(hypot(b.x - a.x, b.y - a.y))
                if d > 0, rest <= d {
                    return CGPoint(x: Double(a.x) + Double(b.x - a.x) * rest / d, y: Double(a.y) + Double(b.y - a.y) * rest / d)
                }
                rest -= d
            }
            last = line.last ?? last
        }
        return last
    }

    /// 文字1つの幅のめやす（文字の大きさに対する割合）。
    static func advance(_ character: Character) -> Double { character.isASCII ? 0.58 : 1 }
}

// MARK: - 台本の場所を、ページの画像座標に直す

/// 動く準備のできた動き1つ。
struct ExplainMove: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case move(CGPoint)
        case draw(ExplainMark.Shape, argb: Int)
        case wait(Double)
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
        case .draw(let shape, _):
            let ratio = shape.lines.reduce(0) { $0 + ExplainGeometry.length($1) } / max(Double(page.width), 1)
            // 文字（何本かの線）は、字の数だけ長く書く。
            if shape.lines.count > 1 { return min(max(0.2 + ratio * 1.5, 0.3), 5) }
            return min(max(0.35 + ratio * 1.1, 0.4), 1.6)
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

    /// 台本をページの座標に直す。`matches` は、文字に当てはまる所すべて（読む順・画像座標）、`glyph` は字を線にする口。
    /// 場所の決まらない動きがあれば、全部まとめて断る（「ここ」と言うのに何も指さない解説を流さないため）。
    static func resolve(_ steps: [ExplainStep], page: StudyPage, matches: [String: [ExplainPlace]],
                        glyph: (Character, Bool) -> ExplainGlyph?) throws -> [ExplainReadyStep] {
        let area = PageExportArea.rect(for: page)
        var missing: [String] = []
        var unwritable: [Character] = []
        let ready = steps.map { step -> ExplainReadyStep in
            let moves = step.actions.flatMap { action -> [ExplainMove] in
                let place = locate(action.target, area: area, matches: matches)
                if place == nil, let find = action.target.find, !missing.contains(find) { missing.append(find) }
                if place == nil, action.verb.needsTarget || action.verb == .write { return [] }
                for character in action.text where !character.isWhitespace && !unwritable.contains(character) {
                    if glyph(character, action.handwritten) == nil { unwritable.append(character) }
                }
                var moves = make(action, place: place ?? ExplainPlace(.zero), area: area, pageWidth: page.imageWidth,
                                 glyph: { glyph($0, action.handwritten) })
                if let on = action.on, !moves.isEmpty, let found = step.say.range(of: on, options: [.caseInsensitive, .widthInsensitive]) {
                    moves[0].startsAt = step.say.utf16.distance(from: step.say.startIndex, to: found.lowerBound)
                }
                return moves
            }
            return ExplainReadyStep(pageID: page.id, pageSize: CGSize(width: page.imageWidth, height: page.imageHeight),
                                    say: step.say, moves: moves, pause: step.pause)
        }
        if !missing.isEmpty {
            let names = missing.prefix(5).map { "「\($0)」" }.joined(separator: "・")
            throw SecretaryActionError("ページの中に \(names) が見つかりません（box でおよその場所も書いてください）")
        }
        if !unwritable.isEmpty {
            throw SecretaryActionError("\(unwritable.prefix(5).map { "「\($0)」" }.joined()) はペンの線で書けない字です（ほかの字にしてください）")
        }
        return ready
    }

    static func scale(_ r: CGRect, _ area: CGRect) -> CGRect {
        CGRect(x: area.minX + r.minX * area.width, y: area.minY + r.minY * area.height,
               width: r.width * area.width, height: r.height * area.height)
    }

    static func locate(_ target: ExplainTarget, area: CGRect, matches: [String: [ExplainPlace]]) -> ExplainPlace? {
        let hint = target.box.map { ExplainPlace(scale($0, area)) }
        guard let find = target.find, let found = matches[find], !found.isEmpty else { return hint }
        if let nth = target.nth { return nth <= found.count ? found[nth - 1] : hint }
        guard let near = hint?.bounds else { return found[0] }
        // 書いてある場所に近い所の文字に合わせる。
        func distance(_ place: ExplainPlace) -> Double {
            let r = place.bounds
            return Double(hypot(r.midX - near.midX, r.midY - near.midY))
        }
        // 書いてある大きさと比べて大きすぎる所は、読み取りの間違いとみて使わない（ページの隅まで広がる丸を書かない）。
        let tallest = max(Double(near.height) * 2, Double(area.width) * 0.05)
        let widest = max(Double(near.width) * 4, Double(area.width) * 0.3)
        let sane = found.filter { place in
            place.lines.allSatisfy { Double($0.height) <= tallest && Double($0.width) <= widest }
        }
        guard let best = sane.min(by: { distance($0) < distance($1) }) else { return hint }
        return distance(best) <= maxDrift * Double(area.width) || best.bounds.intersects(near) ? best : hint
    }

    /// 動き1つを、ページの座標の動きにする。折り返した言葉は、行ごとに囲む・引く。
    private static func make(_ action: ExplainAction, place: ExplainPlace, area: CGRect, pageWidth: Double,
                             glyph: (Character) -> ExplainGlyph?) -> [ExplainMove] {
        // 何も書かなければ、本人のペンの線と並んでも浮かない細めの線。
        let pen = max(pageWidth * action.width.ratio, 1.5)
        let argb = action.color.argb
        // at だけ（大きさ0）で囲む・引く時は、指の先ほどの枠にする。
        let lines = place.lines.map { r -> CGRect in
            guard r.width < 1 || r.height < 1 else { return r }
            let w = max(r.width, pageWidth * 0.05), h = max(r.height, pageWidth * 0.025)
            return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
        }
        func draw(_ points: [CGPoint], _ focus: CGRect) -> ExplainMove {
            ExplainMove(kind: .draw(.ink([points], width: pen), argb: argb), focus: focus)
        }
        switch action.verb {
        case .move:
            let r = place.lines.first ?? .zero
            // 文字を指す時は、字を隠さないように下の端の近くを指す。
            let tip = r.width > 0 ? CGPoint(x: r.midX, y: r.maxY - r.height * 0.15) : r.origin
            return [ExplainMove(kind: .move(tip), focus: r)]
        case .circle:
            return lines.map { draw(ExplainGeometry.circle(around: $0, unit: pageWidth * 0.045), $0) }
        case .box:
            return lines.map { let r = $0.insetBy(dx: -pen * 3, dy: -pen * 3); return draw(ExplainGeometry.rectangle(r), r) }
        case .underline:
            return lines.map { draw(ExplainGeometry.underline($0, pen: pen), $0) }
        case .highlight:
            return lines.map { r in
                ExplainMove(kind: .draw(.band([CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)], width: r.height), argb: action.color.bandARGB), focus: r)
            }
        case .line, .arrow:
            var points = action.points.map { scale(CGRect(origin: $0, size: .zero), area).origin }
            if action.verb == .arrow { points = ExplainGeometry.arrow(points, head: pageWidth * 0.018) }
            let box = points.reduce(CGRect(origin: points[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            return [draw(points, box)]
        case .write:
            let fontSize = action.size.ratio * pageWidth
            let r = place.bounds
            func written(_ y: Double) -> ExplainLetters.Written {
                ExplainLetters.write(action.text, at: CGPoint(x: Double(r.minX), y: y), fontSize: fontSize, area: area, glyph: glyph)
            }
            var text = written(Double(r.minY))
            if r.height > 0 {
                // 文字・枠を指した時は、そのすぐ下。入らなければすぐ上。
                let below = Double(r.maxY) + fontSize * 0.3
                let fits = below + Double(text.rect.height) <= Double(area.maxY)
                text = written(fits ? below : Double(r.minY - text.rect.height) - fontSize * 0.3)
            }
            guard !text.strokes.isEmpty else { return [] }
            return [ExplainMove(kind: .draw(.ink(text.strokes, width: min(pen, fontSize * action.width.letterRatio)), argb: argb), focus: text.rect)]
        case .wait:
            return [ExplainMove(kind: .wait(action.seconds))]
        }
    }
}
