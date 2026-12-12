import Foundation

// 今のアプリ（lib/data/fsrs.dart）の FSRS-5 をそのまま移したもの。同じ答え方なら、
// 同じ安定度・難しさ・次に出す日になる（端末どうし・学びのたねと覚え具合を共有するため）。

/// 復習時の自己判定（4段階）。値は FSRS の評価値（1〜4）。
enum ReviewGrade: Int, CaseIterable, Sendable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4

    var label: String {
        switch self {
        case .again: "もう一度"
        case .hard: "難しい"
        case .good: "正解"
        case .easy: "簡単"
        }
    }

    var recalled: Bool { self != .again }

    static func fromValue(_ value: Int) -> ReviewGrade { ReviewGrade(rawValue: value) ?? .good }
}

/// カードの学習段階。並び（0〜3）は今のアプリの CardState.index と同じで、JSON の ph に入る。
enum CardState: Int, CaseIterable, Sendable {
    case newCard = 0
    case learning = 1
    case review = 2
    case relearning = 3
}

/// 1枚のカードの記憶状態。
struct FsrsMemory: Equatable, Sendable {
    /// 記憶の安定度（日）。この日数が経つと、思い出せる確率が90%まで下がる。
    var stability: Double
    /// 難しさ 1（易）〜10（難）。
    var difficulty: Double
}

/// 1回の復習を反映した結果。
struct FsrsResult: Equatable, Sendable {
    var memory: FsrsMemory
    var state: CardState
    /// 次の復習までの間隔（秒）。
    var interval: TimeInterval
}

/// FSRS-5（Free Spaced Repetition Scheduler）による忘却曲線の計算。
struct FsrsScheduler: Sendable {
    static let defaultWeights: [Double] = [
        0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046,
        1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315,
        2.9898, 0.51655, 0.6621,
    ]

    static let day: TimeInterval = 86_400
    private static let decay = -0.5
    private static let factor = 19.0 / 81.0

    var desiredRetention = 0.9
    var weights = FsrsScheduler.defaultWeights
    var maximumIntervalDays = 36_500
    /// 「もう一度」のあと、同じ日のうちにもう一度出す間隔。
    var relearnDelay: TimeInterval = 10 * 60

    /// 前回の復習から elapsedDays 日後に思い出せる確率（0〜1）。
    func retrievability(_ memory: FsrsMemory, elapsedDays: Double) -> Double {
        if elapsedDays <= 0 { return 1 }
        return pow(1 + Self.factor * elapsedDays / memory.stability, Self.decay)
    }

    /// 思い出せる確率が desiredRetention になるまでの日数。
    func intervalDays(_ stability: Double) -> Double {
        stability / Self.factor * (pow(desiredRetention, 1 / Self.decay) - 1)
    }

    /// grade で答えた結果。memory が nil なら新しいカード。elapsed は前回からの経過（秒）。
    func review(memory: FsrsMemory?, state: CardState, elapsed: TimeInterval, grade: ReviewGrade) -> FsrsResult {
        let next = nextMemory(memory, elapsed: elapsed, grade: grade)
        if grade == .again {
            return FsrsResult(
                memory: next,
                state: memory == nil ? .learning : .relearning,
                interval: relearnDelay
            )
        }
        var days = clampDays(Int(intervalDays(next.stability).rounded()))
        // 復習段階のカードは「難しい ≤ 正解 < 簡単」の順に間隔が並ぶようにする。
        if state == .review, let memory {
            let hard = self.days(nextMemory(memory, elapsed: elapsed, grade: .hard))
            let good = max(self.days(nextMemory(memory, elapsed: elapsed, grade: .good)), hard + 1)
            switch grade {
            case .hard: days = min(hard, good)
            case .good: days = good
            case .easy: days = max(days, good + 1)
            case .again: break
            }
        }
        return FsrsResult(memory: next, state: .review, interval: TimeInterval(clampDays(days)) * Self.day)
    }

    /// 4つの評価それぞれを選んだ場合の、次の復習までの間隔（ボタン表示用）。
    func preview(memory: FsrsMemory?, state: CardState, elapsed: TimeInterval) -> [ReviewGrade: TimeInterval] {
        var out: [ReviewGrade: TimeInterval] = [:]
        for grade in ReviewGrade.allCases {
            out[grade] = review(memory: memory, state: state, elapsed: elapsed, grade: grade).interval
        }
        return out
    }

    private func clampDays(_ days: Int) -> Int { min(max(days, 1), maximumIntervalDays) }

    private func days(_ memory: FsrsMemory) -> Int {
        clampDays(Int(intervalDays(memory.stability).rounded()))
    }

    private func nextMemory(_ memory: FsrsMemory?, elapsed: TimeInterval, grade: ReviewGrade) -> FsrsMemory {
        let w = weights
        let g = Double(grade.rawValue)
        guard let memory else {
            return FsrsMemory(stability: max(w[grade.rawValue - 1], 0.1), difficulty: initialDifficulty(g))
        }
        // Dart の elapsed.inSeconds（切り捨て）と同じにする。
        let elapsedDays = Double(Int(elapsed)) / Self.day
        let difficulty = nextDifficulty(memory.difficulty, g)
        let stability: Double
        if elapsedDays < 1 {
            // 同じ日のうちの復習（短期記憶）。
            stability = memory.stability * exp(w[17] * (g - 3 + w[18]))
        } else {
            let r = retrievability(memory, elapsedDays: elapsedDays)
            stability = grade == .again ? forgetStability(memory, r) : recallStability(memory, r, g)
        }
        return FsrsMemory(
            stability: min(max(stability, 0.1), Double(maximumIntervalDays)),
            difficulty: difficulty
        )
    }

    private func initialDifficulty(_ g: Double) -> Double {
        min(max(weights[4] - exp(weights[5] * (g - 1)) + 1, 1), 10)
    }

    private func nextDifficulty(_ d: Double, _ g: Double) -> Double {
        let delta = -weights[6] * (g - 3)
        let damped = d + delta * (10 - d) / 9
        // 「簡単」の初期難易度へ少しずつ戻す（難しさが上がり続けないように）。
        let reverted = weights[7] * initialDifficulty(4) + (1 - weights[7]) * damped
        return min(max(reverted, 1), 10)
    }

    private func recallStability(_ m: FsrsMemory, _ r: Double, _ g: Double) -> Double {
        let w = weights
        let hardPenalty = g == 2 ? w[15] : 1
        let easyBonus = g == 4 ? w[16] : 1
        return m.stability * (1 + exp(w[8]) * (11 - m.difficulty) * pow(m.stability, -w[9])
            * (exp(w[10] * (1 - r)) - 1) * hardPenalty * easyBonus)
    }

    private func forgetStability(_ m: FsrsMemory, _ r: Double) -> Double {
        let w = weights
        let s = w[11] * pow(m.difficulty, -w[12]) * (pow(m.stability + 1, w[13]) - 1) * exp(w[14] * (1 - r))
        return min(s, m.stability)
    }
}

/// 間隔を「10分後」「3日後」「2か月後」のような短い表記にする。
func formatReviewInterval(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    if minutes < 60 { return "\(max(1, minutes))分後" }
    let hours = Int(seconds / 3600)
    if hours < 24 { return "\(hours)時間後" }
    let days = Int(seconds / FsrsScheduler.day)
    if days < 30 { return "\(days)日後" }
    if days < 365 { return "\(Int((Double(days) / 30).rounded()))か月後" }
    let years = Double(days) / 365
    return years < 10 ? String(format: "%.1f年後", years) : "\(Int(years.rounded()))年後"
}
