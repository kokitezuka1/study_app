import UIKit

/// 本棚の外枠: 左にサイドバー、右にノートの格子（メモ・ファイル・フリーボードと同じ2列）。
/// 狭い画面（Slide Over など）では、サイドバーの一覧から押して入る形になる。
/// ノートを開いている間は、サイドバーを隠して紙を広く使う（戻ると元に戻す）。
@MainActor
final class LibrarySplitViewController: UISplitViewController, UINavigationControllerDelegate {
    let library: LibraryController
    private let sidebar: LibrarySidebarViewController
    private let compactSidebar: LibrarySidebarViewController
    private let secondaryNavigation: UINavigationController
    private let compactNavigation: UINavigationController
    /// ノートを開くために隠したサイドバー（戻ったら出す）。
    private var sidebarHiddenForEditor = false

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

    /// サイドバーの行を開く。フォルダなら、上のフォルダから順に積む（戻るボタンが道筋になる）。
    private func open(_ item: LibrarySidebarViewController.Item, compact: Bool) {
        let controllers: [UIViewController]
        switch item {
        case .scope(let scope):
            controllers = NotesListViewController.stack(for: scope, library: library)
        case .decks:
            guard let cards = library.cards else { return }
            controllers = [AppNavigation.makeDecks(cards: cards, store: library.store)]
        case .foldersHeader:
            return
        }
        if compact {
            compactNavigation.setViewControllers([compactSidebar] + controllers, animated: true)
        } else {
            secondaryNavigation.setViewControllers(controllers, animated: false)
            if case .decks = item { sidebar.selectDecks() }
        }
    }

    // MARK: UINavigationControllerDelegate

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        let isEditor = viewController is NoteEditorViewController
        // 編集画面では、左の端からのなぞりでサイドバーが出ないようにする（ペンの線を取られないため）。
        presentsWithGesture = !isEditor
        guard navigationController === secondaryNavigation else { return }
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
