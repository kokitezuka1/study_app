import Foundation

// ノートの AI 問題（`aiQuizzes`）を解く時の選び方・採点・記録。
// 記録は今のアプリの recordAiAnswer と同じ項目（ok・ng・lw・at）に書くので、
// 苦手の記録（Cards/WeakPoints.swift の AiQuizRecord）と次の問題づくりがそのまま読む。
// 画面から切り離した値なので単体テストする。

enum AIQuizPractice {
    /// まとめて解く時の選び方。
    enum Scope: CaseIterable, Sendable {
        /// 全部（新しいセットから）。
        case all
        /// 1回でもまちがえた問題（苦手の度合いの高い順）。
        case weak
        /// まだ1回も答えていない問題。
        case unanswered

        var title: String {
            switch self {
            case .all: "全部を解く"
            case .weak: "まちがえた問題だけ"
            case .unanswered: "まだ解いていない問題"
            }
        }

        var symbol: String {
            switch self {
            case .all: "list.bullet.rectangle"
            case .weak: "exclamationmark.triangle"
            case .unanswered: "circle.dashed"
            }
        }
    }

    /// 答えた数などのまとめ。
    struct Summary: Equatable, Sendable {
        /// 問題の数。
        var total = 0
        /// 1回でも答えた問題の数。
        var answered = 0
        /// 正解した回数の合計。
        var correct = 0
        /// 答えた回数の合計。
        var attempts = 0
        /// 1回でもまちがえた問題の数（苦手の記録と同じ数え方）。
        var weak = 0

        var unanswered: Int { total - answered }
        /// 正答率（0〜1）。まだ答えていなければ nil。
        var accuracy: Double? { attempts == 0 ? nil : Double(correct) / Double(attempts) }
    }

    /// セットを並べた順（新しいセットが先）に、問題を1つずつ（同じ id は最初の1つだけ）。
    static func allItems(_ batches: [AIQuizBatch]) -> [AIQuizItem] {
        var seen: Set<String> = []
        return batches.flatMap(\.items).filter { seen.insert($0.id).inserted }
    }

    static func items(_ batches: [AIQuizBatch], scope: Scope) -> [AIQuizItem] {
        let all = allItems(batches)
        switch scope {
        case .all:
            return all
        case .unanswered:
            return all.filter { $0.correctCount + $0.wrongCount == 0 }
        case .weak:
            let weak = all.enumerated().filter { WeakPointScore.isWeak(wrong: $0.element.wrongCount) }
            return weak.sorted { a, b in
                let sa = score(a.element)
                let sb = score(b.element)
                if sa != sb { return sa > sb }
                return a.offset < b.offset
            }.map { $0.element }
        }
    }

    /// 苦手の度合い（苦手の記録の並べ方と同じ）。
    static func score(_ item: AIQuizItem) -> Double {
        WeakPointScore.score(wrong: item.wrongCount, correct: item.correctCount, lastWrong: item.lastWrong)
    }

    static func summary(_ items: [AIQuizItem]) -> Summary {
        var s = Summary()
        for item in items {
            s.total += 1
            let n = item.correctCount + item.wrongCount
            if n > 0 { s.answered += 1 }
            s.correct += item.correctCount
            s.attempts += n
            if WeakPointScore.isWeak(wrong: item.wrongCount) { s.weak += 1 }
        }
        return s
    }

    /// 4択の採点（選んだ番号が正解の番号か）。範囲外の番号はまちがい。
    static func isCorrect(_ item: AIQuizItem, choice: Int) -> Bool {
        choice >= 0 && choice < item.choices.count && choice == item.correctIndex
    }

    /// 答えをノートに記録する（どのセットの問題でも）。見つからなければノートは変えない。
    @discardableResult
    static func record(itemID: String, correct: Bool, in document: inout StudyDocument, now: Date = Date()) -> AIQuizItem? {
        AIStudyRecords.recordQuizAnswer(itemID: itemID, correct: correct, in: &document, now: now)
    }

    /// 「正答 3/5・苦手 1」のような短いまとめ。
    static func detail(_ s: Summary) -> String {
        guard s.attempts > 0 else { return "\(s.total)問・まだ解いていない" }
        var parts = ["\(s.total)問", "正答 \(s.correct)/\(s.attempts)"]
        if s.weak > 0 { parts.append("苦手 \(s.weak)") }
        return parts.joined(separator: "・")
    }
}
