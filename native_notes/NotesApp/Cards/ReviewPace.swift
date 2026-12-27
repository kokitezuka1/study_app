import Foundation

// カードの中身・束の種類ごとの復習の間隔（単語・文法・ふつう）。
// 前は全部のカードが同じ FSRS の設定だったので、同じように答えたカードは単語でも文法でも
// 同じ日に同じ間隔で戻ってきた。カードの中身（短い語句・空欄の問題・長い文）と束の種類で
// 「思い出せる見込みの目標」と「いちばん長い間隔」を変え、
// さらにカードごとに少しずらして（±5%）、同じ日に覚えたカードが同じ日に固まらないようにする。
// 覚え具合の形（st, df, due など）は変えないので、学びのたね・前のアプリとの共有はそのまま。

enum ReviewPace: String, CaseIterable, Sendable {
    /// 単語・熟語。短めの間隔で何度も出す。初めて「正解」したカードは次の日にもう一度。
    case words
    /// 文法・語法。理解したものは長くもつので、間隔を広めにとる。
    case grammar
    /// そのほか（今までと同じ設定）。
    case standard

    var label: String {
        switch self {
        case .words: "単語（短めの間隔）"
        case .grammar: "文法（広めの間隔）"
        case .standard: "ふつう"
        }
    }

    var scheduler: FsrsScheduler {
        var s = FsrsScheduler()
        switch self {
        case .words:
            s.desiredRetention = 0.92
            s.maximumIntervalDays = 180
        case .grammar:
            s.desiredRetention = 0.85
            s.maximumIntervalDays = 365
        case .standard:
            break
        }
        return s
    }

    /// 束の出す量（優先・少なめ）を重ねた設定。優先は短め、少なめは広めの間隔になる。
    func scheduler(_ priority: ReviewPriority) -> FsrsScheduler {
        var s = scheduler
        s.desiredRetention = min(max(s.desiredRetention + priority.retentionOffset, 0.7), 0.97)
        return s
    }

    /// 初めて答えたカードの間隔の上限（日）。nil なら上限なし。
    func firstIntervalCapDays(_ grade: ReviewGrade) -> Int? {
        guard self == .words else { return nil }
        switch grade {
        case .again: return nil
        case .hard, .good: return 1
        case .easy: return 3
        }
    }

    // MARK: 束からの判定

    private static let wordKeys = ["単語", "熟語", "語彙", "ボキャ", "ターゲット", "シス単", "鉄壁", "速単", "でる順", "漢字", "vocab", "word", "idiom"]
    private static let grammarKeys = ["文法", "語法", "構文", "句法", "句形", "grammar", "usage", "vintage", "ネクステ", "スクランブル", "アップグレード"]

    /// 束の名前・教科・形から種類を推す。決めた種類（overrides）があればそちらを使う。
    static func detect(_ info: DeckInfo) -> ReviewPace {
        let text = [info.title, info.style, info.subject].joined(separator: " ").lowercased()
        if grammarKeys.contains(where: { text.contains($0.lowercased()) }) { return .grammar }
        if wordKeys.contains(where: { text.contains($0.lowercased()) }) { return .words }
        return .standard
    }

    /// カードの中身から種類を推す。決められなければ nil（束の種類を使う）。
    /// - 種類・章の名前に「単語」「文法」などがあればそれ
    /// - 語源がついている、または短い語句（4語・24文字まで、文でない）なら単語
    /// - 空欄（（　）や ___）や選択肢がある問題、40文字以上の長い文・問題なら文法（広めの間隔）
    static func detect(card: Flashcard) -> ReviewPace? {
        let label = [card.kind, card.section].joined(separator: " ").lowercased()
        if grammarKeys.contains(where: { label.contains($0.lowercased()) }) { return .grammar }
        if wordKeys.contains(where: { label.contains($0.lowercased()) }) { return .words }
        if card.etym != nil { return .words }
        let front = card.front.trimmingCharacters(in: .whitespacesAndNewlines)
        let blanks = ["（　）", "(　)", "( )", "（ ）", "___", "＿＿", "[　]"]
        if card.choices.count >= 2 || blanks.contains(where: { front.contains($0) }) { return .grammar }
        let sentenceMarks: Set<Character> = ["。", "．", "?", "？", "!", "！"]
        let words = front.split(whereSeparator: { $0 == " " || $0 == "　" }).count
        if !front.isEmpty, front.count <= 24, words <= 4, !front.contains(where: { sentenceMarks.contains($0) }) {
            return .words
        }
        if front.count >= 40 { return .grammar }
        return nil
    }

