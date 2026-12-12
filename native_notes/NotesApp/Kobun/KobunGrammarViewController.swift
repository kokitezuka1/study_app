import UIKit

/// 辞典から「ノートに貼る」ときの処理。どちらも nil なら、貼るボタンを出さない（コピー・共有だけ）。
struct KobunPasteHandlers: Sendable {
    /// 表の画像を貼る（白地の PNG。縦横比は image.size のまま）。
    var pasteTable: (@MainActor @Sendable (KobunEntry, UIImage) -> Void)?
    /// 文字で貼る（あとから直せる）。entry.pasteText を使う。
    var pasteText: (@MainActor @Sendable (KobunEntry) -> Void)?

    init(pasteTable: (@MainActor @Sendable (KobunEntry, UIImage) -> Void)? = nil, pasteText: (@MainActor @Sendable (KobunEntry) -> Void)? = nil) {
        self.pasteTable = pasteTable
        self.pasteText = pasteText
    }

    var canPaste: Bool { pasteTable != nil || pasteText != nil }
}

/// 古典文法・漢文の句形の辞典（検索できる一覧）。設定アプリのような角丸のリスト。
/// 何も打っていないときは分類ごとの節、打つと近い順の1つの節。右上のメニューで分類を絞る。
final class KobunGrammarViewController: UITableViewController, UISearchResultsUpdating {
    /// シートで出す入口（ナビゲーションごと返す）。編集画面からは `handlers` で貼る処理を渡す。
    static func make(kind: KobunDictionaryKind, handlers: KobunPasteHandlers = KobunPasteHandlers()) -> UIViewController {
        let list = KobunGrammarViewController(dictionary: .shared(kind), handlers: handlers)
        let nav = UINavigationController(rootViewController: list)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    private let dictionary: KobunDictionary
    private let handlers: KobunPasteHandlers
    private let searchController = UISearchController(searchResultsController: nil)
    private var category: String?
    private var sections: [(title: String?, entries: [KobunEntry])] = []

    init(dictionary: KobunDictionary, handlers: KobunPasteHandlers) {
        self.dictionary = dictionary
        self.handlers = handlers
        super.init(style: .insetGrouped)
        title = dictionary.kind.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .always
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = dictionary.kind.searchPrompt
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        tableView.keyboardDismissMode = .onDrag
        updateFilterButton()
        reload()
    }

    private var query: String { searchController.searchBar.text ?? "" }

    func updateSearchResults(for searchController: UISearchController) {
        reload()
    }

    private func updateFilterButton() {
        let all = UIAction(title: "すべて", state: category == nil ? .on : .off) { [weak self] _ in
            self?.setCategory(nil)
        }
        let items = dictionary.categories.map { c in
            UIAction(title: c, state: category == c ? .on : .off) { [weak self] _ in self?.setCategory(c) }
        }
        let menu = UIMenu(title: "分類", options: .singleSelection, children: [all] + items)
        let symbol = category == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
        let button = UIBarButtonItem(image: UIImage(systemName: symbol), menu: menu)
        button.accessibilityLabel = "分類で絞る"
        navigationItem.rightBarButtonItem = button
    }

    private func setCategory(_ c: String?) {
        category = c
        updateFilterButton()
        reload()
    }

    private func reload() {
        let results = dictionary.search(query, category: category)
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 分類ごとの節（辞典の分類の順）。
            let cats = category.map { [$0] } ?? dictionary.categories
            var built: [(title: String?, entries: [KobunEntry])] = []
            for c in cats {
                let list = results.filter { $0.category == c }
                if !list.isEmpty { built.append((title: c, entries: list)) }
            }
            sections = built
        } else {
            sections = results.isEmpty ? [] : [(title: nil, entries: results)]
        }
        tableView.reloadData()
        if sections.isEmpty {
            var config = UIContentUnavailableConfiguration.search()
            config.text = "見つかりません"
            config.secondaryText = "ほかの言葉（意味・読み・見出しの一部）で探してください。"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].entries.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        let entry = sections[indexPath.section].entries[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.text = entry.title
        config.textProperties.font = .preferredFont(forTextStyle: .headline)
        let preview = entry.preview
        config.secondaryText = sections[indexPath.section].title == nil ? "\(entry.category) · \(preview)" : preview
        config.secondaryTextProperties.color = .secondaryLabel
        config.secondaryTextProperties.numberOfLines = 1
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let entry = sections[indexPath.section].entries[indexPath.row]
        navigationController?.pushViewController(KobunEntryViewController(entry: entry, handlers: handlers), animated: true)
    }
}

/// 項目の中身。表は画像ではなく、画面の文字で描く。下のツールバーから「表を貼る」「文字で貼る」。
final class KobunEntryViewController: UIViewController {
    let entry: KobunEntry
    private let handlers: KobunPasteHandlers

    init(entry: KobunEntry, handlers: KobunPasteHandlers = KobunPasteHandlers()) {
        self.entry = entry
        self.handlers = handlers
        super.init(nibName: nil, bundle: nil)
        title = entry.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])

