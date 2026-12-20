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
        /// 今の授業・次の授業で使いそうなノート（時間割から。HomeClassBoost）。
        case classNote(noteID: String)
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
    /// 授業に合わせて前に出したノートの札（「授業中」「次の授業」。出していなければ空）。
    var classBadge = ""
}

/// 「最近開いたノート」の選び方。開いた記録（NoteOpenedMemory）の新しい順。
/// 記録が少ない間（この欄を足したばかりなど）は、残りを更新日の新しい順で補う。ゴミ箱のノートは出さない。
enum HomeRecent {
    static let limit = 10

    /// boosted は授業に合わせて前に出すノート（HomeClassBoost が選んだ順）。その札が classBadge。
    static func select(documents: [StudyDocument], openedAt: [String: Date], lockedIDs: Set<String>,
                       boosted: [String] = [], classBadge: String = "",
                       limit: Int = HomeRecent.limit) -> [HomeRecentNote] {
        let live = documents.filter { !$0.isTrashed }
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        let front = boosted.compactMap { id -> StudyDocument? in
            guard let note = byID[id], seen.insert(id).inserted else { return nil }
            return note
        }
        let opened = live.compactMap { note -> (StudyDocument, Date)? in
            guard let date = openedAt[note.id] else { return nil }
            return (note, date)
        }
        .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.id < b.0.id }
        .map { $0.0 }
        let rest = live.filter { openedAt[$0.id] == nil }
            .sorted { a, b in a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.id < b.id }
        let ordered = front + (opened + rest).filter { !seen.contains($0.id) }
        return ordered.prefix(max(0, limit)).map { note in
            HomeRecentNote(
                id: note.id, title: note.title, subject: note.subject,
                openedAt: openedAt[note.id], updatedAt: note.updatedAt,
                isLocked: lockedIDs.contains(note.id),
                classBadge: seen.contains(note.id) ? classBadge : ""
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
    /// 授業に合わせてノートを前に出した時の、最近開いたノートの見出しの添え書き（「3限 数学Ⅱ の前」）。
    var classLabel: String?
}

/// ホームの欄を出す・隠す（この端末だけ。「今日」の欄は TodayDashboardPreference）。
enum HomeSectionPreference {
    static let nowHiddenKey = "library.home.now.hidden"
    static let recentHiddenKey = "library.home.recent.hidden"

    // Swift だけの欄なので、ふだんは隠す（ホームを今のアプリと同じ並びにするため）。「⋯」から出せる。
    static func isNowHidden(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: nowHiddenKey) as? Bool ?? true
    }
    static func setNowHidden(_ value: Bool, _ defaults: UserDefaults = .standard) { defaults.set(value, forKey: nowHiddenKey) }
    static func isRecentHidden(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: recentHiddenKey) as? Bool ?? true
    }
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

// MARK: - 授業に合わせたノート（本人の頼み。docs/OLD-HOME-LAYOUT.md の 7）
//
// その日の時間割と今の時刻から、今の授業（始まり〜終わりの間）か次の授業（休み時間・1時間目の前）を決め、
// その教科で使いそうなノートを「最近開いたノート」の先頭と「今からやること」のいちばん上に出す。
// 時間割は、この端末で入れる1週の時間割（ClassTimetableStore）と、入れていればカレンダーの授業の予定。
// ノートとの合わせ方は、確かな順に: 自分で決めた「教科ごとに使うノート」（あればそれだけ）→ ノートの教科
// → フォルダの名前 → 題名 → その教科の授業の時間に開いた記録。

/// 教科名のゆれをそろえる（数学Ⅱ・数II・数学2、英語コミュニケーション・英コミュ、世界史探究・世界史 など）。
enum SubjectName {
    /// 1つの教科の言い方の束。keepsLevel は「Ⅱ・B」などの段を残すか（数学Ⅱ と 数学B は別の授業）。
    private struct Alias: Sendable {
        var canonical: String
        var variants: [String]
        var keepsLevel: Bool
    }

