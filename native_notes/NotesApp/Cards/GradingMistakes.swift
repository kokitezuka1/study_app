import Foundation

// 採点で×だった問題を、単語帳の束「(教科)の間違えた問題」に入れる（今のアプリの「採点で×だった問題」の束と同じ形）。
// 今のアプリでは家のサーバーが採点のあとに束を作っていたが、ここでは採点の結果（問題1件の result.items）から
// 端末の中で作る（家のサーバーにつながっていなくても、届いた採点の結果から入れられる）。
// - 束の id は `grading-<教科>`（教科が無ければ `grading-general`。覚え具合のキーが「:」で区切られるので「:」は入れない）
// - 目次は mistakes: true・style qa・source grading・部分は `main`（ラベル「採点で×だった問題」）
// - カードの id は `束:<問題の id>:<番号>`、no は問題の番号、表は問題の名前と番号（問題文が読めればその文）、
//   裏は模範解答・直した答え（無ければ解答の文から）、ポイントは講評・ミス・弱点。dueFrom は次の日（次の日から復習）
// 同じ id のカードは入れ直さない（覚え具合はそのまま）。

enum GradingMistakes {
    static let part = "main"
    static let partLabel = "採点で×だった問題"

    /// 束の id（教科ごと）。
    static func deckID(subject: String) -> String {
        let cleaned = subject.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        return cleaned.isEmpty ? "grading-general" : "grading-\(cleaned)"
    }

    static func deckTitle(subject: String) -> String {
        let s = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "間違えた問題" : "\(s)の間違えた問題"
    }

    /// 採点で×だった問題（correct が false と書かれたもの）。
    static func wrongItems(of assignment: Assignment) -> [[String: JSONValue]] {
        assignment.resultItems.filter { $0["correct"]?.boolValue == false }
    }

