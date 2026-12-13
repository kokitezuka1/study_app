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

// MARK: - 今からやること・最近開いたノート（Swift だけ。本人の頼みで足した欄。docs/OLD-HOME-LAYOUT.md の 6）

extension HomeLayout {
    /// 「最近開いたノート」の1枚の幅（iPhone は少し小さく）。
    var recentCardWidth: CGFloat { arrangement == .phone ? 100 : 120 }
}

/// 「今からやること」の1行。
struct HomeNowItem: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// 今日の予定の項目（左の丸で済みにできる）。ノート・問題が付いていれば、それを開く。
        case agenda(itemID: String, blockID: String, noteID: String, assignmentID: String)
        /// 学習支援の問題（取り組む日が今日まで）。
        case assignment(id: String, noteID: String)
        /// 今日の復習（暗記マーカーとカード）。
        case review
        /// 授業でわからなかったこと（いちばん古いもの）。
        case classQuestion(noteID: String, page: Int?)
    }

    /// 並べる順（小さいほど上）。
    enum Urgency: Int, Comparable, Sendable {
        /// 今の時間帯・まもなく始まる予定。
        case now = 0
        /// 時間帯の終わり・取り組む日が過ぎた。
        case overdue = 1
        /// 今日の分（時刻の無い予定の次の項目・今日取り組む問題）。
        case today = 2
        /// 今日の予定のまだ先の項目。
        case later = 3
        /// 今日の復習。
        case review = 4
        /// わからなかったことの見直し。
        case question = 5

        static func < (lhs: Urgency, rhs: Urgency) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var kind: Kind
    var urgency: Urgency
    var title: String
    var subject = ""
    /// 2行目（「16:00〜17:00 ・ 30分」「暗記マーカー 3問 ・ カード 12枚」など）。
    var detail = ""
    /// 左の札（「今」「まもなく」「遅れ」「今日」「次」。無ければ空）。
    var badge = ""
    /// 右のボタンの字（「開く」「解く」「復習」「見直す」）。
    var actionTitle = "開く"
    /// 予定の項目以外の行の左の印（SF Symbols）。
    var symbol = "circle"

    /// 左の丸で済みにできるか（予定の項目だけ）。
    var canComplete: Bool {
        if case .agenda = kind { return true }
        return false
    }
}

/// 「今からやること」の選び方。今ある値（今日の予定・問題・今日の復習・わからなかったこと）から、
/// 今すぐやる 1〜3 件を選ぶ。順は「今の時間帯（とまもなく始まる予定）→ 遅れているもの → 今日の分 → 今日の予定の先の項目
/// → 今日の復習 → わからなかったこと」。予定の項目に付いた問題・わからなかったことは二重に出さない。
enum HomeNow {
    /// 出す数。
    static let limit = 3
    /// 予定の項目は2つまで（ほかのやることも見えるように）。
    static let agendaLimit = 2
    /// これより先に始まる時間帯は「まもなく」（分）。
    static let soonMinutes = 60
    /// 始まりだけで終わりの無い時間帯の長さ（項目の分の合計がこれより短い時）。
    static let defaultBlockMinutes = 60