    /// 小さな言い換えの表（字はそろえた後の形。長い言い方から先に当てる）。
    private static let aliases: [Alias] = [
        Alias(canonical: "数学", variants: ["数学", "数"], keepsLevel: true),
        Alias(canonical: "英語コミュニケーション",
              variants: ["英語コミュニケーション", "コミュニケーション英語", "英コミュ", "コミュ英語", "コミュ英"], keepsLevel: true),
        Alias(canonical: "論理表現", variants: ["論理表現", "英語表現", "論表", "英表"], keepsLevel: true),
        Alias(canonical: "英語", variants: ["英語"], keepsLevel: true),
        Alias(canonical: "情報", variants: ["情報"], keepsLevel: true),
        Alias(canonical: "世界史", variants: ["世界史探究", "世界史", "世探"], keepsLevel: false),
        Alias(canonical: "日本史", variants: ["日本史探究", "日本史", "日探"], keepsLevel: false),
        Alias(canonical: "地理", variants: ["地理探究", "地理", "地探"], keepsLevel: false),
        Alias(canonical: "歴史総合", variants: ["歴史総合", "歴総"], keepsLevel: false),
        Alias(canonical: "政治経済", variants: ["政治経済", "政経"], keepsLevel: false),
        Alias(canonical: "現代文", variants: ["現代文", "現文"], keepsLevel: false),
        Alias(canonical: "論理国語", variants: ["論理国語", "論国"], keepsLevel: false),
        Alias(canonical: "文学国語", variants: ["文学国語", "文国"], keepsLevel: false),
        Alias(canonical: "古典", variants: ["古典探究", "古典", "古探", "古文", "漢文"], keepsLevel: false),
        Alias(canonical: "化学基礎", variants: ["化学基礎", "化基"], keepsLevel: false),
        Alias(canonical: "化学", variants: ["化学"], keepsLevel: false),
        Alias(canonical: "物理基礎", variants: ["物理基礎", "物基"], keepsLevel: false),
        Alias(canonical: "物理", variants: ["物理"], keepsLevel: false),
        Alias(canonical: "生物基礎", variants: ["生物基礎", "生基"], keepsLevel: false),
        Alias(canonical: "生物", variants: ["生物"], keepsLevel: false),
        Alias(canonical: "地学基礎", variants: ["地学基礎", "地基"], keepsLevel: false),
        Alias(canonical: "地学", variants: ["地学"], keepsLevel: false),
        Alias(canonical: "保健体育", variants: ["保健体育", "保体"], keepsLevel: false),
        Alias(canonical: "総合的な探究の時間", variants: ["総合的な探究の時間", "総合的な探究", "総探"], keepsLevel: false),
    ]

    /// (言い方, 束) を長い言い方の順に。
    private static let sortedVariants: [(String, Alias)] = aliases
        .flatMap { alias in alias.variants.map { ($0, alias) } }
        .sorted { a, b in a.0.count != b.0.count ? a.0.count > b.0.count : a.0 < b.0 }

    /// 字のゆれをそろえる: 全角→半角・Ⅱ→II（NFKC）、【授業】（演習）などの括弧を除き、空白・中点を除き、
    /// 「I・II・III」を 1・2・3 にして、英字は小文字にする。
    static func normalize(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCompatibilityMapping
        let stripped = removingBracketed(folded)
        let dropped: Set<Character> = [" ", "\u{3000}", "\t", "\n", "・", "/", "-", "_", ".", "、", "。", ":"]
        let chars = Array(stripped.filter { !dropped.contains($0) })
        var out = ""
        var index = 0
        while index < chars.count {
            let c = chars[index]
            if c == "I" {
                var end = index
                while end < chars.count, chars[end] == "I" { end += 1 }
                let run = end - index
                let before: Character? = index > 0 ? chars[index - 1] : nil
                let after: Character? = end < chars.count ? chars[end] : nil
                if run <= 3, !isASCIILetter(before), !isASCIILetter(after) {
                    out.append(String(run))
                    index = end
                    continue
                }
            }
            out.append(c)
            index += 1
        }
        return out.lowercased()
    }

