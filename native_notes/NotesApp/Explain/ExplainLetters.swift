import CoreGraphics
import Foundation

// Duet が書く文字を、ペンで書いた線（点の並び）にする。
//
// 書体の形（塗り）から、太さの真ん中を通る細い線を取り出す（細線化）。だから、書体にある字はどれも、
// 本人がペンで書いた線と同じ「線」になる。字の形を絵（白黒のます目）にする所だけ端末の書体を使い（ExplainGlyphs）、
// ここは計算だけ。

/// 文字1つの線。座標は、文字の大きさを1とした割合（左の端が x=0、字の並ぶ線（ベースライン）が y=0、下が正）。
struct ExplainGlyph: Equatable, Sendable {
    var strokes: [[CGPoint]]
    /// 次の字までの幅。
    var advance: Double
}

/// 白黒のます目の絵。
struct ExplainBitmap {
    let width: Int, height: Int
    var on: [Bool]

    init(width: Int, height: Int, on: [Bool]) {
        self.width = width
        self.height = height
        self.on = on.count == width * height ? on : [Bool](repeating: false, count: width * height)
    }

    subscript(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height && on[y * width + x]
    }
}

enum ExplainLetters {
    /// 塗りの形から、真ん中を通る線を取り出す（ます目の座標）。書く順に近いよう、上・左の線から並べる。
    static func centerlines(_ image: ExplainBitmap) -> [[CGPoint]] {
        let area = image.on.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard area > 0 else { return [] }
        let thin = thinned(image)
        let length = max(1, thin.on.reduce(0) { $0 + ($1 ? 1 : 0) })
        // 線の太さのめやす。
        let pen = max(1.0, min(Double(area) / Double(length), 2 * (Double(area) / .pi).squareRoot()))
        var edges = trace(thin)
        edges = prune(edges, shorterThan: pen * 0.9)
        let lines = join(edges, look: pen * 1.6).map { extend(smooth($0.points), by: $0.closed ? 0 : pen * 0.3) }
        return lines.map(directed).sorted { key($0) < key($1) }
    }

    /// 上の線・左の線を先に。
    private static func key(_ line: [CGPoint]) -> Double {
        guard let p = line.first else { return 0 }
        return Double(p.y) + Double(p.x) * 0.6
    }

    /// 左上の端から書く。
    private static func directed(_ line: [CGPoint]) -> [CGPoint] {
        guard let a = line.first, let b = line.last else { return line }
        return a.x + a.y * 1.2 <= b.x + b.y * 1.2 ? line : line.reversed()
    }

    // MARK: 細くする（Zhang–Suen）

    static func thinned(_ source: ExplainBitmap) -> ExplainBitmap {
        var image = source
        let w = image.width, h = image.height
        func around(_ x: Int, _ y: Int) -> [Bool] {
            [image[x, y - 1], image[x + 1, y - 1], image[x + 1, y], image[x + 1, y + 1],
             image[x, y + 1], image[x - 1, y + 1], image[x - 1, y], image[x - 1, y - 1]]
        }
        var live = image.on.indices.filter { image.on[$0] }
        var changed = true
        while changed {
            changed = false
            for pass in 0..<2 {
                var drop: [Int] = []
                for i in live where image.on[i] {
                    let n = around(i % w, i / w)
                    let count = n.reduce(0) { $0 + ($1 ? 1 : 0) }
                    guard (2...6).contains(count) else { continue }
                    var turns = 0
                    for k in 0..<8 where !n[k] && n[(k + 1) % 8] { turns += 1 }
                    guard turns == 1 else { continue }
                    let ok = pass == 0
                        ? !(n[0] && n[2] && n[4]) && !(n[2] && n[4] && n[6])
                        : !(n[0] && n[2] && n[6]) && !(n[0] && n[4] && n[6])
                    if ok { drop.append(i) }
                }
                for i in drop { image.on[i] = false }
                if !drop.isEmpty { changed = true }
            }
            live = live.filter { image.on[$0] }
        }
        // 階段の角の余りを取る（取っても線が切れない所だけ）。
        for y in 0..<h {
            for x in 0..<w where image[x, y] {
                let n = around(x, y)
                let corner = (n[0] && n[2] && !n[5]) || (n[2] && n[4] && !n[7]) || (n[4] && n[6] && !n[1]) || (n[6] && n[0] && !n[3])
                guard corner else { continue }
                var turns = 0
                for k in stride(from: 0, to: 8, by: 2) where !n[k] && (n[k + 1] || n[(k + 2) % 8]) { turns += 1 }
                if turns == 1 { image.on[y * w + x] = false }
            }
        }
        return image
    }

    // MARK: 線をたどる

    private struct Edge {
        var points: [CGPoint]
        /// 両端の分かれ目・端の番号（輪は -1）。
        var from: Int
        var to: Int
        var length: Double { Double(ExplainGeometry.length(points)) }
    }

