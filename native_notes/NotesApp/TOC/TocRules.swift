import Foundation

// ページの文字から「見出しの候補」を拾う規則（端末の中だけ・無料）。今のアプリの toc_rules.dart と同じ規則。
// 第N章/編/部/節、Chapter/Unit/Lesson N、「1.」「1-2」「(1)」「Ⅰ」で始まる行、
// ページの上の方にある、周りより大きい文字の行。

/// 文字認識した1行（目次づくり用）。位置・高さは 0〜1 の正規化値で、上が 0。
struct OcrTextLine: Equatable, Sendable {
    var text: String
    var top: Double
    var height: Double
}

/// 見出しの候補（行の文字と、規則から見た水準・点数）。
struct HeadingCandidate: Equatable, Sendable {
    var text: String
    /// 1=章、2=節。
    var level: Int
    /// 大きいほど見出しらしい。
    var score: Int
}

enum TocRules {
    /// 1ページに残す候補の数。
    static let maxPerPage = 3

    private static let kanjiNum = "0-9０-９一二三四五六七八九十百"

    private static func regex(_ pattern: String, ignoreCase: Bool = false) -> NSRegularExpression {
        // 決まった文字列から作るので、作れないことはない。
        try! NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    nonisolated(unsafe) private static let bigUnit = regex("^第\\s*[\(kanjiNum)]+\\s*(章|編|部|講|課|回)")
    nonisolated(unsafe) private static let section = regex("^第\\s*[\(kanjiNum)]+\\s*節")
    nonisolated(unsafe) private static let english = regex("^(chapter|unit|lesson|part|module|week)\\s*[0-9ivx]+\\b", ignoreCase: true)
    nonisolated(unsafe) private static let englishSection = regex("^section\\s*[0-9]+\\b", ignoreCase: true)
    nonisolated(unsafe) private static let dotted = regex("^[0-9０-９]+\\s*[-.．－][0-9０-９]+(\\s|[.．、:：)）]|$)")
    nonisolated(unsafe) private static let numbered = regex("^[0-9０-９]{1,2}\\s*[.．、)）]\\s*\\S")
    nonisolated(unsafe) private static let paren = regex("^[（(][0-9０-９]{1,2}[)）]\\s*\\S")
    nonisolated(unsafe) private static let roman = regex("^([ⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩⅪⅫ]+|[IVX]{1,4}\\.)\\s*[.．、]?\\s*\\S")
    nonisolated(unsafe) private static let onlyDigits = regex("^[\\s0-9０-９\\-–—./・:：]+$")
    nonisolated(unsafe) private static let whitespace = regex("\\s+")

    private static func matches(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Dart の `String.length` と同じ数え方（UTF-16 の数）。
    static func length(_ s: String) -> Int { s.utf16.count }

    static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 行が見出しの書き出しなら（水準, 点数）。そうでなければ nil。
    static func pattern(of raw: String) -> (level: Int, score: Int)? {
        let line = trim(raw)
        let n = length(line)
        if n < 2 || n > 60 { return nil }
        if matches(onlyDigits, line) { return nil }
        if matches(bigUnit, line) { return (1, 100) }
        if matches(section, line) { return (2, 90) }
        if matches(english, line) { return (1, 95) }
        if matches(englishSection, line) { return (2, 85) }
        // 長い文は見出しではない（番号つきの箇条書きの本文を避ける）。
        if n > 30, line.hasSuffix("。") || line.hasSuffix(".") { return nil }
        if matches(dotted, line) { return (2, 70) }
        if matches(roman, line) { return (1, 65) }
        if matches(numbered, line), n <= 40 { return (1, 55) }
        if matches(paren, line), n <= 40 { return (2, 45) }
        return nil
    }

    /// 文字だけ（位置のない）のページ本文から、見出しの書き出しの行を拾う。
    static func fromText(_ text: String) -> [HeadingCandidate] {
        var out: [HeadingCandidate] = []
        for raw in text.components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
            let line = trim(raw)
            if let p = pattern(of: line) {
                out.append(HeadingCandidate(text: line, level: p.level, score: p.score))
            }
        }
        return out
    }

    /// 文字認識の行（位置・高さつき）から候補を拾う。
    /// 規則の行に加えて、ページの上の方で、行の高さの中央値の `bigRatio` 倍以上の短い行を足す。
    static func fromLines(_ lines: [OcrTextLine], bigRatio: Double = 1.35, topLimit: Double = 0.45) -> [HeadingCandidate] {
        var out: [HeadingCandidate] = []
        var seen: Set<String> = []
        var median: Double?
        if lines.count >= 3 {
            let heights = lines.map(\.height).sorted()
            median = heights[heights.count / 2]
        }
        for line in lines {
            let text = trim(line.text)
            let p = pattern(of: text)
            let level = p?.level ?? 1
            var score = p?.score ?? 0
            if let m = median, m > 0 {
                let ratio = line.height / m
                let n = length(text)
                if ratio >= bigRatio, line.top <= topLimit, n >= 2, n <= 40, !matches(onlyDigits, text) {
                    let big = 80 + Int(min(max((ratio - bigRatio) * 10, 0), 15).rounded())
                    if big > score { score = big }
                }
            }
            if score > 0, seen.insert(normalize(text)).inserted {
                out.append(HeadingCandidate(text: text, level: level, score: score))
            }
        }
        return top(out)
    }

    /// 点数の高い順に `maxPerPage` 個まで選び、ページの中の並びに戻す（同じ点数は前にあるほうを残す）。
    static func top(_ all: [HeadingCandidate]) -> [HeadingCandidate] {
        guard all.count > maxPerPage else { return all }
        let ranked = all.indices.sorted { a, b in
            all[a].score != all[b].score ? all[a].score > all[b].score : a < b
        }
        let keep = Set(ranked.prefix(maxPerPage))
        return all.indices.filter { keep.contains($0) }.map { all[$0] }
    }

    /// 見出しの文字から、章か節かの水準（規則に当たらなければ 1）。
    static func levelOf(_ text: String) -> Int {
        pattern(of: text)?.level ?? 1
    }

    /// 比べるための正規化（空白を除き、小文字にする）。
    static func normalize(_ s: String) -> String {
        whitespace.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "").lowercased()
    }