    /// そろえた教科名（言い換えの表に当てる。当たらなければ normalize したもの）。
    static func canonical(_ raw: String) -> String {
        let n = normalize(raw)
        guard !n.isEmpty else { return "" }
        if let hit = aliasHit(n) { return hit }
        return n
    }

    /// 言い換えの表に当たる教科名か（カレンダーの予定の題名が授業かを見分ける）。
    static func isKnownSubject(_ raw: String) -> Bool {
        aliasHit(normalize(raw)) != nil
    }

    private static func aliasHit(_ n: String) -> String? {
        for (variant, alias) in sortedVariants where n.hasPrefix(variant) {
            let rest = String(n.dropFirst(variant.count))
            if rest.isEmpty { return alias.canonical }
            if isLevel(rest) { return alias.keepsLevel ? alias.canonical + rest : alias.canonical }
        }
        return nil
    }

    /// 段（「2」「b」「2b」など）を除いた教科名（数学2 → 数学）。段の無い名前はそのまま。
    static func family(_ canonical: String) -> String {
        var chars = Array(canonical)
        var removed = 0
        while removed < 2, let last = chars.last, levelCharacters.contains(last), chars.count > 1 {
            let before = chars[chars.count - 2]
            // 英字の単語の終わり（music の c など）は段ではない。
            if isASCIILetter(before), !levelCharacters.contains(before) { break }
            chars.removeLast()
            removed += 1
        }
        return chars.isEmpty ? canonical : String(chars)
    }

    /// 合い方。
    enum Match: Int, Comparable, Sendable {
        case unrelated = 0
        /// 片方に段が無い同じ教科（数学 と 数学Ⅱ）、または片方が他方の頭（化学 と 化学基礎、数学 と 数学演習）。
        case family = 1
        /// 同じ教科（数Ⅱ と 数学2）。
        case exact = 2

        static func < (lhs: Match, rhs: Match) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// そろえた教科名どうしの合い方。
    static func match(_ a: String, _ b: String) -> Match {
        guard !a.isEmpty, !b.isEmpty else { return .unrelated }
        if a == b { return .exact }
        let fa = family(a)
        let fb = family(b)
        // 段どうしが違う（数学a と 数学2）ものは別の授業。
        guard fa == a || fb == b else { return .unrelated }
        if fa == fb { return .family }
        let (short, long) = fa.count <= fb.count ? (fa, fb) : (fb, fa)
        if short.count >= 2, long.hasPrefix(short) { return .family }
        return .unrelated
    }

    /// 題名（そろえた形）にこの教科の言い方が入っているか。2文字以上の言い方だけを見る。
    static func titleMentions(_ normalizedTitle: String, subject canonical: String) -> Bool {
        guard !normalizedTitle.isEmpty, !canonical.isEmpty else { return false }
        var words: Set<String> = [canonical]
        let fam = family(canonical)
        let level = String(canonical.dropFirst(fam.count))
        words.insert(fam)
        for alias in aliases where alias.canonical == fam || alias.canonical == canonical {
            for variant in alias.variants {
                words.insert(variant)
                if alias.keepsLevel, !level.isEmpty { words.insert(variant + level) }
            }
        }
        return words.contains { $0.count >= 2 && normalizedTitle.contains($0) }
    }

    // MARK: 小道具

    private static let levelCharacters: Set<Character> = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c"]

    private static func isLevel(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 2 && text.allSatisfy { levelCharacters.contains($0) }
    }

    private static func isASCIILetter(_ c: Character?) -> Bool {
        guard let c, c.isASCII else { return false }
        return c.isLetter
    }

