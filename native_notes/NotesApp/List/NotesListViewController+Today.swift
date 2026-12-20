import UIKit

/// 本棚のホーム（「すべて」の上の「今日」の欄。Library/TodayDashboardView.swift）を、一覧につなぐ所。
/// 今のアプリのホームと同じく、今日の一言・予定への影響の知らせ・今日の面（iPhone は今日のタスクと復習）・目標を出し、
/// 押した所から、予定・今日の復習・単語帳・問題・目標の画面を開く。
/// その上の Swift だけの欄（今からやること・最近開いたノート。Library/HomeLayout.swift の HomeNow・HomeRecent）と、
/// 時間割に合わせて前に出すノート（HomeClassBoost・Library/ClassTimetableStore.swift）もここでつなぐ。
/// いちばん上の「今日の復習を始める」は、押すとすぐ今日の復習を始める（startTodayReview）。
extension NotesListViewController {
    /// 「今日」の欄を出すか: 「すべて」の一覧で、探していない時。「⋯」で隠せる（今日・今からやること・最近開いたノートを全部隠した時）。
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
        // サイドバーが一覧の上に浮いている時は、その分を引いた幅（見えている幅）で決める。
        let insets = collectionView.safeAreaInsets
        let contentWidth = max(0, collectionView.bounds.width - insets.left - insets.right)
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

    /// 欄に値と押した時の動きを入れる。出した上の2つの欄の中身を返す（1分ごとの見直しで、変わったかを比べる）。
    @discardableResult
    func configureTodayDashboardView(_ view: TodayDashboardView, with dashboard: TodayDashboard) -> HomeTop {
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
        view.onNowItem = { [weak self] item in self?.performHomeNowItem(item) }
        view.onStartReview = { [weak self] in self?.startTodayReview() }
        view.onOpenRecent = { [weak self] id in self?.openNote(id) }
        view.recentMenu = { [weak self] id, source in
            guard let self, let note = self.library.document(id: id) else { return nil }
            return self.actions.noteMenu(note, sourceView: source)
        }
        view.thumbnailProvider = { [weak self] id, setImage in
            guard let self, let note = self.library.document(id: id) else { return }
            if let image = self.library.thumbnails.cached(for: note) {
                setImage(image)
                return
            }
            self.library.thumbnails.render(note) { image in setImage(image) }
        }
        let top = collectHomeTop(dashboard: dashboard)
        view.apply(
            dashboard,
            brief: collectHomeBrief(),
            layout: currentHomeLayout(),
            showsGoal: AppServices.shared?.agenda != nil,
            top: top
        )
        return top
    }

    // MARK: 今からやること・最近開いたノート（Swift だけ）

    /// 上の2つの欄の中身（隠した欄は空にする）。
    /// 時間割で今の授業・次の授業が決まり、その教科のノートがあれば（HomeClassCollector）、
    /// 「今からやること」のいちばん上に1行（「次の授業」「授業中」）、「最近開いたノート」の先頭にそのノートを出す。
    func collectHomeTop(dashboard: TodayDashboard, now: Date = Date()) -> HomeTop {
        var top = HomeTop()
        top.showsToday = !TodayDashboardPreference.isHidden()
        let nowHidden = HomeSectionPreference.isNowHidden()
        let recentHidden = HomeSectionPreference.isRecentHidden()
        let openedAt = NoteOpenedMemory.all()
        let documents = library.documents
        let pick = nowHidden && recentHidden ? nil : HomeClassCollector.pick(documents: documents, openedAt: openedAt, now: now)
        if !nowHidden {
            var classItem: HomeNowItem?
            if let pick, let first = pick.noteIDs.first, let note = library.document(id: first) {
                classItem = HomeClassBoost.nowItem(
                    focus: pick.focus, noteID: note.id, noteTitle: note.title, otherCount: pick.noteIDs.count - 1
                )
            }
            // 「今日」の欄があれば、今日の復習はいちばん上の「今日の復習を始める」に出すので、ここには入れない（二重にしない）。
            let nowItems = collectHomeNow(dashboard: dashboard, now: now, includesReview: !top.showsToday)
            let items = HomeClassPick.prepend(classItem, to: nowItems)
            // 予定の置き場が無く、やることも無い時は、欄ごと出さない（いつも「ありません」になるため）。
            top.now = items.isEmpty && AppServices.shared?.agenda == nil ? nil : items
        }
        if !recentHidden {
            top.recent = HomeRecent.select(
                documents: documents,
                openedAt: openedAt,
                lockedIDs: NoteLockStore().lockedIDs(),
                boosted: pick?.noteIDs ?? [],
                classBadge: pick?.focus.badge ?? ""
            )
            if let pick, top.recent.contains(where: { !$0.classBadge.isEmpty }) {
                top.classLabel = pick.focus.label
            }
        }
        return top
    }