        // 見出しと分類。
        let titleLabel = UILabel()
        titleLabel.text = entry.title
        titleLabel.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .systemFont(ofSize: 32, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        stack.addArrangedSubview(titleLabel)

        let tag = UILabel()
        tag.text = entry.category
        tag.font = .preferredFont(forTextStyle: .subheadline)
        tag.textColor = .tintColor
        tag.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(tag)
        stack.setCustomSpacing(20, after: tag)

        for table in entry.tables {
            let caption = UILabel()
            caption.text = table.caption.uppercased()
            caption.font = .preferredFont(forTextStyle: .footnote)
            caption.textColor = .secondaryLabel
            caption.adjustsFontForContentSizeCategory = true
            caption.accessibilityTraits = .header
            stack.addArrangedSubview(caption)
            stack.setCustomSpacing(6, after: caption)
            let card = Self.tableCard(table)
            stack.addArrangedSubview(card)
            stack.setCustomSpacing(20, after: card)
        }

        if !entry.notes.isEmpty {
            let notes = UILabel()
            notes.numberOfLines = 0
            notes.font = .preferredFont(forTextStyle: .callout)
            notes.textColor = .secondaryLabel
            notes.adjustsFontForContentSizeCategory = true
            notes.text = entry.notes.map { "・\($0)" }.joined(separator: "\n")
            stack.addArrangedSubview(notes)
        }

        configureBars()
    }

    /// 表を角丸の板に載せる。列が多くて入らない幅なら、横にスクロールさせる。
    private static func tableCard(_ table: KobunTable) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 10
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = true
        scroll.alwaysBounceHorizontal = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)

        let tableView = KobunTableView(table: table)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(tableView)

        let fill = tableView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: card.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            tableView.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor),
            tableView.widthAnchor.constraint(greaterThanOrEqualToConstant: tableView.minimumWidth),
            fill,
            scroll.frameLayoutGuide.heightAnchor.constraint(equalTo: tableView.heightAnchor),
        ])
        return card
    }

    private func configureBars() {
        // 右上: コピー・共有。
        let copyText = UIAction(title: "文字をコピー", image: UIImage(systemName: "doc.on.doc")) { [entry] _ in
            UIPasteboard.general.string = entry.pasteText
        }
        let copyImage = UIAction(title: "表の画像をコピー", image: UIImage(systemName: "photo.on.rectangle")) { [entry] _ in
            UIPasteboard.general.image = KobunTableImage.render(entry)
        }
        let share = UIAction(title: "共有…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.share()
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [copyText, copyImage, share])
        )

        guard handlers.canPaste else { return }
        var items: [UIBarButtonItem] = [.flexibleSpace()]
        if handlers.pasteText != nil {
            let text = UIBarButtonItem(title: "文字で貼る", image: UIImage(systemName: "textformat"), primaryAction: UIAction { [weak self] _ in
                self?.pasteText()
            })
            items.append(text)
        }
        if handlers.pasteTable != nil {
            let table = UIBarButtonItem(title: "表を貼る", image: UIImage(systemName: "tablecells"), primaryAction: UIAction { [weak self] _ in
                self?.pasteTable()
            })
            table.style = .done
            items.append(table)
        }
        toolbarItems = items
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(!handlers.canPaste, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    private func pasteTable() {
        guard handlers.pasteTable != nil else { return }
        let image = KobunTableImage.render(entry)
        dismiss(animated: true) { [self] in
            handlers.pasteTable?(entry, image)
        }
    }

    private func pasteText() {
        guard handlers.pasteText != nil else { return }
        dismiss(animated: true) { [self] in
            handlers.pasteText?(entry)
        }
    }

    private func share() {
        let image = KobunTableImage.render(entry)
        let activity = UIActivityViewController(activityItems: [image, entry.pasteText], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(activity, animated: true)
    }
}

/// 編集画面で使う、貼る位置・大きさの計算（純粋な関数）。
enum KobunPaste {
    /// 画像を貼る枠: ページの幅の70%（高さはページの60%まで）、`center` を中心に、ページからはみ出さないよう寄せる。
    static func imageRect(aspect: CGFloat, center: CGPoint, pageSize: CGSize) -> CGRect {
        let a = aspect > 0 ? aspect : 0.7
        var w = pageSize.width * 0.7
        var h = w / a
        let maxH = pageSize.height * 0.6
        if h > maxH {
            h = maxH
            w = h * a
        }
        var r = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        r.origin.x = min(max(0, r.minX), max(0, pageSize.width - w))
        r.origin.y = min(max(0, r.minY), max(0, pageSize.height - h))
        return r
    }

    /// 文字で貼るテキストボックス: 幅はページの60%、上端を `center` に、文字に合う高さ。ページの中に寄せる。
    static func textNote(text: String, center: CGPoint, pageSize: CGSize, fontSize: Double, color: Int = TextNote.defaultColor) -> TextNote {
        let width = min(pageSize.width * 0.6, pageSize.width)
        var note = TextNote(id: NoteID.make(), rect: CGRect(x: center.x - width / 2, y: center.y, width: width, height: 0),
                            text: text, color: color, fontSize: fontSize)
        note = TextNoteDrawing.fitted(note)
        note.rect.origin.x = min(max(0, note.rect.minX), max(0, pageSize.width - note.rect.width))
        if note.rect.maxY > pageSize.height {
            note.rect.origin.y = max(0, pageSize.height - note.rect.height)
        }
        return note
    }
}
