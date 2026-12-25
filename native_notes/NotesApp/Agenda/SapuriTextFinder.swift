import Foundation
import PDFKit

/// スタサプの講座に対応する専用テキスト（ノートアプリに入っている「[新版] ベーシックレベル漢文-テキスト」など）を探し、
/// その講のページを見つける（12/22 本人「スタサプに対応しとるノート（専用のテキスト）のボタンを付けて」）。
///
/// - テキストは、題名に「テキスト」があるノート。講座の名前（題名・呼び名）と、記号・「新版」を除いて比べる。
/// - 講のページは、テキストが PDF から作ったノートなら、PDF の文字で「第n講」を探す（目次のページは飛ばす）。
enum SapuriTextFinder {
    struct Candidate: Sendable {
        var id: String
        var title: String
        var updatedAt: Date
    }

    /// 比べるための題名（全角→半角、記号・「新版」「テキスト」を除く）。
    nonisolated static func normalized(_ s: String) -> String {
        var t = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
        for word in ["新版", "テキスト", "ﾃｷｽﾄ", "スタサプ", "ｽﾀｻﾌﾟ"] { t = t.replacingOccurrences(of: word, with: "") }
        let drop = CharacterSet(charactersIn: "[]【】<>＜＞〈〉《》()（）-‐－―_・･ 　/／,，.。&＆:：")
        return String(String.UnicodeScalarView(t.unicodeScalars.filter { !drop.contains($0) })).lowercased()
    }

    /// 2つの文字列に共通する、いちばん長い続きの文字数。
    nonisolated static func longestCommon(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: y.count + 1)
        var best = 0
        for i in 1...x.count {
            var cur = [Int](repeating: 0, count: y.count + 1)
            for j in 1...y.count where x[i - 1] == y[j - 1] {
                cur[j] = prev[j - 1] + 1
                best = max(best, cur[j])
            }
            prev = cur
        }
        return best
    }

    /// 講座の名前に合うテキスト。合うものが無ければ nil。
    nonisolated static func bestText(names: [String], candidates: [Candidate]) -> Candidate? {
        let keys = names.map(normalized).filter { $0.count >= 2 }
        guard !keys.isEmpty else { return nil }
        var best: (Candidate, Int)?
        for c in candidates where c.title.contains("テキスト") {
            let t = normalized(c.title)
            var score = 0
            for k in keys {
                if t.contains(k) {
                    score = max(score, k.count * 2)
                } else if k.contains(t), t.count >= 2 {
                    score = max(score, t.count * 2)
                } else {
                    let common = longestCommon(t, k)
                    if common >= 3 { score = max(score, common) }
                }
            }
            guard score >= 4 else { continue }
            if let current = best, current.1 > score || (current.1 == score && current.0.updatedAt >= c.updatedAt) { continue }
            best = (c, score)
        }
        return best?.0
    }

    /// 「漢文スタサプ第1講」などから講の番号。
    nonisolated static func lectureNumber(in text: String) -> Int? {
        let t = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        guard let r = t.range(of: "第\\s*([0-9]+)\\s*講", options: .regularExpression) else { return nil }
        let digits = t[r].filter(\.isNumber)
        return Int(digits)
    }

    /// PDF で「第n講」が出てくるページ（0から）。目次らしいページ（「第x講」が3つ以上）は飛ばす。無ければ nil。
    nonisolated static func pdfPageIndex(of lecture: Int, pdfURL: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: pdfURL.path), let pdf = PDFDocument(url: pdfURL) else { return nil }
        let pattern = "第\\s*\(lecture)\\s*講"
        var firstAny: Int?
        for i in 0..<pdf.pageCount {
            guard let raw = pdf.page(at: i)?.string, !raw.isEmpty else { continue }
            let text = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
            guard text.range(of: pattern, options: .regularExpression) != nil else { continue }
            if firstAny == nil { firstAny = i }
            let all = (try? NSRegularExpression(pattern: "第\\s*[0-9]+\\s*講"))?
                .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
            if all < 3 { return i }
        }
        return firstAny
    }

    /// pdfPageIndex と同じ。見つけた答えをこの端末に覚え、同じ PDF なら次からは探さない（見つからなかったことは覚えない）。
    nonisolated static func rememberedPDFPageIndex(of lecture: Int, noteID: String, pdfURL: URL,
                                                   defaults: UserDefaults = .standard) -> Int? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: pdfURL.path))?[.size] as? NSNumber else { return nil }
        let storeKey = "sapuri.lecturePages"
        let key = "\(noteID)#\(lecture)#\(size.int64Value)"
        if let page = (defaults.dictionary(forKey: storeKey)?[key] as? NSNumber)?.intValue { return page }
        guard let page = pdfPageIndex(of: lecture, pdfURL: pdfURL) else { return nil }
        var all = defaults.dictionary(forKey: storeKey) ?? [:]
        all[key] = page
        defaults.set(all, forKey: storeKey)
        return page
    }

    /// PDF のページ番号を、ノートのページの並びの番号にする（PDF から作ったノートの対応表で）。
    nonisolated static func notePageIndex(pdfIndex: Int, pageMap: [String: Int], pageIDs: [String]) -> Int? {
        pageIDs.firstIndex { pageMap[$0] == pdfIndex }
    }
}
