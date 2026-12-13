import CoreGraphics
import Foundation

/// 本棚のホーム（「すべて」のいちばん上）の並び方。今のアプリ（Flutter の library_screen.dart）の
/// `_todayDashboard` と `_phoneHome` と同じ決まり（docs/OLD-HOME-LAYOUT.md）。
///
/// - 窓の幅が 600 より狭い（iPhone）: 上から「今日のタスク」の面 → 「復習」（カード・暗記マーカー・問題）→ 目標。
/// - それより広い: 「今日」の面（見出し・数字の帯・次にやる予定）と目標の面。
///   中身の幅が 760 以上なら横に並べ（目標は幅 280）、狭ければ縦に積む。
/// - 数字の帯は、窓の幅が 1100 より狭いと 2×2（はみ出さないように）。次にやる予定も 3行ではなく 2行にする。
///
/// 画面から切り離して、テストで確かめられるようにしてある。
struct HomeLayout: Equatable, Sendable {
    enum Arrangement: Equatable, Sendable {
        /// iPhone: 今日のタスク → 復習 → 目標。
        case phone
        /// 今日の面の下に目標の面。
        case stacked
        /// 今日の面の右に目標の面（幅 280）。
        case sideBySide
    }

    /// 数字の帯の1枠（並びは今のアプリと同じ: 予定・暗記マーカー・カード・問題）。
    enum Metric: Equatable, Sendable {
        case agenda
        case stickers
        case cards
        case problems
    }

    var arrangement: Arrangement
    /// 数字の帯の1行に並べる数（nil は全部を1行に）。
    var metricsPerRow: Int?
    /// 次にやる予定を何行出すか。
    var upcomingLimit: Int

    /// これより狭い窓は iPhone の並び（今のアプリの compact）。
    static let phoneWindowWidth: CGFloat = 600
    /// これより狭い窓は、数字の帯を 2×2 にする。
    static let narrowStripWindowWidth: CGFloat = 1100
    /// 中身の幅がこれ以上なら、今日の面と目標の面を横に並べる。
    static let sideBySideContentWidth: CGFloat = 760
    /// 横に並べる時の目標の面の幅。
    static let goalCardWidth: CGFloat = 280

    /// windowWidth はウインドウの幅（サイドバーを含む）、contentWidth は一覧の幅。
    static func make(windowWidth: CGFloat, contentWidth: CGFloat) -> HomeLayout {
        let phone = windowWidth < phoneWindowWidth
        let narrow = phone || windowWidth < narrowStripWindowWidth
        let arrangement: Arrangement
        if phone {
            arrangement = .phone
        } else if contentWidth < sideBySideContentWidth {
            arrangement = .stacked
        } else {
            arrangement = .sideBySide
        }
        // iPhone の今日のタスクは 3行（今のアプリの _phoneHome は left.take(3)）。
        return HomeLayout(arrangement: arrangement, metricsPerRow: narrow ? 2 : nil, upcomingLimit: phone ? 3 : (narrow ? 2 : 3))
    }

    /// 数字の帯の枠（カードの置き場が無い時はカードを抜く）。
    static func metrics(hasCards: Bool) -> [Metric] {
        hasCards ? [.agenda, .stickers, .cards, .problems] : [.agenda, .stickers, .problems]
    }

    /// iPhone の「復習」の並び（カード・暗記マーカー・問題）。予定は「今日のタスク」の面に出すので入れない。
    static func phoneReviewMetrics(hasCards: Bool) -> [Metric] {
        hasCards ? [.cards, .stickers, .problems] : [.stickers, .problems]
    }

    /// 数字の帯を行に分ける。
    func rows<T>(of items: [T]) -> [[T]] {
        let perRow = max(1, metricsPerRow ?? items.count)
        var out: [[T]] = []
        var index = 0
        while index < items.count {
            out.append(Array(items[index..<min(index + perRow, items.count)]))
            index += perRow
        }
        return out
    }
}

/// ホームの文の決まり（今のアプリと同じ言い方）。
enum HomeText {
    /// iPhone の「今日のタスク」の面の1行（「2/5完了・残り45分」など）。
    static func phoneSummary(_ d: TodayDashboard) -> String {
        if d.agendaTotal == 0 { return "今日の予定はまだありません" }
        if d.agendaAllDone { return "すべて完了しました" }
        return "\(d.agendaDone)/\(d.agendaTotal)完了・残り\(d.agendaLeftMinutes)分"
    }

    /// 目標の面の右の札（「期末考査まで 8日」「模試 当日」、目標が無ければ「目標の日」）。
    static func goalPill(_ goal: TodayDashboard.Goal?) -> String {
        guard let goal else { return "目標の日" }
        return goal.daysLeft == 0 ? "\(goal.title) 当日" : "\(goal.title)まで \(goal.daysLeft)日"
    }

    /// 予定に影響しそうな学校の連絡の知らせの文。
    static func changeBanner(_ reason: String) -> String {
        "学校からの連絡で予定に影響がありそうです: \(reason)"
    }
}

/// ホームのいちばん上の「今日の一言」（今のアプリの BriefCard）と、予定への影響の知らせ（BriefChangeBanner）。
struct HomeBrief: Equatable, Sendable {
    /// 「今日の一言」の面を出すか（今日のブリーフがある時）。
    var hasBrief = false
    var headline = ""
    /// ほめること・気をつけることは3つまで。
    var praise: [String] = []
    var warnings: [String] = []
    /// 知らせ（無ければ nil）。
    var changeReason: String?

    static let maxLines = 3

    /// 何も出さない日。
    var isEmpty: Bool { !hasBrief && changeReason == nil }

    static func make(brief: DailyBrief?, change: BriefChange?) -> HomeBrief {
        var b = HomeBrief()
        if let brief, !brief.isEmpty {
            b.hasBrief = true
            b.headline = brief.headline
            b.praise = Array(brief.praise.prefix(maxLines))
            b.warnings = Array(brief.warnings.prefix(maxLines))
        }
        b.changeReason = change?.reason
        return b
    }
}
