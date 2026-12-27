import UIKit

// ホームの「今日の復習を始める」（ワンタップで今日の復習を始める入口）。
// 今日の復習の中身は TodayReview（期限の来た暗記マーカーと、全部の単語帳の今日の復習のカード。
// 採点で×だった問題も「(教科)の間違えた問題」の束のカードとして入る）。新しい選び方は作らない。
//
// 始め方（TodayReviewLauncher）: 今日の復習の画面（TodayReviewViewController）を裏で読み、
// その上に最初の段（暗記マーカー。今日の分を済ませていればカード）を重ねて、1回の動きで積む。
// めくり終えて戻ると今日の復習の画面（残りの段の数が見える）、もう一度戻るとホーム。
// 同じ始め方を、ホームの枠・今からやることの「復習」・機能を探す・毎日の復習の通知・
// ホーム画面のクイックアクション・ショートカット（Siri）・メニューの ⌘R から使う。

/// 始め方の決まり（画面から切り離してテストする）。
enum TodayReviewStart {
    /// 最初に開く段。
    enum Step: Equatable, Sendable {
        /// 期限の来た暗記マーカー（今日の分をまだ済ませていない時）。
        case stickers
        /// 単語帳のカードの今日の復習。
        case cards
        /// 今日の分が無い: 今日の復習の画面だけを出す（次の復習の日を案内する）。
        case overview
    }

    /// 暗記マーカーを先に、今日の分を済ませていればカード、どちらも無ければ画面だけ。
    static func firstStep(stickers: Int, stickersDone: Bool, cards: Int) -> Step {
        if stickers > 0 && !stickersDone { return .stickers }
        if cards > 0 { return .cards }
        return .overview
    }

    /// 毎日の復習の通知の目印（NotificationService が付ける）。
    static let notificationPayload = "review"

    static func isReviewNotification(_ payload: String) -> Bool {
        payload == notificationPayload
    }
}

extension TodayDashboard {
    /// ホームの「今日の復習を始める」を押せるか（今日の分が残っている時）。
    var canStartReview: Bool { reviewTotal > 0 }

    /// 枠の名前（押せる時は「今日の復習を始める」、無い時は「今日の復習は終わり」）。読み上げ・機能の名前に使う。
    var reviewStartTitle: String { canStartReview ? "今日の復習を始める" : "今日の復習は終わり" }

    /// 枠に出す見出し（押せる時は「今日の復習」と右に数と「始める」、無い時は「今日の復習は終わり」）。
    var reviewStartHeading: String { canStartReview ? "今日の復習" : "今日の復習は終わり" }

    /// 数の単位（カードだけなら「枚」、暗記マーカーだけなら「問」、両方なら「件」）。
    var reviewUnit: String {
        let cards = cardsDue ?? 0
        if stickersDue > 0 && cards > 0 { return "件" }
        return stickersDue > 0 ? "問" : "枚"
    }

    /// 枠の2行目（「暗記マーカー 3問 ・ カード 9枚」。無い時は済んだこと・次の復習の日）。
    func reviewStartDetail(calendar: Calendar = .current) -> String {
        let cards = cardsDue ?? 0
        if canStartReview {
            var parts: [String] = []
            if stickersDue > 0 { parts.append("暗記マーカー \(stickersDue)問") }
            if cards > 0 { parts.append("カード \(cards)枚") }
            return parts.joined(separator: " ・ ")
        }
        if stickersDone || cardsLater > 0 { return "今日の分はすべて済みました" }
        if let next = nextStickerReview {
            let c = calendar.dateComponents([.month, .day], from: next)
            return "次の復習は \(c.month ?? 0)/\(c.day ?? 0)"
        }
        return "復習の日が来たものはありません"
    }

    /// 読み上げ（「今日の復習を始める、12件、暗記マーカー 3問 ・ カード 9枚」）。
    func reviewStartSpoken(calendar: Calendar = .current) -> String {
        let detail = reviewStartDetail(calendar: calendar)
        if canStartReview { return "\(reviewStartTitle)、\(reviewTotal)\(reviewUnit)、\(detail)" }
        return "\(reviewStartTitle)、\(detail)"
    }
}

/// 今日の復習をすぐ始める係（どの入口からも同じ始め方にする）。
@MainActor
enum TodayReviewLauncher {
    /// 読んでいる間に続けて押されても、二重に積まない。
    private static var launching = false
    /// 本棚が出るのを待っている、外からの頼み。
    private static var waiting: Task<Void, Never>?

    /// navigation の上に、今日の復習の画面とその最初の段を、1回の動きで積む。
    /// 前に開いた今日の復習の画面が積まれていれば、そこから先は置き換える。
    static func start(in navigation: UINavigationController?, library: CardLibrary?, notes: DocumentStore) {
        guard let navigation, !TodayReviewLauncher.launching else { return }
        TodayReviewLauncher.launching = true
        let review = TodayReviewViewController(library: library, notes: notes)
        review.prepareFirstStep { [weak navigation] first in
            TodayReviewLauncher.launching = false
            guard let navigation else { return }
            let base = Array(navigation.viewControllers.prefix(while: { !($0 is TodayReviewViewController) }))
            var stack: [UIViewController] = base + [review]
            if let first { stack.append(first) }
            navigation.setViewControllers(stack, animated: true)
        }
    }

    /// 外から（通知・クイックアクション・ショートカット）: いちばん前のウインドウの本棚で始める。
    /// 起動したばかりで本棚がまだ出ていなければ、出るまで少し待つ（最大10秒）。
    static func startWhenReady() {
        TodayReviewLauncher.waiting?.cancel()
        TodayReviewLauncher.waiting = Task { @MainActor in
            for _ in 0..<40 {
                if Task.isCancelled { return }
                if let split = NotesWindowRouter.shared.activeSplit(), split.viewIfLoaded?.window != nil {
                    split.startTodayReview(dismissingSheets: true)
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }
}

extension LibrarySplitViewController {
    /// 今日の復習をすぐ始める（今見ている側の一覧の上に積む）。
    /// dismissingSheets が false なら、シートが出ている間は何もしない（メニューの ⌘R。書きかけを閉じないため）。
    func startTodayReview(dismissingSheets: Bool) {
        if presentedViewController != nil {
            guard dismissingSheets else { return }
            dismiss(animated: false)
        }
        TodayReviewLauncher.start(in: currentNavigation, library: library.cards, notes: library.store)
    }
}
