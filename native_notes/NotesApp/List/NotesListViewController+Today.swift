import UIKit

/// 本棚の「すべて」の上の「今日」の欄（Library/TodayDashboard.swift）を、一覧につなぐ所。
/// 押した所から、予定・今日の復習・単語帳・問題・目標の画面を開く。
extension NotesListViewController {
    /// 「今日」の欄を出すか: 「すべて」の一覧で、探していない時。「⋯」で隠せる。
    static func showsTodayDashboard(scope: LibraryScope, searching: Bool, hidden: Bool) -> Bool {
        scope == .all && !searching && !hidden
    }

    /// 2×2 に並べる幅か（今のアプリと同じく、狭い窓・iPhone）。
    static func todayDashboardIsCompact(width: CGFloat) -> Bool {
        width < 760
    }

    /// 今の値を集める（ノートは本棚が読んだものを使う）。
    func collectTodayDashboard() -> TodayDashboard {
        TodayDashboard.collect(
            hub: AppServices.shared?.agenda,
            documents: library.documents,
            cards: library.cards?.store
        )
    }

    /// 欄に値と押した時の動きを入れる。
    func configureTodayDashboardView(_ view: TodayDashboardView, with dashboard: TodayDashboard) {
        view.onOpen = { [weak self] destination in self?.openTodayDestination(destination) }
        view.onToggleItem = { [weak self] id in self?.toggleTodayAgendaItem(id) }
        view.onToggleCollapsed = { [weak self] in
            TodayDashboardPreference.setCollapsed(!TodayDashboardPreference.isCollapsed())
            self?.refreshTodayDashboard()
        }
        view.apply(
            dashboard,
            collapsed: TodayDashboardPreference.isCollapsed(),
            compact: Self.todayDashboardIsCompact(width: collectionView.bounds.width)
        )
    }

    /// 欄の押した所の画面を開く。
    func openTodayDestination(_ destination: TodayDashboardView.Destination) {
        let split = splitViewController as? LibrarySplitViewController
        switch destination {
        case .agenda:
            AppNavigation.presentAgenda(from: self)
        case .todayReview:
            if let split {
                split.show(.todayReview)
            } else {
                navigationController?.pushViewController(TodayReviewViewController(library: library.cards, notes: library.store), animated: true)
            }
        case .cards:
            guard let cards = library.cards else {
                openTodayDestination(.todayReview)
                return
            }
            if let split {
                split.show(.decks)
            } else {
                navigationController?.pushViewController(AppNavigation.makeDecks(cards: cards, store: library.store), animated: true)
            }
        case .assignments:
            guard let hub = AppServices.shared?.agenda else { return }
            // 学習マネージャーを開き、その上に問題を積む（戻ると今日の予定）。
            let navigation = hub.makeRootViewController(showsDoneButton: true)
            navigation.pushViewController(hub.makeAssignmentsViewController(), animated: false)
            present(navigation, animated: true)
        case .goals:
            guard let hub = AppServices.shared?.agenda else { return }
            let navigation = hub.makeRootViewController(showsDoneButton: true)
            navigation.pushViewController(hub.makeGoalsViewController(), animated: false)
            present(navigation, animated: true)
        }
    }

    /// 次にやる予定のチェック（授業でわからなかったことの振り返りなら、わかったにもする）。
    func toggleTodayAgendaItem(_ id: String) {
        guard let hub = AppServices.shared?.agenda else { return }
        let today = hub.agenda.today
        guard let item = hub.agenda.agenda(for: today)?.items.first(where: { $0.id == id }) else { return }
        hub.toggleItem(today, item)
        // 予定の知らせ（agendaDataChanged）でも描き直るが、押した手応えのため、すぐにも描き直す。
        refreshTodayDashboard()
    }
}
