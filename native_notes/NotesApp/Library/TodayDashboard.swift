import Foundation

/// 本棚の「すべて」のいちばん上に出す「今日」のまとめ（今のアプリのライブラリの _todayDashboard と同じ中身）。
///
/// - 今日の予定: 済んだ数／全部・残りの分・次にやる項目（優先度の順で最初のまだの項目）。
/// - 暗記マーカー: 今日の復習の数（今日の復習を済ませたら 0）。無い日は次の復習の日。
/// - カード: 今日の復習の枚数（全部の単語帳）。
/// - 問題: 取り組む日が今日までで、まだ出していない問題の数（未提出）。
/// - 授業でわからなかったこと: まだ振り返っていない数。
/// - 目標: いちばん近い目標（印を付けたものが先）まで、あと何日。
///
/// 数え方は画面から切り離して、テストで確かめられるようにしてある（`make`）。
struct TodayDashboard: Equatable, Sendable {
    /// 次にやる予定の1行。
    struct NextItem: Equatable, Sendable {
        var id: String
        var task: String
        var subject: String
        var minutes: Int
        /// 時間帯の始まり（「16:00」など）か、優先度のまとまりの名前（「最優先」など）。
        var slot: String
    }

    struct Goal: Equatable, Sendable {
        var title: String
        /// 当日は 0。
        var daysLeft: Int
    }

    /// 「12月12日（土）」。
    var dateText = ""
    /// 今日の予定の数（隠した項目を除く）。予定がまだ無い日は 0。
    var agendaTotal = 0
    var agendaDone = 0
    /// まだの項目の分の合計。
    var agendaLeftMinutes = 0
    /// まだの項目（次にやる順）の最初のいくつか。
    var upcoming: [NextItem] = []
    /// 暗記マーカーの今日の復習の数（済ませた日は 0）。
    var stickersDue = 0
    /// 今日の暗記マーカーを済ませたか。
    var stickersDone = false
    /// 今日の復習が無い時の、次の復習の日。
    var nextStickerReview: Date?
    /// カードの今日の復習の枚数（単語帳が無ければ nil）。
    var cardsDue: Int?
    /// 1日の上限に入らず、後の日に回るカードの枚数。
    var cardsLater = 0
    /// 未提出の問題の数（取り組む日が今日まで）。
    var assignmentsTodo = 0
    /// まだ振り返っていない「授業でわからなかったこと」。
    var classQuestionsOpen = 0
    var goal: Goal?

    /// 次に出す項目の最大の数（今のアプリは広い時3つ、狭い時2つ）。
    static let upcomingLimit = 3

    var agendaFraction: Double { agendaTotal == 0 ? 0 : Double(agendaDone) / Double(agendaTotal) }
    var agendaAllDone: Bool { agendaTotal > 0 && agendaDone == agendaTotal }
    /// 今日の復習（暗記マーカーとカード）の合計。
    var reviewTotal: Int { stickersDue + (cardsDue ?? 0) }

    /// 予定の欄の下の一言（今のアプリと同じ言い方）。
    var agendaDetail: String {
        if agendaTotal == 0 { return "まだありません" }
        if agendaAllDone { return "すべて完了" }
        return "残り \(agendaLeftMinutes)分"
    }

    /// 暗記マーカーの欄の下の一言。
    func stickerDetail(calendar: Calendar = .current) -> String {
        if stickersDone { return "今日は完了" }
        if stickersDue > 0 { return "今日の復習" }
        if let next = nextStickerReview {
            let c = calendar.dateComponents([.month, .day], from: next)
            return "次は \(c.month ?? 0)/\(c.day ?? 0)"
        }
        return "復習なし"
    }

    /// 目標の欄の一言（「期末考査まで あと8日」「今日は期末考査」）。
    var goalText: String? {
        guard let goal else { return nil }
        return goal.daysLeft == 0 ? "今日は「\(goal.title)」" : "「\(goal.title)」まで あと\(goal.daysLeft)日"
    }

    /// 閉じている時の1行（「予定 2/5 ・ 復習 12 ・ 未提出 1 ・ 期末まで8日」）。
    var collapsedSummary: String {
        var parts: [String] = []
        parts.append(agendaTotal == 0 ? "予定なし" : "予定 \(agendaDone)/\(agendaTotal)")
        parts.append("復習 \(reviewTotal)")
        if assignmentsTodo > 0 { parts.append("未提出 \(assignmentsTodo)") }
        if let goal { parts.append("\(goal.title)まで\(goal.daysLeft)日") }
        return parts.joined(separator: " ・ ")
    }