    private static func trace(_ image: ExplainBitmap) -> [Edge] {
        let w = image.width
        func next(_ i: Int) -> [Int] {
            let x = i % w, y = i / w
            var out: [Int] = []
            for (dx, dy) in [(0, -1), (1, 0), (0, 1), (-1, 0)] where image[x + dx, y + dy] { out.append((y + dy) * w + x + dx) }
            // 斜めは、縦横で行けない時だけつながりとみる。
            for (dx, dy) in [(1, -1), (1, 1), (-1, 1), (-1, -1)]
            where image[x + dx, y + dy] && !image[x + dx, y] && !image[x, y + dy] { out.append((y + dy) * w + x + dx) }
            return out
        }
        let live = image.on.indices.filter { image.on[$0] }
        var links: [Int: [Int]] = [:]
        for i in live { links[i] = next(i) }
        // 分かれ目と端。隣り合う分かれ目は1つにまとめる。
        var node: [Int: Int] = [:]
        var centers: [CGPoint] = []
        for i in live where links[i]!.count != 2 && node[i] == nil {
            let isEnd = links[i]!.count < 2
            var group = [i], at = 0
            node[i] = centers.count
            while at < group.count, !isEnd {
                for j in links[group[at]]! where node[j] == nil && links[j]!.count > 2 {
                    node[j] = centers.count
                    group.append(j)
                }
                at += 1
            }
            let sx = group.reduce(0) { $0 + $1 % w }, sy = group.reduce(0) { $0 + $1 / w }
            centers.append(CGPoint(x: Double(sx) / Double(group.count) + 0.5, y: Double(sy) / Double(group.count) + 0.5))
        }
        func point(_ i: Int) -> CGPoint { CGPoint(x: Double(i % w) + 0.5, y: Double(i / w) + 0.5) }
        var used = Set<Int>()
        var edges: [Edge] = []
        for i in live {
            guard let from = node[i] else { continue }
            if links[i]!.isEmpty {
                // 点（「・」や i の点）。短い線にする。
                edges.append(Edge(points: [point(i), CGPoint(x: point(i).x + 0.5, y: point(i).y + 0.5)], from: from, to: from))
                continue
            }
            for first in links[i]! where node[first] != from && !used.contains(first) {
                if let to = node[first] {
                    // 分かれ目どうしが直に隣り合う（1回だけ）。
                    if from < to { edges.append(Edge(points: [centers[from], centers[to]], from: from, to: to)) }
                    continue
                }
                var points = [centers[from]]
                var last = i, here = first
                while true {
                    used.insert(here)
                    points.append(point(here))
                    guard let on = links[here]!.first(where: { $0 != last }) else { break }
                    if let to = node[on] {
                        points.append(centers[to])
                        edges.append(Edge(points: points, from: from, to: to))
                        break
                    }
                    if used.contains(on) { break }
                    last = here
                    here = on
                }
            }
        }
        // 分かれ目の無い輪（○ や 0）。
        for i in live where node[i] == nil && !used.contains(i) {
            var points = [point(i)]
            used.insert(i)
            var here = links[i]![0]
            var last = i
            while here != i, !used.contains(here) {
                used.insert(here)
                points.append(point(here))
                guard let on = links[here]!.first(where: { $0 != last }) else { break }
                last = here
                here = on
            }
            points.append(point(i))
            edges.append(Edge(points: points, from: -1, to: -1))
        }
        return edges
    }

    /// 細くした時に角に出る、短いひげを取る。
    private static func prune(_ input: [Edge], shorterThan limit: Double) -> [Edge] {
        var degree: [Int: Int] = [:]
        for e in input where e.from >= 0 { degree[e.from, default: 0] += 1; degree[e.to, default: 0] += 1 }
        return input.filter { e in
            guard e.from >= 0, e.from != e.to, e.length < limit else { return true }
            let a = degree[e.from] ?? 0, b = degree[e.to] ?? 0
            return !((a == 1 && b > 2) || (b == 1 && a > 2))
        }
    }

