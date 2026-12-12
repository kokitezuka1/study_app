import UIKit

/// 本棚の外枠: 左にサイドバー、右にノートの格子（メモ・ファイル・フリーボードと同じ2列）。
/// 狭い画面（Slide Over など）では、サイドバーの一覧から押して入る形になる。
/// ノートを開いている間は、サイドバーを隠して紙を広く使う（戻ると元に戻す）。
@MainActor
final class LibrarySplitViewController: UISplitViewController, UINavigationControllerDelegate, UISplitViewControllerDelegate {
    let library: LibraryController
    private let sidebar: LibrarySidebarViewController
    private let compactSidebar: LibrarySidebarViewController
    private let secondaryNavigation: UINavigationController
    private let compactNavigation: UINavigationController
    /// ノートを開くために隠したサイドバー（戻ったら出す）。
    private var sidebarHiddenForEditor = false
    /// 右に出している、一覧の場所ではない行（今日の復習・単語帳・苦手）。シートを閉じた後の選び直しに使う。
    private var shownDestination: LibrarySidebarViewController.Item?
    /// 幅が変わって画面を列の間で移している間（ノートを開いた時のサイドバーの出し入れをしない）。
    private var isTransferringStacks = false

    convenience init(store: DocumentStore, cards: CardLibrary?) {
        self.init(library: LibraryController(store: store, cards: cards))
    }

