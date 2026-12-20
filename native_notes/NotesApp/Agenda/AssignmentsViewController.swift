import UIKit

/// 学習支援の「問題」一覧（やること・採点中・採点済み。それぞれ教科ごとに分ける）。今のアプリの AssignmentsScreen の移植。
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

    /// 行をホームの板と同じガラスにする（GlassScreen）。
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        GlassScreen.styleCell(cell)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ホームと同じ背景とガラスの行（Theme/LiquidGlass.swift の GlassScreen。12/21「統一感」）。
        GlassScreen.applyBackground(tableView)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .valueChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [
            UIAction(title: "やることを全部消す…", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmDeleteAllTodo()
            },
        ]))
        rebuild()
        refresh()
    }

    /// やること（未着手・取り組み中）の問題を全部消す。確かめてから。ノートは消さない。
    private func confirmDeleteAllTodo() {
        let todo = hub.assignments.sections.todo
        guard !todo.isEmpty else { return }
        let alert = UIAlertController(
            title: "やることの問題 \(todo.count)件を消しますか？",
            message: "問題の一覧から外します。家のサーバーには消した印を付けるだけなので、あとで戻せます。問題のノートは消しません。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "\(todo.count)件を消す", style: .destructive) { [weak self] _ in
            self?.delete(todo)
        })
        present(alert, animated: true)
    }

    private func delete(_ list: [Assignment]) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let count = try await self.hub.assignments.softDelete(list)
                if count < list.count {
                    self.showMessage("\(list.count)件のうち\(count)件を消しました。残りはつながる時にもう一度試してください。")
                }
            } catch {
                self.showMessage("家のサーバーにつながらないので、消せませんでした。")
            }
        }
    }

    private func showMessage(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let a = sections[indexPath.section].items[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "消す") { [weak self] _, _, done in
            self?.delete([a])
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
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
            (title: "やること", items: s.todo), (title: "採点中", items: s.waiting), (title: "採点済み", items: s.graded),
        ]
        // 問題も結果も教科ごとに分ける（見出しは「やること ・ 英語」）。教科の順は、そのまとまりの中で先に出てくる順。
        var grouped: [(title: String, items: [Assignment])] = []
        for status in all where !status.items.isEmpty {
            var order: [String] = []
            var bySubject: [String: [Assignment]] = [:]
            for item in status.items {
                let subject = item.subjectGroup
                if bySubject[subject] == nil { order.append(subject) }
                bySubject[subject, default: []].append(item)
            }
            for subject in order {
                grouped.append((title: "\(status.title) ・ \(subject)", items: bySubject[subject] ?? []))
            }
        }
        sections = grouped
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
        if a.status == "submitted" {
            // 採点中: くるくると「採点中」で、採点していることが分かるようにする。
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let label = UILabel()
            label.text = a.statusLabel
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textColor = .secondaryLabel
            let stack = UIStackView(arrangedSubviews: [spinner, label])
            stack.spacing = 6
            stack.alignment = .center
            stack.frame = CGRect(origin: .zero, size: stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
            cell.accessoryView = stack
        } else if a.status == "graded", let score = a.score, let total = a.total {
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

/// 問題1件: 範囲・状態・文章の問題（と、見てよいときは解答）・採点結果。
/// 手書きで解く（問題のノートを作って開く）・キーボードで答える・解答をノートに加えて見る（Agenda/AssignmentNotes.swift）。
/// 手書きの提出は、問題のノートの上のバーの「提出」から（Agenda/AssignmentEditorBar.swift）。
final class AssignmentDetailViewController: UITableViewController {
    private let hub: AgendaHub
    private var assignment: Assignment

    private enum Row {
        case info(String, String)
        case text(String)
        case openNote
        /// 問題のノートを作って開く（まだ無いとき）。
        case solve
        /// キーボードで答える（Cards/TypedAnswerViewController.swift）。
        case typed
        /// 解答をノートの最後に加えて、そのページを開く。自分で採点する問題は「解答確認済み」にもする。
        case answers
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
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        build()
    }

    /// 開いた・提出した・採点が届いたら、新しい内容で作り直す。
    @objc private func dataChanged() {
        guard let latest = hub.assignments.assignment(id: assignment.assignmentId), latest != assignment else { return }
        assignment = latest
        title = latest.displayTitle
        build()
        tableView.reloadData()
    }

    private func build() {
        sections = []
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

        let hasNote = hub.documents.flatMap { AssignmentNotes.note(of: a, store: $0) } != nil
        let connected = hub.assignments.canSubmit
        var actions: [Row] = []
        if hasNote {
            actions.append(.openNote)
        } else if a.hasProblems, connected, hub.documents != nil {
            actions.append(.solve)
        }
        if a.opensTyped, connected {
            actions.append(.typed)
        }
        if a.hasAnswers, hasNote, a.selfGrade || a.status == "graded", a.selfGrade || connected {
            actions.append(.answers)
        }
        if !actions.isEmpty {
            let footer: String? = a.todo && !a.selfGrade && hasNote
                ? "解き終わったら、ノートの上のバーの「提出」を押すと採点に送られます。" : nil
            sections.append((nil, footer, actions))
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
        if !connected, a.todo, !hasNote {
            sections.append((nil, "問題を取り込んで解く・提出するのは、家のサーバーとつないでからできます。", []))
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
            config.text = assignment.todo ? "問題のノートを開く" : "解いたノートを開く"
            config.image = UIImage(systemName: "book")
            config.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .solve:
            config.text = "手書きで解く"
            config.image = UIImage(systemName: "pencil.and.scribble")
            config.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .typed:
            config.text = assignment.todo ? "キーボードで答える" : "キーボードで答え直す"
            config.image = UIImage(systemName: "keyboard")
            config.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .answers:
            config.text = assignment.selfGrade ? "解答を見る（ノートの最後に加える）" : "解答をノートの最後に加えて見る"
            config.image = UIImage(systemName: "doc.text.magnifyingglass")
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
        switch sections[indexPath.section].rows[indexPath.row] {
        case .importMistakes: importMistakes()
        case .openNote, .solve: solve()
        case .typed: answerTyped()
        case .answers: showAnswers()
        default: break
        }
    }

    /// 問題のノートを開く（無ければ家のサーバーから問題を取ってきて作る）。
    private func solve() {
        guard let store = hub.documents else { return }
        let a = assignment
        let service = hub.assignments
        let progress = AssignmentNotes.showProgress("問題を用意しています…", on: self)
        Task { [weak self] in
            do {
                let noteID = try await AssignmentNotes.open(a, service: service, store: store) { message in
                    progress.message = message
                }
                AssignmentNotes.finish(progress) { [weak self] in
                    guard let self else { return }
                    AppNavigation.openNote(id: noteID, store: store, in: self.navigationController)
                }
            } catch {
                AssignmentNotes.finish(progress) { [weak self] in
                    guard let self else { return }
                    AssignmentNotes.showError(error, on: self)
                }
            }
        }
    }

    /// キーボードで答える（書きかけは端末に残る。提出すると採点待ちになる）。
    private func answerTyped() {
        let a = assignment
        let service = hub.assignments
        var handwrite: (() -> Void)?
        if a.hasProblems, hub.documents != nil {
            handwrite = { [weak self] in self?.solve() }
        }
        let typed = TypedAnswerViewController(
            title: a.displayTitle, assignmentID: a.assignmentId, intro: a.typedIntro, items: a.typedItems,
            translation: !a.translationItems.isEmpty, initialAnswers: a.typedAnswers,
            onHandwrite: handwrite,
            submit: { answers in
                let latest = service.assignment(id: a.assignmentId) ?? a
                try await service.submitTyped(latest, answers: answers)
            }
        )
        navigationController?.pushViewController(typed, animated: true)
    }

    /// 解答をノートの最後に加えて、そのページを開く。
    private func showAnswers() {
        guard let store = hub.documents else { return }
        let a = assignment
        let service = hub.assignments
        let progress = AssignmentNotes.showProgress("解答を用意しています…", on: self)
        Task { [weak self] in
            do {
                let start: Int
                if a.selfGrade {
                    start = try await AssignmentNotes.showAnswersForSelfGrade(a, service: service, store: store)
                } else {
                    start = try await AssignmentNotes.appendAnswers(a, service: service, store: store)
                }
                AssignmentNotes.finish(progress) { [weak self] in
                    guard let self else { return }
                    AppNavigation.openNote(id: a.noteId, store: store, in: self.navigationController, pageIndex: start)
                }
            } catch {
                AssignmentNotes.finish(progress) { [weak self] in
                    guard let self else { return }
                    AssignmentNotes.showError(error, on: self)
                }
            }
        }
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
