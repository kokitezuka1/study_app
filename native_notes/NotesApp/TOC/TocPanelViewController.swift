import UIKit

/// 目次の画面から、編集画面（か `TocController`）へ頼むこと。ノートは変えずに頼むだけで、
/// 頼まれた側が変えた後に `reload(_:currentIndex:)` を呼ぶ。
@MainActor
protocol TocPanelDelegate: AnyObject {
    /// そのページへ移る（閉じるのも頼まれた側。ページ一覧と同じ）。
    func tocPanel(_ panel: TocPanelViewController, openPageAt index: Int)
    func tocPanel(_ panel: TocPanelViewController, renameBookmark id: String, to title: String)
    func tocPanel(_ panel: TocPanelViewController, deleteBookmark id: String)
    /// `index` のページをしおりに登録する（題は本人が打ったもの）。
    func tocPanel(_ panel: TocPanelViewController, addBookmarkForPageAt index: Int, title: String)
    func tocPanel(_ panel: TocPanelViewController, renameChapter id: String, to title: String)
    func tocPanel(_ panel: TocPanelViewController, deleteChapter id: String)
    /// `index` のページから新しい章を始める。
    func tocPanel(_ panel: TocPanelViewController, splitChapterAtPage index: Int, title: String)
    func tocPanel(_ panel: TocPanelViewController, mergeChapterWithNext id: String)
    /// 目次を作る（`regenerate` なら全ページを調べ直す。本人が直した章は残る）。
    func tocPanel(_ panel: TocPanelViewController, build regenerate: Bool)
}

extension TocPanelDelegate {
    func tocPanel(_ panel: TocPanelViewController, renameChapter id: String, to title: String) {}
    func tocPanel(_ panel: TocPanelViewController, deleteChapter id: String) {}
    func tocPanel(_ panel: TocPanelViewController, splitChapterAtPage index: Int, title: String) {}
    func tocPanel(_ panel: TocPanelViewController, mergeChapterWithNext id: String) {}
    func tocPanel(_ panel: TocPanelViewController, build regenerate: Bool) {}
}

/// 目次（今のアプリの toc_panel.dart。Goodnotes・ブックの「目次」と同じ見せ方）。
///
/// - 角丸のリストに「目次」（自動の章。節は字下げ、右に範囲）と「しおり」（右にページ）の2つのまとまり
/// - いまの章を色と太字で示し、開いた時にそこへスクロールする。上の検索で章・しおりを絞る
/// - タップでそのページへ。左へのスワイプで名前の変更・削除。長押しで名前を変更・ここで章を分ける・下の章とまとめる・消す
/// - 下のツールバー: 元に戻す・「Nページをしおりに登録」。左上のメニュー: ページへ移動・作り直す
/// - 章もしおりも無い時は、システムの「何もない」表示
///
/// 並べ替えは無い（今のアプリと同じ。章もしおりもページの並びで決まる）。
@MainActor
final class TocPanelViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating {
    enum Section: Int, Hashable, Sendable {
        case chapters
        case bookmarks
    }

    weak var delegate: TocPanelDelegate?

    private(set) var document: StudyDocument
    private(set) var currentIndex: Int
    private var statusText: String?
    private var isBusy = false
    private var query = ""
    private var rowsByID: [String: TocRow] = [:]
    private var currentChapterID: String?
    private var didScrollToCurrent = false

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, String>!
    private let searchController = UISearchController(searchResultsController: nil)
    private let editUndo = UndoManager()
    private var undoItem: UIBarButtonItem!
    private var addBookmarkItem: UIBarButtonItem!
    private var addBookmarkButton: UIButton?
    private var menuItem: UIBarButtonItem!

    /// 目次の画面での直し（消した章・しおりなど）を戻す履歴。頼まれた側（delegate）がここに戻し方を登録する。
    var editUndoManager: UndoManager { editUndo }

    override var undoManager: UndoManager? { editUndo }

