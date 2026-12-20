import UIKit

/// アプリ全体の検索の画面（今のアプリの SearchScreen）。
///
/// - 上に検索欄（UISearchController）。打つと少し待って裏で探す。スコープは「すべて・題名・本文・単語帳」。
/// - 何も打っていない時は「最近の検索」。
/// - 結果はノートごとの角丸のまとまり: ノートの行（題名・教科・フォルダ）、一致したしおり、一致したページ
///   （ページ番号と、当たった所の前後。当たった語は太字）。ページは3つまで出し、「ほかに N ページ」で全部。
/// - 下の帯（メールアプリと同じ）に件数と、この端末での文字の読み取りのボタン・進み具合。
///
/// 開き方: `GlobalSearchViewController(store:cards:open:)` をナビゲーションに積むか、
/// `GlobalSearchViewController.makeNavigation(...)` をシートで出す。結果をタップすると `open(ノートの id, ページの番号)`。
@MainActor
final class GlobalSearchViewController: UITableViewController, UISearchResultsUpdating, UISearchBarDelegate, UISearchControllerDelegate {
    private enum Row {
        case recent(String)
        case clearRecents
        case note(GlobalNoteResult)
        case bookmark(GlobalNoteResult, SearchableBookmark)
        case page(GlobalNoteResult, GlobalPageMatch)
        case more(noteID: String, remaining: Int)
        case card(GlobalCardResult)
    }

    private struct Section {
        var header: String?
        var footer: String?
        var rows: [Row]
    }

    /// ノートのまとまりに最初から出すページ・しおりの数。
    static let collapsedPageCount = 3
    static let collapsedBookmarkCount = 3
    /// 打ってから探すまで待つ時間。
    static let debounceNanoseconds: UInt64 = 150_000_000

    private let store: DocumentStore
    private let cards: CardLibrary?
    private let open: (String, Int) -> Void
    private let openCard: ((String, String) -> Void)?
    private let index: GlobalSearchIndex
    private let ocr: GlobalSearchOCRRunner
    /// 家のサーバーの AI で読む（ページの txt に書く。GlobalSearchAIRunner.swift）。
    private let aiReader: GlobalSearchAIRunner
    private let recents: RecentSearches
    private let scopes: [GlobalSearchScope]

    private let searchController = UISearchController(searchResultsController: nil)
    private var query = ""
    /// 開いた時に入れておく検索の文字。
    var initialQuery: String?
    private var scope: GlobalSearchScope = .all
    private var results = GlobalSearchResults.empty
    private var sections: [Section] = []
    private var expandedNotes: Set<String> = []
    private var status = GlobalSearchIndexStatus()
    private var isLoaded = false
    private var ocrProgress: (done: Int, total: Int)?
    private var searchTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var didActivateSearch = false
    private var wasToolbarHidden = true
    /// シートで出した時の「閉じる」ボタン。
    var showsCloseButton = false

