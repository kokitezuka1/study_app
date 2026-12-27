import CoreGraphics
import Foundation

// ノート内検索（今のアプリの widgets/note_search_panel.dart と data/page_text_layout.dart と同じ考え方）。
// 印刷された文字（PDF の文字、または写真から読み取った文字）・手書きを読み取った文字・テキストボックスをまとめて探す。

/// 検索用に文字列をそろえる（全角英数字・記号を半角に、空白を除き、小文字に）。Dart の normalizeForSearch と同じ。
enum SearchText {
    nonisolated static func normalize(_ s: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x20 || v == 0x3000 || v == 0x09 { continue }
            if v >= 0xFF01, v <= 0xFF5E, let half = Unicode.Scalar(v - 0xFEE0) {
                scalars.append(half)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars).lowercased()
    }
}

/// 読み取った文字の1行。座標はページの画像座標（左上が原点・y が下向き）。
struct TextLine: Equatable, Sendable {
    var text: String
    var bounds: CGRect
    /// 1文字（書記素）ごとの枠。`glyphs` と同じ数。
    var chars: [CGRect]

    var glyphs: [String] { text.map(String.init) }

    /// 文字の数と枠の数が合わないときは、行の枠を等分する（Dart の lineFrom と同じ）。
    init(text: String, bounds: CGRect, chars: [CGRect]) {
        self.text = text
        self.bounds = bounds
        let count = text.count
        if chars.count == count {
            self.chars = Self.inLine(chars, bounds)
        } else {
            let step = bounds.width / CGFloat(max(1, count))
            self.chars = (0..<count).map {
                CGRect(x: bounds.minX + step * CGFloat($0), y: bounds.minY, width: step, height: bounds.height)
            }
        }
    }

    /// 行から外れた枠を、前の文字の右に細く置き直す。写真の読み取りでは、空白などの枠がページの隅
    /// （大きさ0）で返ることがあり、そのまま合わせると、言葉の枠が隅まで広がってしまう。
    private static func inLine(_ chars: [CGRect], _ bounds: CGRect) -> [CGRect] {
        guard bounds.width > 0, bounds.height > 0 else { return chars }
        // 傾いた行や、枠が少しはみ出した字は、そのまま使う。
        let near = bounds.insetBy(dx: -bounds.height, dy: -bounds.height)
        var out: [CGRect] = []
        for r in chars {
            if !r.isNull, near.contains(CGPoint(x: r.midX, y: r.midY)) {
                out.append(r)
            } else {
                let prev = out.last ?? CGRect(x: bounds.minX, y: bounds.minY, width: 0, height: bounds.height)
                out.append(CGRect(x: prev.maxX, y: prev.minY, width: 0, height: prev.height))
            }
        }
        return out
    }
}

/// ページ全体の文字の配置。行は読む順（上から下、同じ高さなら左から右）。
struct PageTextLayout: Equatable, Sendable {
    let lines: [TextLine]

    init(_ lines: [TextLine]) {
        self.lines = Self.readingOrder(lines)
    }

    var isEmpty: Bool { lines.isEmpty }
    var fullText: String { lines.map(\.text).joined(separator: "\n") }

    /// 今のアプリが家のサーバーに置く形（`txl-画像のキー` の blob。座標はページの大きさで割った 0〜1）を読む。
    init?(blob: Data, width: Double, height: Double) {
        guard let root = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              (root["v"] as? NSNumber)?.intValue == 1,
              let items = root["lines"] as? [Any]
        else { return nil }
        func rect(_ v: [Double], _ i: Int) -> CGRect {
            CGRect(x: v[i] * width, y: v[i + 1] * height, width: v[i + 2] * width, height: v[i + 3] * height)
        }
        var result: [TextLine] = []
        for item in items {
            guard let map = item as? [String: Any],
                  let text = map["t"] as? String,
                  let b = (map["b"] as? [NSNumber])?.map(\.doubleValue), b.count >= 4
            else { continue }
            let c = (map["c"] as? [NSNumber])?.map(\.doubleValue) ?? []
            let chars = stride(from: 0, to: c.count - 3, by: 4).map { rect(c, $0) }
            guard chars.count == text.count else { continue }
            result.append(TextLine(text: text, bounds: rect(b, 0), chars: chars))
        }
        self.init(result)
    }

    /// `query` に当たる所すべての枠（1行の中で見つかったものだけ）。全角・半角、大文字・小文字、空白の違いは見ない。
    func findAll(_ query: String) -> [CGRect] {
        let target = Array(SearchText.normalize(query))
        guard !target.isEmpty else { return [] }
        var result: [CGRect] = []
        for line in lines {
            // そろえた後の1文字ごとに、元の何文字目かを覚える。
            var owner: [Int] = []
            var text: [Character] = []
            for (i, glyph) in line.glyphs.enumerated() {
                let norm = SearchText.normalize(glyph)
                for ch in norm {
                    owner.append(i)
                    text.append(ch)
                }
            }
            var from = 0
            while let at = Self.index(of: target, in: text, from: from) {
                let first = owner[at], last = owner[at + target.count - 1]
                result.append(line.chars[first...last].reduce(CGRect.null) { $0.union($1) })
                from = at + target.count
            }
        }
        return result
    }

