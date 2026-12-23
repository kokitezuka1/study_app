import UIKit

/// ノート内検索の画面から、編集画面へ知らせること。
@MainActor
protocol NoteSearchDelegate: AnyObject {
    /// 今のページの並び（検索するたびに読む）。
    func noteSearchPages(_ search: NoteSearchViewController) -> [StudyPage]
    /// いま一番見えているページ（「このページ」で使う）。
    func noteSearchCurrentPage(_ search: NoteSearchViewController) -> Int
    /// 探す文字が変わった（空なら光を消す）。読み取りが進んだ時にも呼ぶ。
    func noteSearch(_ search: NoteSearchViewController, didChangeQuery query: String)
    /// その一致を見せる（`within` はそのページの中の何番目か）。
    func noteSearch(_ search: NoteSearchViewController, show hit: NoteSearchHit, within: Int)
    /// 閉じた。
    func noteSearchDidClose(_ search: NoteSearchViewController)
}

/// ノート内検索（iPad はツールバーの虫めがねから出る吹き出し、iPhone は下からのシート）。
/// 印刷された文字・手書き・テキストボックスをまとめて探し、ページごとに並べる。⌘G / ⇧⌘G で次・前の一致へ。
final class NoteSearchViewController: UIViewController, UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate,
    UIAdaptivePresentationControllerDelegate, UIPopoverPresentationControllerDelegate {
    weak var delegate: NoteSearchDelegate?
    private let index: PageTextIndex
    private(set) var query: String
    private var currentPageOnly = false
    private(set) var hits: [NoteSearchHit] = []
    /// 全体で何番目の一致を見ているか（まだ選んでいなければ nil）。
    private(set) var current: Int?
    private var isIndexing = false
    /// この画面が頼んだ読み取り（閉じる時はこの分だけ止め、目次やノートのAIが頼んだ分は読み続ける）。
    private var indexRuns: [PageTextIndex.Run] = []

    private let searchBar = UISearchBar()
    private let counterLabel = UILabel()
    private let previousButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let counterRow = UIStackView()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let progressLabel = UILabel()
    private let progressRow = UIStackView()
    private let tableView = UITableView(frame: .zero, style: .plain)

    init(index: PageTextIndex, query: String) {
        self.index = index
        self.query = query
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 380, height: 540)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    var totalCount: Int { hits.reduce(0) { $0 + $1.count } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        searchBar.searchBarStyle = .minimal
        searchBar.placeholder = "ノート内を検索"
        searchBar.text = query
        searchBar.delegate = self
        searchBar.returnKeyType = .search
        searchBar.scopeButtonTitles = ["すべてのページ", "このページ"]
        searchBar.showsScopeBar = true
        // 閉じるのは右上の × に任せる（検索欄の「キャンセル」は、打っている間しか出ず、iPhone では × が2つ並んでいた）。
        searchBar.showsCancelButton = false
        searchBar.searchTextField.accessibilityIdentifier = "noteSearchField"
        searchBar.sizeToFit()

        counterLabel.font = .preferredFont(forTextStyle: .footnote)
        counterLabel.textColor = .secondaryLabel
        counterLabel.adjustsFontForContentSizeCategory = true
        counterLabel.accessibilityIdentifier = "searchCounter"
        for (button, symbol, title, id, delta) in [
            (previousButton, "chevron.up", "前の一致", "searchPrevious", -1),
            (nextButton, "chevron.down", "次の一致", "searchNext", 1),
        ] {
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.accessibilityLabel = title
            button.accessibilityIdentifier = id
            button.addAction(UIAction { [weak self] _ in self?.step(delta) }, for: .primaryActionTriggered)
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        counterRow.axis = .horizontal
        counterRow.alignment = .center
        counterRow.addArrangedSubview(counterLabel)
        counterRow.addArrangedSubview(UIView())
        counterRow.addArrangedSubview(previousButton)
        counterRow.addArrangedSubview(nextButton)
        // 閉じるボタン（12/23 シミュレーター確認: iPad で閉じる手段が見えず、戻るボタンも効かなかった。
        // 検索欄の「キャンセル」は文字を打っている間しか出ない）。
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.tintColor = .secondaryLabel
        closeButton.accessibilityLabel = "閉じる"
        closeButton.accessibilityIdentifier = "searchClose"
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .primaryActionTriggered)
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true

        progressLabel.font = .preferredFont(forTextStyle: .caption1)
        progressLabel.textColor = .secondaryLabel
        progressLabel.adjustsFontForContentSizeCategory = true
        progressRow.axis = .vertical
        progressRow.spacing = 4
        progressRow.addArrangedSubview(progressView)
        progressRow.addArrangedSubview(progressLabel)
        progressRow.isHidden = true

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "hit")
        tableView.keyboardDismissMode = .onDrag
        tableView.accessibilityIdentifier = "searchResults"

        let header = UIStackView(arrangedSubviews: [counterRow, progressRow])
        header.axis = .vertical
        header.spacing = 4
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 8)

        // × は検索欄の横に置く。件数の行の中だと、0件の間は行ごと隠れて × も出なかった（12/23 シミュレーター再確認）。
        let topRow = UIStackView(arrangedSubviews: [searchBar, closeButton])
        topRow.axis = .horizontal
        topRow.alignment = .top   // 検索欄の下に「すべてのページ／このページ」が付くので、× は欄の高さにそろえる
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        topRow.spacing = 0
        topRow.isLayoutMarginsRelativeArrangement = true
        topRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 8)
        let stack = UIStackView(arrangedSubviews: [topRow, header, tableView])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchBar.becomeFirstResponder()
        startIndexing()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            stopIndexing()
        }
    }

    // MARK: 読み取り

    /// まだ文字を読んでいないページを、端末の中で順に読む。読めたページから結果に入る。
    func startIndexing() {
        guard let pages = delegate?.noteSearchPages(self), !index.pending(pages).isEmpty else { return }
        isIndexing = true
        progressView.progress = 0
        progressLabel.text = "文字を読み取っています"
        progressRow.isHidden = false
        let run = index.index(pages, progress: { [weak self] done, total in
            guard let self else { return }
            self.progressView.setProgress(Float(done) / Float(max(total, 1)), animated: true)
            self.progressLabel.text = "文字を読み取っています \(done) / \(total)"
            self.refresh()
            self.delegate?.noteSearch(self, didChangeQuery: self.query)
        }, completion: { [weak self] in
            guard let self else { return }
            self.isIndexing = false
            self.progressRow.isHidden = true
            self.refresh()
        })
        indexRuns.append(run)
    }

    private func stopIndexing() {
        for run in indexRuns { index.cancel(run) }
        indexRuns.removeAll()
    }

    // MARK: 検索

    /// 今の文字と範囲で探し直し、表を作り直す。
    func refresh() {
        guard let delegate else { return }
        let pages = delegate.noteSearchPages(self)
        let only = currentPageOnly ? delegate.noteSearchCurrentPage(self) : nil
        hits = NoteSearch.search(query, pages: pages, layouts: index.cachedLayouts(for: pages), onlyPage: only)
        if let current, current >= totalCount { self.current = nil }
        updateCounter()
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateCounter() {
        let total = totalCount
        counterRow.isHidden = total == 0
        counterLabel.text = current.map { "\($0 + 1) / \(total)" } ?? "\(total)件"
        previousButton.isEnabled = total > 0
        nextButton.isEnabled = total > 0
    }

    private func updateEmptyState() {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "magnifyingglass")
            config.text = "ノートの文字を探す"
            config.secondaryText = "印刷された文字・手書き・テキストボックスをまとめて探します。"
            contentUnavailableConfiguration = config
        } else if hits.isEmpty {
            var config = UIContentUnavailableConfiguration.search()
            if isIndexing { config.secondaryText = "まだ文字を読み取っているページがあります。" }
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    /// 次（前）の一致へ進み、そのページのその場所を見せる。
    func step(_ delta: Int) {
        guard let next = NoteSearch.step(from: current, by: delta, total: totalCount),
              let place = NoteSearch.locate(next, in: hits) else { return }
        current = next
        updateCounter()
        let row = IndexPath(row: place.hit, section: 0)
        tableView.selectRow(at: row, animated: true, scrollPosition: .middle)
        delegate?.noteSearch(self, show: hits[place.hit], within: place.within)
    }

    // MARK: UISearchBarDelegate

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        query = searchText
        current = nil
        refresh()
        delegate?.noteSearch(self, didChangeQuery: query)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        step(1)
    }

    func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
        currentPageOnly = selectedScope == 1
        current = nil
        refresh()
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        close()
    }

    /// 検索の画面を閉じる（編集画面の検索ボタンをもう一度押した時も）。
    func close() {
        stopIndexing()
        dismiss(animated: true)
        delegate?.noteSearchDidClose(self)
    }

    // MARK: 表

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        hits.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let hit = hits[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "hit", for: indexPath)
        var config = UIListContentConfiguration.subtitleCell()
        config.text = "ページ \(hit.pageIndex + 1)"
        config.textProperties.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        config.secondaryAttributedText = Self.highlighted(hit.snippet, query: query)
        config.secondaryTextProperties.numberOfLines = 2
        config.textToSecondaryTextVerticalPadding = 3
        cell.contentConfiguration = config
        let count = UILabel()
        count.text = "\(hit.count)"
        count.font = .preferredFont(forTextStyle: .footnote)
        count.textColor = .secondaryLabel
        count.sizeToFit()
        cell.accessoryView = count
        cell.accessibilityIdentifier = "searchHit\(hit.pageIndex + 1)"
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // そのページの最初の一致へ。
        let before = hits[..<indexPath.row].reduce(0) { $0 + $1.count }
        current = before
        updateCounter()
        delegate?.noteSearch(self, show: hits[indexPath.row], within: 0)
    }

    /// 見せる文の中の当たった所を太字・黄色の背景にする。
    static func highlighted(_ text: String, query: String) -> NSAttributedString {
        let font = UIFont.preferredFont(forTextStyle: .footnote)
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: UIColor.secondaryLabel,
        ])
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return result }
        let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: needle, options: options, range: searchRange) {
            result.addAttributes([
                .font: font.withWeight(.semibold),
                .foregroundColor: UIColor.label,
                .backgroundColor: UIColor.systemYellow.withAlphaComponent(0.35),
            ], range: NSRange(range, in: text))
            searchRange = range.upperBound..<text.endIndex
        }
        return result
    }

    // MARK: キー操作

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(title: "次の一致", action: #selector(nextPressed), input: "g", modifierFlags: .command),
            UIKeyCommand(title: "前の一致", action: #selector(previousPressed), input: "g", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "閉じる", action: #selector(escapePressed), input: UIKeyCommand.inputEscape),
        ]
    }

    @objc private func nextPressed() { step(1) }
    @objc private func previousPressed() { step(-1) }
    @objc private func escapePressed() { close() }

    // MARK: 吹き出し・シートを外側のタップで閉じた

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        stopIndexing()
        delegate?.noteSearchDidClose(self)
    }

    /// iPhone では吹き出しではなくシートにする。
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        traitCollection.horizontalSizeClass == .compact ? .pageSheet : .none
    }
}
