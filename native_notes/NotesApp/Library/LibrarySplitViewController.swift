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
    /// サイドバーの行ごとに作った画面（広い画面のとき）。もう一度押したときは作り直さずに出すので、すぐ切り替わる。
    private var pageCache: [LibrarySidebarViewController.Item: [UIViewController]] = [:]
    /// ウインドウが出てから開くノート（ウインドウの復元・「新しいウインドウで開く」）。
    private var noteToOpenWhenShown: (id: String, pageIndex: Int?, allowsUnlock: Bool, skipsTrashed: Bool)?
    private var hasAppeared = false
    /// このウインドウで開いているノートが変わった（nil は本棚に戻った）。ウインドウの復元に覚える。
    var onOpenNoteChange: (@MainActor (String?) -> Void)?
    /// 新しいウインドウでノートを開く（このウインドウの SwiftUI の openWindow。外枠が付ける）。
    var openNoteWindow: (@MainActor (String) -> Void)?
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
        // 狭い画面（iPhone・Slide Over）でも、最初の画面はホーム（「すべて」と「今日」の欄）にする。
        // 今のアプリの iPhone と同じく、サイドメニュー（ここではサイドバーの一覧）は左上の戻るボタンから出す。
        compactNavigation.setViewControllers(
            [compactSidebar, NotesListViewController(library: library, scope: .all)], animated: false
        )

        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        // iPadOS 26 は、左の列の昔の面を使わず、サイドバー自身の浮いたガラスの板を見せる（LibrarySidebarViewController）。
        primaryBackgroundStyle = LiquidGlass.isAvailable ? .none : .sidebar
        // サイドバーの位置（設定の「外観 › サイドバーの位置」。左が標準）。
        primaryEdge = LibrarySidebarSettings.edge().primaryEdge
        setViewController(UINavigationController(rootViewController: sidebar), for: .primary)
        setViewController(secondaryNavigation, for: .secondary)
        setViewController(compactNavigation, for: .compact)
        secondaryNavigation.delegate = self
        compactNavigation.delegate = self
        // iPhone（大きい iPhone の横向き）・iPad の Slide Over で幅が変わった時、開いているノートを見える側へ移す。
        delegate = self

        sidebar.onSelect = { [weak self] item in self?.open(item, compact: false) }
        compactSidebar.onSelect = { [weak self] item in self?.open(item, compact: true) }
        NotificationCenter.default.addObserver(self, selector: #selector(sidebarEdgeChanged),
                                               name: LibrarySidebarSettings.didChange, object: nil)
    }

    /// サイドバーの位置の設定が変わった: 開いているウインドウにもすぐ当てる。
    @objc private func sidebarEdgeChanged() {
        primaryEdge = LibrarySidebarSettings.edge().primaryEdge
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// いま見えている側のナビゲーション（狭い画面では押して入る側）。外から画面を積むときに使う。
    var currentNavigation: UINavigationController {
        isCollapsed ? compactNavigation : secondaryNavigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ホームと同じ色のにじみを、分割画面のいちばん後ろに1枚だけ敷く（左のサイドバーのガラスが、これを透かす）。
        GlassScreen.applyBackground(view)
        // 右下の秘書ボタン（本棚にもノートにも出す。押すと小さな秘書の窓。Secretary/SecretaryMiniPanel.swift）。
        // 設定の「秘書を表示」で隠せる。UI テストでは置かない（下の行を押すのを邪魔しないように）。
        if let env = AppServices.shared?.secretary, !ProcessInfo.processInfo.arguments.contains("-UITestTempStore") {
            dock = SecretaryMiniPanel.installDock(in: self, environment: env)
        }
    }

    /// 右下の秘書ボタン。列の画面が入れ替わっても、いつもいちばん上に置く（下に潜ると押せなくなるため）。
    private weak var dock: UIView?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let dock, view.subviews.last !== dock {
            view.bringSubviewToFront(dock)
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // 起動の時だけ、本棚が出る直前にアニメーションをかぶせる（読み込みは裏で進む）。
        LaunchAnimationView.runOnce(in: view.window)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        if let request = noteToOpenWhenShown {
            noteToOpenWhenShown = nil
            openNote(id: request.id, pageIndex: request.pageIndex, allowsUnlock: request.allowsUnlock, skipsTrashed: request.skipsTrashed)
        }
    }

    // MARK: ウインドウ（iPad の複数ウインドウ）

    /// このウインドウでノートを開く。まだ画面に出ていなければ、出てから開く。
    /// `allowsUnlock` が false なら、ロックしたノートは開かない（復元のたびに Face ID を求めないため）。
    /// `skipsTrashed` なら、ゴミ箱のノートは開かない（今のアプリと同じく、新しいウインドウ・復元の最初のノートとしても）。
    func openNote(id: String, pageIndex: Int? = nil, allowsUnlock: Bool = true, skipsTrashed: Bool = false) {
        guard hasAppeared else {
            noteToOpenWhenShown = (id, pageIndex, allowsUnlock, skipsTrashed)
            return
        }
        if !allowsUnlock, NoteLock.shared.needsUnlock(id) { return }
        if skipsTrashed, library.document(id: id)?.isTrashed == true { return }
        // 既にこのノートを開いていれば、積み直さない。
        if let top = currentNavigation.topViewController as? NoteEditorViewController, top.document.id == id { return }
        AppNavigation.openNote(id: id, store: library.store, in: currentNavigation, pageIndex: pageIndex)
    }

    /// いま開いているノートの編集画面（無ければ nil）。秘書の会話に、開いているノートを付けるため。
    var openEditor: NoteEditorViewController? {
        currentNavigation.topViewController as? NoteEditorViewController
    }

    /// 裏へ回る時: 開いているノートの書きかけを確定する（保存はこの後でまとめて書く）。
    func commitPendingEdits() {
        for navigation in [secondaryNavigation, compactNavigation] {
            for case let editor as NoteEditorViewController in navigation.viewControllers {
                editor.commitPendingEdits()
            }
        }
    }

    /// 開いているノートを知らせ、ウインドウの名前（App スイッチャー・Stage Manager に出る）を合わせる。
    private func reportOpenNote() {
        let editor = currentNavigation.viewControllers.last { $0 is NoteEditorViewController } as? NoteEditorViewController
        view.window?.windowScene?.title = editor?.document.title
        onOpenNoteChange?(editor?.document.id)
        if let editor {
            // ホーム画面のクイックアクションの「最近のノート」。
            QuickActions.shared.noteOpened(id: editor.document.id, title: editor.document.title)
            // ホームの「最近開いたノート」（Library/HomeLayout.swift の HomeRecent）。
            NoteOpenedMemory.record(noteID: editor.document.id)
        }
    }

    /// 外から（「機能を探す」など）サイドバーの行を開く。
    func show(_ item: LibrarySidebarViewController.Item) {
        open(item, compact: isCollapsed)
    }

    /// アプリ全体の検索（一覧の検索の欄の右の印・「⋯ › 本文・手書きも検索」と同じ）。
    func presentGlobalSearch() {
        AppNavigation.presentGlobalSearch(from: self, store: library.store, cards: library.cards, navigation: currentNavigation)
    }

    /// サイドバーの行を開く。フォルダなら、上のフォルダから順に積む（戻るボタンが道筋になる）。
    private func open(_ item: LibrarySidebarViewController.Item, compact: Bool) {
        // 広い画面では、前に作った画面を使い回す（一覧を作り直す・全部数え直すと、押してから出るまでが遅かった）。
        if !compact, item != .agent, item != .foldersHeader, let cached = pageCache[item],
           cached.allSatisfy({ $0.navigationController == nil || $0.navigationController === secondaryNavigation }) {
            if secondaryNavigation.viewControllers.map(ObjectIdentifier.init) != cached.map(ObjectIdentifier.init) {
                secondaryNavigation.setViewControllers(cached, animated: false)
            }
            switch item {
            case .todayReview, .decks, .weakPoints, .agenda, .secretary, .assignments, .problemBox, .sapuri, .morningAudio:
                shownDestination = item
            default: shownDestination = nil
            }
            if shownDestination == item { sidebar.select(item) }
            return
        }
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
        // 「学習」の行は、今のアプリと同じく右（狭い時は次の画面）にページとして出す（シートにしない）。
        case .agenda:
            guard let hub = AppServices.shared?.agenda else { return }
            controllers = [AgendaViewController(hub: hub)]
        case .secretary:
            guard let env = AppServices.shared?.secretary else { return }
            controllers = [SecretaryViewController(environment: env)]
        case .agent:
            present(NoteAgent.make(context: AgentContext()), animated: true)
            (compact ? compactSidebar : sidebar).restoreSelection(to: shownDestination)
            return
        case .assignments, .sapuri:
            // 今のアプリのサイドメニューの「問題」「受講予定表」。
            guard let hub = AppServices.shared?.agenda else { return }
            controllers = [item == .assignments ? hub.makeAssignmentsViewController() : hub.makeSapuriViewController()]
        case .problemBox:
            guard let hub = AppServices.shared?.agenda else { return }
            controllers = [hub.makeProblemBoxViewController()]
        case .morningAudio:
            // 今朝の音声（朝の学校連絡）。
            controllers = [MorningAudioViewController()]
        case .foldersHeader:
            return
        }
        switch item {
        case .todayReview, .decks, .weakPoints, .agenda, .secretary, .assignments, .problemBox, .sapuri, .morningAudio:
            shownDestination = item
        default: shownDestination = nil
        }
        if compact {
            compactNavigation.setViewControllers([compactSidebar] + controllers, animated: true)
        } else {
            secondaryNavigation.setViewControllers(controllers, animated: false)
            if shownDestination == item { sidebar.select(item) }
            // 今日の復習は開くたびに数え直したいので、使い回さない。
            if item != .todayReview { pageCache[item] = controllers }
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

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        guard navigationController === currentNavigation else { return }
        reportOpenNote()
    }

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

/// 本棚のサイドバーの位置（今のアプリの設定「サイドバーの位置」に当たる。今のアプリはペンケースの左右だった）。
enum LibrarySidebarEdge: String, CaseIterable, Sendable {
    case left
    case right

    var label: String {
        switch self {
        case .left: "左"
        case .right: "右"
        }
    }

    /// 左から右へ書く言葉の画面では、leading が左、trailing が右。
    var primaryEdge: UISplitViewController.PrimaryEdge {
        switch self {
        case .left: .leading
        case .right: .trailing
        }
    }
}

/// サイドバーの位置の設定（この端末だけで覚える）。
enum LibrarySidebarSettings {
    static let key = "notes.library.sidebarEdge"
    static let didChange = Notification.Name("LibrarySidebarSettingsDidChange")

    static func edge(_ defaults: UserDefaults = .standard) -> LibrarySidebarEdge {
        defaults.string(forKey: key).flatMap(LibrarySidebarEdge.init(rawValue:)) ?? .left
    }

    static func setEdge(_ edge: LibrarySidebarEdge, _ defaults: UserDefaults = .standard) {
        defaults.set(edge.rawValue, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
