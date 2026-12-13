import UIKit

/// 学習支援の「問題」一覧（やること・採点待ち・採点済み）。今のアプリの AssignmentsScreen の移植。
final class AssignmentsViewController: UITableViewController {
    private let hub: AgendaHub
    private var sections: [(title: String, items: [Assignment])] = []

    init(hub: AgendaHub) {
        self.hub = hub
        super.init(style: .insetGrouped)
        title = "問題"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .valueChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        rebuild()
        refresh()
    }

    @objc private func dataChanged() { rebuild() }

    private func refresh() {
        Task { [weak self] in
            await self?.hub.assignments.refresh()
            self?.refreshControl?.endRefreshing()
        }
    }

    private func rebuild() {
        let s = hub.assignments.sections
        let all: [(title: String, items: [Assignment])] = [
            (title: "やること", items: s.todo), (title: "採点待ち", items: s.waiting), (title: "採点済み", items: s.graded),
        ]
        sections = all.filter { !$0.items.isEmpty }
        tableView.reloadData()
        let service = hub.assignments
        if sections.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            if service.loading {
                config = .loading()
            } else {
                config.image = UIImage(systemName: "doc.text")
                config.text = "まだ問題はありません"
                config.secondaryText = service.lastError.map { "サーバーから最新の一覧を取れませんでした。\n\($0)" }
                    ?? "家のサーバーが問題を作ると、ここに出ます。"
            }
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].items.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == sections.count - 1, let error = hub.assignments.lastError else { return nil }
        return "サーバーから最新の一覧を取れませんでした。\(error)"
    }

    static func symbol(_ a: Assignment) -> (String, UIColor) {
        switch a.status {
        case "graded": ("checkmark.seal", .systemGray)
        case "submitted": ("hourglass", .systemGray)
        case "in_progress": ("pencil", .tintColor)
        default: ("doc.text", .systemGray)
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let a = sections[indexPath.section].items[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var config = UIListContentConfiguration.subtitleCell()
        let (symbol, color) = Self.symbol(a)
        config.image = UIImage(systemName: symbol)
        config.imageProperties.tintColor = color
        config.text = a.displayTitle
        config.textProperties.numberOfLines = 2
        config.secondaryText = [a.detailLine, a.rangeText].filter { !$0.isEmpty }.joined(separator: "\n")
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        if a.status == "graded", let score = a.score, let total = a.total {
            let ring = ProgressRingView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
            ring.progress = total > 0 ? Double(score) / Double(total) : 0
            ring.text = "\(score)/\(total)"
            cell.accessoryView = ring
        } else {
            let label = UILabel()
            label.text = a.statusLabel
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textColor = color == .systemGray ? .secondaryLabel : color
            label.sizeToFit()
            cell.accessoryView = label
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let a = sections[indexPath.section].items[indexPath.row]
        navigationController?.pushViewController(AssignmentDetailViewController(hub: hub, assignment: a), animated: true)
    }
}

/// 問題1件: 範囲・状態・文章の問題（と、見てよいときは解答）・採点結果。ノートがこの端末にあれば開ける。
/// PDF の問題を取り込んで問題ノートにする・提出する・キーボードで答えるのは、家のサーバーとの同期の段で。
final class AssignmentDetailViewController: UITableViewController {
    private let hub: AgendaHub
    private let assignment: Assignment

    private enum Row {
        case info(String, String)
        case text(String)
        case openNote
        case resultItem(no: String, tag: String, correct: Bool, comment: String)
        case weak(String)
        /// ×だった問題を単語帳の束に入れる（Cards/GradingMistakes.swift）。
        case importMistakes(Int)
    }

    private var sections: [(title: String?, footer: String?, rows: [Row])] = []

    init(hub: AgendaHub, assignment: Assignment) {
        self.hub = hub
        self.assignment = assignment
        super.init(style: .insetGrouped)
        title = assignment.displayTitle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        build()
    }

    private func build() {
        let a = assignment
        var info: [Row] = [.info("種類", a.kindLabel), .info("状態", a.statusLabel)]
        if !a.subject.isEmpty { info.append(.info("教科", a.subject)) }
        if !a.forDate.isEmpty { info.append(.info("取り組む日", AgendaTime.monthDay(a.forDate))) }
        if !a.due.isEmpty { info.append(.info("本番", AgendaTime.monthDay(a.due))) }
        if !a.rangeText.isEmpty { info.append(.info("範囲", a.rangeText)) }
        if let s = a.score, let t = a.total {
            let pct = t == 0 ? 0 : Int((Double(s) * 100 / Double(t)).rounded())
            info.append(.info("点数", "\(s) / \(t)（\(pct)%）"))
        }
        sections.append((nil, nil, info))

        if !a.noteId.isEmpty, hub.documents?.exists(id: a.noteId) == true {
            sections.append((nil, nil, [.openNote]))
        }
        if !a.weakTags.isEmpty {
            sections.append(("弱点", nil, a.weakTags.map { .weak($0) }))
        }
        let items = a.resultItems.map { item -> Row in
            let no = item["no"].map { $0 == .null ? "" : $0.plainText } ?? ""
            return .resultItem(no: no, tag: item["tag"]?.stringValue ?? "", correct: item["correct"]?.boolValue == true,
                               comment: item["comment"]?.stringValue ?? "")
        }
        if !items.isEmpty { sections.append(("問題ごと", nil, items)) }
        let wrong = GradingMistakes.wrongItems(of: a).count
        if wrong > 0, hub.cards != nil {
            sections.append((nil, "「\(GradingMistakes.deckTitle(subject: a.subject))」の束に入れ、次の日からカードでめくれます。",
                             [.importMistakes(wrong)]))
        }
        if !a.problemsText.isEmpty {
            sections.append(("問題", nil, [.text(a.problemsText)]))
        }
        // 解答は、自分で採点する問題か採点が終わってから。
        if !a.answersText.isEmpty, a.selfGrade || a.status == "graded" {
            sections.append(("解答", nil, [.text(a.answersText)]))
        }
        if a.problemsText.isEmpty, !a.problemKey.isEmpty, a.noteId.isEmpty || hub.documents?.exists(id: a.noteId) != true {
            sections.append((nil, "問題の PDF を取り込んで手書きで解くのは、家のサーバーとつないでからできます。", []))
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.accessoryType = .none
        var config = UIListContentConfiguration.cell()
        switch sections[indexPath.section].rows[indexPath.row] {
        case .info(let label, let value):
            config = .valueCell()
            config.text = label
            config.secondaryText = value
            config.secondaryTextProperties.numberOfLines = 0
        case .text(let text):
            config.text = PlainMarkdown.plain(text)
            config.textProperties.font = .preferredFont(forTextStyle: .body)
        case .openNote:
            config.text = "解いたノートを開く"
            config.image = UIImage(systemName: "book")
            config.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .resultItem(let no, let tag, let correct, let comment):
            config = .subtitleCell()
            config.image = UIImage(systemName: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
            config.imageProperties.tintColor = correct ? .systemGreen : .systemRed
            config.text = [no, tag].filter { !$0.isEmpty }.joined(separator: "  ")
            config.secondaryText = comment.isEmpty ? nil : comment
            config.secondaryTextProperties.color = .secondaryLabel
        case .weak(let tag):
            config.text = tag
            config.image = UIImage(systemName: "tag")
        case .importMistakes(let count):
            config.text = "×だった\(count)問を単語帳に入れる"
            config.image = UIImage(systemName: "xmark.seal")
            config.textProperties.color = .tintColor
            cell.selectionStyle = .default
        }
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .importMistakes = sections[indexPath.section].rows[indexPath.row] {
            importMistakes()
            return
        }
        guard case .openNote = sections[indexPath.section].rows[indexPath.row],
              let store = hub.documents, let doc = try? store.load(id: assignment.noteId) else { return }
        navigationController?.pushViewController(NoteEditorViewController(store: store, document: doc), animated: true)
    }

    /// ×だった問題を、教科の「間違えた問題」の束に入れる（もう入っている問題は入れ直さない）。
    private func importMistakes() {
        guard let library = hub.cards else { return }
        let result = GradingMistakes.add(assignment, to: library.store)
        if result.added > 0 { library.saveNow() }
        let message = result.added > 0
            ? "「\(result.deckTitle)」に\(result.added)問入れました。次の日からカードでめくれます。"
                + (result.skipped > 0 ? "（\(result.skipped)問はもう入っていました）" : "")
            : "この問題の×だった所は、もう「\(result.deckTitle)」に入っています。"
        let alert = UIAlertController(title: "単語帳に入れました", message: message, preferredStyle: .alert)
        if result.added == 0 { alert.title = "もう入っています" }
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// Markdown の記号を落として読みやすい文にする（見出しの #、強調の * と _、行頭の > など）。
enum PlainMarkdown {
    static func plain(_ md: String) -> String {
        md.components(separatedBy: "\n").map { line -> String in
            var l = line
            if let r = l.range(of: #"^\s{0,3}#{1,6}\s*"#, options: .regularExpression) { l.removeSubrange(r) }
            if let r = l.range(of: #"^\s{0,3}>\s?"#, options: .regularExpression) { l.removeSubrange(r) }
            l = l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            return l
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