    /// 「時間割と授業のノート」の設定をシートで出す（本棚の「⋯」から）。
    func presentClassNotesSettings() {
        let navigation = UINavigationController(rootViewController: ClassNotesSettingsViewController(library: library))
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    /// 今からやることを選ぶ（復習の数は「今日」の欄で数えたものを使う。includesReview が false なら今日の復習の行を入れない）。
    func collectHomeNow(dashboard: TodayDashboard, now: Date = Date(), includesReview: Bool = true) -> [HomeNowItem] {
        let hub = AppServices.shared?.agenda
        let calendar = Calendar.current
        let today = hub?.agenda.today ?? AgendaTime.dateKey(now, calendar: calendar)
        let agendaService = hub?.agenda
        let questions = hub?.classQuestions ?? ClassQuestionStore.shared
        return HomeNow.select(
            agenda: agendaService?.agenda(for: today),
            isChecked: { agendaService?.isChecked(today, $0) ?? false },
            assignments: hub?.assignments.items ?? [],
            classQuestions: questions.open,
            stickersDue: includesReview ? dashboard.stickersDue : 0,
            cardsDue: includesReview ? (dashboard.cardsDue ?? 0) : 0,
            today: today,
            nowMinutes: HomeNow.minutes(of: now, calendar: calendar)
        )
    }

    /// 今からやることの行・ボタン: 予定の項目はノート・問題が付いていればそれを、無ければ学習マネージャーのその時間帯を開く。
    /// 問題は問題のノート（あれば）か問題の画面、復習は今日の復習、わからなかったことは記録したノートのページ。
    func performHomeNowItem(_ item: HomeNowItem) {
        let hub = AppServices.shared?.agenda
        let store = library.store
        switch item.kind {
        case .agenda(_, let blockID, let noteID, let assignmentID):
            if !assignmentID.isEmpty {
                openHomeAssignment(assignmentID, noteID: "")
                return
            }
            if !noteID.isEmpty, store.exists(id: noteID) {
                openNote(noteID)
                return
            }
            guard let hub else { return }
            present(hub.makeRootViewController(showsDoneButton: true, focusBlock: blockID), animated: true)
        case .assignment(let id, let noteID):
            openHomeAssignment(id, noteID: noteID)
        case .review:
            startTodayReview()
        case .classQuestion(let noteID, let page):
            if !noteID.isEmpty, store.exists(id: noteID) {
                AppNavigation.openNote(id: noteID, store: store, in: navigationController, pageIndex: page)
            } else {
                AppNavigation.presentAgenda(from: self)
            }
        case .classNote(let noteID):
            // 授業のノート: 最近開いたノートと同じく、前に見ていたページから開く。
            openNote(noteID)
        }
    }

    /// 問題を開く: 問題のノートがこの端末にあればそれを、無ければ学習マネージャーの上に問題の画面を積んで出す。
    private func openHomeAssignment(_ id: String, noteID: String) {
        let store = library.store
        let hub = AppServices.shared?.agenda
        let assignment = hub?.assignments.assignment(id: id)
        let note = noteID.isEmpty ? (assignment?.noteId ?? "") : noteID
        if !note.isEmpty, store.exists(id: note) {
            openNote(note)
            return
        }
        guard let hub else { return }
        guard let assignment else {
            // まだ一覧に無い（取り直す前）時は、問題の一覧を開く。
            AppNavigation.presentAgenda(.assignments, from: self)
            return
        }
        let navigation = hub.makeRootViewController(showsDoneButton: true)
        navigation.pushViewController(AssignmentDetailViewController(hub: hub, assignment: assignment), animated: false)
        present(navigation, animated: true)
    }

    /// 今日の復習をすぐ始める（ホームの「今日の復習を始める」・今からやることの「復習」・機能を探す）。
    /// 今日の復習の画面を裏で読み、その上に最初の段（暗記マーカーかカード）を重ねて積む（Cards/TodayReviewStart.swift）。
    func startTodayReview() {
        TodayReviewLauncher.start(in: navigationController, library: library.cards, notes: library.store)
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