    private lazy var statusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.accessibilityIdentifier = "globalSearchStatus"
        return label
    }()
    private lazy var statusItem = UIBarButtonItem(customView: statusLabel)
    private lazy var ocrItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "text.viewfinder"),
            primaryAction: UIAction(title: "文字を読み取る") { [weak self] _ in self?.ocrButtonTapped() }
        )
        item.accessibilityIdentifier = "globalSearchOCRButton"
        return item
    }()

    /// - Parameters:
    ///   - cards: 単語帳（あればスコープに「単語帳」を出す）。
    ///   - open: ノートの id と、開くページの番号（0始まり）。
    ///   - openCard: 束の id とカードの id（無ければカードの行はタップしても何もしない）。
    init(
        store: DocumentStore,
        cards: CardLibrary? = nil,
        open: @escaping (String, Int) -> Void,
        openCard: ((String, String) -> Void)? = nil,
        recents: RecentSearches = RecentSearches()
    ) {
        self.store = store
        self.cards = cards
        self.open = open
        self.openCard = openCard
        self.recents = recents
        let cache = GlobalSearchOCRCache(url: GlobalSearchOCRCache.defaultURL())
        let index = GlobalSearchIndex(directory: store.directory, pdfDirectory: store.pdfDirectory, ocrCache: cache)
        self.index = index
        self.ocr = GlobalSearchOCRRunner(store: store, index: index)
        self.aiReader = GlobalSearchAIRunner(store: store, index: index)
        self.scopes = cards == nil ? [.all, .titles, .pages] : GlobalSearchScope.allCases
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// シートで出す時の入れ物（左上に「閉じる」）。`open` の中で先に閉じてからノートを開くとよい。
    static func makeNavigation(
        store: DocumentStore,
        cards: CardLibrary? = nil,
        query: String? = nil,
        open: @escaping (String, Int) -> Void,
        openCard: ((String, String) -> Void)? = nil
    ) -> UINavigationController {
        let controller = GlobalSearchViewController(store: store, cards: cards, open: open, openCard: openCard)
        controller.showsCloseButton = true
        controller.initialQuery = query
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        return navigation
    }

    // MARK: 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "検索"
        navigationItem.largeTitleDisplayMode = .never
        tableView.accessibilityIdentifier = "globalSearchTable"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.keyboardDismissMode = .onDrag

        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.delegate = self
        searchController.searchBar.placeholder = "ノート・ページ・単語帳を検索"
        searchController.searchBar.scopeButtonTitles = scopes.map(\.title)
        searchController.searchBar.selectedScopeButtonIndex = 0
        searchController.scopeBarActivation = .onSearchActivation
        searchController.searchBar.searchTextField.accessibilityIdentifier = "globalSearchField"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true

        if showsCloseButton {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .close,
                primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
            )
        }

        ocr.onProgress = { [weak self] done, total in
            self?.ocrProgress = (done, total)
            self?.updateToolbar()
        }
        ocr.onNoteFinished = { [weak self] _ in self?.scheduleRefresh() }
        ocr.onFinish = { [weak self] in
            self?.ocrProgress = nil
            self?.updateToolbar()
            self?.refresh()
        }
        aiReader.onProgress = { [weak self] done, total in
            self?.ocrProgress = (done, total)
            self?.updateToolbar()
        }
        aiReader.onNoteFinished = { [weak self] _ in self?.scheduleRefresh() }
        aiReader.onFinish = { [weak self] in
            self?.ocrProgress = nil
            self?.updateToolbar()
            self?.refresh()
            self?.reportAIReading()
        }
        rebuild()
        updateToolbar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        wasToolbarHidden = navigationController?.isToolbarHidden ?? true
        navigationController?.setToolbarHidden(false, animated: animated)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didActivateSearch {
            didActivateSearch = true
            searchController.isActive = true
            // 読み取った文字などから開いた時は、その文字で探しておく。
            if let initialQuery, !initialQuery.isEmpty {
                searchController.searchBar.text = initialQuery
                updateSearchResults(for: searchController)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setToolbarHidden(wasToolbarHidden, animated: animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            ocr.cancel()
            aiReader.cancel()
        }
    }

    func didPresentSearchController(_ searchController: UISearchController) {
        Task { @MainActor [weak self] in self?.searchController.searchBar.becomeFirstResponder() }
    }

    // MARK: 索引

    /// 単語帳を、裏のキューへ渡せる形にする。
    private func cardSnapshot() -> [SearchableCard] {
        guard let store = cards?.store else { return [] }
        var result: [SearchableCard] = []
        for deck in store.deckList {
            for (order, card) in store.cardsOf(deck.id).enumerated() {
                result.append(SearchableCard(deck: deck, card: card, order: order))
            }
        }
        return result
    }

    /// ノートを読み直して、今の言葉で探し直す。
    private func refresh() {
        refreshTask?.cancel()
        refreshTask = nil
        store.flushAndWait()
        index.refresh(cards: cardSnapshot()) { [weak self] status in
            guard let self else { return }
            self.status = status
            self.isLoaded = true
            self.runSearch()
            self.updateToolbar()
        }
    }

    /// 読み取りの途中は、1冊ごとに読み直さず少しまとめる。
    private func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.refreshTask = nil
            self.refresh()
        }
    }

    // MARK: 探す

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != query else { return }
        query = text
        expandedNotes.removeAll()
        searchTask?.cancel()
        if trimmedQuery.isEmpty {
            results = .empty
            rebuild()
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: GlobalSearchViewController.debounceNanoseconds)
            guard !Task.isCancelled else { return }
            self?.runSearch()
        }
    }

    func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
        scope = scopes.indices.contains(selectedScope) ? scopes[selectedScope] : .all
        expandedNotes.removeAll()
        runSearch()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        recents.add(query)
        searchBar.resignFirstResponder()
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func runSearch() {
        let text = trimmedQuery
        guard !text.isEmpty else {
            results = .empty
            rebuild()
            return
        }
        index.search(text, scope: scope) { [weak self] results in
            guard let self else { return }
            self.results = results
            self.rebuild()
        }
    }

    // MARK: 表

    private func rebuild() {
        var built: [Section] = []
        if trimmedQuery.isEmpty {
            let items = recents.items
            if !items.isEmpty {
                built.append(Section(header: "最近の検索", footer: nil, rows: items.map { Row.recent($0) } + [Row.clearRecents]))
            }
        } else {
            for (i, note) in results.notes.enumerated() {
                var rows: [Row] = [.note(note)]
                let expanded = expandedNotes.contains(note.noteID)
                let bookmarks = expanded ? note.bookmarks : Array(note.bookmarks.prefix(Self.collapsedBookmarkCount))
                rows += bookmarks.map { Row.bookmark(note, $0) }
                let pages = expanded ? note.pages : Array(note.pages.prefix(Self.collapsedPageCount))
                rows += pages.map { Row.page(note, $0) }
                let hidden = (note.pages.count - pages.count) + (note.bookmarks.count - bookmarks.count)
                if hidden > 0 { rows.append(.more(noteID: note.noteID, remaining: hidden)) }
                let header = i == 0 ? "ノート（\(results.notes.count)冊）" : nil
                built.append(Section(header: header, footer: nil, rows: rows))
            }
            if !results.cards.isEmpty {
                let footer = results.omittedCards > 0 ? "ほかに \(results.omittedCards) 枚。言葉を足すと絞り込めます。" : nil
                built.append(Section(header: "単語帳（\(results.cards.count + results.omittedCards)枚）", footer: footer, rows: results.cards.map { Row.card($0) }))
            }
        }
        sections = built
        tableView.reloadData()
        updateEmptyState()
        updateToolbar()
    }

    private func updateEmptyState() {
        guard sections.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        if !isLoaded {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
            return
        }
        let text = trimmedQuery
        if text.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "magnifyingglass")
            empty.text = "ノートを検索"
            empty.secondaryText = cards == nil
                ? "題名・教科・フォルダ・しおり・ページの文字・テキストボックス・読み取った手書きから探せます。"
                : "題名・教科・フォルダ・しおり・ページの文字・テキストボックス・読み取った手書き・単語帳のカードから探せます。"
            contentUnavailableConfiguration = empty
        } else if results.query == text {
            var none = UIContentUnavailableConfiguration.search()
            none.text = "「\(text)」は見つかりませんでした"
            var hints: [String] = []
            if scope != .all { hints.append("スコープを「すべて」にすると、ほかの所からも探します。") }
            if status.ocrPendingPages > 0 {
                hints.append("まだ読み取っていない手書き・プリントが \(status.ocrPendingPages) ページあります。下の読み取りのボタンで、本文からも探せるようになります。")
            }
            none.secondaryText = hints.isEmpty ? "別の言葉で試してください。" : hints.joined(separator: "\n")
            contentUnavailableConfiguration = none
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].header
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        let body = UIFont.preferredFont(forTextStyle: .body)
        let small = UIFont.preferredFont(forTextStyle: .subheadline)
        cell.accessoryType = .none
        cell.accessibilityIdentifier = nil
        switch sections[indexPath.section].rows[indexPath.row] {
        case .recent(let text):
            content.image = UIImage(systemName: "clock.arrow.circlepath")
            content.imageProperties.tintColor = .secondaryLabel
            content.text = text
        case .clearRecents:
            content.text = "最近の検索を消去"
            content.textProperties.color = .tintColor
        case .note(let note):
            content.image = UIImage(systemName: "doc.text")
            content.attributedText = highlighted(note.title.isEmpty ? "無題のノート" : note.title, font: body, color: .label)
            content.secondaryAttributedText = noteSubtitle(note, font: small)
            content.secondaryTextProperties.numberOfLines = 1
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "globalSearchNote-\(note.noteID)"
        case .bookmark(_, let bookmark):
            content.image = UIImage(systemName: "bookmark")
            content.attributedText = highlighted(bookmark.title, font: body, color: .label)
            content.secondaryText = "\(bookmark.pageIndex + 1)ページ目のしおり"
            content.secondaryTextProperties.color = .secondaryLabel
            cell.accessoryType = .disclosureIndicator
        case .page(let note, let page):
            content.image = UIImage(systemName: "text.magnifyingglass")
            content.imageProperties.tintColor = .secondaryLabel
            content.text = page.count > 1 ? "\(page.pageIndex + 1)ページ目・\(page.count)か所" : "\(page.pageIndex + 1)ページ目"
            content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
            content.textProperties.color = .secondaryLabel
            content.secondaryAttributedText = highlighted(page.snippet, font: body, color: .label)
            content.secondaryTextProperties.numberOfLines = 2
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "globalSearchPage-\(note.noteID)-\(page.pageIndex)"
        case .more(_, let remaining):
            content.text = "ほかに \(remaining) 件を表示"
            content.textProperties.color = .tintColor
        case .card(let card):
            content.image = UIImage(systemName: "rectangle.on.rectangle.angled")
            content.attributedText = highlighted(card.front, font: body, color: .label)
            let subtitle = NSMutableAttributedString(attributedString: highlighted(card.answer, font: small, color: .secondaryLabel))
            if !card.deckTitle.isEmpty {
                subtitle.append(NSAttributedString(string: "  ·  \(card.deckTitle)", attributes: [.font: small, .foregroundColor: UIColor.tertiaryLabel]))
            }
            content.secondaryAttributedText = subtitle
            content.secondaryTextProperties.numberOfLines = 2
            cell.accessoryType = openCard == nil ? .none : .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .recent(let text):
            searchController.isActive = true
            searchController.searchBar.text = text
            updateSearchResults(for: searchController)
            recents.add(text)
        case .clearRecents:
            recents.clear()
            rebuild()
        case .note(let note):
            openResult(note.noteID, note.openPageIndex)
        case .bookmark(let note, let bookmark):
            openResult(note.noteID, bookmark.pageIndex)
        case .page(let note, let page):
            openResult(note.noteID, page.pageIndex)
        case .more(let noteID, _):
            expandedNotes.insert(noteID)
            rebuild()
        case .card(let card):
            guard let openCard else { return }
            recents.add(query)
            openCard(card.deckID, card.cardID)
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case .recent(let text) = sections[indexPath.section].rows[indexPath.row] else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.recents.remove(text)
            self?.rebuild()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    private func openResult(_ noteID: String, _ pageIndex: Int) {
        recents.add(query)
        open(noteID, pageIndex)
    }

    // MARK: 文字の見た目

    /// 当たった語を太字・強調の色にする。
    private func highlighted(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let ranges = GlobalSearchEngine.highlightRanges(trimmedQuery, in: text)
        guard !ranges.isEmpty else { return result }
        let boldDescriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) ?? font.fontDescriptor
        let bold = UIFont(descriptor: boldDescriptor, size: 0)
        for range in ranges where range.location + range.length <= result.length {
            result.addAttributes([.font: bold, .foregroundColor: UIColor.tintColor], range: range)
        }
        return result
    }

    /// ノートの行の2行目: 教科・フォルダ（当たっていれば太字）と、本文で当たったページの数。
    private func noteSubtitle(_ note: GlobalNoteResult, font: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let separator = NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
        var parts: [NSAttributedString] = []
        if !note.subject.isEmpty { parts.append(highlighted(note.subject, font: font, color: .secondaryLabel)) }
        if !note.group.isEmpty { parts.append(highlighted(note.group, font: font, color: .secondaryLabel)) }
        if !note.pages.isEmpty {
            parts.append(NSAttributedString(string: "\(note.pages.count)ページで一致", attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
        } else {
            parts.append(NSAttributedString(
                string: note.updatedAt.formatted(date: .abbreviated, time: .omitted),
                attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]
            ))
        }
        for (i, part) in parts.enumerated() {
            if i > 0 { result.append(separator) }
            result.append(part)
        }
        return result
    }

    // MARK: 下の帯・文字の読み取り

    /// 端末か AI のどちらかで読み取っている。
    private var isReading: Bool { ocr.isRunning || aiReader.isRunning }

    private func updateToolbar() {
        if isReading {
            ocrItem.image = UIImage(systemName: "stop.circle")
            ocrItem.accessibilityLabel = "読み取りを止める"
            ocrItem.isEnabled = true
        } else {
            ocrItem.image = UIImage(systemName: "text.viewfinder")
            ocrItem.accessibilityLabel = "文字を読み取る"
            ocrItem.isEnabled = isLoaded && status.ocrPendingPages > 0
        }
        statusLabel.text = statusText()
        statusLabel.sizeToFit()
        toolbarItems = [ocrItem, .flexibleSpace(), statusItem, .flexibleSpace(), .fixedSpace(44)]
    }

    private func statusText() -> String {
        if let progress = ocrProgress, isReading {
            return (aiReader.isRunning ? "AI で読み取り中 " : "文字を読み取り中 ") + "\(progress.done) / \(progress.total)"
        }
        if !isLoaded { return "読み込み中…" }
        if !trimmedQuery.isEmpty, results.query == trimmedQuery {
            var parts: [String] = []
            if scope != .cards { parts.append("\(results.notes.count)冊・\(results.pageMatchCount)ページ") }
            if cards != nil, scope.includesCards { parts.append("カード \(results.cards.count + results.omittedCards)枚") }
            return parts.joined(separator: "・")
        }
        var text = "ノート \(status.noteCount)冊"
        if status.ocrPendingPages > 0 { text += "・未読み取り \(status.ocrPendingPages)ページ" }
        return text
    }

    private func ocrButtonTapped() {
        if isReading {
            ocr.cancel()
            aiReader.cancel()
            return
        }
        guard status.ocrPendingPages > 0 else { return }
        let sheet = UIAlertController(
            title: "手書きとプリントの文字を読み取る",
            message: "まだ読み取っていないページが \(status.ocrPendingPages) ページあります。文字を読み取ると、本文からも検索できます。"
                + (AISettingsStore.load().hasAI
                    ? "この端末で読むとどこにも送りません。AI で読むとページの絵を家のサーバーに送り、読んだ文字はノートに書かれて同期されます。"
                    : "この端末の中で読みます（どこにも送りません）。"),
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: "この端末で読み取る", style: .default) { [weak self] _ in
            guard let self else { return }
            self.ocr.start(noteIDs: self.status.ocrPendingNoteIDs, pageCount: self.status.ocrPendingPages)
        })
        if AISettingsStore.load().hasAI {
            // 今のアプリの「文字を取り込む」: 家のサーバーの AI が読み、ページに書く（ほかの端末にも同期で届く）。
            sheet.addAction(UIAlertAction(title: "家のサーバーの AI で読み取る", style: .default) { [weak self] _ in
                guard let self else { return }
                self.aiReader.start(noteIDs: self.status.ocrPendingNoteIDs, pageCount: self.status.ocrPendingPages)
            })
        }
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = ocrItem
        present(sheet, animated: true)
    }

    /// AI で読んだ後、読めなかったページ・開いていて飛ばしたノートがあれば知らせる。
    private func reportAIReading() {
        var lines: [String] = []
        if aiReader.failures > 0 { lines.append("\(aiReader.failures)ページは読めませんでした（家のサーバーにつながっているか確かめてください）。") }
        if aiReader.skippedOpen > 0 { lines.append("開いているノート \(aiReader.skippedOpen)冊は飛ばしました。閉じてからもう一度読み取れます。") }
        guard !lines.isEmpty, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "AI での読み取りが終わりました", message: lines.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
