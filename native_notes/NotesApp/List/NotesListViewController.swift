import UIKit
import UniformTypeIdentifiers

/// 本棚の一覧。上にフォルダ、下にノートの1ページ目の絵を並べる（ファイル・フリーボード・メモのギャラリーと同じ見せ方）。
///
/// - 場所（scope）: すべて・お気に入り・未分類・ゴミ箱・フォルダ。フォルダを押すと中へ（戻るボタンが道筋になる）。
///   フォルダの中では、題名を押すと上のフォルダへ移れるメニューとフォルダの操作が出る。
/// - 新規作成（今のフォルダに入る）・開く・読み込み（JSON・PDF）・PDF への書き出し・題名とフォルダ名で探す・並べ替え・教科ごとに分ける。
/// - 長押しのメニュー: 名前と教科・お気に入り・複製・フォルダに移動・書き出し・ゴミ箱。フォルダは名前・色・移動・削除。
/// - ドラッグ: ノートやフォルダをフォルダ（格子の中・サイドバー）に落として移す。
/// - 「選択」（2本指でなぞっても始まる）: ノートとフォルダを選んで、まとめて移動・お気に入り・複製・PDFで書き出す・削除。
/// - 新規ノートは覚えた用紙（白紙・罫線・方眼など）で作る。新規ボタンの長押しで用紙を選べる。
/// - 移動・お気に入り・ゴミ箱・フォルダの操作は「元に戻す」で戻せる（左上のボタン・本体を振る）。
/// - 上のバーは今のアプリ（Flutter のライブラリ）と同じ並び: 左に大きな題名、右に「並べ替え・選択・新しいフォルダ・その他」の
///   ひとまとまりと、少し離していちばん右に新規ノート。題名の下にいつも検索の欄があり、その右の印で本文・手書きも探す。
///   選ぶ時は、左に「キャンセル」、右に「すべて選択」（下のバーに移動・お気に入り・複製・書き出し・削除）。
@MainActor
final class NotesListViewController: UICollectionViewController, UIDocumentPickerDelegate, UISearchResultsUpdating,
    UISearchBarDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate, UINavigationItemRenameDelegate {
    /// 一覧の右上のボタン。
    enum TopBarButton: Equatable {
        case sort
        case select
        case newFolder
        case more
        case newNote
        case emptyTrash
    }

    private enum Section: Hashable {
        case folders
        /// ノート（教科ごとに分けるときは教科の名前。分けないときは ""）。
        case notes(String)
    }

    private enum Item: Hashable {
        case folder(String)
        case note(String)
    }

    let library: LibraryController
    /// 出している場所。フォルダの名前が変わったり消えたりすると、付け替える。
    private(set) var scope: LibraryScope

    private var store: DocumentStore { library.store }
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var sectionTitles: [Section: String] = [:]
    private var searchText = ""
    /// 編集画面から戻った時に、ディスクから読み直す。
    private var needsReloadOnAppear = false
    private(set) lazy var actions: LibraryActions = {
        let actions = LibraryActions(library: library, presenter: self)
        actions.openScope = { [weak self] scope in self?.open(scope) }
        actions.openNote = { [weak self] id in self?.openNote(id) }
        actions.exportPDF = { [weak self] id, anchor in self?.exportPDF(id: id, anchor: anchor) }
        actions.exportWithOptions = { [weak self] id, anchor in self?.exportWithOptions(id: id, anchor: anchor) }
        actions.exportRaw = { [weak self] id, anchor in self?.exportRaw(ids: [id], anchor: anchor, barItem: nil) }
        return actions
    }()
    private lazy var undoItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "arrow.uturn.backward"),
            primaryAction: UIAction(title: "元に戻す") { [weak self] _ in self?.library.undoManager.undo() },
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { completion([]); return }
                let canRedo = self.library.undoManager.canRedo
                let name = self.library.undoManager.redoActionName
                let redo = UIAction(
                    title: canRedo && !name.isEmpty ? "やり直す: \(name)" : "やり直す",
                    image: UIImage(systemName: "arrow.uturn.forward"),
                    attributes: canRedo ? [] : .disabled
                ) { [weak self] _ in self?.library.undoManager.redo() }
                completion([redo])
            }])
        )
        item.accessibilityIdentifier = "libraryUndoButton"
        item.accessibilityLabel = "元に戻す"
        return item
    }()

    /// 書き出し（PDF・PNG・印刷・元データの zip）と、zip の読み込み（Library/NoteExportCoordinator.swift）。
    private lazy var exporter = NoteExportCoordinator(presenter: self, store: store)
    /// 新規ノートの用紙の絵を作っている間（2冊できないように）。
    private var isCreatingNote = false
    /// 「今日」の欄の中身（Library/TodayDashboard.swift）と、格子の上に出しているか。
    private var todayDashboard = TodayDashboard()
    private var layoutShowsTodayDashboard = false
    /// 「今日」の欄の並べ方（HomeLayout。幅が変わって変わったら描き直す）。
    private var todayDashboardLayout: HomeLayout?
    /// 出している上の2つの欄（今からやること・最近開いたノート）と、見えている間だけ1分ごとに見直す時計
    /// （「今」「まもなく」・授業のノートが時刻で変わるため。変わった時だけ描き直す）。
    private var shownHomeTop: HomeTop?
    private var homeClockTimer: Timer?
    #if DEBUG
    private var didRunTestImport = false
    #endif

    /// 今までの入口（サイドバー無しで、この一覧だけを使う）。
    convenience init(store: DocumentStore, cards: CardLibrary? = nil) {
        self.init(library: LibraryController(store: store, cards: cards), scope: .all)
    }

    init(library: LibraryController, scope: LibraryScope) {
        self.library = library
        self.scope = scope
        super.init(collectionViewLayout: UICollectionViewFlowLayout())
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// その場所を開くときの画面の積み方（フォルダなら、いちばん上のフォルダから順に）。
    static func stack(for scope: LibraryScope, library: LibraryController) -> [NotesListViewController] {
        if case .folder(let path) = scope {
            return FolderTree.ancestorsAndSelf(path).map { NotesListViewController(library: library, scope: .folder($0)) }
        }
        return [NotesListViewController(library: library, scope: scope)]
    }

    /// 題名・教科・フォルダで絞る（今のアプリの検索の欄と同じ。大文字・小文字、ひらがな・カタカナの幅は区別しない）。空なら全部。
    static func filter(_ notes: [StudyDocument], by text: String) -> [StudyDocument] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return notes }
        let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]
        return notes.filter { note in
            [note.title, note.subject, note.group].contains { $0.range(of: query, options: options) != nil }
        }
    }

    /// フォルダを作れる・入れられる場所（すべて・フォルダの中）。
    static func holdsFolders(_ scope: LibraryScope) -> Bool {
        switch scope {
        case .all, .folder: true
        default: false
        }
    }

    /// 右上のボタン（左から右の順）。今のアプリのライブラリの上のバーと同じ並び:
    /// 並べ替え・選択・新しいフォルダ・その他 ｜ 新規ノート（いちばん右に離して置く）。
    /// 新しいフォルダは、幅の狭い時（iPhone・Slide Over）は出さない（新規の長押しにある。今のアプリと同じ）。
    /// ゴミ箱では並べ替え・新規の代わりに、選択・その他 ｜ 空にする。
    static func topBarButtons(for scope: LibraryScope, compactWidth: Bool) -> [TopBarButton] {
        if scope == .trash { return [.select, .more, .emptyTrash] }
        var buttons: [TopBarButton] = [.sort, .select]
        if holdsFolders(scope) && !compactWidth { buttons.append(.newFolder) }
        buttons += [.more, .newNote]
        return buttons
    }

    // MARK: 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationController?.navigationBar.prefersLargeTitles = true
        layoutShowsTodayDashboard = shouldShowTodayDashboard
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        applyHomeBackground()
        collectionView.alwaysBounceVertical = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        configureDataSource()

        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "タイトル・教科・フォルダを検索"
        // 今のアプリと同じく、検索の欄の右に「本文・手書きも検索」（アプリ全体の検索）の印を置く。
        search.searchBar.delegate = self
        search.searchBar.showsBookmarkButton = true
        search.searchBar.setImage(UIImage(systemName: "doc.text.magnifyingglass"), for: .bookmark, state: .normal)
        navigationItem.searchController = search
        // 検索の欄は題名の下にいつも出しておく（今のアプリと同じ）。
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.preferredSearchBarPlacement = .stacked
        navigationItem.leftItemsSupplementBackButton = true

        updateTitle()
        applySnapshot(animated: false)

        NotificationCenter.default.addObserver(self, selector: #selector(libraryDidChange), name: .libraryDidChange, object: library)
        // テーマ（ドット・標準）を切り替えたら、その場で描き直す。
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange), name: ThemeService.didChange, object: nil)
        // ほかの端末・秘書がノートを変えたら読み直す。
        NotificationCenter.default.addObserver(self, selector: #selector(notesChangedElsewhere), name: .homeSyncNoteDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(notesChangedElsewhere), name: .secretaryDidEditNote, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        // 「今日」の欄: 予定・問題・目標・授業でわからなかったことが変わった時、日付が変わった時に数え直す。
        for name in [Notification.Name.agendaDataChanged, ClassQuestionStore.didChange, UIApplication.significantTimeChangeNotification,
                     HomeClassPreference.didChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(todayDataDidChange), name: name, object: nil)
        }

        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoStateDidChange), name: name, object: library.undoManager)
        }
        // 幅が変わったら（Slide Over・画面の分割）、右上のボタンを並べ直す。
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: NotesListViewController, _: UITraitCollection) in
            controller.updateBarItems()
        }
    }

    /// 初めて出る時か（viewDidLoad で並べたばかりなので、もう一度並べない）。
    private var firstAppearance = true

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if needsReloadOnAppear {
            needsReloadOnAppear = false
            // 読み直すと libraryDidChange で一覧と「今日」の欄も描き直すので、ここでは二度しない。
            library.reload()
        } else if firstAppearance {
            // 一覧は viewDidLoad で並べてある。「今日」の欄は、画面を出してから数える（押してすぐ出るように）。
            DispatchQueue.main.async { [weak self] in self?.refreshTodayDashboard() }
        } else {
            applySnapshot(animated: false)
            // 復習やカードをめくって戻った時も、数え直す（画面を出してから）。
            DispatchQueue.main.async { [weak self] in self?.refreshTodayDashboard() }
        }
        firstAppearance = false
        updateBarItems()
        updateRefreshControl()
    }

    /// 「今日」の欄を最後に並べた時の一覧の幅。
    private var lastDashboardWidth: CGFloat = 0

    /// 最後に格子を並べた時の、見えている幅（変わったら並べ直す）。
    private var lastLayoutWidth: CGFloat = 0

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let visible = visibleContentWidth(sideInsets: 0)
        if abs(visible - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = visible
            collectionView.collectionViewLayout.invalidateLayout()
        }
        // 幅が変わって「今日」の欄の並び（iPhone の並び・横並び・縦積み・数字の帯の 2×2）が変わったら、描き直す。
        // 並びの種類が同じでも幅が変わったら（サイドバーを出した・隠した時）、欄を今の幅で並べ直す（はみ出して切れないように）。
        let insets = collectionView.safeAreaInsets
        let width = collectionView.bounds.width - insets.left - insets.right
        if layoutShowsTodayDashboard, let shown = todayDashboardLayout,
           shown != currentHomeLayout() || abs(width - lastDashboardWidth) > 0.5 {
            lastDashboardWidth = width
            refreshTodayDashboard()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        library.didShow(scope)
        becomeFirstResponder()
        // 時間割をカレンダーから入れる設定なら、少し時間がたっていれば入れ直す（3時間おき・カレンダーが変わった時）。
        TimetableCalendarFill.runIfNeeded()
        startHomeClock()
        if navigationController?.viewControllers.first === self {
            MorningAudioPrompt.presentIfNeeded(from: self)
        }
        #if DEBUG
        // UI テスト用: -UITestImportPaths <パス,パス> があれば、ファイル選択を飛ばして読み込む。
        let arguments = ProcessInfo.processInfo.arguments
        if !didRunTestImport, let index = arguments.firstIndex(of: "-UITestImportPaths"), index + 1 < arguments.count {
            didRunTestImport = true
            let urls = arguments[index + 1].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            importFiles(urls)
        }
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isEditing { setEditing(false, animated: false) }
        stopHomeClock()
    }

    /// 見えている間だけ、分の変わり目ごとに上の欄（今日の復習の数・今からやること・最近開いたノート）を見直す（変わった時だけ描き直す）。
    private func startHomeClock() {
        stopHomeClock()
        let now = Date()
        let nextMinute = (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 61
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: nextMinute), interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.homeClockTick() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        homeClockTimer = timer
    }

    private func stopHomeClock() {
        homeClockTimer?.invalidate()
        homeClockTimer = nil
    }

    private func homeClockTick() {
        guard isViewLoaded, view.window != nil, layoutShowsTodayDashboard else { return }
        // 後ろのウインドウでは数え直さない（前に出た時の読み直しで描く）。
        guard isShownInActiveWindow else {
            needsReloadOnAppear = true
            return
        }
        // 今日の復習の数（日付が変わった・ほかの端末でカードをめくった）も見直す。
        let fresh = collectTodayDashboard()
        if fresh != todayDashboard || collectHomeTop(dashboard: fresh) != shownHomeTop {
            refreshTodayDashboard()
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    /// 本棚の「元に戻す」（本体を振る・キーボードの ⌘Z もこれを使う）。
    override var undoManager: UndoManager? { library.undoManager }

    override var keyCommands: [UIKeyCommand]? {
        var commands = [UIKeyCommand(title: "新規ノート", action: #selector(newNoteCommand), input: "n", modifierFlags: .command)]
        if canHoldFolders {
            commands.append(UIKeyCommand(title: "新しいフォルダ", action: #selector(newFolderCommand), input: "n", modifierFlags: [.command, .shift]))
        }
        commands.append(UIKeyCommand(title: "機能を探す", action: #selector(featureFinderCommand), input: "k", modifierFlags: .command))
        if isEditing {
            // 選ぶ間: esc でやめる・⌘⌫ でゴミ箱へ（ファイルアプリと同じ）。
            commands.append(UIKeyCommand(title: "選ぶのをやめる", action: #selector(endSelectionCommand), input: UIKeyCommand.inputEscape))
            if scope != .trash {
                commands.append(UIKeyCommand(title: "ゴミ箱に入れる", action: #selector(trashSelectionCommand),
                                             input: UIKeyCommand.inputDelete, modifierFlags: .command))
            }
        }
        return commands
    }

    @objc private func endSelectionCommand() {
        setEditing(false, animated: true)
    }

    @objc private func trashSelectionCommand() {
        deleteSelection()
    }

    /// ⌘A・メニューの「すべてを選択」: 選ぶ状態にして全部を選ぶ（ファイルアプリと同じ）。
    /// 検索の欄に字を打っている間は、欄の方が先に受ける（字を全部選ぶ）。
    override func selectAll(_ sender: Any?) {
        guard let dataSource else { return }
        let items = dataSource.snapshot().itemIdentifiers
        guard !items.isEmpty else { return }
        if !isEditing { setEditing(true, animated: true) }
        for item in items {
            guard let indexPath = dataSource.indexPath(for: item) else { continue }
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
        updateBarItems()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.selectAll(_:)) {
            return (dataSource?.snapshot().numberOfItems ?? 0) > 0
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// ⌘N とメニューバーの「新規ノート」（LibrarySplitViewController.createNoteFromMenu）。
    @objc func newNoteCommand() { createNote() }
    @objc private func featureFinderCommand() { showFeatureFinder() }
    @objc private func newFolderCommand() { actions.askNewFolder(parent: scope.folderForNewNotes) }

    @objc private func libraryDidChange() {
        followFolderChanges()
        applySnapshot(animated: view.window != nil)
        updateBarItems()
        // 最初のノートができた・全部消えた時は、「今日」の欄を出す・隠す。
        updateTodayDashboardVisibility()
        refreshTodayDashboard()
    }

    @objc private func todayDataDidChange() {
        refreshTodayDashboard()
    }

    // MARK: 今日の欄

    /// 今「今日」の欄を出すべきか。
    private var shouldShowTodayDashboard: Bool {
        Self.showsTodayDashboard(
            scope: scope,
            searching: !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            // 今日・今からやること・最近開いたノートを全部隠した時だけ、欄ごと出さない。
            hidden: HomeSectionPreference.allHidden(),
            isEmpty: library.documents.isEmpty && library.folders(in: .all).isEmpty
        )
    }

    /// 「⋯」でホームの欄を出す・隠すを切り替えた時: 欄ごと出す・隠すが変われば組み直し、変わらなければ中身を描き直す。
    private func homeSectionsDidChange() {
        updateTodayDashboardVisibility()
        refreshTodayDashboard()
    }

    /// 出すか・隠すかが変わったら、格子の組み方を替える。
    private func updateTodayDashboardVisibility() {
        guard isViewLoaded else { return }
        let show = shouldShowTodayDashboard
        guard show != layoutShowsTodayDashboard else { return }
        layoutShowsTodayDashboard = show
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        refreshTodayDashboard()
    }

    /// 「今日」の欄を数え直し、出ていれば描き直す（高さが変わるので並べ直す）。
    func refreshTodayDashboard() {
        guard isViewLoaded, layoutShowsTodayDashboard else { return }
        todayDashboard = collectTodayDashboard()
        todayDashboardLayout = currentHomeLayout()
        let headers = collectionView.visibleSupplementaryViews(ofKind: TodayDashboardHeaderView.elementKind)
        guard !headers.isEmpty else { return }
        for case let header as TodayDashboardHeaderView in headers {
            shownHomeTop = configureTodayDashboardView(header.dashboardView, with: todayDashboard)
        }
        collectionView.collectionViewLayout.invalidateLayout()
    }

    /// 本棚の後ろ。iPadOS 26 では、ガラスの面が透けて見えるよう、色のにじみを敷く（Theme/LiquidGlass.swift）。
    private func applyHomeBackground() {
        collectionView.backgroundColor = DotTheme.isOn ? DotTheme.background : .systemBackground
        if LiquidGlass.isAvailable {
            collectionView.backgroundView = LiquidBackdropView(dark: DotTheme.isOn)
            collectionView.backgroundColor = .clear
        } else {
            collectionView.backgroundView = nil
        }
    }

    @objc private func themeDidChange() {
        guard isViewLoaded else { return }
        applyHomeBackground()
        applySnapshot(animated: false, reconfigureAll: true)
        collectionView.collectionViewLayout.invalidateLayout()
        refreshVisibleHeaders()
        refreshTodayDashboard()
    }

    /// 同期でノートが続けて届く間は、読み直しを少し待ってまとめる（1冊ごとに一覧を作り直すと重いため）。
    private var pendingElsewhereReload: Task<Void, Never>?

    /// このウインドウが前に出ていて、この一覧が見えているか。窓をいくつも開いた時、
    /// 後ろのウインドウは読み直しを後回しにする（前のアプリは全部の窓が毎回読み直して重かった）。
    private var isShownInActiveWindow: Bool {
        guard let window = view.window else { return false }
        guard let scene = window.windowScene else { return true }
        return scene.activationState == .foregroundActive
    }

    /// 後回しにした読み直しを、ウインドウが前に出た時にする。
    @objc private func sceneDidActivate(_ note: Notification) {
        guard let scene = note.object as? UIWindowScene, scene === view.window?.windowScene,
              needsReloadOnAppear else { return }
        needsReloadOnAppear = false
        library.reload()
    }

    @objc private func notesChangedElsewhere() {
        guard isShownInActiveWindow else {
            needsReloadOnAppear = true
            return
        }
        guard pendingElsewhereReload == nil else { return }
        pendingElsewhereReload = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self else { return }
            self.pendingElsewhereReload = nil
            if self.isShownInActiveWindow {
                self.library.reload()
            } else {
                self.needsReloadOnAppear = true
            }
        }
    }

    @objc private func undoStateDidChange() {
        undoItem.isEnabled = library.undoManager.canUndo
    }

    /// 出しているフォルダの名前が変わった・消えた時に、新しい道筋（無ければ残っている親）に付け替える。
    private func followFolderChanges() {
        guard case .folder(let path) = scope else { return }
        var newScope = scope
        if let move = library.lastFolderMove, FolderTree.isWithin(path, move.from) {
            newScope = .folder(FolderTree.moved(path, from: move.from, to: move.to))
        } else if !library.folderExists(path) {
            var parent = FolderTree.parentOf(path)
            while !parent.isEmpty, !library.folderExists(parent) { parent = FolderTree.parentOf(parent) }
            newScope = parent.isEmpty ? .all : .folder(parent)
        }
        guard newScope != scope else { return }
        scope = newScope
        updateTitle()
        // フォルダが消えて「すべて」に戻った時は「今日」の欄も出す。
        updateTodayDashboardVisibility()
        if view.window != nil { library.didShow(scope) }
    }

    private var canHoldFolders: Bool { Self.holdsFolders(scope) }

    // MARK: 題名と道筋

    private func updateTitle() {
        title = scope.title
        if case .folder(let path) = scope {
            // ファイルアプリと同じく、題名を押すと上のフォルダとフォルダの操作が出る。
            navigationItem.style = .browser
            navigationItem.largeTitleDisplayMode = .never
            navigationItem.renameDelegate = self
            navigationItem.titleMenuProvider = { [weak self] suggested in
                guard let self else { return nil }
                return self.titleMenu(path: path, suggested: suggested)
            }
        } else {
            navigationItem.style = .navigator
            navigationItem.largeTitleDisplayMode = .always
            navigationItem.renameDelegate = nil
            navigationItem.titleMenuProvider = nil
        }
    }

    private func titleMenu(path: String, suggested: [UIMenuElement]) -> UIMenu {
        // 上のフォルダ（近い順）と、いちばん上の「すべて」。
        var places: [UIMenuElement] = FolderTree.ancestorsAndSelf(FolderTree.parentOf(path)).reversed().map { ancestor in
            UIAction(title: FolderTree.nameOf(ancestor), image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.jump(to: .folder(ancestor))
            }
        }
        places.append(UIAction(title: "すべてのノート", image: UIImage(systemName: "square.grid.2x2")) { [weak self] _ in
            self?.jump(to: .all)
        })
        let favorite = library.tree.isFavorite(path)
        return UIMenu(children: [
            UIMenu(title: "場所", options: .displayInline, children: places),
            UIMenu(options: .displayInline, children: suggested + [
                UIAction(
                    title: favorite ? "お気に入りから外す" : "お気に入りに追加",
                    image: UIImage(systemName: favorite ? "star.slash" : "star")
                ) { [weak self] _ in self?.library.setFolderFavorite(path, !favorite) },
                UIAction(title: "この中に新しいフォルダ", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                    self?.actions.askNewFolder(parent: path)
                },
                UIAction(title: "移動…", image: UIImage(systemName: "folder.badge.gearshape")) { [weak self] _ in
                    self?.actions.pickFolderDestination(for: path)
                },
            ]),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "フォルダを削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.actions.confirmDeleteFolder(path)
                },
            ]),
        ])
    }

    func navigationItem(_ navigationItem: UINavigationItem, didEndRenamingWith title: String) {
        guard case .folder(let path) = scope else { return }
        if library.renameFolder(path, to: title) == nil {
            // 変えられなかった（空・同じ名前）ときは、元の題名に戻す。
            updateTitle()
        }
    }

    /// 場所を開く。今のフォルダのすぐ下なら積み、それ以外は道筋ごと入れ替える。
    private func open(_ target: LibraryScope) {
        let here: String? = scope == .all ? "" : scope.folderPath
        if case .folder(let path) = target, let here, FolderTree.parentOf(path) == here {
            navigationController?.pushViewController(NotesListViewController(library: library, scope: target), animated: true)
        } else {
            jump(to: target)
        }
    }

    /// 道筋ごと入れ替える（同じ場所が積んであれば、そこまで戻る）。
    private func jump(to target: LibraryScope) {
        guard let navigation = navigationController else { return }
        if let existing = navigation.viewControllers.first(where: { ($0 as? NotesListViewController)?.scope == target }) {
            navigation.popToViewController(existing, animated: true)
            return
        }
        let prefix = Array(navigation.viewControllers.prefix { !($0 is NotesListViewController) })
        let root: [UIViewController]
        // サイドバーの無い時は「すべて」をいちばん下に残す（戻るといつも本棚の入口へ）。
        if splitViewController == nil, target != .all {
            root = [NotesListViewController(library: library, scope: .all)]
        } else {
            root = []
        }
        navigation.setViewControllers(prefix + root + Self.stack(for: target, library: library), animated: true)
    }

    // MARK: ボタン

    private func updateBarItems() {
        guard isViewLoaded else { return }
        undoItem.isEnabled = library.undoManager.canUndo
        // 選ぶ間は戻るボタンを隠して、左を「キャンセル」だけにする（今のアプリと同じ）。
        navigationItem.hidesBackButton = isEditing
        if isEditing {
            // 今のアプリと同じ: 左に「キャンセル」、右に「すべて選択／すべて解除」。
            let cancel = UIBarButtonItem(title: "キャンセル", primaryAction: UIAction { [weak self] _ in
                self?.setEditing(false, animated: true)
            })
            cancel.accessibilityIdentifier = "librarySelectCancelButton"
            navigationItem.leftBarButtonItems = [cancel]
            let all = dataSource?.snapshot().numberOfItems ?? 0
            let allSelected = all > 0 && (collectionView.indexPathsForSelectedItems ?? []).count == all
            navigationItem.rightBarButtonItems = [UIBarButtonItem(
                title: allSelected ? "すべて解除" : "すべて選択",
                primaryAction: UIAction { [weak self] _ in self?.toggleSelectAll() }
            )]
            updateSelectionUI()
            return
        }
        title = scope.title

        // 右上: 今のアプリの並び（topBarButtons）。rightBarButtonItems は右から順に入れる。
        let compactWidth = traitCollection.horizontalSizeClass == .compact
        var right: [UIBarButtonItem] = []
        for button in Self.topBarButtons(for: scope, compactWidth: compactWidth).reversed() {
            let item = barItem(for: button)
            right.append(item)
            if button == .newNote || button == .emptyTrash {
                // いちばん右のボタンは、ほかのボタンのまとまりから離す（iPadOS 26 では別のガラスになる）。
                right.append(.fixedSpace(0))
            }
        }
        navigationItem.rightBarButtonItems = right

        var left: [UIBarButtonItem] = []
        let isRoot = navigationController?.viewControllers.first === self
        if splitViewController == nil && isRoot {
            // サイドバーの無い時の入口: お気に入り・未分類・ゴミ箱・単語帳。
            let places = UIBarButtonItem(
                image: UIImage(systemName: "sidebar.left"),
                menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.placesMenuElements() ?? [])
                }])
            )
            places.accessibilityIdentifier = "libraryPlacesButton"
            places.accessibilityLabel = "ライブラリ"
            left.append(places)
            if let cards = library.cards {
                let decks = UIBarButtonItem(
                    image: UIImage(systemName: "rectangle.on.rectangle.angled"),
                    primaryAction: UIAction(title: "単語帳") { [weak self] _ in
                        guard let self else { return }
                        self.navigationController?.pushViewController(AppNavigation.makeDecks(cards: cards, store: self.store), animated: true)
                    }
                )
                decks.accessibilityIdentifier = "decksButton"
                decks.accessibilityLabel = "単語帳"
                left.append(decks)
            }
        }
        if splitViewController == nil && isRoot {
            // サイドバーが無い時だけ、検索・予定・秘書・設定をここに出す（ふだんはサイドバーにある）。
            left.append(contentsOf: appToolItems())
        }
        left.append(undoItem)
        navigationItem.leftBarButtonItems = left
    }

    /// 右上のボタン1つを作る。
    private func barItem(for button: TopBarButton) -> UIBarButtonItem {
        switch button {
        case .sort:
            // 並べ替え（今のアプリと同じく、印の付いたメニュー）。教科ごとに分けるも、ここに置く。
            let item = UIBarButtonItem(
                image: UIImage(systemName: "arrow.up.arrow.down"),
                menu: UIMenu(title: "並べ替え", children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.sortMenuElements() ?? [])
                }])
            )
            item.accessibilityIdentifier = "librarySortButton"
            item.accessibilityLabel = "並べ替え"
            return item
        case .select:
            let item = UIBarButtonItem(
                image: UIImage(systemName: "checkmark.circle"),
                primaryAction: UIAction(title: "選択") { [weak self] _ in self?.setEditing(true, animated: true) }
            )
            item.isEnabled = (dataSource?.snapshot().numberOfItems ?? 0) > 0
            item.accessibilityIdentifier = "librarySelectButton"
            item.accessibilityLabel = "選択"
            return item
        case .newFolder:
            let item = UIBarButtonItem(
                image: UIImage(systemName: "folder.badge.plus"),
                primaryAction: UIAction(title: "新しいフォルダ") { [weak self] _ in
                    guard let self else { return }
                    self.actions.askNewFolder(parent: self.scope.folderForNewNotes)
                }
            )
            item.accessibilityIdentifier = "newFolderButton"
            item.accessibilityLabel = "新しいフォルダ"
            return item
        case .more:
            let item = UIBarButtonItem(
                image: UIImage(systemName: "ellipsis.circle"),
                menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.moreMenuElements() ?? [])
                }])
            )
            item.accessibilityIdentifier = "libraryMoreButton"
            item.accessibilityLabel = "その他"
            return item
        case .newNote:
            // 新規作成はメモと同じ記号（square.and.pencil）。押すとすぐ新しいノート、長押しで用紙・新しいフォルダ・読み込み。
            let item = UIBarButtonItem(
                image: UIImage(systemName: "square.and.pencil"),
                primaryAction: UIAction(title: "新規ノート") { [weak self] _ in self?.createNote() },
                menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.newMenuElements() ?? [])
                }])
            )
            // 今のアプリの丸い新規ボタンのように、色の付いた目立つボタンにする（iPadOS 26 から）。
            if #available(iOS 26.0, *) { item.style = .prominent }
            item.accessibilityIdentifier = "newNoteButton"
            item.accessibilityLabel = "新規ノート"
            return item
        case .emptyTrash:
            let item = UIBarButtonItem(title: "空にする", primaryAction: UIAction { [weak self] _ in
                self?.actions.confirmEmptyTrash()
            })
            item.isEnabled = !library.trash.isEmpty
            item.accessibilityIdentifier = "emptyTrashButton"
            return item
        }
    }

    /// 並べ替えのボタンの中身（並べ方と、教科ごとに分ける）。
    private func sortMenuElements() -> [UIMenuElement] {
        let sorts = LibrarySort.allCases.map { sort in
            UIAction(title: sort.label, state: library.sort == sort ? .on : .off) { [weak self] _ in self?.library.sort = sort }
        }
        return [
            UIMenu(options: .displayInline, children: sorts),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "教科ごとに分ける", image: UIImage(systemName: "square.split.1x2"),
                         state: library.groupsBySubject ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.library.groupsBySubject.toggle()
                },
            ]),
        ]
    }

    /// 本文・手書きも探す（アプリ全体の検索）。検索の欄の右の印と「⋯」から。
    private func presentGlobalSearch() {
        AppNavigation.presentGlobalSearch(from: self, store: store, cards: library.cards, navigation: navigationController)
    }

    func searchBarBookmarkButtonClicked(_ searchBar: UISearchBar) {
        presentGlobalSearch()
    }

    /// 一覧のいちばん上の画面にだけ出す入口: アプリ全体の検索・学習マネージャー・設定。
    private func appToolItems() -> [UIBarButtonItem] {
        let search = UIBarButtonItem(
            image: UIImage(systemName: "magnifyingglass"),
            primaryAction: UIAction(title: "すべてを検索") { [weak self] _ in
                guard let self else { return }
                AppNavigation.presentGlobalSearch(from: self, store: self.store, cards: self.library.cards, navigation: self.navigationController)
            }
        )
        search.accessibilityIdentifier = "globalSearchButton"
        let agenda = UIBarButtonItem(
            image: UIImage(systemName: "checklist"),
            primaryAction: UIAction(title: "学習マネージャー") { [weak self] _ in
                guard let self else { return }
                AppNavigation.presentAgenda(from: self)
            }
        )
        agenda.accessibilityIdentifier = "agendaButton"
        let settings = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction(title: "設定") { [weak self] _ in
                guard let self else { return }
                AppNavigation.presentSettings(from: self)
            }
        )
        settings.accessibilityIdentifier = "settingsButton"
        // 秘書（一覧はスクロールするので、浮かせたボタンではなくバーに置く）。
        let secretary = UIBarButtonItem(
            image: UIImage(systemName: "person.crop.circle.badge.checkmark"),
            primaryAction: UIAction(title: "秘書") { [weak self] _ in
                guard let self, let env = AppServices.shared?.secretary else { return }
                Secretary.present(from: self, environment: env)
            }
        )
        secretary.accessibilityIdentifier = "secretaryButton"
        return [search, agenda, secretary, settings]
    }

    /// 「新規」の長押しの中身。
    private func newMenuElements() -> [UIMenuElement] {
        var items: [UIMenuElement] = [
            UIAction(title: "新規ノート", subtitle: "用紙: \(PageTemplate.loadNewNote().summary)",
                     image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in self?.createNote() },
            UIAction(title: "クイックノート", subtitle: "白紙ですぐ書く", image: UIImage(systemName: "bolt")) { [weak self] _ in
                self?.createQuickNote()
            },
            UIAction(title: "フリーボード", subtitle: "ページの外へどこまでも広がる白紙", image: UIImage(systemName: "rectangle.dashed")) { [weak self] _ in
                self?.createFreeboardNote()
            },
            UIAction(title: "用紙を選んで新規ノート…", image: UIImage(systemName: "doc.badge.gearshape")) { [weak self] _ in
                self?.presentPaperPicker()
            },
        ]
        if canHoldFolders {
            items.append(UIAction(title: "新しいフォルダ", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                guard let self else { return }
                self.actions.askNewFolder(parent: self.scope.folderForNewNotes)
            })
        }
        items.append(UIAction(title: "読み込む（PDF・画像・ノート・zip）", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.presentImporter()
        })
        items += LibraryScanExtras.menuElements(library: library, presenter: self, folder: { [weak self] in
            self?.scope.folderForNewNotes ?? ""
        }, open: { [weak self] document in self?.openNote(document.id) })
        return items
    }

    /// 本棚の機能を全部集めて、名前で探せるようにする（「⋯ › 機能を探す」）。
    private func showFeatureFinder() {
        var entries = FeatureFinder.entries(from: newMenuElements(), place: ["新規（長押し）"])
        entries += FeatureFinder.entries(from: moreMenuElements(includeFinder: false), place: ["⋯"])
        if scope != .trash {
            entries += FeatureFinder.entries(from: sortMenuElements(), place: ["並べ替え"])
        }
        if (dataSource?.snapshot().numberOfItems ?? 0) > 0 {
            entries.append(FeatureFinder.entry("選択", place: "右上", symbol: "checkmark.circle") { [weak self] in
                self?.setEditing(true, animated: true)
            })
        }
        // 今日の復習をすぐ始める（ホームのいちばん上の枠・メニューの ⌘R と同じ）。
        entries.append(FeatureFinder.entry("今日の復習を始める", place: "ホームのいちばん上（⌘R）", symbol: "play.circle") { [weak self] in
            self?.startTodayReview()
        })
        let split = splitViewController as? LibrarySplitViewController
        let sidebar: [(String, String, LibrarySidebarViewController.Item)] = [
            ("今日の予定", "calendar", .agenda),
            ("秘書", "person.crop.circle.badge.checkmark", .secretary),
            ("問題", "pencil.and.list.clipboard", .assignments),
            ("問題の箱", "tray.full", .problemBox),
            ("カード（単語帳）", "rectangle.on.rectangle.angled", .decks),
            ("受講予定表", "tablecells", .sapuri),
            ("今朝の音声", "headphones", .morningAudio),
            ("今日の復習", "sun.max", .todayReview),
            ("苦手", "exclamationmark.triangle", .weakPoints),
            ("エージェント", "sparkles", .agent),
            ("お気に入り", "star", .scope(.favorites)),
            ("未分類", "tray", .scope(.unfiled)),
            ("ゴミ箱", "trash", .scope(.trash)),
        ]
        if let split {
            for (title, symbol, item) in sidebar {
                entries.append(FeatureFinder.entry(title, place: "サイドバー", symbol: symbol) { [weak split] in split?.show(item) })
            }
        }
        FeatureFinder.present(from: self, entries: entries)
    }

    /// 「⋯」（その他）の中身。今のアプリの「その他」と同じく、ふだんのボタンに無いものをここに集める:
    /// 機能を探す・本文と手書きも検索・（フォルダの中なら）フォルダの操作・予定と課題・秘書・設定。
    private func moreMenuElements(includeFinder: Bool = true) -> [UIMenuElement] {
        var elements: [UIMenuElement] = []
        var find: [UIMenuElement] = []
        if includeFinder {
            find.append(UIAction(title: "機能を探す…", subtitle: "名前で探して、そのまま使う（⌘K）", image: UIImage(systemName: "magnifyingglass.circle")) { [weak self] _ in
                self?.showFeatureFinder()
            })
        }
        find.append(UIAction(title: "本文・手書きも検索…", image: UIImage(systemName: "doc.text.magnifyingglass")) { [weak self] _ in
            self?.presentGlobalSearch()
        })
        elements.append(UIMenu(options: .displayInline, children: find))
        // 「ここで」のまとまり: 新しいフォルダ（狭い時）・「今日」の欄・フォルダの操作・元データ（zip）。
        // 区切りは 探す ／ ここで ／ アプリ の3つまで（docs/DESIGN-RULES.md）。
        var here: [UIMenuElement] = []
        // 幅の狭い時は、右上に新しいフォルダのボタンを出さないので、ここにも置く。
        if canHoldFolders && traitCollection.horizontalSizeClass == .compact {
            here.append(UIAction(title: "新しいフォルダ", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                guard let self else { return }
                self.actions.askNewFolder(parent: self.scope.folderForNewNotes)
            })
        }
        if scope == .all {
            // 「今日」の欄（予定・復習・未提出・目標）を出す・隠す。
            let hidden = TodayDashboardPreference.isHidden()
            here.append(UIAction(title: "「今日」の欄を表示", image: UIImage(systemName: "sun.max"), state: hidden ? .off : .on) { [weak self] _ in
                TodayDashboardPreference.setHidden(!hidden)
                self?.homeSectionsDidChange()
            })
            // Swift だけの欄（今からやること・最近開いたノート）も同じように出す・隠す。
            let nowHidden = HomeSectionPreference.isNowHidden()
            here.append(UIAction(title: "「今からやること」を表示", image: UIImage(systemName: "checklist"), state: nowHidden ? .off : .on) { [weak self] _ in
                HomeSectionPreference.setNowHidden(!nowHidden)
                self?.homeSectionsDidChange()
            })
            let recentHidden = HomeSectionPreference.isRecentHidden()
            here.append(UIAction(title: "「最近開いたノート」を表示", image: UIImage(systemName: "clock.arrow.circlepath"),
                                 state: recentHidden ? .off : .on) { [weak self] _ in
                HomeSectionPreference.setRecentHidden(!recentHidden)
                self?.homeSectionsDidChange()
            })
            // 時間割と、教科ごとに使うノート（授業に合わせてノートを前に出す。Library/ClassNotesSettingsViewController.swift）。
            here.append(UIAction(title: "時間割と授業のノート…", image: UIImage(systemName: "calendar.day.timeline.left")) { [weak self] _ in
                self?.presentClassNotesSettings()
            })
        }
        if case .folder(let path) = scope {
            // 今のアプリのフォルダの中の「⋯」（フォルダの操作）。題名を押しても同じものが出る。
            here.append(UIMenu(title: "フォルダの操作", image: UIImage(systemName: "folder.badge.gearshape"),
                               children: actions.folderMenu(path).children))
        }
        if scope != .trash {
            // 元データの zip（ほかの端末・前のアプリとのやりとり）。
            let ids = library.notes(in: scope).map(\.id)
            here.append(UIMenu(title: "元データ（zip）", image: UIImage(systemName: "archivebox"), children: [
                UIAction(title: scope == .all ? "すべてのノートを書き出す" : "ここのノートを書き出す",
                         subtitle: ids.isEmpty ? nil : "\(ids.count)冊", image: UIImage(systemName: "square.and.arrow.up"),
                         attributes: ids.isEmpty ? .disabled : []) { [weak self] _ in
                    guard let self else { return }
                    let more = self.navigationItem.rightBarButtonItems?.first { $0.accessibilityIdentifier == "libraryMoreButton" }
                    self.exportRaw(ids: ids, anchor: nil, barItem: more ?? self.navigationItem.rightBarButtonItems?.first)
                },
                UIAction(title: "zip を読み込む…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                    self?.presentImporter()
                },
            ]))
        }
        if !here.isEmpty {
            elements.append(UIMenu(options: .displayInline, children: here))
        }
        var tools: [UIMenuElement] = []
        if AppServices.shared?.agenda != nil {
            tools.append(UIAction(title: "予定と課題", image: UIImage(systemName: "checklist")) { [weak self] _ in
                guard let self else { return }
                AppNavigation.presentAgenda(from: self)
            })
        }
        if AppServices.shared?.secretary != nil {
            tools.append(UIAction(title: "秘書", image: UIImage(systemName: "person.crop.circle.badge.checkmark")) { [weak self] _ in
                guard let self, let env = AppServices.shared?.secretary else { return }
                Secretary.present(from: self, environment: env)
            })
        }
        // Swift だけの画面（サイドバーは今のアプリと同じ6行にしたので、ここから開く）。
        if let split = splitViewController as? LibrarySplitViewController {
            tools.append(UIAction(title: "今日の復習", image: UIImage(systemName: "sun.max")) { [weak split] _ in
                split?.show(.todayReview)
            })
            if library.cards != nil {
                tools.append(UIAction(title: "苦手", image: UIImage(systemName: "exclamationmark.triangle")) { [weak split] _ in
                    split?.show(.weakPoints)
                })
            }
            tools.append(UIAction(title: "エージェント", image: UIImage(systemName: "sparkles")) { [weak split] _ in
                split?.show(.agent)
            })
        }
        tools.append(UIAction(title: "設定", image: UIImage(systemName: "gearshape")) { [weak self] _ in
            guard let self else { return }
            AppNavigation.presentSettings(from: self)
        })
        elements.append(UIMenu(options: .displayInline, children: tools))
        return elements
    }

    private func placesMenuElements() -> [UIMenuElement] {
        let scopes: [(LibraryScope, String, String)] = [
            (.all, "すべて", "square.grid.2x2"),
            (.favorites, "お気に入り", "star"),
            (.unfiled, "未分類", "tray"),
            (.trash, "ゴミ箱", "trash"),
        ]
        return scopes.map { scope, title, image in
            let count = library.count(for: scope)
            return UIAction(title: title, subtitle: count > 0 ? "\(count)" : nil, image: UIImage(systemName: image),
                            state: self.scope == scope ? .on : .off) { [weak self] _ in
                self?.jump(to: scope)
            }
        }
    }

    // MARK: 格子

    /// 一覧のうち、いま画面に見えている幅（左右の安全な範囲と、sideInsets を除く）。
    private func visibleContentWidth(sideInsets: CGFloat) -> CGFloat {
        guard let collectionView else { return .greatestFiniteMagnitude }
        var width = collectionView.bounds.width - collectionView.safeAreaInsets.left - collectionView.safeAreaInsets.right
        if let window = collectionView.window {
            let frame = collectionView.convert(collectionView.bounds, to: window).intersection(window.bounds)
            if !frame.isNull, frame.width > 0 {
                width = min(width, frame.width - collectionView.safeAreaInsets.left - collectionView.safeAreaInsets.right)
            }
        }
        return max(width - sideInsets, 100)
    }

    /// 上はフォルダ（横長のタイル）、下はノート（幅に合わせて列の数を変える格子、1枚 180〜240 点ほど）。
    private func makeLayout() -> UICollectionViewLayout {
        // 「すべて」の上に「今日」の欄（格子全体の見出し）。
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        if layoutShowsTodayDashboard {
            let dashboard = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(220)),
                elementKind: TodayDashboardHeaderView.elementKind,
                alignment: .top
            )
            configuration.boundarySupplementaryItems = [dashboard]
        }
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self else { return nil }
            let kind = self.dataSource?.sectionIdentifier(for: index)
            // 実際に見えている幅（画面からはみ出した分・浮いたサイドバーの下を除く）。
            // 前は、見えない所まで列を並べて、右の列が画面の端で切れていた。
            let width = min(environment.container.effectiveContentSize.width, self.visibleContentWidth(sideInsets: 36))
            let section: NSCollectionLayoutSection
            if kind == .folders {
                let columns = max(1, Int((width + 12) / 280))
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .absolute(floor(width / CGFloat(columns))),
                    heightDimension: .absolute(64)
                ))
                item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(width), heightDimension: .absolute(64)),
                    repeatingSubitem: item,
                    count: columns
                )
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 12
                section.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 18, bottom: 16, trailing: 18)
            } else {
                let columns = max(2, Int((width + 20) / 220))
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                    heightDimension: .estimated(300)
                ))
                item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(300)),
                    repeatingSubitem: item,
                    count: columns
                )
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 24
                section.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 14, bottom: 32, trailing: 14)
            }
            if let kind, self.sectionTitles[kind] != nil {
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(40)),
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                section.boundarySupplementaryItems = [header]
            }
            return section
        }, configuration: configuration)
    }

    private func configureDataSource() {
        let noteRegistration = UICollectionView.CellRegistration<NoteGridCell, String> { [weak self] cell, indexPath, id in
            self?.configure(cell, noteID: id, index: indexPath.item + 1)
        }
        let folderRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, path in
            self?.configure(cell, folder: path)
        }
        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let self else { return }
            header.contentConfiguration = self.headerContent(at: indexPath)
            header.backgroundConfiguration = .clear()
        }
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case .note(let id):
                return collectionView.dequeueConfiguredReusableCell(using: noteRegistration, for: indexPath, item: id)
            case .folder(let path):
                return collectionView.dequeueConfiguredReusableCell(using: folderRegistration, for: indexPath, item: path)
            }
        }
        let dashboardRegistration = UICollectionView.SupplementaryRegistration<TodayDashboardHeaderView>(
            elementKind: TodayDashboardHeaderView.elementKind
        ) { [weak self] header, _, _ in
            guard let self else { return }
            self.shownHomeTop = self.configureTodayDashboardView(header.dashboardView, with: self.todayDashboard)
        }
        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == TodayDashboardHeaderView.elementKind {
                return collectionView.dequeueConfiguredReusableSupplementary(using: dashboardRegistration, for: indexPath)
            }
            return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    /// 見出しの中身。ドットのテーマでは「01 ・ノート」のように番号を付け、右に数を出す。
    private func headerContent(at indexPath: IndexPath) -> UIListContentConfiguration {
        let section = dataSource.sectionIdentifier(for: indexPath.section)
        var content = scope == .trash ? UIListContentConfiguration.groupedHeader() : UIListContentConfiguration.prominentInsetGroupedHeader()
        let text = section.flatMap { sectionTitles[$0] }
        if DotTheme.isOn, scope != .trash, let text, let section {
            content.attributedText = DotHeading.attributed(number: indexPath.section + 1, title: text)
            content.secondaryText = "\(dataSource.snapshot().numberOfItems(inSection: section))"
            content.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            content.secondaryTextProperties.color = DotTheme.textSecondary
            content.prefersSideBySideTextAndSecondaryText = true
        } else {
            content.text = text
        }
        return content
    }

    /// 見えている見出しを付け直す。
    private func refreshVisibleHeaders() {
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
            guard let header = collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: indexPath)
                as? UICollectionViewListCell else { continue }
            header.contentConfiguration = headerContent(at: indexPath)
        }
    }

    private func configure(_ cell: NoteGridCell, noteID: String, index: Int? = nil) {
        cell.noteID = noteID
        cell.isSelectionMode = isEditing
        guard let note = library.document(id: noteID) else { return }
        var detail: [String] = []
        if !note.subject.isEmpty { detail.append(note.subject) }
        detail.append(note.updatedAt.formatted(date: .abbreviated, time: .shortened))
        if !searchText.isEmpty, scope != .trash, !note.group.isEmpty, note.group != scope.folderPath {
            detail.append(FolderTree.nameOf(note.group))
        }
        cell.configure(
            title: note.title,
            date: detail.joined(separator: " ・ "),
            pageAspect: Self.aspect(of: note),
            isFavorite: note.isFavorite,
            daysLeft: scope == .trash ? LibraryOperations.trashDaysLeft(note) : nil,
            isLocalOnly: note.isLocalOnly
        )
        cell.setDotStyle(DotTheme.isOn, index: index, pages: note.pages.count)
        if let image = library.thumbnails.cached(for: note) {
            cell.setThumbnail(image)
        } else {
            library.thumbnails.render(note) { [weak cell] image in
                guard let cell, cell.noteID == noteID else { return }
                cell.setThumbnail(image)
            }
        }
    }

    private func configure(_ cell: UICollectionViewListCell, folder path: String) {
        var content = UIListContentConfiguration.subtitleCell()
        content.text = FolderTree.nameOf(path)
        let count = library.count(for: .folder(path))
        let subfolders = library.childFolders(of: path).count
        var detail = count > 0 ? "\(count)冊" : "空"
        if subfolders > 0 { detail += " ・ フォルダ\(subfolders)" }
        if !searchText.isEmpty, !FolderTree.parentOf(path).isEmpty { detail += " ・ \(FolderTree.parentOf(path))" }
        content.secondaryText = detail
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = UIImage(systemName: "folder.fill")
        content.imageProperties.tintColor = LibraryColors.folder(library.tree.colorOf(path))
        let dot = DotTheme.isOn
        if dot {
            // ドット: 色は白と灰色だけ（強調の赤橙は星だけ）。
            content.imageProperties.tintColor = DotTheme.dotNeutral
            content.textProperties.color = DotTheme.text
            content.secondaryTextProperties.color = DotTheme.textSecondary
        }
        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title2)
        // 枠の中に余白をとる（前は記号が枠の左の端からはみ出していた）。
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 8)
        content.imageToTextPadding = 12
        cell.insetsLayoutMarginsFromSafeArea = false
        cell.contentView.insetsLayoutMarginsFromSafeArea = false
        cell.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 12)
        cell.contentConfiguration = content
        var accessories: [UICellAccessory] = []
        if library.tree.isFavorite(path) {
            accessories.append(.customView(configuration: .init(
                customView: UIImageView(image: UIImage(systemName: "star.fill")),
                placement: .trailing(displayed: .always),
                tintColor: dot ? DotTheme.accent : .systemYellow,
                maintainsFixedSize: true
            )))
        }
        if isEditing {
            // 選ぶ時は、ノートと同じく丸い印（右の矢印の代わり）。
            accessories.append(.multiselect(displayed: .always, options: .init(tintColor: dot ? DotTheme.accent : nil)))
        } else {
            accessories.append(.disclosureIndicator())
        }
        cell.accessories = accessories
        cell.accessibilityIdentifier = "folderCell"
        LiquidGlass.addHover(to: cell)
        let editing = isEditing
        cell.configurationUpdateHandler = { cell, state in
            var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
            background.cornerRadius = dot ? 18 : 12
            var stroke: UIColor? = dot ? DotTheme.hairline : nil
            var strokeWidth: CGFloat = dot ? 0.5 : 0
            if state.cellDropState == .targeted {
                background.backgroundColor = UIColor.tintColor.withAlphaComponent(0.25)
            } else if state.isSelected && editing {
                // 選んだフォルダ: ノートの絵と同じく、強調の色で縁どる。
                background.backgroundColor = dot ? DotTheme.tileRaised : UIColor.tintColor.withAlphaComponent(0.12)
                stroke = .tintColor
                strokeWidth = 2
            } else if !state.isHighlighted && !state.isSelected {
                // iPadOS 26 では、フォルダの面もガラスにする（使えない端末は今までの塗り）。
                if let glass = LiquidGlass.makeView(cornerRadius: dot ? 18 : 12) {
                    // ガラスの形はガラス自身が決める（入れ物で切り抜かない）。縁の線も付けない（バーのボタンと同じ見た目）。
                    // 12/21: 一覧の行の背景（listGroupedCell）は、自分の面や影を足して、上の「今からやること」の板と
                    // 違う質感に見えていた。何も足さない背景（clear）の上にガラスだけを置く（上の板と同じ書き方）。
                    background = UIBackgroundConfiguration.clear()
                    background.customView = glass
                    stroke = nil
                    strokeWidth = 0
                } else {
                    background.backgroundColor = dot ? DotTheme.tile : .secondarySystemBackground
                }
            }
            if let stroke {
                background.strokeColor = stroke
                background.strokeWidth = strokeWidth
            }
            cell.backgroundConfiguration = background
        }
    }

    /// 1ページ目の縦÷横（ページが無ければ A4）。
    private static func aspect(of note: StudyDocument) -> CGFloat {
        guard let page = note.pages.first, page.imageWidth > 0 else { return 1754.0 / 1240.0 }
        return CGFloat(page.imageHeight / page.imageWidth)
    }

    private func applySnapshot(animated: Bool, reconfigureAll: Bool = false) {
        guard let dataSource else { return }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let folders: [String]
        let notes: [StudyDocument]
        if query.isEmpty {
            folders = library.folders(in: scope)
            notes = library.notes(in: scope)
        } else {
            folders = LibraryQuery.searchFolders(query, in: scope, tree: library.tree, documents: library.documents)
            let found = Self.filter(
                LibraryQuery.searchableNotes(in: scope, documents: library.documents, trash: library.trash),
                by: query
            )
            notes = scope == .trash ? found : library.sort.apply(found)
        }

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        var titles: [Section: String] = [:]
        if !folders.isEmpty {
            snapshot.appendSections([.folders])
            snapshot.appendItems(folders.map { Item.folder($0) }, toSection: .folders)
        }
        if library.groupsBySubject && scope != .trash {
            for group in LibraryQuery.groupedBySubject(notes) {
                let section = Section.notes(group.subject)
                snapshot.appendSections([section])
                snapshot.appendItems(group.notes.map { Item.note($0.id) }, toSection: section)
                titles[section] = group.subject.isEmpty ? "教科なし" : group.subject
            }
        } else if !notes.isEmpty {
            snapshot.appendSections([.notes("")])
            snapshot.appendItems(notes.map { Item.note($0.id) }, toSection: .notes(""))
            // ドットのテーマでは、フォルダが無くても「01 ・ノート」の見出しを出す。
            if !folders.isEmpty || DotTheme.isOn { titles[.notes("")] = "ノート" }
            if scope == .trash {
                titles[.notes("")] = "長押しで元に戻せます。\(LibraryOperations.trashDays)日たつと自動で完全に削除されます。"
            }
        }
        if !folders.isEmpty && (snapshot.numberOfSections > 1 || DotTheme.isOn) { titles[.folders] = "フォルダ" }

        // 同じノート・フォルダ（題名・星・数だけ変わったもの）も描き直す。
        // ノートは、最後の読み直しで中身が変わったものだけ（編集画面から戻った時に全部を描き直すと重いため）。
        // ドットの見た目は番号を出すので、並びが変わると全部描き直す。
        let before = Set(dataSource.snapshot().itemIdentifiers)
        let changed = (reconfigureAll || DotTheme.isOn) ? nil : library.lastChangedIDs
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { item in
            guard before.contains(item) else { return false }
            guard let changed, case .note(let id) = item else { return true }
            return changed.contains(id)
        })
        let headersChanged = Set(titles.keys) != Set(sectionTitles.keys) || titles != sectionTitles
        sectionTitles = titles
        dataSource.apply(snapshot, animatingDifferences: animated)
        if headersChanged {
            collectionView.collectionViewLayout.invalidateLayout()
            // 見出しの文字を付け直す。
            refreshVisibleHeaders()
        } else if DotTheme.isOn {
            // 見出しの右の数だけ変わった時。
            refreshVisibleHeaders()
        }
        updateEmptyState(isEmpty: snapshot.numberOfItems == 0, searching: !query.isEmpty)
    }

    /// 何も無い時・探して見つからない時の表示（システムの「何もない」画面）。
    private func updateEmptyState(isEmpty: Bool, searching: Bool) {
        guard isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        if searching {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.search()
            return
        }
        var empty = UIContentUnavailableConfiguration.empty()
        switch scope {
        case .all:
            // 今のアプリのホームの「最初のノートを作成」と同じ（ボタンで新しいノート）。
            empty.image = UIImage(systemName: "doc.on.doc")
            empty.text = "最初のノートを作成"
            empty.secondaryText = "プリントやPDFを取り込むか、白紙・罫線入りのページから始められます。"
            var button = LiquidGlass.prominentButton()
            button.title = "新しいノート"
            button.image = UIImage(systemName: "plus")
            button.imagePadding = 6
            button.cornerStyle = .capsule
            empty.button = button
            empty.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.createNote() }
        case .favorites:
            empty.image = UIImage(systemName: "star")
            empty.text = "お気に入りはまだありません"
            empty.secondaryText = "ノートやフォルダを長押しして「お気に入りに追加」できます。"
        case .unfiled:
            empty.image = UIImage(systemName: "tray")
            empty.text = "未分類のノートはありません"
            empty.secondaryText = "フォルダに入っていないノートがここに出ます。"
        case .trash:
            empty.image = UIImage(systemName: "trash")
            empty.text = "ゴミ箱は空です"
            empty.secondaryText = "削除したノートはここに入り、\(LibraryOperations.trashDays)日たつと自動で消えます。"
        case .folder:
            empty.image = UIImage(systemName: "folder")
            empty.text = "このフォルダは空です"
            empty.secondaryText = "ノートをここへドラッグするか、ノートを長押しして「フォルダに移動」で入れられます。"
        }
        contentUnavailableConfiguration = empty
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != searchText else { return }
        searchText = text
        applySnapshot(animated: false)
        updateTodayDashboardVisibility()
    }

    // MARK: 選ぶ・開く

    private func noteIDs(in items: [Item]) -> [String] {
        items.compactMap { if case .note(let id) = $0 { return id } else { return nil } }
    }

    private var selectedItems: [Item] {
        // 画面の並び順（選んだ順ではなく）にそろえる。
        (collectionView.indexPathsForSelectedItems ?? []).sorted().compactMap { dataSource.itemIdentifier(for: $0) }
    }

    private var selectedNoteIDs: [String] {
        noteIDs(in: selectedItems)
    }

    /// 選んでいるフォルダとノート。
    private var selection: LibrarySelection {
        let items = selectedItems
        let folders = items.compactMap { item -> String? in
            if case .folder(let path) = item { return path } else { return nil }
        }
        return LibrarySelection(folders: folders, notes: noteIDs(in: items))
    }

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        // 選ぶ時は、ノートもフォルダも選べる（ファイルアプリと同じ）。
        true
    }

    // 2本指でなぞると、選ぶ状態になって続けて選べる（写真・ファイル・メモと同じ）。

    override func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        true
    }

    override func collectionView(_ collectionView: UICollectionView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        if !isEditing { setEditing(true, animated: true) }
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if isEditing {
            updateBarItems()
            return
        }
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .folder(let path):
            open(.folder(path))
        case .note(let id):
            if scope == .trash {
                showTrashActions(id: id, anchor: collectionView.cellForItem(at: indexPath))
            } else {
                openNote(id)
            }
        }
    }

    override func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if isEditing { updateBarItems() }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        collectionView.isEditing = editing
        if !editing {
            for indexPath in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: indexPath, animated: false)
            }
        }
        for cell in collectionView.visibleCells {
            (cell as? NoteGridCell)?.isSelectionMode = editing
        }
        // フォルダの右の印（矢印と選ぶ丸）と、選んだ時の縁を付け替える。
        if let dataSource {
            var snapshot = dataSource.snapshot()
            let folders = snapshot.itemIdentifiers.filter { if case .folder = $0 { return true } else { return false } }
            if !folders.isEmpty {
                snapshot.reconfigureItems(folders)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
        }
        navigationController?.setToolbarHidden(!editing, animated: animated)
        updateBarItems()
        updateRefreshControl()
    }

    // MARK: 下へ引いて同期（家のサーバーと同期している時だけ）

    /// 下へ引いて今すぐ送受信できるか。ゴミ箱は同期の操作をしないので出さない。
    static func offersPullToRefresh(scope: LibraryScope, syncConfigured: Bool) -> Bool {
        syncConfigured && scope != .trash
    }

    private func updateRefreshControl() {
        guard isViewLoaded else { return }
        let configured = AppServices.shared?.sync.isConfigured == true
        let wants = !isEditing && Self.offersPullToRefresh(scope: scope, syncConfigured: configured)
        if wants, collectionView.refreshControl == nil {
            let control = UIRefreshControl()
            control.addAction(UIAction { [weak self] _ in self?.pullToSync() }, for: .valueChanged)
            collectionView.refreshControl = control
        } else if !wants, let control = collectionView.refreshControl, !control.isRefreshing {
            collectionView.refreshControl = nil
        }
    }

    private func pullToSync() {
        guard let control = collectionView.refreshControl else { return }
        guard let sync = AppServices.shared?.sync else {
            control.endRefreshing()
            return
        }
        Task { @MainActor [weak control] in
            await sync.syncNow()
            control?.endRefreshing()
        }
        // 家のサーバーに届かない時も、くるくるを出したままにしない（同期は裏で続く）。
        Task { @MainActor [weak control] in
            try? await Task.sleep(for: .seconds(15))
            control?.endRefreshing()
        }
    }

    private func toggleSelectAll() {
        let items = dataSource.snapshot().itemIdentifiers
        let selectAll = (collectionView.indexPathsForSelectedItems ?? []).count < items.count
        for item in items {
            guard let indexPath = dataSource.indexPath(for: item) else { continue }
            if selectAll {
                collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
            } else {
                collectionView.deselectItem(at: indexPath, animated: false)
            }
        }
        updateBarItems()
    }

    /// 選んでいる数と、下のバーのボタン（移動・お気に入り・複製・PDF・削除、ゴミ箱では元に戻す・削除）。
    /// フォルダも選べる。複製と PDF はノートにだけ効く（フォルダだけを選んでいる時は押せない）。
    private func updateSelectionUI() {
        let picked = selection
        title = picked.title
        let enabled = !picked.isEmpty
        func button(_ title: String, _ image: String, enabled only: Bool? = nil, _ action: @escaping @MainActor (UIBarButtonItem) -> Void) -> UIBarButtonItem {
            let item = UIBarButtonItem(title: title, image: UIImage(systemName: image), primaryAction: nil)
            item.primaryAction = UIAction(title: title, image: UIImage(systemName: image)) { [weak item] _ in
                guard let item else { return }
                action(item)
            }
            item.isEnabled = only ?? enabled
            item.accessibilityLabel = title
            return item
        }
        let flexible = UIBarButtonItem.flexibleSpace()
        if scope == .trash {
            let delete = button("削除", "trash") { [weak self] _ in
                guard let self else { return }
                self.actions.confirmDeletePermanently(self.selectedNoteIDs)
                self.setEditing(false, animated: true)
            }
            delete.tintColor = .systemRed
            toolbarItems = [
                button("元に戻す", "arrow.uturn.backward") { [weak self] _ in
                    guard let self else { return }
                    self.library.restore(noteIDs: self.selectedNoteIDs)
                    self.setEditing(false, animated: true)
                },
                flexible,
                delete,
            ]
            return
        }
        let notes = picked.notes.compactMap { library.document(id: $0) }
        let allFavorite = enabled
            && notes.allSatisfy(\.isFavorite)
            && picked.folders.allSatisfy { library.tree.isFavorite($0) }
        let exportable = notes.contains { !$0.pages.isEmpty }
        toolbarItems = [
            button("移動", "folder") { [weak self] _ in
                guard let self else { return }
                let picked = self.selection
                self.setEditing(false, animated: true)
                self.actions.pickDestination(for: picked)
            },
            flexible,
            button(allFavorite ? "お気に入りから外す" : "お気に入り", allFavorite ? "star.slash" : "star") { [weak self] _ in
                guard let self else { return }
                let picked = self.selection
                // ノートとフォルダを同じ操作の中で変えるので、「元に戻す」は1回で両方戻る。
                if !picked.notes.isEmpty { self.library.setFavorite(noteIDs: picked.notes, !allFavorite) }
                if !picked.folders.isEmpty { self.library.setFoldersFavorite(picked.folders, !allFavorite) }
                self.setEditing(false, animated: true)
            },
            flexible,
            button("複製", "plus.square.on.square", enabled: !notes.isEmpty) { [weak self] _ in
                guard let self else { return }
                let ids = self.selectedNoteIDs
                self.setEditing(false, animated: true)
                for id in ids { self.library.duplicate(id: id) }
            },
            flexible,
            selectionExportItem(exportable: exportable, hasNotes: !notes.isEmpty),
            flexible,
            button("削除", "trash") { [weak self] _ in
                self?.deleteSelection()
            },
        ]
    }

    /// 選んだものをゴミ箱へ（下のバーの「削除」と ⌘⌫）。
    private func deleteSelection() {
        let picked = selection
        guard !picked.isEmpty, scope != .trash else { return }
        if picked.folders.isEmpty {
            library.moveToTrash(noteIDs: picked.notes)
            setEditing(false, animated: true)
        } else {
            // フォルダがある時は確かめてから（やめたら選んだまま）。
            actions.deleteSelection(picked) { [weak self] in self?.setEditing(false, animated: true) }
        }
    }

    /// 選んだノートの「書き出す」（PDF・元データの zip）。共有シートはこのボタンから出すので、
    /// 選ぶ状態のまま書き出す（ファイルアプリと同じ）。
    private func selectionExportItem(exportable: Bool, hasNotes: Bool) -> UIBarButtonItem {
        let item = UIBarButtonItem(title: "書き出す", image: UIImage(systemName: "square.and.arrow.up"), primaryAction: nil, menu: nil)
        item.menu = UIMenu(children: [
            UIAction(title: "PDFで書き出す", image: UIImage(systemName: "doc.richtext"),
                     attributes: exportable ? [] : .disabled) { [weak self, weak item] _ in
                guard let self else { return }
                self.exportPDFs(ids: self.selectedNoteIDs, anchor: nil, barItem: item)
            },
            UIAction(title: "元データ（zip）で書き出す", subtitle: "ほかの端末・前のアプリで読み込める",
                     image: UIImage(systemName: "archivebox")) { [weak self, weak item] _ in
                guard let self else { return }
                self.exportRaw(ids: self.selectedNoteIDs, anchor: nil, barItem: item)
            },
        ])
        item.isEnabled = hasNotes
        item.accessibilityLabel = "書き出す"
        item.accessibilityIdentifier = "librarySelectionExport"
        return item
    }

    func openNote(_ id: String) {
        guard let document = try? store.load(id: id) else {
            showMessage("ノートを開けませんでした。")
            return
        }
        needsReloadOnAppear = true
        // ロックしたノートは、Face ID などで確かめてから開く。
        NoteLockFlow.openIfAllowed(noteID: id, presenter: self) { [weak self] in
            guard let self else { return }
            self.navigationController?.pushViewController(
                NoteEditorViewController(store: self.store, document: document),
                animated: true
            )
        }
    }

    private func showTrashActions(id: String, anchor: UIView?) {
        guard let note = library.document(id: id) else { return }
        let sheet = UIAlertController(
            title: note.title,
            message: "あと\(LibraryOperations.trashDaysLeft(note))日で完全に削除されます。",
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: "元に戻す", style: .default) { [weak self] _ in
            self?.library.restore(noteIDs: [id])
        })
        sheet.addAction(UIAlertAction(title: "完全に削除", style: .destructive) { [weak self] _ in
            self?.actions.confirmDeletePermanently([id])
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = anchor ?? view
            popover.sourceRect = (anchor ?? view).bounds
        }
        present(sheet, animated: true)
    }

    /// 長押しのメニュー（ノート・フォルダ・ゴミ箱のノート）。
    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isEditing, indexPaths.count == 1, let item = dataSource.itemIdentifier(for: indexPaths[0]) else { return nil }
        let cell = collectionView.cellForItem(at: indexPaths[0])
        switch item {
        case .folder(let path):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                self?.actions.folderMenu(path)
            }
        case .note(let id):
            guard let note = library.document(id: id) else { return nil }
            let isTrash = scope == .trash
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak cell] _ in
                guard let self else { return nil }
                return isTrash ? self.actions.trashMenu(note) : self.actions.noteMenu(note, sourceView: cell)
            }
        }
    }

    /// 長押しで持ち上げるのは紙（タイル）の形だけ。角の丸みも合わせる（ファイル・写真と同じ見え方）。
    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        contextMenuPreview(at: indexPath)
    }

    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        contextMenuPreview(at: indexPath)
    }

    private func contextMenuPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? NoteGridCell, cell.window != nil else { return nil }
        let target = cell.contextMenuPreview
        guard target.view.window != nil, !target.view.bounds.isEmpty else { return nil }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: target.view.bounds, cornerRadius: target.cornerRadius)
        return UITargetedPreview(view: target.view, parameters: parameters)
    }

    // MARK: ドラッグ＆ドロップ（ノート・フォルダを、格子の中のフォルダへ）

    private func dragItems(at indexPath: IndexPath) -> [UIDragItem] {
        guard !isEditing, let item = dataSource.itemIdentifier(for: indexPath) else { return [] }
        switch item {
        case .note(let id):
            guard scope != .trash, let note = library.document(id: id) else { return [] }
            return [LibraryDragItem.note(id).dragItem(title: note.title)]
        case .folder(let path):
            return [LibraryDragItem.folder(path).dragItem(title: FolderTree.nameOf(path))]
        }
    }

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        dragItems(at: indexPath)
    }

    /// ドラッグ中に、ほかのノートを押すと一緒に運べる（ファイルアプリと同じ）。
    func collectionView(
        _ collectionView: UICollectionView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point: CGPoint
    ) -> [UIDragItem] {
        let carried = Set(session.items.compactMap { $0.localObject as? LibraryDragItem })
        return dragItems(at: indexPath).filter { item in
            guard let local = item.localObject as? LibraryDragItem else { return false }
            return !carried.contains(local)
        }
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        // 本棚の中の並べ替えと、外の app（ファイル・Finder）から落とした元データの zip。
        session.localDragSession != nil || NoteArchiveImportFlow.canAccept(session)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        if NoteArchiveImportFlow.canAccept(session) {
            return UICollectionViewDropProposal(operation: .copy)
        }
        let items = LibraryDragItem.items(in: session)
        guard !items.isEmpty, let destinationIndexPath,
              case .folder(let path)? = dataSource.itemIdentifier(for: destinationIndexPath) else {
            return UICollectionViewDropProposal(operation: .cancel)
        }
        let library = library
        let allowed = LibraryDrop.canDrop(
            items,
            on: .folder(path),
            groupOf: { library.document(id: $0)?.group },
            isFavorite: { library.document(id: $0)?.isFavorite ?? false }
        )
        return allowed
            ? UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
            : UICollectionViewDropProposal(operation: .forbidden)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        if NoteArchiveImportFlow.canAccept(coordinator.session) {
            let providers = coordinator.session.items.map(\.itemProvider)
            Task { @MainActor [weak self] in
                let urls = await NoteArchiveImportFlow.loadDroppedArchives(providers)
                guard let self, !urls.isEmpty else { return }
                self.importArchives(urls, folder: self.scope.folderForNewNotes, removesSources: true)
            }
            return
        }
        let items = LibraryDragItem.items(in: coordinator.session)
        guard !items.isEmpty, let destinationIndexPath = coordinator.destinationIndexPath,
              case .folder(let path)? = dataSource.itemIdentifier(for: destinationIndexPath) else { return }
        LibraryDrop.perform(items, on: .folder(path), library: library)
    }

    // MARK: 作る・読み込む・書き出す

    /// 新しいノートを作って開く。用紙は template（無ければ覚えた新規ノートの用紙）。
    /// 罫線・方眼・色つきの紙は、1ページ目の背景の絵を裏で作ってから作る（編集画面の「ページを追加」と同じ）。
    private func createNote(template chosen: PageTemplate? = nil) {
        guard !isCreatingNote else { return }
        let template = chosen ?? PageTemplate.loadNewNote()
        let folder = scope.folderForNewNotes
        guard template.needsImage else {
            finishCreateNote(in: folder, template: nil, imageKey: nil)
            return
        }
        isCreatingNote = true
        let directory = store.images.directory
        let width = StudyPage.blankWidth
        let height = StudyPage.blankHeight
        Task { @MainActor [weak self] in
            let key = await Task.detached(priority: .userInitiated) {
                PageTemplateRenderer.write(template, width: width, height: height, into: directory)
            }.value
            guard let self else { return }
            self.isCreatingNote = false
            // 絵を作れなかった時は、白紙で作る。
            self.finishCreateNote(in: folder, template: key == nil ? nil : template, imageKey: key)
        }
    }

    /// クイックノート（今のアプリと同じ）: 覚えた用紙に関わらず白紙で、今のフォルダにすぐ作って開く。
    private func createQuickNote() {
        guard !isCreatingNote else { return }
        finishCreateNote(in: scope.folderForNewNotes, template: nil, imageKey: nil)
    }

    /// フリーボードのノート（今のアプリと同じ）: 横長の白紙1枚で、書くほど上下左右に広がる。今のフォルダに作って開く。
    private func createFreeboardNote() {
        guard !isCreatingNote else { return }
        do {
            let document = try library.createFreeboardNote(in: scope.folderForNewNotes)
            needsReloadOnAppear = true
            navigationController?.pushViewController(
                NoteEditorViewController(store: store, document: document),
                animated: true
            )
        } catch {
            showMessage(FileErrorText.message("ノートを作れませんでした", error))
        }
    }

    private func finishCreateNote(in folder: String, template: PageTemplate?, imageKey: String?) {
        do {
            let document = try library.createNote(in: folder, template: template, imageKey: imageKey)
            needsReloadOnAppear = true
            navigationController?.pushViewController(
                NoteEditorViewController(store: store, document: document),
                animated: true
            )
        } catch {
            showMessage(FileErrorText.message("ノートを作れませんでした", error))
        }
    }

    /// 用紙を選ぶシートを出し、選んだ用紙で新しいノートを作る（選んだ用紙は次からの既定になる）。
    private func presentPaperPicker() {
        let sheet = NewNotePaperViewController.makeSheet(initial: PageTemplate.loadNewNote()) { [weak self] template in
            self?.createNote(template: template)
        }
        present(sheet, animated: true)
    }

    /// ファイルアプリから JSON（今のアプリのノート）・PDF・画像を選ぶ。
    private func presentImporter() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .pdf, .image, .zip])
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        importFiles(urls)
    }

    /// 読み込んだノートは、今のフォルダに入れる。
    private func importFiles(_ urls: [URL]) {
        let folder = scope.folderForNewNotes
        let zips = urls.filter { $0.pathExtension.lowercased() == "zip" }
        if !zips.isEmpty {
            importArchives(zips, folder: folder)
            return
        }
        Task { @MainActor in
            do {
                // PDF に書き込み（注釈）があれば、線として取り込むかを聞く。
                guard let inkMode = await PDFAnnotationImportPrompt.choose(for: urls, presenter: self) else { return }
                let document = try await NoteFileImporter.importFiles(urls, into: store, inkMode: inkMode)
                if folder.isEmpty {
                    library.reload()
                } else {
                    library.placeImported(id: document.id, in: folder)
                }
                // 取り込んだノートをすぐ開く（PDF の背景は見える所から細かく描いていくので、待たずに書ける）。
                openNote(document.id)
            } catch NoteFileImporter.ImportError.noNoteFile {
                showMessage("読み込めるのは、今のアプリのノート（JSON）か PDF です。")
            } catch NoteFileImporter.ImportError.multipleNoteFiles {
                showMessage("ノートの JSON や PDF は、一度に1つだけ選んでください。")
            } catch {
                showMessage(FileErrorText.message("読み込めませんでした", error))
            }
        }
    }

    /// 元データの zip（今のアプリ・このアプリの書き出し）を読み込む。1冊なら今のフォルダに入れ、何冊もなら zip の中のフォルダのまま並べる。
    /// 同じノートがあれば「新しく取り込む／置き換える」を聞き、終わったら何を取り込んだかを知らせる（Import/NoteArchiveImportFlow.swift）。
    private func importArchives(_ urls: [URL], folder: String, removesSources: Bool = false) {
        NoteArchiveImportFlow.start(urls: urls, library: library, presenter: self, folder: folder,
                                    removesSources: removesSources) { [weak self] id in
            self?.openNote(id)
        }
    }

    /// ノートを PDF に書き出す。進み具合を出し、キャンセルできる。終わったら共有シート。
    private func exportPDF(id: String, anchor: UIView?) {
        exportPDFs(ids: [id], anchor: anchor, barItem: nil)
    }

    /// いくつかのノートを、1冊ずつ順に PDF に書き出す。全部できたら1つの共有シートで渡す。
    /// 進み具合（何冊目・何%）を出し、キャンセルできる。開けないノート・ページの無いノートは飛ばす。
    private func exportPDFs(ids: [String], anchor: UIView?, barItem: UIBarButtonItem?) {
        exporter.export(ids: ids, anchor: Self.exportAnchor(view: anchor, barItem: barItem))
    }

    /// 書き出しの設定（範囲・PNG・印刷・背景）を選んでから書き出す。
    private func exportWithOptions(id: String, anchor: UIView?) {
        exporter.presentOptions(noteID: id, anchor: .view(anchor))
    }

    /// 元データの zip にして渡す（1冊・選んだノート・本棚の全部）。
    private func exportRaw(ids: [String], anchor: UIView?, barItem: UIBarButtonItem?) {
        exporter.exportRaw(ids: ids, anchor: Self.exportAnchor(view: anchor, barItem: barItem))
    }

    /// 共有シートを出す場所（下のバーのボタンがあれば、セルより先に使う）。
    private static func exportAnchor(view: UIView?, barItem: UIBarButtonItem?) -> NoteExportCoordinator.Anchor {
        if let barItem { return .barItem(barItem) }
        return .view(view)
    }

    private func showMessage(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