    init(library: LibraryController) {
        self.library = library
        sidebar = LibrarySidebarViewController(library: library, compact: false)
        compactSidebar = LibrarySidebarViewController(library: library, compact: true)
        secondaryNavigation = UINavigationController(rootViewController: NotesListViewController(library: library, scope: .all))
        compactNavigation = UINavigationController(rootViewController: compactSidebar)
        super.init(style: .doubleColumn)

        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        primaryBackgroundStyle = .sidebar
        setViewController(UINavigationController(rootViewController: sidebar), for: .primary)
        setViewController(secondaryNavigation, for: .secondary)
        setViewController(compactNavigation, for: .compact)
        secondaryNavigation.delegate = self
        compactNavigation.delegate = self
        // iPhone（大きい iPhone の横向き）・iPad の Slide Over で幅が変わった時、開いているノートを見える側へ移す。
        delegate = self

        sidebar.onSelect = { [weak self] item in self?.open(item, compact: false) }
        compactSidebar.onSelect = { [weak self] item in self?.open(item, compact: true) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// いま見えている側のナビゲーション（狭い画面では押して入る側）。外から画面を積むときに使う。
    var currentNavigation: UINavigationController {
        isCollapsed ? compactNavigation : secondaryNavigation
    }

    /// 外から（「機能を探す」など）サイドバーの行を開く。
    func show(_ item: LibrarySidebarViewController.Item) {
        open(item, compact: isCollapsed)
    }

    /// アプリ全体の検索（サイドバーの上の虫めがねと同じ）。
    func presentGlobalSearch() {
        AppNavigation.presentGlobalSearch(from: self, store: library.store, cards: library.cards, navigation: currentNavigation)
    }

    /// サイドバーの行を開く。フォルダなら、上のフォルダから順に積む（戻るボタンが道筋になる）。
    private func open(_ item: LibrarySidebarViewController.Item, compact: Bool) {
        let controllers: [UIViewController]
        switch item {
        case .scope(let scope):
            controllers = NotesListViewController.stack(for: scope, library: library)
        case .todayReview:
            controllers = [TodayReviewViewController(library: library.cards, notes: library.store)]
        case .decks:
            guard let cards = library.cards else { return }
            controllers = [AppNavigation.makeDecks(cards: cards, store: library.store)]
        case .weakPoints:
            guard let cards = library.cards else { return }
            let dashboard = WeakPointDashboardViewController(library: cards, notes: library.store)
            let store = library.store
            dashboard.onOpenNote = { [weak dashboard] noteID, pageID in
                AppNavigation.openNote(id: noteID, store: store, in: dashboard?.navigationController, pageID: pageID)
            }
            controllers = [dashboard]
        case .agenda:
            // シートで出す（右の一覧はそのまま）。
            AppNavigation.presentAgenda(from: self)
            (compact ? compactSidebar : sidebar).restoreSelection(to: shownDestination)
            return
        case .secretary:
            if let env = AppServices.shared?.secretary {
                Secretary.present(from: self, environment: env)
            }
            (compact ? compactSidebar : sidebar).restoreSelection(to: shownDestination)
            return
        case .agent:
            present(NoteAgent.make(context: AgentContext()), animated: true)
            (compact ? compactSidebar : sidebar).restoreSelection(to: shownDestination)
            return
        case .foldersHeader:
            return
        }
        switch item {
        case .todayReview, .decks, .weakPoints: shownDestination = item
        default: shownDestination = nil
        }
        if compact {
            compactNavigation.setViewControllers([compactSidebar] + controllers, animated: true)
        } else {
            secondaryNavigation.setViewControllers(controllers, animated: false)
            if item == .todayReview || item == .decks || item == .weakPoints { sidebar.select(item) }
        }
    }

    // MARK: メニューバー（Platform/AppMenuCommands.swift）

    /// 「新規ノート」。見えている一覧があればそこ（今のフォルダ）に、無ければ「すべてのノート」に作る。
    func createNoteFromMenu() {
        guard presentedViewController == nil else { return }
        let nav = currentNavigation
        if let list = nav.topViewController as? NotesListViewController {
            list.newNoteCommand()
            return
        }
        if let list = nav.viewControllers.last(where: { $0 is NotesListViewController }) as? NotesListViewController {
            nav.popToViewController(list, animated: false)
            list.newNoteCommand()
            return
        }
        let list = NotesListViewController(library: library, scope: .all)
        let stack: [UIViewController] = isCollapsed ? [compactSidebar, list] : [list]
        nav.setViewControllers(stack, animated: false)
        list.newNoteCommand()
    }

    /// 「すべてを検索」。
    func presentGlobalSearchFromMenu() {
        guard presentedViewController == nil else { return }
        presentGlobalSearch()
    }

    /// 「設定…」。
    func presentSettingsFromMenu() {
        guard presentedViewController == nil else { return }
        AppNavigation.presentSettings(from: self)
    }

    // MARK: UISplitViewControllerDelegate（幅が変わった時。決まりは Platform/CompactLayout.swift の SplitStackTransfer）

    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column {
        // 狭くなった: 右の列でノートを開いていれば、押して入る側（サイドバーの上）へ移す。
        if let moved = SplitStackTransfer.stackToCollapse(
            secondary: secondaryNavigation.viewControllers,
            isEditor: { $0 is NoteEditorViewController }
        ) {
            isTransferringStacks = true
            // 先に右の列から外す（1つの画面を2つのナビゲーションに同時に入れない）。
            secondaryNavigation.setViewControllers([NotesListViewController(library: library, scope: .all)], animated: false)
            compactNavigation.setViewControllers([compactSidebar as UIViewController] + moved, animated: false)
            isTransferringStacks = false
            sidebarHiddenForEditor = false
        }
        return proposedTopColumn
    }

    func splitViewController(
        _ svc: UISplitViewController,
        displayModeForExpandingToProposedDisplayMode proposedDisplayMode: UISplitViewController.DisplayMode
    ) -> UISplitViewController.DisplayMode {
        // 広くなった: 押して入る側でノートを開いていれば、右の列へ移し、サイドバーは隠して紙を広く使う。
        let library = library
        guard let moved = SplitStackTransfer.stackToExpand(
            compact: compactNavigation.viewControllers,
            root: compactSidebar as UIViewController,
            isEditor: { $0 is NoteEditorViewController },
            isList: { $0 is NotesListViewController },
            makeList: { NotesListViewController(library: library, scope: .all) as UIViewController }
        ) else { return proposedDisplayMode }
        isTransferringStacks = true
        compactNavigation.setViewControllers([compactSidebar], animated: false)
        secondaryNavigation.setViewControllers(moved, animated: false)
        isTransferringStacks = false
        sidebarHiddenForEditor = true
        return .secondaryOnly
    }

    // MARK: UINavigationControllerDelegate

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        let isEditor = viewController is NoteEditorViewController
        // 編集画面では、左の端からのなぞりでサイドバーが出ないようにする（ペンの線を取られないため）。
        presentsWithGesture = !isEditor
        guard navigationController === secondaryNavigation, !isTransferringStacks else { return }
        if isEditor {
            if displayMode == .oneBesideSecondary || displayMode == .oneOverSecondary {
                sidebarHiddenForEditor = true
                hide(.primary)
            }
        } else if sidebarHiddenForEditor {
            sidebarHiddenForEditor = false
            show(.primary)
        }
    }
}
