import Foundation

/// キーボードで打った答えの照らし合わせ（カードをめくる画面の「キーボードで答える」）。
/// 選択問題は番号（1〜）か選択肢の文、それ以外は手書きと同じ AnswerJudge で照らす。
enum TypedAnswer {
    /// 合っていそうなら true、違いそうなら false、判断できなければ nil。
    static func judge(_ typed: String, card: Flashcard) -> Bool? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !card.choices.isEmpty, let correct = AnswerJudge.correctChoice(card) {
            // 全角の数字も番号として読む。
            let digits = t.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? t
            if let n = Int(digits) {
                guard (1...card.choices.count).contains(n) else { return false }
                return n - 1 == correct
            }
            if let picked = card.choices.firstIndex(where: { AnswerJudge.judge(written: t, answer: $0) == true }) {
                return picked == correct
            }
        }
        return AnswerJudge.judge(written: t, answer: card.answer)
    }
}
