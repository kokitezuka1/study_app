import UIKit

/// 1冊の単語帳。今日の復習・新しいカード・苦手・全部と、部分（ページの範囲など）から選んでめくる。
@MainActor
final class DeckViewController: UITableViewController {
    private enum Row {
        case range(CardRange.By, title: String, symbol: String)
        /// この束の、今日の復習の分（1日の上限から割り当てたもの）。
        case today
        case part(DeckPart)
        case test(CardTestRange)
        case setTest
    }

    private let library: CardLibrary
    private let deckID: String
    private var sections: [(title: String?, rows: [Row])] = []
    private var todayCards: [Flashcard] = []

    init(library: CardLibrary, deckID: String) {
        self.library = library
        self.deckID = deckID
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var store: CardStore { library.store }
    private var info: DeckInfo? { store.decks[deckID] }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        let weakExport = UIAction(title: "苦手なカードを書き出す", image: UIImage(systemName: "exclamationmark.triangle")) { [weak self] _ in
            self?.exportWeakCards()
        }
        weakExport.subtitle = "類似問題を作ってもらうプロンプト"
        let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), menu: UIMenu(children: [
            UIAction(title: "学びのたね用に書き出す", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                self?.exportManabi()
            },
            weakExport,
        ]))
        share.accessibilityLabel = "書き出す"
        let pace = UIBarButtonItem(image: UIImage(systemName: "calendar.badge.clock"), menu: paceMenu())
        pace.accessibilityLabel = "復習の間隔と出す量"
        navigationItem.rightBarButtonItems = [share, pace]
    }

    /// 復習の間隔（自動・単語・文法・ふつう）。自動ならカードの中身と束の名前から決める。
    private func paceMenu() -> UIMenu {
        let chosen = ReviewPaceSettings.override(for: deckID)
        let guess = info.map { ReviewPace.detect($0) } ?? .standard
        let auto = UIAction(title: "自動（カードの中身で決める）", state: chosen == nil ? .on : .off) { [weak self] _ in
            self?.setPace(nil)
        }
        auto.subtitle = "短い語句は短め、空欄の問題や長い文は広め。ほかは「\(guess.label)」"
        let fixed = ReviewPace.allCases.map { pace in
            UIAction(title: pace.label, state: chosen == pace ? .on : .off) { [weak self] _ in
                self?.setPace(pace)
            }
        }
        return UIMenu(children: [
            UIMenu(title: "復習の間隔", options: [.displayInline, .singleSelection], children: [auto] + fixed),
            ReviewPriorityMenu.make(
                title: "今日の復習に出す量", chosen: ReviewLimitSettings.deckOverride(deckID),
                automatic: ReviewLimitSettings.automatic(for: deckID, info: info)
            ) { [weak self] priority in
                guard let self else { return }
                ReviewLimitSettings.setDeckOverride(priority, for: self.deckID)
                self.navigationItem.rightBarButtonItems?.last?.menu = self.paceMenu()
                self.reload()
            },
        ])
    }

    private func setPace(_ pace: ReviewPace?) {
        ReviewPaceSettings.setOverride(pace, for: deckID)
        navigationItem.rightBarButtonItems?.last?.menu = paceMenu()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        title = info?.title ?? "単語帳"
        todayCards = store.reviewPicks().today.filter { $0.deck == deckID }.map(\.card)
        let testRow: Row = store.testRangeOf(deckID).map { Row.test($0) } ?? .setTest
        sections = [
            ("次のテスト", [testRow]),
            (nil, [
                .today,
                .range(.due, title: "期限が来たカード全部", symbol: "tray.full"),
                .range(.new, title: "新しいカード", symbol: "sparkles"),
                .range(.weak, title: "苦手", symbol: "exclamationmark.triangle"),
                .range(.all, title: "全部", symbol: "rectangle.stack"),
            ]),
        ]
        if let parts = info?.parts, !parts.isEmpty {
            let heading = parts.first?.by == "page" ? "ページ" : "まとまり"
            sections.append((heading, parts.map { Row.part($0) }))
        }
        tableView.reloadData()
        updateHeader()
    }

    /// 上に、覚えた・今日の復習・苦手の数を大きく出す（設定アプリの見出しのような控えめな形）。
    private func updateHeader() {
        let stats = store.statsOf(deckID)
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 12
        for (value, label) in [(stats.learned, "覚えた"), (todayCards.count, "今日の復習"), (stats.weak, "苦手")] {
            let number = UILabel()
            number.font = .systemFont(ofSize: 28, weight: .semibold)
            number.text = "\(value)"
            number.textAlignment = .center
            number.adjustsFontForContentSizeCategory = true
            let caption = UILabel()
            caption.font = .preferredFont(forTextStyle: .footnote)
            caption.textColor = .secondaryLabel
            caption.text = label
            caption.textAlignment = .center
            let column = UIStackView(arrangedSubviews: [number, caption])
            column.axis = .vertical
            column.spacing = 2
            column.isAccessibilityElement = true
            column.accessibilityLabel = "\(label) \(value)枚"
            stack.addArrangedSubview(column)
        }
        let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 96))
        stack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        tableView.tableHeaderView = header
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        let stats = store.statsOf(deckID)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .range(let by, let title, let symbol):
            content.text = title
            content.image = UIImage(systemName: symbol)
            switch by {
            case .due: content.secondaryText = "\(stats.due)"
            case .new: content.secondaryText = "\(stats.fresh)"
            case .weak: content.secondaryText = "\(stats.weak)"
            default: content.secondaryText = "\(store.cardsOf(deckID).count)"
            }
            cell.accessibilityIdentifier = "range-\(by.rawValue)"
        case .today:
            content.text = "今日の復習"
            content.image = UIImage(systemName: "clock.arrow.circlepath")
            content.secondaryText = "\(todayCards.count)"
            cell.accessibilityIdentifier = "range-today"
        case .part(let part):
            content.text = part.label
            content.secondaryText = "\(cards(of: part).count)"
            cell.accessibilityIdentifier = "part-\(part.part)"
        case .test(let range):
            var c = UIListContentConfiguration.subtitleCell()
            c.text = range.label.isEmpty ? range.rangeLabel : "\(range.label)  \(range.rangeLabel)"
            let stats = store.testRangeStats(range)
            var detail = [String]()
            if let d = range.dateLabel() { detail.append(d) }
            detail.append("覚えた \(stats.learned) / \(stats.total)")
            detail.append(stats.left > 0 ? "今めくる \(stats.left)枚" : "今めくるカードはありません")
            c.secondaryText = detail.joined(separator: " · ")
            c.secondaryTextProperties.color = .secondaryLabel
            c.image = UIImage(systemName: "calendar")
            cell.contentConfiguration = c
            let edit = UIButton(type: .system)
            edit.setTitle("変える", for: .normal)
            LiquidGlass.adopt(edit)
            edit.sizeToFit()
            edit.addAction(UIAction { [weak self] _ in self?.editTestRange() }, for: .primaryActionTriggered)
            cell.accessoryView = edit
            cell.accessibilityIdentifier = "testRange"
            return cell
        case .setTest:
            content.text = "次のテストの範囲を決める"
            content.image = UIImage(systemName: "calendar.badge.plus")
            content.textProperties.color = .tintColor
            cell.contentConfiguration = content
            cell.accessoryType = .none
            cell.accessoryView = nil
            cell.accessibilityIdentifier = "setTestRange"
            return cell
        }
        cell.contentConfiguration = content
        cell.accessoryView = nil
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let list: [Flashcard]
        let name: String
        switch sections[indexPath.section].rows[indexPath.row] {
        case .range(let by, let title, _):
            let range = CardRange(deck: deckID, by: by)
            list = store.select(range)
            // 「今日の復習」の続きと混ざらないように、期限が来た全部は別の名前にする。
            name = by == .due ? "\(info?.title ?? deckID) \(title)" : range.describe(info)
        case .today:
            list = todayCards
            name = CardRange(deck: deckID, by: .due).describe(info)
        case .part(let part):
            if let n = Int(part.part) {
                let range = CardRange(deck: deckID, by: .part, from: n, to: n)
                list = store.select(range)
            } else {
                list = cards(of: part)
            }
            name = "\(info?.title ?? "") \(part.label)"
        case .test(let range):
            let all = store.testRangeCards(range)
            let left = store.unfinished(deckID, all)
            // 今めくるものが無ければ、範囲を全部めくり直す。
            list = left.isEmpty ? all : left
            name = range.label.isEmpty ? "\(info?.title ?? "") \(range.rangeLabel)" : range.label
        case .setTest:
            editTestRange()
            return
        }
        guard !list.isEmpty else {
            let alert = UIAlertController(title: "めくるカードがありません", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        let items = list.map { StudySession.Item(deck: deckID, card: $0) }
        // 前回途中で閉じていれば、その続きから。
        let session = store.session(name).flatMap { StudySession(items: items, resume: $0, now: Date()) }
            ?? StudySession(items: items)
        let study = StudyViewController(library: library, title: name, session: session)
        navigationController?.pushViewController(study, animated: true)
    }

    private func editTestRange() {
        guard let info else { return }
        let editor = TestRangeViewController(info: info, current: store.testRanges[deckID]) { [weak self] range in
            guard let self else { return }
            self.store.setTestRange(self.deckID, range)
            self.reload()
        }
        let nav = UINavigationController(rootViewController: editor)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func cards(of part: DeckPart) -> [Flashcard] {
        store.cardsOf(deckID).filter { $0.part == part.part }
    }

    // MARK: 書き出し

    /// この束の苦手なカードを、類似問題を作ってもらうプロンプトにする（苦手の記録の書き出しと同じ形）。
    private func exportWeakCards() {
        let data = DeckWeakData.all(from: store).filter { $0.info.id == deckID }
        let cards = WeakPointReport.build(notes: [], decks: data).items
        let temp = FileManager.default.temporaryDirectory
        guard !cards.isEmpty,
              let export = try? WeakPointExporter.export(
                  title: info?.title ?? "単語帳", subject: info?.subject ?? "", pages: [], cards: cards,
                  imageDirectory: temp, pdfDirectory: temp, base: temp.appendingPathComponent("苦手の記録", isDirectory: true)
              ) else {
            let alert = UIAlertController(title: "苦手なカードはありません", message: "「もう一度」を2回以上押して、まだ定着していないカードが苦手として数えられます。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        present(WeakPointExportViewController.make(export: export), animated: true)
    }

    /// 学びのたねの decks.js と同じ形で書き出す（この束だけ）。
    private func exportManabi() {
        let script = store.manabiScript(decks: [deckID])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("decks-\(deckID).js")
        do {
            try Data(script.utf8).write(to: url, options: .atomic)
        } catch {
            return
        }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(share, animated: true)
    }
}