    // MARK: 苦手の度合い

    /// 苦手の度合いで間隔を縮める。カードの種類（単語・文法）とは別に、そのカードの忘れた回数と難しさで決める。
    /// - 忘れた回数が4回以上: 半分、いちばん長くて30日
    /// - 2〜3回: 7割、いちばん長くて60日
    /// - 難しさ（1〜10）が8以上: さらに85%
    /// - 「難しい」と答えたときに苦手なら、いちばん長くて14日
    /// 忘れていない・難しくないカードは、そのまま（今までと同じ）。
    static func weaknessAdjustedDays(_ days: Int, lapses: Int, difficulty: Double, grade: ReviewGrade) -> Int {
        guard days > 1 else { return days }
        var d = Double(days)
        var cap = Double.infinity
        if lapses >= 4 {
            d *= 0.5
            cap = 30
        } else if lapses >= 2 {
            d *= 0.7
            cap = 60
        }
        if difficulty >= 8 { d *= 0.85 }
        if grade == .hard, lapses >= 2 || difficulty >= 8 { cap = min(cap, 14) }
        return max(1, Int(min(d, cap).rounded()))
    }

    // MARK: 間隔のずらし

    /// 同じ日に同じように答えたカードが、同じ日に固まって戻ってこないように少しずらす。
    /// 3日以上の間隔だけ ±5%（4日以上なら少なくとも ±1日の幅）。カードと回数で決まるので、何度計算しても同じ。
    static func fuzzedDays(_ days: Int, cardId: String, reps: Int, maximum: Int) -> Int {
        guard days >= 3 else { return days }
        let spread = max(Double(days) * 0.05, days >= 4 ? 1 : 0)
        let unit = Double(stableHash("\(cardId)#\(reps)") % 10_001) / 10_000 // 0〜1
        let shifted = Int((Double(days) + (unit * 2 - 1) * spread).rounded())
        return min(max(shifted, 2), maximum)
    }

    /// 端末やアプリの起動に左右されないハッシュ（FNV-1a）。
    static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }
}

/// 束ごとに決めた復習の間隔（自動のときは保存しない）。
enum ReviewPaceSettings {
    private static let prefix = "cards.reviewPace."

    /// 決めた種類。自動なら nil。
    static func override(for deckId: String, defaults: UserDefaults = .standard) -> ReviewPace? {
        defaults.string(forKey: prefix + deckId).flatMap(ReviewPace.init(rawValue:))
    }

    static func setOverride(_ pace: ReviewPace?, for deckId: String, defaults: UserDefaults = .standard) {
        if let pace {
            defaults.set(pace.rawValue, forKey: prefix + deckId)
        } else {
            defaults.removeObject(forKey: prefix + deckId)
        }
    }

    /// そのカードで使う種類（束ごとに決めた種類 → カードの中身から推した種類 → 束から推した種類 → ふつう）。
    static func pace(for deckId: String, info: DeckInfo?, card: Flashcard? = nil,
                     defaults: UserDefaults = .standard) -> ReviewPace {
        if let chosen = override(for: deckId, defaults: defaults) { return chosen }
        if let card, let byCard = ReviewPace.detect(card: card) { return byCard }
        return info.map { ReviewPace.detect($0) } ?? .standard
    }
}