    nonisolated static func index(of target: [Character], in text: [Character], from: Int) -> Int? {
        guard !target.isEmpty, text.count >= target.count, from <= text.count - target.count else { return nil }
        var i = from
        while i <= text.count - target.count {
            if text[i] == target[0], Array(text[i..<(i + target.count)]) == target { return i }
            i += 1
        }
        return nil
    }

    private static func readingOrder(_ input: [TextLine]) -> [TextLine] {
        let sorted = input.sorted { $0.bounds.midY < $1.bounds.midY }
        var rows: [[TextLine]] = []
        for line in sorted {
            if let row = rows.last {
                let band = row.reduce(CGRect.null) { $0.union($1.bounds) }
                let overlap = min(band.maxY, line.bounds.maxY) - max(band.minY, line.bounds.minY)
                if overlap > min(band.height, line.bounds.height) * 0.5 {
                    rows[rows.count - 1].append(line)
                    continue
                }
            }
            rows.append([line])
        }
        return rows.flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
    }
}

extension StudyPage {
    private func extraString(_ key: String) -> String? {
        guard case .string(let value)? = extra[key] else { return nil }
        return value
    }

    /// 今のアプリが読み取って保存した、ページの文字（`txt`）。
    var extractedText: String? { extraString("txt") }
    /// 今のアプリが手書きを読み取って保存した文字。
    var handwrittenText: String? { extraString("handwrittenText") }
    /// 今のアプリが家のサーバーに置いた、文字の配置の blob のキー（`tlk`）。
    var textLayoutKey: String? { extraString("tlk") }
}

/// 検索結果の1ページ分。
struct NoteSearchHit: Equatable, Sendable {
    var pageIndex: Int
    var pageID: String
    /// 最初に当たった所の前後（見せる用）。
    var snippet: String
    /// 何か所当たったか。
    var count: Int
}

enum NoteSearch {
    /// ページで探す文字（読み取った文字・保存された文字・手書きの文字・テキストボックス）。Dart の _pageText と同じ順。
    nonisolated static func pageText(_ page: StudyPage, layout: PageTextLayout?) -> String {
        var parts: [String] = [layout?.fullText ?? "", page.extractedText ?? "", page.handwrittenText ?? ""]
        parts += page.textNotes.map(\.text)
        return parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
    }

    /// ページごとに数える。`onlyPage` を渡すと、そのページだけ。
    nonisolated static func search(
        _ query: String,
        pages: [StudyPage],
        layouts: [String: PageTextLayout],
        onlyPage: Int? = nil
    ) -> [NoteSearchHit] {
        let target = Array(SearchText.normalize(query))
        guard !target.isEmpty else { return [] }
        var hits: [NoteSearchHit] = []
        for (i, page) in pages.enumerated() {
            if let onlyPage, onlyPage != i { continue }
            let text = pageText(page, layout: layouts[page.id])
            guard !text.isEmpty else { continue }
            let normalized = Array(SearchText.normalize(text))
            var count = 0, first = -1, from = 0
            while let at = PageTextLayout.index(of: target, in: normalized, from: from) {
                if first < 0 { first = at }
                count += 1
                from = at + target.count
            }
            guard count > 0 else { continue }
            hits.append(NoteSearchHit(pageIndex: i, pageID: page.id, snippet: snippet(text, ratio: Double(first) / Double(normalized.count)), count: count))
        }
        return hits
    }

    /// 元の文字列の、だいたい同じ位置の前後を切り出す（そろえる前と後で長さが違うので割合で合わせる）。
    nonisolated static func snippet(_ text: String, ratio: Double) -> String {
        let compact = Array(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard !compact.isEmpty else { return "" }
        let center = Int((Double(compact.count) * ratio).rounded())
        let start = min(max(center - 18, 0), compact.count)
        let end = min(max(center + 30, 0), compact.count)
        return (start > 0 ? "…" : "") + String(compact[start..<end]) + (end < compact.count ? "…" : "")
    }

    /// 全体で `index` 番目（0始まり）の一致が、どの結果の何番目か。
    nonisolated static func locate(_ index: Int, in hits: [NoteSearchHit]) -> (hit: Int, within: Int)? {
        var rest = index
        for (i, hit) in hits.enumerated() {
            if rest < hit.count { return (i, rest) }
            rest -= hit.count
        }
        return nil
    }

    /// 次（前）の一致。端まで来たら反対側へ回る。まだ選んでいなければ先頭（末尾）から。
    nonisolated static func step(from current: Int?, by delta: Int, total: Int) -> Int? {
        guard total > 0 else { return nil }
        guard let current else { return delta > 0 ? 0 : total - 1 }
        return ((current + delta) % total + total) % total
    }

    /// ページの上で光らせる枠（画像座標）。読み取った文字の中の一致と、一致を含むテキストボックスの枠。
    nonisolated static func highlightRects(_ query: String, page: StudyPage, layout: PageTextLayout?) -> [CGRect] {
        let target = SearchText.normalize(query)
        guard !target.isEmpty else { return [] }
        var rects = layout?.findAll(query) ?? []
        for note in page.textNotes where SearchText.normalize(note.text).contains(target) {
            rects.append(note.rect)
        }
        return rects
    }
}