    // MARK: ページ

    /// 端末で読んだ文字の配置を、目次づくりの行（0〜1 の位置・高さ、上から下）にする。
    static func ocrLines(_ layout: PageTextLayout, pageHeight: Double) -> [OcrTextLine] {
        guard pageHeight > 0 else { return [] }
        return layout.lines
            .map { OcrTextLine(text: $0.text, top: Double($0.bounds.minY) / pageHeight, height: Double($0.bounds.height) / pageHeight) }
            .sorted { $0.top < $1.top }
    }

    /// ページの印刷の文字。保存された `txt` があればそれ、無ければ端末で読んだ配置の文字。
    static func printedText(_ page: StudyPage, layout: PageTextLayout?) -> String? {
        if let text = page.extractedText { return text }
        guard let layout, !layout.isEmpty else { return nil }
        return layout.fullText
    }

    /// ページの本文（印刷の文字・手書き・テキストボックス）をまとめた文字列。
    static func pageText(_ page: StudyPage, layout: PageTextLayout? = nil) -> String {
        var parts: [String] = []
        if let printed = printedText(page, layout: layout), !trim(printed).isEmpty { parts.append(trim(printed)) }
        if let hand = page.handwrittenText, !trim(hand).isEmpty { parts.append(trim(hand)) }
        for note in page.textNotes where !trim(note.text).isEmpty {
            parts.append(trim(note.text))
        }
        return parts.joined(separator: "\n")
    }

    /// 保存された見出しの候補（`hd`）。無ければ、端末で読んだ配置の行から拾う（今のアプリの文字集めと同じ規則）。
    static func storedHeadings(_ page: StudyPage, layout: PageTextLayout?) -> [String] {
        if let saved = page.headings { return saved }
        guard page.extractedText == nil, let layout, !layout.isEmpty else { return [] }
        return fromLines(ocrLines(layout, pageHeight: page.imageHeight)).map(\.text)
    }

    /// ページの見出しの候補（最大 `maxPerPage`）。保存済みの候補（印刷の文字の認識で拾ったもの）を先に、
    /// 手書き・テキストボックス・印刷の文字の規則の行を足す。
    static func candidates(of page: StudyPage, layout: PageTextLayout? = nil) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        func add(_ s: String) {
            let t = trim(s)
            if t.isEmpty || out.count >= maxPerPage { return }
            if seen.insert(normalize(t)).inserted { out.append(t) }
        }
        for heading in storedHeadings(page, layout: layout) { add(heading) }
        // 端末で読んだ配置は手書きの行も含むので、手書きの文字が保存されていれば印刷の文字は保存された分だけを使う。
        let printed = page.extractedText ?? (page.handwrittenText == nil ? printedText(page, layout: layout) : nil) ?? ""
        let sources = [page.handwrittenText ?? ""] + page.textNotes.map(\.text) + [printed]
        for source in sources {
            for candidate in fromText(source) { add(candidate.text) }
        }
        // テキストボックスで、ほかより明らかに大きい文字の短い1行。
        if out.count < maxPerPage, page.textNotes.count >= 2 {
            let sizes = page.textNotes.map(\.fontSize).sorted()
            let median = sizes[sizes.count / 2]
            for note in page.textNotes {
                let first = trim(trim(note.text).components(separatedBy: "\n").first ?? "")
                let n = length(first)
                if median > 0, note.fontSize >= median * 1.4, n >= 2, n <= 40 {
                    add(first)
                }
            }
        }
        return out
    }
}