    /// 文字の項目（null や空は ""）。
    private static func text(_ value: JSONValue?) -> String {
        guard let value, value != .null else { return "" }
        if case .array = value { return "" }
        if case .object = value { return "" }
        return value.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Markdown の問題文・解答文から、番号 no の所を取り出す（見つからなければ ""）。
    /// 番号で始まる行（「1」「1.」「(1)」「（1）」「問1」「[1]」など）から、空の行か次の番号の行の手前まで（最大6行・300文字）。
    static func section(no: String, in markdown: String) -> String {
        let n = no.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !markdown.isEmpty else { return "" }
        let lines = PlainMarkdown.plain(markdown).components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { startsWithNumber(n, $0) }) else { return "" }
        var out: [String] = []
        for (offset, line) in lines[start...].enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if offset > 0 {
                if t.isEmpty || startsWithAnyNumber(t) { break }
            }
            out.append(t)
            if out.count >= 6 { break }
        }
        return String(out.joined(separator: "\n").prefix(300))
    }

    private static let numberMarker = #"^(問\s*|Q\s*|\(|（|\[|【)?"#

    private static func startsWithNumber(_ no: String, _ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let escaped = NSRegularExpression.escapedPattern(for: no)
        let pattern = numberMarker + escaped + #"(\)|）|\]|】|\.|．|、|:|：|\s|$)"#
        return t.range(of: pattern, options: .regularExpression) != nil
    }

    private static func startsWithAnyNumber(_ line: String) -> Bool {
        line.range(of: numberMarker + #"[0-9０-９]+(\)|）|\]|】|\.|．|、|:|：|\s|$)"#, options: .regularExpression) != nil
    }

    /// 問題1件の×だった問題を、カードにする（純粋な関数）。
    static func cards(for assignment: Assignment, deckID: String, dueFrom: String) -> [Flashcard] {
        let title = assignment.displayTitle
        return wrongItems(of: assignment).enumerated().map { index, item -> Flashcard in
            let no = text(item["no"])
            let label = no.isEmpty ? "\(index + 1)" : no
            let prompt = section(no: no, in: assignment.problemsText)
            let tag = text(item["tag"])
            var front = "\(title)  \(label)"
            if !prompt.isEmpty {
                front += "\n" + prompt
            } else if !tag.isEmpty {
                front += "（\(tag)）"
            }
            let model = text(item["model"])
            let corrected = text(item["corrected"])
            var answer = !model.isEmpty ? model : corrected
            if answer.isEmpty { answer = section(no: no, in: assignment.answersText) }
            if answer.isEmpty { answer = "（解答はプリント・ノートで確かめる）" }
            var points: [String] = []
            let comment = text(item["comment"])
            if !comment.isEmpty { points.append(comment) }
            let review = text(item["review"])
            if !review.isEmpty, review != comment { points.append(review) }
            let mistakes = (item["mistakes"]?.arrayValue ?? []).compactMap(\.objectValue).map { m -> String in
                let note = text(m["note"])
                return "× \(text(m["wrong"])) → ○ \(text(m["right"]))" + (note.isEmpty ? "" : "（\(note)）")
            }
            points.append(contentsOf: mistakes)
            // 問題文を表に出したときは、弱点は表に無いのでポイントに書く。
            if !tag.isEmpty, !prompt.isEmpty { points.append("弱点: \(tag)") }
            let serial = String(index + 1)
            return Flashcard(
                id: "\(deckID):\(assignment.assignmentId):\(no.isEmpty ? serial : cardKey(no))",
                front: front, answer: answer, no: label, page: 0, part: part, kind: "qa",
                point: points.joined(separator: "\n"), dueFrom: dueFrom
            )
        }
    }

    /// カードの id に入れる番号（空白と「:」を除く）。
    private static func cardKey(_ no: String) -> String {
        no.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
    }

    /// 今ある束に足す（同じ id は入れない）。
    static func merge(existing: [Flashcard], new: [Flashcard]) -> (cards: [Flashcard], added: [String]) {
        var seen = Set(existing.map(\.id))
        var added: [Flashcard] = []
        for card in new where seen.insert(card.id).inserted {
            added.append(card)
        }
        return (existing + added, added.map(\.id))
    }

    /// 束の目次（今のアプリの「採点で×だった問題」の束と同じ形）。
    static func deckInfo(subject: String, count: Int, now: Date) -> DeckInfo {
        var info = DeckInfo(
            id: deckID(subject: subject), title: deckTitle(subject: subject), subject: subject, style: "qa",
            mistakes: true, count: count,
            parts: [DeckPart(part: part, from: 0, to: max(0, count - 1), by: "part", count: count, title: partLabel)]
        )
        info.extra = [
            "source": .string("grading"),
            "updated": .string(NoteJSON.formatUTC(now)),
        ]
        return info
    }

    /// 次の日（YYYY-MM-DD）。
    static func nextDay(after now: Date, calendar: Calendar = .current) -> String {
        let next = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        return CardDates.dateKey(next, calendar: calendar)
    }

    /// 入れた結果。
    struct Result: Equatable, Sendable {
        var deckID: String
        var deckTitle: String
        var added: Int
        /// もう入っていて入れなかった数。
        var skipped: Int
    }

    /// 問題1件の×だった問題を、教科の束に入れる。
    @MainActor
    @discardableResult
    static func add(_ assignment: Assignment, to store: CardStore, now: Date = Date()) -> Result {
        let id = deckID(subject: assignment.subject)
        let title = store.decks[id]?.title ?? deckTitle(subject: assignment.subject)
        let made = cards(for: assignment, deckID: id, dueFrom: nextDay(after: now))
        let existing = store.cardsOf(id).filter { $0.part == part }
        let merged = merge(existing: existing, new: made)
        if !merged.added.isEmpty {
            var info = deckInfo(subject: assignment.subject, count: merged.cards.count, now: now)
            info.title = title
            store.setDeck(info, cards: merged.cards)
        }
        return Result(deckID: id, deckTitle: title, added: merged.added.count, skipped: made.count - merged.added.count)
    }
}