    /// 括弧（【】・()・（）・[]・〔〕・<>。「」は除かない）で囲んだところを除く。閉じていない括弧は、そこから先を残す。
    static func removingBracketed(_ text: String) -> String {
        let pairs: [Character: Character] = ["【": "】", "(": ")", "（": "）", "[": "]", "［": "］", "〔": "〕", "<": ">"]
        var out = ""
        var pending = ""
        var closer: Character?
        for c in text {
            if let close = closer {
                pending.append(c)
                if c == close {
                    closer = nil
                    pending = ""
                }
            } else if let close = pairs[c] {
                closer = close
                pending = String(c)
            } else {
                out.append(c)
            }
        }
        return out + pending
    }
}

/// 授業の1コマ。
struct ClassPeriod: Equatable, Sendable {
    /// 何限か（1から。カレンダーの予定で分からなければ 0）。
    var period: Int
    /// 時間割に書いた教科名（出す時はこのまま）。
    var subject: String
    /// 0 時からの分。
    var start: Int
    var end: Int

    /// 「3限」、何限か分からなければ「10:45」。
    var label: String {
        period > 0 ? "\(period)限" : Self.clock(start)
    }

    /// 「10:45〜11:35」。
    var timeText: String { "\(Self.clock(start))〜\(Self.clock(end))" }

    /// 0 時からの分を「8:40」の形に。
    static func clock(_ minutes: Int) -> String {
        let m = max(0, minutes)
        let rest = m % 60
        return "\(m / 60):" + (rest < 10 ? "0\(rest)" : "\(rest)")
    }
}

/// この端末で入れる1週の時間割（月〜土。コマの時刻は全部の曜日で同じ）。
struct WeeklyTimetable: Equatable, Sendable, Codable {
    /// 1コマの時刻（0 時からの分）。
    struct Bell: Equatable, Sendable, Codable {
        var start: Int
        var end: Int
    }

    static let weekdayNames = ["月", "火", "水", "木", "金", "土"]
    /// 決めていない時のコマの時刻（50分・休み10分・昼休み45分）。
    static let defaultBells: [Bell] = [
        Bell(start: 8 * 60 + 40, end: 9 * 60 + 30),
        Bell(start: 9 * 60 + 40, end: 10 * 60 + 30),
        Bell(start: 10 * 60 + 40, end: 11 * 60 + 30),
        Bell(start: 11 * 60 + 40, end: 12 * 60 + 30),
        Bell(start: 13 * 60 + 15, end: 14 * 60 + 5),
        Bell(start: 14 * 60 + 15, end: 15 * 60 + 5),
        Bell(start: 15 * 60 + 15, end: 16 * 60 + 5),
    ]
    static let maxPeriods = 8

    var bells: [Bell] = WeeklyTimetable.defaultBells
    /// 曜日ごとのコマの教科（0 が月曜 … 5 が土曜）。空の字は空きコマ。
    var days: [[String]] = Array(repeating: [], count: WeeklyTimetable.weekdayNames.count)

    init(bells: [Bell] = WeeklyTimetable.defaultBells, days: [[String]] = []) {
        self.bells = bells
        self.days = days
        normalizeShape()
    }

    private enum CodingKeys: String, CodingKey { case bells, days }

    /// 壊れた値は読み飛ばす（決めていない時の形に戻す）。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bells = (try? c.decodeIfPresent([Bell].self, forKey: .bells)) ?? nil
        self.bells = (bells ?? WeeklyTimetable.defaultBells).filter { $0.end > $0.start }
        days = ((try? c.decodeIfPresent([[String]].self, forKey: .days)) ?? nil) ?? []
        normalizeShape()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bells, forKey: .bells)
        try c.encode(days, forKey: .days)
    }

    /// 曜日の数を6つに、コマの数を時刻の数にそろえる。
    private mutating func normalizeShape() {
        if bells.count > Self.maxPeriods { bells = Array(bells.prefix(Self.maxPeriods)) }
        var shaped: [[String]] = []
        for index in 0..<Self.weekdayNames.count {
            var row = index < days.count ? days[index] : []
            if row.count > bells.count { row = Array(row.prefix(bells.count)) }
            while row.count < bells.count { row.append("") }
            shaped.append(row)
        }
        days = shaped
    }