    /// 今の時刻（0 時からの分）。
    static func minutes(of date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private enum Group: Hashable {
        case agenda
        case assignment
        case review
        case question
    }

    private struct Candidate {
        var item: HomeNowItem
        var group: Group
        /// 同じものを指す鍵（予定の項目・問題・わからなかったこと）。
        var keys: [String]
    }

    /// 集めた値から選ぶ（UI に触らない）。today は YYYY-MM-DD、nowMinutes は 0 時からの分。
    static func select(
        agenda: Agenda?,
        isChecked: (String) -> Bool,
        assignments: [Assignment],
        classQuestions: [ClassQuestion],
        stickersDue: Int,
        cardsDue: Int,
        today: String,
        nowMinutes: Int,
        limit: Int = HomeNow.limit
    ) -> [HomeNowItem] {
        var candidates: [Candidate] = []

        // 予定: 優先度の順（時間帯の予定は元の順）に、まだの項目。
        if let agenda {
            var firstUntimed = true
            for block in agenda.orderedBlocks {
                for item in block.items where !isChecked(item.id) {
                    let urgency: HomeNowItem.Urgency
                    let badge: String
                    if let start = AgendaTime.minutes(block.start) {
                        let end = AgendaTime.minutes(block.end) ?? (start + max(block.minutes, defaultBlockMinutes))
                        if nowMinutes >= end {
                            urgency = .overdue
                            badge = "遅れ"
                        } else if nowMinutes >= start {
                            urgency = .now
                            badge = "今"
                        } else if start - nowMinutes <= soonMinutes {
                            urgency = .now
                            badge = "まもなく"
                        } else {
                            urgency = .later
                            badge = ""
                        }
                    } else if firstUntimed {
                        // 時刻の無い予定（優先度のまとまり）は、最初のまだの項目が「次にやること」。
                        firstUntimed = false
                        urgency = .today
                        badge = "次"
                    } else {
                        urgency = .later
                        badge = ""
                    }
                    var detail: [String] = []
                    let when = block.start.isEmpty ? block.slot : block.timeText
                    if !when.isEmpty { detail.append(when) }
                    if item.minutes > 0 { detail.append("\(item.minutes)分") }
                    var keys = ["i:\(item.id)"]
                    if !item.assignmentId.isEmpty { keys.append("a:\(item.assignmentId)") }
                    if !item.classQuestion.isEmpty { keys.append("q:\(item.classQuestion)") }
                    candidates.append(Candidate(
                        item: HomeNowItem(
                            kind: .agenda(itemID: item.id, blockID: block.id, noteID: item.noteId, assignmentID: item.assignmentId),
                            urgency: urgency,
                            title: item.task,
                            subject: item.subject,
                            detail: detail.joined(separator: " ・ "),
                            badge: badge,
                            actionTitle: item.assignmentId.isEmpty ? "開く" : "解く"
                        ),
                        group: .agenda,
                        keys: keys
                    ))
                }
            }
        }

        // 問題: まだやっていなくて、取り組む日が今日まで（日の無いものは今日の分）。取り組む日の早い順。
        let due = assignments.enumerated()
            .filter { $0.element.todo && ($0.element.forDate.isEmpty || $0.element.forDate <= today) }
            .sorted { a, b in
                let ka = a.element.forDate.isEmpty ? today : a.element.forDate
                let kb = b.element.forDate.isEmpty ? today : b.element.forDate
                return ka != kb ? ka < kb : a.offset < b.offset
            }
            .map(\.element)
        for assignment in due {
            let overdue = !assignment.forDate.isEmpty && assignment.forDate < today
            var detail = [assignment.kindLabel]
            detail.append(overdue ? "\(AgendaTime.monthDay(assignment.forDate))に取り組む予定" : "今日取り組む")
            candidates.append(Candidate(
                item: HomeNowItem(
                    kind: .assignment(id: assignment.assignmentId, noteID: assignment.noteId),
                    urgency: overdue ? .overdue : .today,
                    title: assignment.displayTitle,
                    subject: assignment.subject,
                    detail: detail.joined(separator: " ・ "),
                    badge: overdue ? "遅れ" : "今日",
                    actionTitle: "解く",
                    symbol: "square.and.pencil"
                ),
                group: .assignment,
                keys: ["a:\(assignment.assignmentId)"]
            ))
        }

        // 今日の復習（暗記マーカーとカード）。
        if stickersDue + cardsDue > 0 {
            var detail: [String] = []
            if stickersDue > 0 { detail.append("暗記マーカー \(stickersDue)問") }
            if cardsDue > 0 { detail.append("カード \(cardsDue)枚") }
            candidates.append(Candidate(
                item: HomeNowItem(
                    kind: .review, urgency: .review, title: "今日の復習",
                    detail: detail.joined(separator: " ・ "), actionTitle: "復習",
                    symbol: "arrow.triangle.2.circlepath"
                ),
                group: .review,
                keys: ["review"]
            ))
        }

        // 授業でわからなかったこと（古い順。1つだけ出す）。
        let openQuestions = classQuestions.filter { !$0.resolved }
        for question in openQuestions {
            candidates.append(Candidate(
                item: HomeNowItem(
                    kind: .classQuestion(noteID: question.noteID, page: question.page),
                    urgency: .question,
                    title: question.text,
                    subject: question.subject,
                    detail: "わからなかったこと \(openQuestions.count)件",
                    actionTitle: "見直す",
                    symbol: "questionmark.bubble"
                ),
                group: .question,
                keys: ["q:\(question.id)"]
            ))
        }

        // 急ぐ順に並べ（同じ順位は上で足した順）、重なり・数の上限を見ながら取る。
        let sorted = candidates.enumerated()
            .sorted { a, b in
                a.element.item.urgency != b.element.item.urgency
                    ? a.element.item.urgency < b.element.item.urgency
                    : a.offset < b.offset
            }
            .map(\.element)
        var used = Set<String>()
        var counts: [Group: Int] = [:]
        var out: [HomeNowItem] = []
        for candidate in sorted {
            guard out.count < max(0, limit) else { break }
            if candidate.keys.contains(where: { used.contains($0) }) { continue }
            let cap = candidate.group == .agenda ? agendaLimit : (candidate.group == .assignment ? limit : 1)
            if counts[candidate.group, default: 0] >= cap { continue }
            out.append(candidate.item)
            used.formUnion(candidate.keys)
            counts[candidate.group, default: 0] += 1
        }
        return out
    }
}

/// 「最近開いたノート」の1枚。
struct HomeRecentNote: Equatable, Sendable {
    var id: String
    var title: String
    var subject = ""
    /// 最後に開いた時刻（開いた記録が無いノートは nil。その時は更新日で並べた補い）。
    var openedAt: Date?
    var updatedAt: Date
    /// ロックしたノート（絵を出さない）。
    var isLocked = false
}

/// 「最近開いたノート」の選び方。開いた記録（NoteOpenedMemory）の新しい順。
/// 記録が少ない間（この欄を足したばかりなど）は、残りを更新日の新しい順で補う。ゴミ箱のノートは出さない。
enum HomeRecent {
    static let limit = 10