    /// 分かれ目で、まっすぐ続く線どうしをつなぐ（十字は縦と横の2本になる）。
    private static func join(_ edges: [Edge], look: Double) -> [(points: [CGPoint], closed: Bool)] {
        struct End: Hashable { var edge: Int; var start: Bool }
        func heading(_ e: End) -> (x: Double, y: Double) {
            let p = e.start ? edges[e.edge].points : edges[e.edge].points.reversed()
            let far = p.first { hypot(Double($0.x - p[0].x), Double($0.y - p[0].y)) >= look } ?? p[p.count - 1]
            let dx = Double(far.x - p[0].x), dy = Double(far.y - p[0].y), d = max(hypot(dx, dy), 0.001)
            return (dx / d, dy / d)
        }
        var at: [Int: [End]] = [:]
        for (i, e) in edges.enumerated() where e.from >= 0 {
            at[e.from, default: []].append(End(edge: i, start: true))
            at[e.to, default: []].append(End(edge: i, start: false))
        }
        var partner: [End: End] = [:]
        for (_, ends) in at.sorted(by: { $0.key < $1.key }) {
            var pairs: [(Double, End, End)] = []
            for i in ends.indices {
                for j in ends.indices where j > i {
                    let a = heading(ends[i]), b = heading(ends[j])
                    pairs.append((a.x * b.x + a.y * b.y, ends[i], ends[j]))
                }
            }
            // いちばんまっすぐな組から。2本だけの所は、角でもつなぐ。
            for (dot, a, b) in pairs.sorted(by: { $0.0 < $1.0 }) where partner[a] == nil && partner[b] == nil {
                if dot < -0.75 || (ends.count == 2 && a.edge != b.edge) { partner[a] = b; partner[b] = a }
            }
        }
        var used = Set<Int>()
        var out: [(points: [CGPoint], closed: Bool)] = []
        func walk(from start: End) {
            var points: [CGPoint] = []
            var end = start
            while !used.contains(end.edge) {
                used.insert(end.edge)
                let e = edges[end.edge]
                let p = end.start ? e.points : e.points.reversed()
                points += points.isEmpty ? p : Array(p.dropFirst())
                guard let go = partner[End(edge: end.edge, start: !end.start)] else { break }
                end = go
            }
            if points.count > 1 { out.append((points, false)) }
        }
        for (i, e) in edges.enumerated() where !used.contains(i) {
            if e.from < 0 { used.insert(i); out.append((e.points, true)); continue }
            if partner[End(edge: i, start: true)] == nil { walk(from: End(edge: i, start: true)) }
            else if partner[End(edge: i, start: false)] == nil { walk(from: End(edge: i, start: false)) }
        }
        // 残りは、ぐるっとつながった線。
        for i in edges.indices where !used.contains(i) { walk(from: End(edge: i, start: true)) }
        return out
    }

    // MARK: なめらかにする

    private static func smooth(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 4 else { return points }
        let closed = points.first == points.last
        var line = points
        for _ in 0..<3 {
            var next = line
            for i in line.indices {
                if !closed, i == 0 || i == line.count - 1 { continue }
                let a = line[i == 0 ? line.count - 2 : i - 1], b = line[i], c = line[i == line.count - 1 ? 1 : i + 1]
                next[i] = CGPoint(x: (a.x + b.x * 2 + c.x) / 4, y: (a.y + b.y * 2 + c.y) / 4)
            }
            line = next
        }
        // 点を間引く（端は残す）。
        var out = [line[0]]
        for p in line.dropFirst().dropLast() where hypot(p.x - out[out.count - 1].x, p.y - out[out.count - 1].y) >= 2.5 { out.append(p) }
        out.append(line[line.count - 1])
        return out
    }

    /// 細くした分だけ短くなった端を、少し延ばす。
    private static func extend(_ points: [CGPoint], by amount: Double) -> [CGPoint] {
        guard amount > 0, points.count > 1 else { return points }
        func pushed(_ tip: CGPoint, _ inner: CGPoint) -> CGPoint {
            let dx = Double(tip.x - inner.x), dy = Double(tip.y - inner.y), d = max(hypot(dx, dy), 0.001)
            return CGPoint(x: Double(tip.x) + dx / d * amount, y: Double(tip.y) + dy / d * amount)
        }
        var out = points
        out[0] = pushed(points[0], points[min(2, points.count - 1)])
        out[out.count - 1] = pushed(points[points.count - 1], points[max(points.count - 3, 0)])
        return out
    }

    // MARK: 並べる

    /// 文字を並べた線と、その枠。
    struct Written: Equatable, Sendable {
        var strokes: [[CGPoint]]
        var rect: CGRect
    }

    /// 字を左から並べる。右の端（枠の幅）で折り返す。`origin` は1行目の左上。
    static func write(_ text: String, at origin: CGPoint, fontSize: Double, area: CGRect,
                      glyph: (Character) -> ExplainGlyph?) -> Written {
        let lineHeight = fontSize * 1.35
        let limit = max(min(max(Double(area.width) * 0.45, fontSize * 4), Double(area.width)), fontSize)
        var placed: [(glyph: ExplainGlyph, x: Double, line: Int)] = []
        var x = 0.0, line = 0, widest = 0.0
        for character in text {
            if character.isNewline { x = 0; line += 1; continue }
            let g = character.isWhitespace ? nil : glyph(character)
            let space = character.isASCII ? 0.3 : 1.0
            let w = (g?.advance ?? space) * fontSize
            if x > 0, x + w > limit { x = 0; line += 1 }
            if let g { placed.append((g, x, line)) }
            x += w
            widest = max(widest, x)
        }
        let size = CGSize(width: min(widest, Double(area.width)), height: min(Double(line + 1) * lineHeight, Double(area.height)))
        // ページからはみ出さない。
        let left = min(max(origin.x, area.minX), area.maxX - size.width)
        let top = min(max(origin.y, area.minY), area.maxY - size.height)
        let strokes = placed.flatMap { item in
            item.glyph.strokes.map { points in
                points.map { p in
                    CGPoint(x: Double(left) + item.x + Double(p.x) * fontSize,
                            y: Double(top) + Double(item.line) * lineHeight + (1.0 + Double(p.y)) * fontSize)
                }
            }
        }
        return Written(strokes: strokes, rect: CGRect(x: left, y: top, width: size.width, height: size.height))
    }
}