    init(document: StudyDocument, currentIndex: Int) {
        self.document = document
        self.currentIndex = currentIndex
        super.init(nibName: nil, bundle: nil)
        title = "目次"
        preferredContentSize = CGSize(width: 380, height: 560)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 閉じるボタン・ツールバーつきのナビゲーションに入れる（シートでも吹き出しでも使える）。
    func embeddedInNavigation() -> UINavigationController {
        let nav = UINavigationController(rootViewController: self)
        nav.isToolbarHidden = false
        nav.preferredContentSize = preferredContentSize
        return nav
    }

    // MARK: 外から

    /// ノートが変わった後に呼ぶ。
    func reload(_ document: StudyDocument, currentIndex: Int) {
        self.document = document
        self.currentIndex = min(max(currentIndex, 0), max(document.pages.count - 1, 0))
        guard isViewLoaded else { return }
        applySnapshot(animated: true)
        updateToolbar()
    }

    /// 目次づくりの進み具合（「ページの文字を読んでいます 3 / 12」など）。`busy` の間は作り直しを止め、回る印を出す。
    func setStatus(_ text: String?, busy: Bool) {
        statusText = (text?.isEmpty ?? true) ? nil : text
        isBusy = busy
        guard isViewLoaded else { return }
        updateMenu()
        refreshFooters()
        setNeedsUpdateContentUnavailableConfiguration()
    }

    // MARK: 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "tocPanel"

        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        menuItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "ellipsis.circle"), primaryAction: nil, menu: nil)
        menuItem.accessibilityLabel = "目次の操作"
        menuItem.accessibilityIdentifier = "tocMenu"
        navigationItem.leftBarButtonItem = menuItem
        updateMenu()

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        searchController.searchBar.placeholder = "章・しおりを検索"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.preferredSearchBarPlacement = .stacked

        configureCollectionView()
        configureToolbar()
        applySnapshot(animated: false)

        NotificationCenter.default.addObserver(self, selector: #selector(undoChanged), name: .NSUndoManagerDidCloseUndoGroup, object: editUndo)
        NotificationCenter.default.addObserver(self, selector: #selector(undoChanged), name: .NSUndoManagerDidUndoChange, object: editUndo)
        NotificationCenter.default.addObserver(self, selector: #selector(undoChanged), name: .NSUndoManagerDidRedoChange, object: editUndo)

        // 一度も作っていなければ、開いた時に作る（今のアプリの ensureBuilt）。
        if document.tocMeta == nil {
            delegate?.tocPanel(self, build: false)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didScrollToCurrent, collectionView.bounds.height > 0 else { return }
        didScrollToCurrent = true
        if let id = currentChapterID, let indexPath = dataSource.indexPath(for: id) {
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !searchController.isActive { becomeFirstResponder() }
    }

    override var keyCommands: [UIKeyCommand]? {
        // ⌘Z / ⇧⌘Z は、この画面の undoManager でシステムが受け持つ。
        [UIKeyCommand(title: "ページへ移動", action: #selector(goToPagePressed), input: "g", modifierFlags: [.command, .alternate])]
    }

    private func configureCollectionView() {
        var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        list.headerMode = .supplementary
        list.footerMode = .supplementary
        list.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            self?.swipeActions(at: indexPath)
        }
        let layout = UICollectionViewCompositionalLayout.list(using: list)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.accessibilityIdentifier = "tocList"
        view.addSubview(collectionView)

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
            guard let self, let row = rowsByID[id] else { return }
            configure(cell, row: row)
        }
        dataSource = UICollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: id)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] cell, _, indexPath in
            guard let self else { return }
            var content = UIListContentConfiguration.groupedHeader()
            content.text = section(at: indexPath.section) == .bookmarks ? "しおり" : "目次"
            cell.contentConfiguration = content
        }
        let footer = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionFooter) { [weak self] cell, _, indexPath in
            guard let self else { return }
            var content = UIListContentConfiguration.groupedFooter()
            content.text = footerText(for: section(at: indexPath.section))
            cell.contentConfiguration = content
        }
        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == UICollectionView.elementKindSectionHeader {
                return collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
            }
            return collectionView.dequeueConfiguredReusableSupplementary(using: footer, for: indexPath)
        }
    }

    private func configureToolbar() {
        undoItem = UIBarButtonItem(image: UIImage(systemName: "arrow.uturn.backward"), primaryAction: UIAction(title: "元に戻す") { [weak self] _ in
            self?.undoPressed()
        })
        undoItem.accessibilityLabel = "元に戻す"
        undoItem.accessibilityIdentifier = "tocUndo"
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "bookmark")
        config.imagePadding = 6
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.promptAddBookmark()
        })
        button.accessibilityIdentifier = "tocAddBookmark"
        addBookmarkButton = button
        addBookmarkItem = UIBarButtonItem(customView: button)
        toolbarItems = [undoItem, .flexibleSpace(), addBookmarkItem]
        updateToolbar()
    }

    private func updateToolbar() {
        undoItem?.isEnabled = editUndo.canUndo
        let title = "\(currentIndex + 1)ページをしおりに登録"
        addBookmarkButton?.configuration?.title = title
        addBookmarkButton?.isEnabled = !document.pages.isEmpty
        addBookmarkButton?.sizeToFit()
    }

    private func updateMenu() {
        guard let menuItem else { return }
        let goTo = UIAction(title: "ページへ移動…", image: UIImage(systemName: "arrow.right.doc.on.clipboard")) { [weak self] _ in
            self?.goToPagePressed()
        }
        let rebuild = UIAction(
            title: "目次を作り直す",
            image: UIImage(systemName: "arrow.clockwise"),
            attributes: isBusy ? [.disabled] : []
        ) { [weak self] _ in
            guard let self else { return }
            delegate?.tocPanel(self, build: true)
        }
        rebuild.subtitle = "本人が直した章は残ります"
        menuItem.menu = UIMenu(children: [goTo, rebuild])
    }

    // MARK: 行

    private func section(at index: Int) -> Section {
        let ids = dataSource.snapshot().sectionIdentifiers
        return ids.indices.contains(index) ? ids[index] : .chapters
    }

    private func footerText(for section: Section) -> String? {
        switch section {
        case .chapters: statusText
        case .bookmarks: nil
        }
    }

    private static let chapterFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
    private static let sectionFont = UIFont.preferredFont(forTextStyle: .body)

    private func configure(_ cell: UICollectionViewListCell, row: TocRow) {
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.textProperties.numberOfLines = 2
        let summary = row.summary
        content.secondaryText = summary.isEmpty ? nil : summary
        content.secondaryTextProperties.numberOfLines = 1
        content.secondaryTextProperties.color = .secondaryLabel
        let isCurrent = row.id == currentChapterID
        if row.isBookmark {
            content.image = UIImage(systemName: "bookmark.fill")
            content.imageProperties.tintColor = .tintColor
            content.textProperties.font = Self.sectionFont
        } else {
            content.textProperties.font = (row.level == 1 || isCurrent) ? Self.chapterFont : Self.sectionFont
        }
        content.textProperties.adjustsFontForContentSizeCategory = true
        content.textProperties.color = isCurrent ? .tintColor : .label
        cell.contentConfiguration = content
        cell.indentationLevel = row.level == 2 ? 1 : 0
        cell.indentationWidth = 18
        let page = UICellAccessory.label(text: row.pageText, options: .init(isHidden: false, reservedLayoutWidth: .actual, tintColor: .secondaryLabel, font: .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular), adjustsFontForContentSizeCategory: true))
        cell.accessories = [page]
        var background = UIBackgroundConfiguration.listGroupedCell()
        if isCurrent { background.backgroundColor = UIColor.tintColor.withAlphaComponent(0.12) }
        cell.backgroundConfiguration = background
        cell.accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
        cell.accessibilityLabel = [row.isBookmark ? "しおり" : (row.level == 2 ? "節" : "章"), row.title, row.pageText.replacingOccurrences(of: "p.", with: "ページ ")]
            .joined(separator: "、")
        cell.accessibilityIdentifier = row.id
    }

    private func applySnapshot(animated: Bool) {
        let chapters = TocRows.filter(TocRows.chapters(document), query: query)
        let bookmarks = TocRows.filter(TocRows.bookmarks(document), query: query)
        currentChapterID = document.currentToc(pageIndex: currentIndex).map { "toc-\($0.id)" }

        var byID: [String: TocRow] = [:]
        func unique(_ rows: [TocRow]) -> [String] {
            var ids: [String] = []
            for row in rows where byID[row.id] == nil {
                byID[row.id] = row
                ids.append(row.id)
            }
            return ids
        }
        let chapterIDs = unique(chapters)
        let bookmarkIDs = unique(bookmarks)
        let old = dataSource.snapshot()
        rowsByID = byID

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        if !chapterIDs.isEmpty || (statusText != nil && query.isEmpty) {
            snapshot.appendSections([.chapters])
            snapshot.appendItems(chapterIDs, toSection: .chapters)
        }
        if !bookmarkIDs.isEmpty {
            snapshot.appendSections([.bookmarks])
            snapshot.appendItems(bookmarkIDs, toSection: .bookmarks)
        }
        let kept = Set(old.itemIdentifiers).intersection(byID.keys)
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { kept.contains($0) })
        dataSource.apply(snapshot, animatingDifferences: animated)
        setNeedsUpdateContentUnavailableConfiguration()
    }

    private func refreshFooters() {
        // 状態の文字は「目次」の下に出す。章が無くても出すため、まとまりの有無から作り直す。
        applySnapshot(animated: false)
        let snapshot = dataSource.snapshot()
        if let index = snapshot.sectionIdentifiers.firstIndex(of: .chapters) {
            let path = IndexPath(item: 0, section: index)
            if let footer = collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionFooter, at: path) as? UICollectionViewListCell {
                var content = UIListContentConfiguration.groupedFooter()
                content.text = statusText
                footer.contentConfiguration = content
            }
            let context = UICollectionViewLayoutInvalidationContext()
            context.invalidateSupplementaryElements(ofKind: UICollectionView.elementKindSectionFooter, at: [path])
            collectionView.collectionViewLayout.invalidateLayout(with: context)
        }
    }

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        let isEmpty = (dataSource?.snapshot().numberOfItems ?? 0) == 0
        guard isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        if !query.isEmpty {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.search()
        } else if isBusy {
            var config = UIContentUnavailableConfiguration.loading()
            config.text = statusText ?? "ページの内容から章を作っています"
            contentUnavailableConfiguration = config
        } else {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "list.bullet.indent")
            config.text = "目次はまだありません"
            config.secondaryText = "ページの文字を読み終えると、見出しから自動で作ります。大事なページはしおりとして登録できます。"
            var button = UIButton.Configuration.borderless()
            button.title = "\(currentIndex + 1)ページをしおりに登録"
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.promptAddBookmark() }
            contentUnavailableConfiguration = config
        }
    }

    // MARK: タップ・スワイプ・メニュー

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath), let row = rowsByID[id] else { return }
        delegate?.tocPanel(self, openPageAt: row.pageIndex)
    }

    private func swipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let row = rowsByID[id] else { return nil }
        let delete = UIContextualAction(style: .destructive, title: row.isBookmark ? "削除" : "消す") { [weak self] _, _, done in
            self?.delete(row)
            done(true)
        }
        delete.image = UIImage(systemName: "trash")
        let rename = UIContextualAction(style: .normal, title: "名前を変更") { [weak self] _, _, done in
            self?.promptRename(row)
            done(true)
        }
        rename.image = UIImage(systemName: "pencil")
        rename.backgroundColor = .systemBlue
        let config = UISwipeActionsConfiguration(actions: [delete, rename])
        config.performsFirstActionWithFullSwipe = true
        return config
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let id = dataSource.itemIdentifier(for: indexPaths[0]), let row = rowsByID[id] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return menu(for: row)
        }
    }

    private func menu(for row: TocRow) -> UIMenu {
        let rename = UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.promptRename(row)
        }
        let open = UIAction(title: "このページを開く", image: UIImage(systemName: "doc.text")) { [weak self] _ in
            guard let self else { return }
            delegate?.tocPanel(self, openPageAt: row.pageIndex)
        }
        switch row.kind {
        case .bookmark:
            let delete = UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.delete(row)
            }
            return UIMenu(children: [open, rename, UIMenu(options: .displayInline, children: [delete])])
        case .chapter(let entry, _):
            let split = UIAction(title: "\(currentIndex + 1)ページで章を分ける", image: UIImage(systemName: "rectangle.split.1x2")) { [weak self] _ in
                self?.promptSplit()
            }
            let sorted = TocNav.sorted(document.toc, pages: document.pages)
            let hasNext = (sorted.firstIndex { $0.id == entry.id }).map { $0 + 1 < sorted.count } ?? false
            let merge = UIAction(
                title: "下の章とまとめる",
                image: UIImage(systemName: "arrow.triangle.merge"),
                attributes: hasNext ? [] : [.disabled]
            ) { [weak self] _ in
                guard let self else { return }
                delegate?.tocPanel(self, mergeChapterWithNext: entry.id)
            }
            let delete = UIAction(title: "この章を消す", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.delete(row)
            }
            return UIMenu(children: [open, rename, split, merge, UIMenu(options: .displayInline, children: [delete])])
        }
    }

    private func delete(_ row: TocRow) {
        switch row.kind {
        case .bookmark(let entry): delegate?.tocPanel(self, deleteBookmark: entry.id)
        case .chapter(let entry, _): delegate?.tocPanel(self, deleteChapter: entry.id)
        }
    }

    // MARK: 文字を打つ

    private func promptText(title: String, placeholder: String, initial: String, action: String, completion: @escaping @MainActor (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        let save = UIAlertAction(title: action, style: .default) { [weak alert] _ in
            let text = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { completion(text) }
        }
        alert.addTextField { field in
            field.text = initial
            field.placeholder = placeholder
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .none
            field.accessibilityIdentifier = "tocTitleField"
            field.addAction(UIAction { [weak save] action in
                let text = (action.sender as? UITextField)?.text ?? ""
                save?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }, for: .editingChanged)
        }
        save.isEnabled = !initial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(save)
        alert.preferredAction = save
        present(alert, animated: true)
    }

    private func promptRename(_ row: TocRow) {
        switch row.kind {
        case .bookmark(let entry):
            promptText(title: "しおりの名前を変更", placeholder: "しおりの名前", initial: entry.title, action: "保存") { [weak self] text in
                guard let self else { return }
                delegate?.tocPanel(self, renameBookmark: entry.id, to: text)
            }
        case .chapter(let entry, _):
            promptText(title: "章の題を変更", placeholder: "章の題", initial: entry.title, action: "保存") { [weak self] text in
                guard let self else { return }
                delegate?.tocPanel(self, renameChapter: entry.id, to: text)
            }
        }
    }

    private func promptSplit() {
        let index = currentIndex
        promptText(title: "\(index + 1)ページから新しい章", placeholder: "章の題", initial: "", action: "分ける") { [weak self] text in
            guard let self else { return }
            delegate?.tocPanel(self, splitChapterAtPage: index, title: text)
        }
    }

    private func promptAddBookmark() {
        guard !document.pages.isEmpty else { return }
        let index = currentIndex
        promptText(title: "しおりに登録", placeholder: "見出し", initial: "\(index + 1)ページ", action: "登録") { [weak self] text in
            guard let self else { return }
            delegate?.tocPanel(self, addBookmarkForPageAt: index, title: text)
        }
    }

    // MARK: 検索・元に戻す・ページへ移動

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != query else { return }
        query = text
        applySnapshot(animated: true)
    }

    @objc private func undoChanged() {
        updateToolbar()
    }

    @objc private func undoPressed() {
        if editUndo.canUndo { editUndo.undo() }
        updateToolbar()
    }

    @objc private func goToPagePressed() {
        let alert = GoToPagePrompt.make(pageCount: document.pages.count, currentIndex: currentIndex) { [weak self] index in
            guard let self else { return }
            delegate?.tocPanel(self, openPageAt: index)
        }
        present(alert, animated: true)
    }
}
