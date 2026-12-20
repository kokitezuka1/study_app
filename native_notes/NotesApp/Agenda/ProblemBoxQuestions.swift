import Foundation

/// 問題の文（problems_md）を、1問ずつに分け、選択肢があればそれを拾う。
/// 選択肢がある問題は、アプリでボタンにして選ぶ（書かずに押すだけで答えられる）。
struct ProblemBoxQuestion: Equatable, Sendable {
    /// 問題の番号の呼び名（「問1」「(2)」など）。分けられなければ空。
    var label: String
    var text: String
    /// 選択肢（記号と中身）。2つ以上あるときだけ入る。
    var choices: [Choice]

    struct Choice: Equatable, Sendable {
        /// 記号（ア・A・① など）。答えにはこれを書く。
        var mark: String
        /// 記号のあとの中身（短く切ったもの）。
        var body: String
        var buttonTitle: String { body.isEmpty ? mark : "\(mark)  \(body)" }
    }

    var hasChoices: Bool { choices.count >= 2 }
}

enum ProblemBoxQuestions {
    /// 問題の頭（行の初め）。問1・(1)・（1）・1. ・1) ・Q1。
    private static let headPattern = #"^\s*(?:#+\s*)?(?:\*\*)?(問\s*[0-9０-９]+|[\(（][0-9０-９]+[\)）]|[0-9０-９]+\s*[\.．\)）]|Q\s*[0-9]+)"#

    /// 選択肢の記号の並び（どれか1種類だけ使う）。
    private static let markSets: [[String]] = [
        ["ア", "イ", "ウ", "エ", "オ", "カ", "キ", "ク"],
        ["①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧"],
        ["A", "B", "C", "D", "E", "F"],
        ["a", "b", "c", "d", "e", "f"],
    ]

    static func parse(_ markdown: String) -> [ProblemBoxQuestion] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [(label: String, lines: [String])] = []
        var intro: [String] = []
        let head = try? NSRegularExpression(pattern: headPattern)
        for line in lines {
            let range = NSRange(line.startIndex..., in: line)
            if let m = head?.firstMatch(in: line, range: range), let r = Range(m.range(at: 1), in: line) {
                // 数字で選ぶ選択肢（「1) りんご」）は問題の頭として扱う（数字の選択肢はボタンにしない）。
                let label = String(line[r]).replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " .．"))
                blocks.append((label, [line]))
            } else if blocks.isEmpty {
                intro.append(line)
            } else {
                blocks[blocks.count - 1].lines.append(line)
            }
        }
        if blocks.isEmpty {
            return [ProblemBoxQuestion(label: "", text: clean(markdown), choices: choices(in: markdown))]
        }
        return blocks.map { block in
            let text = block.lines.joined(separator: "\n")
            return ProblemBoxQuestion(label: block.label, text: clean(text), choices: choices(in: text))
        }
    }

    /// 文の中の選択肢。記号の並びのうち、2つ以上が順に見つかった最初のもの。
    static func choices(in text: String) -> [ProblemBoxQuestion.Choice] {
        for marks in markSets {
            var found: [(mark: String, range: Range<String.Index>)] = []
            var searchFrom = text.startIndex
            for mark in marks {
                guard let r = findMark(mark, in: text, from: searchFrom) else { break }
                found.append((mark, r))
                searchFrom = r.upperBound
            }
            guard found.count >= 2 else { continue }
            var out: [ProblemBoxQuestion.Choice] = []
            for (i, item) in found.enumerated() {
                let end = i + 1 < found.count ? found[i + 1].range.lowerBound : (text[item.range.upperBound...].firstIndex(of: "\n") ?? text.endIndex)
                var body = String(text[item.range.upperBound..<end])
                if let nl = body.firstIndex(of: "\n") { body = String(body[..<nl]) }
                body = clean(body).trimmingCharacters(in: CharacterSet(charactersIn: " 　.．、,:：)）\t/／|｜"))
                if body.count > 40 { body = String(body.prefix(40)) + "…" }
                out.append(.init(mark: item.mark, body: body))
            }
            return out
        }
        return []
    }

    /// 記号が「選択肢の記号」として置かれているところ（前が行の初め・空白・かっこ、後ろが区切り）。
    private static func findMark(_ mark: String, in text: String, from: String.Index) -> Range<String.Index>? {
        var start = from
        while let r = text.range(of: mark, range: start..<text.endIndex) {
            let beforeOK: Bool = {
                guard r.lowerBound > text.startIndex else { return true }
                let c = text[text.index(before: r.lowerBound)]
                return c.isWhitespace || "(（[［【|｜/／・".contains(c)
            }()
            let after = r.upperBound < text.endIndex ? text[r.upperBound] : " "
            let isCircled = mark.unicodeScalars.first.map { (0x2460...0x2473).contains($0.value) } ?? false
            let afterOK = isCircled || ".．、:：)）]］】 　\t".contains(after)
            if beforeOK && afterOK {
                // かっこで始まる「(ア)」は、かっこごと記号の範囲にする。
                return r
            }
            start = r.upperBound
        }
        return nil
    }

    /// 書式の印（** や # など）を外した、読むための文。
    static func clean(_ markdown: String) -> String {
        var s = markdown
        for token in ["**", "__", "`"] { s = s.replacingOccurrences(of: token, with: "") }
        s = s.replacingOccurrences(of: #"(?m)^\s*#+\s*"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 1問ずつの答えを、採点に出す1つの文にまとめる（「問1: ア」のように）。
    static func answerText(_ questions: [ProblemBoxQuestion], answers: [Int: String]) -> String {
        if questions.count == 1 && questions[0].label.isEmpty {
            return answers[0]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return questions.indices.compactMap { i -> String? in
            let a = answers[i]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !a.isEmpty else { return nil }
            let name = questions[i].label.isEmpty ? "\(i + 1)" : questions[i].label
            return "\(name): \(a)"
        }.joined(separator: "\n")
    }
}
