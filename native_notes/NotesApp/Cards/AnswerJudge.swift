import Foundation

// 書いて答えたときの照らし合わせと、選択問題の正解の番号（今のアプリの answer_pad.dart・flashcards_screen.dart と同じ決まり）。
// 長さと似ている度合いは、今のアプリと同じく UTF-16 の数で数える。

enum AnswerJudge {
    /// 手書きを読んだ文字が、カードの答えと合っていそうか（自信がなければ nil）。
    static func judge(written: String, answer: String) -> Bool? {
        let w = normalize(written)
        if w.isEmpty { return nil }
        let candidates = self.candidates(answer)
        if candidates.isEmpty { return nil }
        let wCount = w.utf16.count
        for c in candidates where !c.isEmpty {
            if w == c { return true }
            let cCount = c.utf16.count
            if cCount >= 3, wCount >= 3 {
                if w.contains(c) { return true }
                if c.contains(w), wCount >= Int((Double(cCount) * 0.7).rounded(.up)) { return true }
                if similarity(w, c) >= 0.8 { return true }
            }
        }
        return false
    }

    /// 書き方のゆれをそろえる（全角→半角、①→1、記号・空白を取る、小文字）。
    static func normalize(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            var v = scalar.value
            if v >= 0xFF01, v <= 0xFF5E { v -= 0xFEE0 }
            if v >= 0x2460, v <= 0x2473 {
                out += String(v - 0x2460 + 1)
                continue
            }
            guard let u = Unicode.Scalar(v) else { continue }
            if removed.contains(u) || u.properties.isWhitespace { continue }
            out += String(u).lowercased()
        }
        return out
    }

    private static let removed: Set<Unicode.Scalar> = Set(
        "、。，．,.!?！？・'\"“”‘’「」『』()（）[]［］〈〉【】:：;；-ー―~〜_/／".unicodeScalars
    )

    // 中身を変えない正規表現なので、どこから読んでも安全。
    nonisolated(unsafe) private static let splitter = try! NSRegularExpression(pattern: #"[/／、,;；]|または|\bor\b"#)
    nonisolated(unsafe) private static let numbered = try! NSRegularExpression(pattern: #"^\s*([①-⑳]|\d+)[\s.．)）]*(.*)$"#,
                                                                               options: [.dotMatchesLineSeparators])
    nonisolated(unsafe) private static let note = try! NSRegularExpression(pattern: #"[（(][^）)]*[）)]"#)
    nonisolated(unsafe) private static let leadingNumber = try! NSRegularExpression(pattern: #"^(\d+)[\s.．)）]"#)

    /// 答えとして認める書き方の候補（並びは問わない）。
    static func candidates(_ answer: String) -> Set<String> {
        var out: Set<String> = []
        // 括弧の中の補足（「（to を削る）」など）を除いたもの。
        let core = replace(note, in: answer, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        for base in Set([answer, core]) {
            out.insert(normalize(base))
            for piece in split(splitter, base) { out.insert(normalize(piece)) }
            // 「③ go」→「3」と「go」。
            let ns = base as NSString
            if let m = numbered.firstMatch(in: base, range: NSRange(location: 0, length: ns.length)) {
                out.insert(normalize(ns.substring(with: m.range(at: 1))))
                let rest = ns.substring(with: m.range(at: 2))
                if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.insert(normalize(rest)) }
            }
        }
        out.remove("")
        return out
    }

    /// 選択問題の正解の番号（0から）。答えが「③ go」「3. go」、または選択肢と同じ文字のとき。
    static func correctChoice(_ card: Flashcard) -> Int? {
        guard !card.choices.isEmpty else { return nil }
        let a = card.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = a.unicodeScalars.first else { return nil }
        if first.value >= 0x2460, first.value <= 0x2473 { return Int(first.value - 0x2460) }
        let ns = a as NSString
        if let m = leadingNumber.firstMatch(in: a, range: NSRange(location: 0, length: ns.length)),
           let n = Int(ns.substring(with: m.range(at: 1))) {
            return n - 1
        }
        return card.choices.firstIndex { $0.trimmingCharacters(in: .whitespacesAndNewlines) == a }
    }

    /// 2つの文字列の似ている度合い（0〜1、編集距離から）。
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a.utf16), y = Array(b.utf16)
        let n = x.count, m = y.count
        if max(n, m) == 0 { return 1 }
        var prev = Array(0...m)
        if n > 0, m > 0 {
            for i in 1...n {
                var cur = [Int](repeating: 0, count: m + 1)
                cur[0] = i
                for j in 1...m {
                    let cost = x[i - 1] == y[j - 1] ? 0 : 1
                    cur[j] = min(cur[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost)
                }
                prev = cur
            }
        } else {
            prev[m] = max(n, m)
        }
        return 1 - Double(prev[m]) / Double(max(n, m))
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }

    private static func split(_ re: NSRegularExpression, _ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var start = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: start, length: m.range.location - start)))
            start = m.range.location + m.range.length
        }
        out.append(ns.substring(from: start))
        return out
    }
}