    /// 集めた値から作る（UI に触らない）。
    static func make(
        agenda: Agenda?,
        isChecked: (String) -> Bool,
        today: String,
        date: Date,
        stickersDue: Int,
        stickersDone: Bool,
        nextStickerReview: Date?,
        cardsDue: Int?,
        assignmentsTodo: Int,
        classQuestionsOpen: Int,
        goal: StudyGoal?,
        calendar: Calendar = .current
    ) -> TodayDashboard {
        var d = TodayDashboard()
        d.dateText = dateText(date, calendar: calendar)
        if let agenda {
            let p = agenda.progress(isChecked: isChecked)
            d.agendaTotal = p.total
            d.agendaDone = p.done
            d.agendaLeftMinutes = p.totalMinutes - p.doneMinutes
            var rows: [NextItem] = []
            for block in agenda.orderedBlocks {
                for item in block.items where !isChecked(item.id) {
                    guard rows.count < upcomingLimit else { break }
                    let slot = block.start.isEmpty ? block.slot : block.start
                    rows.append(NextItem(id: item.id, task: item.task, subject: item.subject, minutes: item.minutes, slot: slot))
                }
            }
            d.upcoming = rows
        }
        d.stickersDone = stickersDone
        d.stickersDue = stickersDone ? 0 : stickersDue
        d.nextStickerReview = stickersDue == 0 ? nextStickerReview : nil
        d.cardsDue = cardsDue
        d.assignmentsTodo = assignmentsTodo
        d.classQuestionsOpen = classQuestionsOpen
        if let goal { d.goal = Goal(title: goal.title, daysLeft: goal.daysLeft(from: today)) }
        return d
    }

    /// 「12月12日（土）」。
    static func dateText(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.month, .day, .weekday], from: date)
        let weekdays = ["日", "月", "火", "水", "木", "金", "土"]
        let w = c.weekday.map { weekdays[($0 - 1 + 7) % 7] } ?? ""
        return "\(c.month ?? 0)月\(c.day ?? 0)日（\(w)）"
    }
}

extension TodayDashboard {
    /// アプリの置き場（予定・単語帳・ノート）から集める。hub が無ければ予定・問題・目標は空。
    @MainActor
    static func collect(
        hub: AgendaHub?,
        documents: [StudyDocument],
        cards: CardStore?,
        classQuestions: ClassQuestionStore = .shared,
        reviewDoneStore: TodayReviewDoneStore = TodayReviewDoneStore(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TodayDashboard {
        let plan = TodayReview.plan(documents: documents, store: cards, now: now, calendar: calendar)
        let today = hub?.agenda.today ?? AgendaTime.dateKey(now, calendar: calendar)
        let done = reviewDoneStore.isDone(now: now, calendar: calendar) || (hub?.reviewDone.todayReviewDone ?? false)
        let agendaService = hub?.agenda
        var dashboard = make(
            agenda: agendaService?.agenda(for: today),
            isChecked: { agendaService?.isChecked(today, $0) ?? false },
            today: today,
            date: now,
            stickersDue: plan.stickers.count,
            stickersDone: done && !plan.stickers.isEmpty,
            nextStickerReview: plan.next?.date,
            cardsDue: cards == nil ? nil : plan.cards.count,
            assignmentsTodo: hub?.assignments.todoCount ?? 0,
            classQuestionsOpen: classQuestions.open.count,
            goal: hub?.goals.main,
            calendar: calendar
        )
        dashboard.cardsLater = plan.cardsLater
        return dashboard
    }
}

/// 「今日」の欄の設定。この端末だけに覚える。
/// 閉じる（collapsed）は、ホームを今のアプリと同じ並びに戻した時に印を外したので、今は画面からは使わない（値だけ残す）。
enum TodayDashboardPreference {
    static let collapsedKey = "library.todayDashboard.collapsed"
    static let hiddenKey = "library.todayDashboard.hidden"

    static func isCollapsed(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: collapsedKey) }
    static func setCollapsed(_ value: Bool, _ defaults: UserDefaults = .standard) { defaults.set(value, forKey: collapsedKey) }
    /// 欄そのものを出さない（「⋯」から切り替える）。
    static func isHidden(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: hiddenKey) }
    static func setHidden(_ value: Bool, _ defaults: UserDefaults = .standard) { defaults.set(value, forKey: hiddenKey) }
}