    /// 教科を1つも入れていないか。
    var isEmpty: Bool {
        days.allSatisfy { row in row.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    /// Calendar の weekday（1 = 日曜 … 7 = 土曜）から days の番号（日曜は nil）。
    static func dayIndex(weekday: Int) -> Int? {
        (2...7).contains(weekday) ? weekday - 2 : nil
    }

    func subject(day: Int, period: Int) -> String {
        guard days.indices.contains(day), days[day].indices.contains(period) else { return "" }
        return days[day][period]
    }

    mutating func setSubject(_ subject: String, day: Int, period: Int) {
        guard days.indices.contains(day), days[day].indices.contains(period) else { return }
        days[day][period] = subject.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// コマの数を変える（増やす時は前のコマの 10分後から 50分）。
    mutating func setPeriodCount(_ count: Int) {
        let target = min(max(1, count), Self.maxPeriods)
        while bells.count > target { bells.removeLast() }
        while bells.count < target {
            let start = (bells.last?.end ?? 8 * 60 + 30) + 10
            bells.append(Bell(start: start, end: start + 50))
        }
        normalizeShape()
    }

    mutating func setBell(_ bell: Bell, period: Int) {
        guard bells.indices.contains(period), bell.end > bell.start else { return }
        bells[period] = bell
    }

    /// その曜日の授業（空きコマは除く）。weekday は Calendar の weekday。
    func periods(weekday: Int) -> [ClassPeriod] {
        guard let day = Self.dayIndex(weekday: weekday) else { return [] }
        var out: [ClassPeriod] = []
        for (index, bell) in bells.enumerated() {
            let subject = self.subject(day: day, period: index).trimmingCharacters(in: .whitespaces)
            guard !subject.isEmpty else { continue }
            out.append(ClassPeriod(period: index + 1, subject: subject, start: bell.start, end: bell.end))
        }
        return out
    }

    /// 入れてある教科（重なりを除き、出てきた順）。
    var subjects: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for row in days {
            for subject in row {
                let trimmed = subject.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, seen.insert(SubjectName.canonical(trimmed)).inserted else { continue }
                out.append(trimmed)
            }
        }
        return out
    }
}

/// カレンダーの予定1つ（その日の 0 時からの分）。
struct ClassCalendarEvent: Equatable, Sendable {
    var title: String
    var start: Int
    var end: Int
    var isAllDay = false
}

/// その日の授業の決め方: カレンダーに授業の予定があればそれ（時間割の変更が入るため）、無ければ1週の時間割。
enum ClassTimetableResolver {
    /// 授業とみなす予定の長さ（分）。
    static let classMinutes = 20...150

    /// 予定の題名から教科名を取り出す（【授業】・「3限」・（教室）などを除く）。教科でなければ空。
    static func subject(fromEventTitle title: String, knownSubjects: Set<String>) -> String {
        // 出す時は書いたままの字（数学Ⅱ）を使うので、ここでは字をそろえない。
        var text = SubjectName.removingBracketed(title)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 頭の「第3限」「3限目」「3時間目」を除く。
        if let range = text.range(of: #"^第?[0-9０-９]+\s*(限目?|時間目|時限)\s*"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #"\s*(の)?授業$"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let canonical = SubjectName.canonical(text)
        if SubjectName.isKnownSubject(text) || knownSubjects.contains(canonical) { return text }
        return ""
    }

    /// 予定の題名の頭の「3限」から何限か（無ければ nil）。
    static func periodNumber(inTitle title: String) -> Int? {
        let text = title.precomposedStringWithCompatibilityMapping
        guard let range = text.range(of: #"[0-9]+(?=(限|時間目|時限))"#, options: .regularExpression) else { return nil }
        return Int(text[range])
    }

    /// カレンダーの予定から、その日の授業。knownSubjects はそろえた教科名（時間割・ノートの教科）。
    static func periods(fromCalendar events: [ClassCalendarEvent], knownSubjects: Set<String>,
                        bells: [WeeklyTimetable.Bell]) -> [ClassPeriod] {
        var out: [ClassPeriod] = []
        for event in events where !event.isAllDay && classMinutes.contains(event.end - event.start) {
            let name = Self.subject(fromEventTitle: event.title, knownSubjects: knownSubjects)
            guard !name.isEmpty else { continue }
            var period = periodNumber(inTitle: event.title) ?? 0
            if period == 0, let index = bells.firstIndex(where: { abs($0.start - event.start) <= 10 }) {
                period = index + 1
            }
            out.append(ClassPeriod(period: period, subject: name, start: event.start, end: event.end))
        }
        return out.sorted { $0.start != $1.start ? $0.start < $1.start : $0.period < $1.period }
    }

    /// その日の授業: カレンダーに授業があればそれ、無ければ1週の時間割の曜日の分。
    static func periods(weekly: WeeklyTimetable, weekday: Int, calendarEvents: [ClassCalendarEvent],
                        knownSubjects: Set<String>) -> [ClassPeriod] {
        let fromCalendar = periods(fromCalendar: calendarEvents, knownSubjects: knownSubjects, bells: weekly.bells)
        return fromCalendar.isEmpty ? weekly.periods(weekday: weekday) : fromCalendar
    }
}

/// 今の授業・次の授業。
struct HomeClassFocus: Equatable, Sendable {
    var period: ClassPeriod
    /// 授業中か（false は次の授業）。
    var isCurrent: Bool

    /// 「3限 数学Ⅱ の授業中」「3限 数学Ⅱ の前」。
    var label: String {
        "\(period.label) \(period.subject) " + (isCurrent ? "の授業中" : "の前")
    }

    /// ノートの表紙・今からやることの札。
    var badge: String { isCurrent ? "授業中" : "次の授業" }
}

/// 今の時刻から、どの授業に合わせるか。
enum HomeClassClock {
    /// 次の授業を出し始める時の選び方（分前）。0 は「休み時間はいつも」（1時間目の前だけは firstClassLead 分前から）。
    static let leadChoices = [0, 15, 30, 60]
    /// 「休み時間はいつも」の時、1時間目の何分前から出すか。
    static let firstClassLead = 60

    /// 授業中ならその授業。そうでなければ次の授業（lead 分前から。0 なら休み時間はいつも）。
    /// 最後の授業が終わった後・授業の無い日は nil。
    static func focus(periods: [ClassPeriod], nowMinutes: Int, leadMinutes: Int) -> HomeClassFocus? {
        let classes = periods
            .filter { !$0.subject.trimmingCharacters(in: .whitespaces).isEmpty && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        if let current = classes.first(where: { $0.start <= nowMinutes && nowMinutes < $0.end }) {
            return HomeClassFocus(period: current, isCurrent: true)
        }
        guard let next = classes.first(where: { $0.start > nowMinutes }) else { return nil }
        let inBreak = classes.contains { $0.start <= nowMinutes }
        let lead: Int
        if leadMinutes > 0 {
            lead = leadMinutes
        } else {
            lead = inBreak ? Int.max : firstClassLead
        }
        guard next.start - nowMinutes <= lead else { return nil }
        return HomeClassFocus(period: next, isCurrent: false)
    }
}

/// ノートを開いた1回（NoteOpenLog）。
struct NoteOpenEvent: Equatable, Sendable {
    var noteID: String
    var at: Date
}

/// 自分で決めた「教科ごとに使うノート」（あれば自動の合わせ方より先に、それだけを出す）。
struct ClassNoteMapping: Equatable, Sendable, Codable {
    struct Entry: Equatable, Sendable, Codable {
        var noteIDs: [String] = []
        /// フォルダの道筋（中のフォルダのノートも入る）。
        var folders: [String] = []

        var isEmpty: Bool { noteIDs.isEmpty && folders.isEmpty }

        func contains(_ note: StudyDocument) -> Bool {
            if noteIDs.contains(note.id) { return true }
            return folders.contains { folder in
                !folder.isEmpty && (note.group == folder || note.group.hasPrefix(folder + FolderTree.separator))
            }
        }
    }

    /// そろえた教科名 → 使うノート。
    var entries: [String: Entry] = [:]

    func entry(for subject: String) -> Entry? {
        guard let entry = entries[SubjectName.canonical(subject)], !entry.isEmpty else { return nil }
        return entry
    }

    mutating func set(_ entry: Entry, for subject: String) {
        let key = SubjectName.canonical(subject)
        guard !key.isEmpty else { return }
        entries[key] = entry.isEmpty ? nil : entry
    }
}

/// 今の授業・次の授業で使いそうなノートの選び方。
enum HomeClassBoost {
    /// 前に出すノートの数（残りの「最近開いたノート」も見えるように）。
    static let maxNotes = 4
    /// 開いた記録だけで合わせる時に要る回数。
    static let minHistoryOpens = 2
    /// 授業の何分前に開いたものまで、その授業の記録とみなすか。
    static let historyLeadMinutes = 10

    /// 合わせ方（小さいほど確か）。
    enum Signal: Int, Comparable, Sendable {
        case mapping = 0
        case subject = 1
        case subjectFamily = 2
        case folder = 3
        case folderFamily = 4
        case title = 5
        case history = 6

        static func < (lhs: Signal, rhs: Signal) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// 1冊がこの教科にどう合うか（合わなければ nil）。opens はこの教科の授業の時間に開いた回数。
    static func signal(note: StudyDocument, subject canonical: String, opens: Int) -> Signal? {
        switch SubjectName.match(SubjectName.canonical(note.subject), canonical) {
        case .exact: return .subject
        case .family: return .subjectFamily
        case .unrelated: break
        }
        var best = SubjectName.Match.unrelated
        for component in note.group.split(separator: Character(FolderTree.separator)) {
            best = max(best, SubjectName.match(SubjectName.canonical(String(component)), canonical))
        }
        if best == .exact { return .folder }
        if best == .family { return .folderFamily }
        if SubjectName.titleMentions(SubjectName.normalize(note.title), subject: canonical) { return .title }
        if opens >= minHistoryOpens { return .history }
        return nil
    }

    /// 教科ごと・ノートごとの、その教科の授業の時間（始まる10分前から終わりまで）に開いた回数。
    /// 1週の時間割で見る（カレンダーの昔の予定は読まない）。キーはそろえた教科名。
    static func historyCounts(events: [NoteOpenEvent], timetable: WeeklyTimetable,
                              calendar: Calendar = .current) -> [String: [String: Int]] {
        var out: [String: [String: Int]] = [:]
        var periodsByWeekday: [Int: [ClassPeriod]] = [:]
        for event in events where !event.noteID.isEmpty {
            let weekday = calendar.component(.weekday, from: event.at)
            let periods: [ClassPeriod]
            if let cached = periodsByWeekday[weekday] {
                periods = cached
            } else {
                periods = timetable.periods(weekday: weekday)
                periodsByWeekday[weekday] = periods
            }
            guard !periods.isEmpty else { continue }
            let minutes = HomeNow.minutes(of: event.at, calendar: calendar)
            guard let period = periods.first(where: { $0.start - historyLeadMinutes <= minutes && minutes < $0.end }) else { continue }
            let key = SubjectName.canonical(period.subject)
            out[key, default: [:]][event.noteID, default: 0] += 1
        }
        return out
    }

    /// 開いた記録をまとめる（開いた1回ずつの記録と、ノートごとの最後に開いた時刻。同じ時刻は1回に数える）。
    static func mergedEvents(log: [NoteOpenEvent], openedAt: [String: Date]) -> [NoteOpenEvent] {
        var seen = Set<String>()
        var out: [NoteOpenEvent] = []
        for event in log + openedAt.map({ NoteOpenEvent(noteID: $0.key, at: $0.value) }) {
            let key = "\(event.noteID)@\(Int(event.at.timeIntervalSince1970))"
            if seen.insert(key).inserted { out.append(event) }
        }
        return out
    }

    /// 前に出すノートの id（確かな合わせ方の順、同じ合わせ方なら授業の時間に開いた回数・最後に開いた時刻・更新日の順）。
    /// 自分で決めたノートがあれば、それだけ（自動の合わせ方は使わない）。
    static func noteIDs(for subject: String, documents: [StudyDocument], mapping: ClassNoteMapping,
                        history: [String: [String: Int]], openedAt: [String: Date],
                        limit: Int = HomeClassBoost.maxNotes) -> [String] {
        let canonical = SubjectName.canonical(subject)
        guard !canonical.isEmpty, limit > 0 else { return [] }
        let live = documents.filter { !$0.isTrashed }
        let opens = history[canonical] ?? [:]
        var scored: [(note: StudyDocument, signal: Signal)] = []
        if let entry = mapping.entry(for: subject) {
            scored = live.filter { entry.contains($0) }.map { (note: $0, signal: Signal.mapping) }
        } else {
            for note in live {
                if let found = Self.signal(note: note, subject: canonical, opens: opens[note.id] ?? 0) {
                    scored.append((note: note, signal: found))
                }
            }
        }
        let distantPast = Date(timeIntervalSince1970: 0)
        return scored
            .sorted { a, b in
                if a.signal != b.signal { return a.signal < b.signal }
                let oa = opens[a.note.id] ?? 0
                let ob = opens[b.note.id] ?? 0
                if oa != ob { return oa > ob }
                let da = openedAt[a.note.id] ?? distantPast
                let db = openedAt[b.note.id] ?? distantPast
                if da != db { return da > db }
                if a.note.updatedAt != b.note.updatedAt { return a.note.updatedAt > b.note.updatedAt }
                return a.note.id < b.note.id
            }
            .prefix(limit)
            .map { $0.note.id }
    }

    /// 「今からやること」のいちばん上の行（「次の授業」・「授業中」）。
    static func nowItem(focus: HomeClassFocus, noteID: String, noteTitle: String, otherCount: Int) -> HomeNowItem {
        var detail = [focus.label, focus.period.timeText]
        if otherCount > 0 { detail.append("ほか\(otherCount)冊") }
        return HomeNowItem(
            kind: .classNote(noteID: noteID),
            urgency: .now,
            title: noteTitle.isEmpty ? "無題のノート" : noteTitle,
            subject: focus.period.subject,
            detail: detail.joined(separator: " ・ "),
            badge: focus.badge,
            actionTitle: "開く",
            symbol: "book.closed"
        )
    }
}

/// 授業に合わせて選んだもの（今の授業・次の授業と、前に出すノート）。
struct HomeClassPick: Equatable, Sendable {
    var focus: HomeClassFocus
    var noteIDs: [String]

    /// 時間割・今の時刻・ノートから選ぶ（UI に触らない）。ノートが1冊も合わなければ nil。
    static func make(periods: [ClassPeriod], nowMinutes: Int, leadMinutes: Int, documents: [StudyDocument],
                     mapping: ClassNoteMapping, history: [String: [String: Int]], openedAt: [String: Date]) -> HomeClassPick? {
        guard let focus = HomeClassClock.focus(periods: periods, nowMinutes: nowMinutes, leadMinutes: leadMinutes) else { return nil }
        let ids = HomeClassBoost.noteIDs(for: focus.period.subject, documents: documents, mapping: mapping,
                                         history: history, openedAt: openedAt)
        guard !ids.isEmpty else { return nil }
        return HomeClassPick(focus: focus, noteIDs: ids)
    }

    /// 「今からやること」の上に足す（授業の行は数の上限の外。同じノートを指す行があっても二重にはしない）。
    static func prepend(_ item: HomeNowItem?, to items: [HomeNowItem]) -> [HomeNowItem] {
        guard let item else { return items }
        return [item] + items
    }
}