    static func select(documents: [StudyDocument], openedAt: [String: Date], lockedIDs: Set<String>,
                       limit: Int = HomeRecent.limit) -> [HomeRecentNote] {
        let live = documents.filter { !$0.isTrashed }
        let opened = live.compactMap { note -> (StudyDocument, Date)? in
            guard let date = openedAt[note.id] else { return nil }
            return (note, date)
        }
        .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.id < b.0.id }
        .map { $0.0 }
        let rest = live.filter { openedAt[$0.id] == nil }
            .sorted { a, b in a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.id < b.id }
        return (opened + rest).prefix(max(0, limit)).map { note in
            HomeRecentNote(
                id: note.id, title: note.title, subject: note.subject,
                openedAt: openedAt[note.id], updatedAt: note.updatedAt,
                isLocked: lockedIDs.contains(note.id)
            )
        }
    }
}

/// ホームのいちばん上の2つの欄（今からやること・最近開いたノート）と、「今日」の欄を出すか。
struct HomeTop: Equatable, Sendable {
    /// 「今日」の欄（今日の一言・今日の面・目標）を出すか（「⋯」で隠せる）。
    var showsToday = true
    /// 今からやること。nil は欄を出さない（隠した時・予定の置き場が無くやることも無い時）。空は「今やることはありません」。
    var now: [HomeNowItem]?
    /// 最近開いたノート。空なら欄を出さない。
    var recent: [HomeRecentNote] = []
}

/// ホームの欄を出す・隠す（この端末だけ。「今日」の欄は TodayDashboardPreference）。
enum HomeSectionPreference {
    static let nowHiddenKey = "library.home.now.hidden"
    static let recentHiddenKey = "library.home.recent.hidden"

    static func isNowHidden(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: nowHiddenKey) }
    static func setNowHidden(_ value: Bool, _ defaults: UserDefaults = .standard) { defaults.set(value, forKey: nowHiddenKey) }
    static func isRecentHidden(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: recentHiddenKey) }
    static func setRecentHidden(_ value: Bool, _ defaults: UserDefaults = .standard) { defaults.set(value, forKey: recentHiddenKey) }

    /// ホームの欄が全部隠れているか（今日・今からやること・最近開いたノート）。
    static func allHidden(_ defaults: UserDefaults = .standard) -> Bool {
        TodayDashboardPreference.isHidden(defaults) && isNowHidden(defaults) && isRecentHidden(defaults)
    }
}

extension HomeText {
    /// 「たった今」「5分前」「3時間前」「昨日」「4日前」、それより前は「12/3」。
    static func relative(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "たった今" }
        if seconds < 3600 { return "\(Int(seconds / 60))分前" }
        if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600))時間前" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 1 { return "昨日" }
        if days < 7 { return "\(days)日前" }
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    /// 最近開いたノートの1枚の下の字（開いた記録が無ければ更新日）。
    static func recentSubtitle(_ note: HomeRecentNote, now: Date, calendar: Calendar = .current) -> String {
        if let opened = note.openedAt { return relative(opened, now: now, calendar: calendar) }
        return "更新 " + relative(note.updatedAt, now: now, calendar: calendar)
    }
}
