import CoreGraphics
import Foundation

// 解説で指す言葉の場所。印刷の文字も、テキストボックスの中の文字も、箱ではなく「言葉そのもの」の枠で持つ。

/// 見つかった言葉1か所（画像座標）。折り返しをまたぐ言葉は、行ごとの枠に分かれる。
struct ExplainPlace: Equatable, Sendable {
    var lines: [CGRect]

    init(lines: [CGRect]) { self.lines = lines }
    init(_ rect: CGRect) { lines = [rect] }

    /// 全部の行を合わせた枠。
    var bounds: CGRect { lines.reduce(CGRect.null) { $0.union($1) } }
}

enum ExplainWords {
    /// 行に分かれた文字の中で `query` のある所すべて。行の終わりで折り返した言葉も見つける。
    /// 全角・半角、大文字・小文字、空白の違いは見ない（ノート内検索と同じそろえ方）。
    static func find(_ query: String, in lines: [TextLine]) -> [ExplainPlace] {
        let target = Array(SearchText.normalize(query))
        guard !target.isEmpty else { return [] }
        var text: [Character] = []
        var owner: [(line: Int, glyph: Int)] = []
        for (l, line) in lines.enumerated() {
            for (g, glyph) in line.glyphs.enumerated() {
                for ch in SearchText.normalize(glyph) where !ch.isNewline {
                    text.append(ch)
                    owner.append((l, g))
                }
            }
        }
        var out: [ExplainPlace] = []
        var from = 0
        while let at = PageTextLayout.index(of: target, in: text, from: from) {
            var rects: [Int: CGRect] = [:]
            for o in owner[at..<(at + target.count)] {
                rects[o.line] = (rects[o.line] ?? .null).union(lines[o.line].chars[o.glyph])
            }
            let found = rects.sorted { $0.key < $1.key }.map(\.value).filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
            if !found.isEmpty { out.append(ExplainPlace(lines: found)) }
            from = at + target.count
        }
        return out
    }

    /// 回した箱の中の枠を、ページの上の枠に直す（`angle` は度・時計回り、中心は `center`）。
    static func rotated(_ rect: CGRect, by angle: Double, around center: CGPoint) -> CGRect {
        guard angle != 0 else { return rect }
        let a = angle * .pi / 180
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)].map { p in
            let dx = Double(p.x - center.x), dy = Double(p.y - center.y)
            return CGPoint(x: Double(center.x) + dx * cos(a) - dy * sin(a), y: Double(center.y) + dx * sin(a) + dy * cos(a))
        }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}
