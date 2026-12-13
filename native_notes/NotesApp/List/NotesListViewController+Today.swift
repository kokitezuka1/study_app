import UIKit

/// 本棚のホーム（「すべて」の上の「今日」の欄。Library/TodayDashboardView.swift）を、一覧につなぐ所。
/// 今のアプリのホームと同じく、今日の一言・予定への影響の知らせ・今日の面（iPhone は今日のタスクと復習）・目標を出し、
/// 押した所から、予定・今日の復習・単語帳・問題・目標の画面を開く。
extension NotesListViewController {
    /// 「今日」の欄を出すか: 「すべて」の一覧で、探していない時。「⋯」で隠せる。
    /// ノートもフォルダも無い時は、今のアプリと同じく「最初のノートを作成」だけを出す（isEmpty）。
    static func showsTodayDashboard(scope: LibraryScope, searching: Bool, hidden: Bool, isEmpty: Bool = false) -> Bool {
        scope == .all && !searching && !hidden && !isEmpty
    }

    /// 今日の面と目標の面を縦に積む幅か（HomeLayout.sideBySideContentWidth より狭い一覧）。
    static func todayDashboardIsCompact(width: CGFloat) -> Bool {
        width < HomeLayout.sideBySideContentWidth
    }

    /// 今の幅でのホームの並べ方（窓の幅で iPhone の並び・数字の帯の 2×2、一覧の幅で横並び・縦積みを決める）。
    func currentHomeLayout() -> HomeLayout {
        let contentWidth = collectionView.bounds.width
        let windowWidth = view.window?.bounds.width ?? splitViewController?.view.bounds.width ?? contentWidth
        return HomeLayout.make(windowWidth: windowWidth, contentWidth: contentWidth)
    }

    /// 今の値を集める（ノートは本棚が読んだものを使う）。
    func collectTodayDashboard() -> TodayDashboard {
        TodayDashboard.collect(
            hub: AppServices.shared?.agenda,
            documents: library.documents,
            cards: library.cards?.store
        )
    }

    /// 今日の一言と、予定への影響の知らせ（予定の置き場が無ければ空）。
    func collectHomeBrief() -> HomeBrief {
        guard let hub = AppServices.shared?.agenda else { return HomeBrief() }
        let today = hub.agenda.today
        let generated = hub.agenda.agenda(for: today)?.generatedAt
        return HomeBrief.make(
            brief: hub.briefs.todayBrief,
            change: hub.briefs.pendingChange(date: today, agendaGeneratedAt: generated)
        )
    }

    /// 欄に値と押した時の動きを入れる。
    func configureTodayDashboardView(_ view: TodayDashboardView, with dashboard: TodayDashboard) {
        view.onOpen = { [weak self] destination in self?.openTodayDestination(destination) }
        view.onToggleItem = { [weak self] id in self?.toggleTodayAgendaItem(id) }
        view.onRebuildAgenda = { [weak self] in
            guard let self else { return }
            AppNavigation.presentAgendaRegenerating(from: self)
        }
        view.onDismissChange = { [weak self] in
            AppServices.shared?.agenda.briefs.dismiss()
            // 閉じた知らせは予定の知らせ（agendaDataChanged）でも消えるが、すぐにも描き直す。
            self?.refreshTodayDashboard()
        }
        view.apply(
            dashboard,
            brief: collectHomeBrief(),
            layout: currentHomeLayout(),
            showsGoal: AppServices.shared?.agenda != nil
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
            AppNavigation.presentAgenda(.assignments, from: self)
        case .goals:
            AppNavigation.presentAgenda(.goals, from: self)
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
