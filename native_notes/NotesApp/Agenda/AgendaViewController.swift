import UIKit

/// 学習マネージャーの「今日の予定」。リマインダーのように、まとまりごとに項目を並べて丸で完了にする。
/// 項目から関係するノート・問題・カードを開ける。今のアプリの AgendaScreen の移植。
final class AgendaViewController: UITableViewController {
    private let hub: AgendaHub
    private let showsDoneButton: Bool
    /// 開いたときにその時間帯まで送る（空文字はいま・次の時間帯、nil は送らない）。
    private var focusBlock: String?
    private var date: String
    private var sections: [Section] = []
    private var reloadScheduled = false
    /// 講座ごとのスタサプのノート（id。無ければ空）。組み直すたびに数え直す。
    private var sapuriNoteCache: [String: String] = [:]
    /// カードの項目をめくりに行った項目（戻ってきたら、全部済んでいれば完了にする）。
    private var pendingCards: (date: String, item: AgendaItem)?
    /// 閉じても消さない要望欄の下書き。
    private static var requestDraft = ""
    /// 開いてすぐ「予定を作り直す」の入力を出す（ホームの知らせから。今のアプリの rebuildOnOpen）。
    var asksRegenerateOnAppear = false

    private let dateControl = UISegmentedControl(items: ["今日", "明日"])

    init(hub: AgendaHub, showsDoneButton: Bool = false, date: String? = nil, focusBlock: String? = nil) {
        self.hub = hub
        self.showsDoneButton = showsDoneButton
        self.focusBlock = focusBlock
        self.date = date ?? hub.agenda.today
        super.init(style: .insetGrouped)
        title = "学習マネージャー"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var service: AgendaService { hub.agenda }
    private var isToday: Bool { date == service.today }

    // MARK: 表の形

    private enum Row {
        case summary(MorningSummary)
        case change(BriefChange)
        case generating(String)
        case error(String)
        case empty
        case now(AgendaItem, AgendaBlock)
        case allDone(String)
        case progress(Agenda.Progress)
        case notes(String)
        case diaryChanged
        case item(AgendaItem)
        case diaryLine(String, String)
        case diaryNote(String)
        case dated(date: String, title: String, sub: String)
        case sapuri(SapuriPending)
        case sapuriAllVerified
        /// 授業でわからなかったこと（まだ解決していないもの）と、記録する行。
        case question(ClassQuestion)
        case recordQuestion
    }

    private struct Section {
        var header: String?
        var headerDetail: String?
        var headerSymbol: String?
        var headerTint: UIColor?
        var footer: String?
        var blockID: String?
        var rows: [Row]
    }

    // MARK: 画面

    /// 行をホームの板と同じガラスにする（GlassScreen）。
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        GlassScreen.styleCell(cell)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ホームと同じ背景とガラスの行（Theme/LiquidGlass.swift の GlassScreen。12/21「統一感」）。
        GlassScreen.applyBackground(tableView)
        navigationItem.largeTitleDisplayMode = .always
        tableView.register(AgendaCheckCell.self, forCellReuseIdentifier: AgendaCheckCell.reuseID)
        tableView.register(MorningSummaryCell.self, forCellReuseIdentifier: MorningSummaryCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "plain")
        tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "header")
        tableView.keyboardDismissMode = .onDrag

        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .valueChanged)

        let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48))
        header.autoresizingMask = [.flexibleWidth]
        dateControl.translatesAutoresizingMaskIntoConstraints = false
        dateControl.selectedSegmentIndex = isToday ? 0 : 1
        dateControl.addAction(UIAction { [weak self] _ in self?.dateChanged() }, for: .valueChanged)
        header.addSubview(dateControl)
        NSLayoutConstraint.activate([
            dateControl.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
            dateControl.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
            dateControl.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        tableView.tableHeaderView = header

        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged),
                                               name: .agendaDataChanged, object: nil)
        // 通知のオン・オフ、次の通知、授業でわからなかったことが変わったら出し直す。
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged),
                                               name: NotificationService.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged),
                                               name: ClassQuestionStore.didChange, object: nil)
        updateBarItems()
        rebuild()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        finishPendingCards()
        rebuild()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        scrollToFocusBlockOnce()
        if asksRegenerateOnAppear {
            asksRegenerateOnAppear = false
            askRegenerate()
        } else {
            AgendaNotifyUI.askOnce(from: self)
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    private func updateBarItems() {
        let regenerate = UIBarButtonItem(
            title: "作り直す", image: UIImage(systemName: "arrow.clockwise"),
            primaryAction: UIAction { [weak self] _ in self?.askRegenerate() }
        )
        regenerate.isEnabled = service.generating == nil
        regenerate.accessibilityLabel = service.agenda(for: date) == nil ? "予定を作る" : "予定を作り直す"

        let todo = hub.assignments.todoCount
        let hub = self.hub
        let menu = UIMenu(children: [
            UIAction(title: "問題", subtitle: todo > 0 ? "やること \(todo)件" : nil,
                     image: UIImage(systemName: "pencil.and.list.clipboard")) { [weak self] _ in
                self?.push(AssignmentsViewController(hub: hub))
            },
            UIAction(title: "受講予定表", image: UIImage(systemName: "tablecells")) { [weak self] _ in
                self?.push(SapuriViewController(hub: hub))
            },
            UIAction(title: "目標の日", image: UIImage(systemName: "flag")) { [weak self] _ in
                self?.push(GoalsViewController(hub: hub))
            },
            UIMenu(options: .displayInline, children: [
                UIAction(title: "更新", image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
                    self?.refresh()
                },
            ]),
        ])
        let more = UIBarButtonItem(title: "その他", image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        navigationItem.rightBarButtonItems = [more, regenerate, AgendaNotifyUI.barButtonItem(presenter: self)]
        if showsDoneButton {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
            )
        }
    }

    private func push(_ vc: UIViewController) {
        navigationController?.pushViewController(vc, animated: true)
    }

    @objc private func dataChanged() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.updateBarItems()
            self.rebuild()
        }
    }

    private func dateChanged() {
        date = dateControl.selectedSegmentIndex == 0 ? service.today : service.tomorrow
        rebuild()
        refresh()
    }

    private func refresh() {
        let date = self.date
        Task { [weak self] in
            guard let self else { return }
            await self.hub.agenda.refresh(date)
            await self.hub.assignments.refresh()
            self.refreshControl?.endRefreshing()
        }
    }

    // MARK: 中身を組む

    private func rebuild() {
        sapuriNoteCache = [:]
        sections = makeSections()
        tableView.reloadData()
    }

    private func makeSections() -> [Section] {
        var out: [Section] = []
        let agenda = service.agenda(for: date)
        let checked: (String) -> Bool = { [service, date] in service.isChecked(date, $0) }

        var top: [Row] = []
        if isToday {
            let summary = hub.morningSummary()
            if !summary.headline.isEmpty || !summary.lines.isEmpty { top.append(.summary(summary)) }
            if let change = summary.change { top.append(.change(change)) }
        }
        if let g = service.generating { top.append(.generating(g)) }
        if let e = service.lastError, agenda == nil { top.append(.error(e)) }
        if !top.isEmpty { out.append(Section(header: isToday ? "朝のまとめ" : nil, rows: top)) }

        guard let agenda else {
            out.append(Section(rows: [.empty]))
            out.append(questionSection())
            out += sapuriSections()
            return out
        }

        // いまやること
        let nowTitle = isToday ? "いまやること" : "最初にやること"
        if let next = agenda.nextItem(isChecked: checked) {
            let moved = agenda.movedOnFromMust(next: next.block, isChecked: checked)
            out.append(Section(
                header: nowTitle, headerDetail: next.block.isPriority ? next.block.slot : nil,
                headerSymbol: "scope", headerTint: next.block.isPriority ? AgendaStyle.blockColor(next.block.kind) : nil,
                footer: moved ? "最優先はすべて終わりました。次に進みます。" : nil,
                rows: [.now(next.item, next.block)]
            ))
        } else {
            let text = agenda.items.isEmpty ? "予定の項目がありません"
                : (isToday ? "今日の予定はすべて終わりました" : "明日の予定はすべて終わりました")
            out.append(Section(header: nowTitle, headerSymbol: "scope", rows: [.allDone(text)]))
        }

        // 進み具合
        var progressRows: [Row] = [.progress(agenda.progress(isChecked: checked))]
        if !agenda.notes.isEmpty { progressRows.append(.notes(agenda.notes)) }
        if isToday && service.diaryChanged(since: date) { progressRows.append(.diaryChanged) }
        var footer: [String] = []
        if !agenda.summary.isEmpty { footer.append(agenda.summary) }
        if let made = agenda.generatedAt {
            let c = Calendar.current.dateComponents([.hour, .minute], from: made)
            var line = "\(agenda.source == "app" ? "アプリから" : "毎朝の自動で")作成 \(c.hour ?? 0):\(String(format: "%02d", c.minute ?? 0))"
            if !agenda.request.isEmpty { line += " ・ 要望: \(agenda.request)" }
            footer.append(line)
        }
        if let next = AgendaNotifyUI.nextAlertLine(now: service.now()) { footer.append(next) }
        out.append(Section(header: "進み具合", footer: footer.isEmpty ? nil : footer.joined(separator: "\n"), rows: progressRows))

        // まとまり
        for block in agenda.blocks {
            let allDone = !block.items.isEmpty && block.items.allSatisfy { checked($0.id) }
            let detail: String?
            if block.isPriority {
                let left = block.items.filter { !checked($0.id) }.count
                detail = allDone ? "完了" : "残り \(left)/\(block.items.count)" + (block.minutes > 0 ? "・\(block.minutes)分" : "")
            } else {
                detail = block.timeText.isEmpty ? nil : block.timeText
            }
            out.append(Section(
                header: block.slot, headerDetail: detail,
                headerSymbol: allDone ? "checkmark.circle.fill" : AgendaStyle.blockSymbol(block.kind),
                headerTint: allDone ? .tintColor : AgendaStyle.blockColor(block.kind),
                blockID: block.id, rows: block.items.map { .item($0) }
            ))
        }

        // 日記から
        let diary = agenda.diary
        if !diary.isEmpty || !diary.read.isEmpty || agenda.diaryUpdatedAt > 0 {
            var rows: [Row] = []
            if !diary.mood.isEmpty { rows.append(.diaryLine("気分", diary.mood)) }
            if !diary.health.isEmpty { rows.append(.diaryLine("体調", diary.health)) }
            if !diary.adjust.isEmpty { rows.append(.diaryNote(diary.adjust)) }
            if !diary.wishes.isEmpty { rows.append(.diaryLine("やりたいこと", diary.wishes.map { "・\($0)" }.joined(separator: "\n"))) }
            if !diary.events.isEmpty { rows.append(.diaryLine("今日の予定", diary.events.map { "・\($0)" }.joined(separator: "\n"))) }
            if diary.isEmpty {
                rows.append(.diaryNote(diary.read.isEmpty
                    ? "前日・今日の日記が見つかりませんでした。日記を書いてから「作り直す」と、気分や予定に合わせます。"
                    : "日記から読み取れることはありませんでした。"))
            }
            let sources = [
                diary.read.isEmpty ? nil : "日記 \(diary.read.map(AgendaTime.monthDay).joined(separator: "・"))",
                diary.studyRecords.isEmpty ? nil : "Study Record \(diary.studyRecords.map(AgendaTime.monthDay).joined(separator: "・"))",
            ].compactMap { $0 }.joined(separator: " ／ ")
            out.append(Section(header: "日記から", headerSymbol: "book", footer: sources.isEmpty ? nil : sources, rows: rows))
        }
        out.append(questionSection())

        if !agenda.deadlines.isEmpty {
            out.append(Section(header: "近い提出・テスト", rows: agenda.deadlines.map {
                .dated(date: $0.date, title: $0.title, sub: $0.subject)
            }))
        }
        if !agenda.untilDays.isEmpty {
            let title = (agenda.untilTitle.isEmpty ? "次のテスト" : agenda.untilTitle)
                + (agenda.untilDate.isEmpty ? "" : "(\(AgendaTime.monthDay(agenda.untilDate)))") + "まで"
            out.append(Section(header: title, rows: agenda.untilDays.map { .dated(date: $0.date, title: $0.focus, sub: "") }))
        }
        out += sapuriSections()
        return out
    }

    /// 授業でわからなかったこと: まだ解決していないものと、記録する行（今のアプリの _questionsCard）。
    private func questionSection() -> Section {
        let open = hub.classQuestions.open
        return Section(
            header: "授業でわからなかったこと", headerDetail: open.isEmpty ? nil : "\(open.count)件",
            headerSymbol: "questionmark.circle.fill", headerTint: .systemOrange,
            footer: "記録すると、次の日の予定で振り返りのタスクになります。",
            rows: open.map { Row.question($0) } + [Row.recordQuestion]
        )
    }

    private func sapuriSections() -> [Section] {
        guard let s = hub.sapuri.agendaSection(for: date) else { return [] }
        let all = s.remaining.count + s.verified.count
        var rows: [Row] = s.remaining.map { .sapuri($0) }
        if s.remaining.isEmpty { rows.append(.sapuriAllVerified) }
        rows += s.verified.map { .sapuri($0) }
        return [Section(
            header: "今週の受講(スタサプ)", headerDetail: "確認済み \(s.verified.count)/\(all)",
            footer: "チェックは自己申告です。スタサプでの完了は、受講予定表に反映されたときに「確認済み」になります。前の週に終わらなかった講は、今週に持ち越して先に出します。",
            rows: rows
        )]
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let s = sections[section]
        guard let title = s.header else { return nil }
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: "header")
        var config = UIListContentConfiguration.prominentInsetGroupedHeader()
        config.text = title
        config.secondaryText = s.headerDetail
        config.prefersSideBySideTextAndSecondaryText = true
        if let symbol = s.headerSymbol {
            config.image = UIImage(systemName: symbol)
            config.imageProperties.tintColor = s.headerTint ?? .secondaryLabel
        }
        view?.contentConfiguration = config
        return view
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        sections[section].header == nil ? (section == 0 ? 8 : UITableView.automaticDimension) : UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case .summary(let summary):
            let cell = tableView.dequeueReusableCell(withIdentifier: MorningSummaryCell.reuseID, for: indexPath)
            (cell as? MorningSummaryCell)?.configure(summary)
            cell.selectionStyle = .none
            return cell
        case .now(let item, let block):
            return checkCell(item, at: indexPath, prominent: true, tint: block.isPriority ? AgendaStyle.blockColor(block.kind) : .tintColor)
        case .item(let item):
            return checkCell(item, at: indexPath, prominent: false, tint: .tintColor)
        case .sapuri(let p):
            let cell = tableView.dequeueReusableCell(withIdentifier: AgendaCheckCell.reuseID, for: indexPath)
            let badge = p.verified ? "スタサプで確認済み"
                : (p.selfReported ? "自己申告済み" : (p.isCarried ? SapuriService.carriedLabel(p.carriedFrom) : nil))
            let detail = [(!p.course.selfOnly && !p.name.isEmpty) ? p.name : nil, badge].compactMap { $0 }.joined(separator: "\n")
            (cell as? AgendaCheckCell)?.configure(
                .init(title: "\(p.course.displayLabel) \(p.course.lectureTitle(p.n))",
                      detail: detail.isEmpty ? nil : detail,
                      checked: p.verified || p.selfReported, locked: p.verified,
                      tint: p.verified ? AgendaStyle.sapuriColor(.done) : .tintColor,
                      extras: lectureExtras(course: p.course, subject: "", lecture: p.n)),
                onToggle: p.verified ? nil : { [weak self] in
                    self?.hub.sapuri.setSelfReported(p.course.key, p.n, !p.selfReported)
                }
            )
            cell.selectionStyle = .none
            return cell
        default:
            let cell = tableView.dequeueReusableCell(withIdentifier: "plain", for: indexPath)
            configurePlain(cell, row)
            return cell
        }
    }

    private func checkCell(_ item: AgendaItem, at indexPath: IndexPath, prominent: Bool, tint: UIColor) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AgendaCheckCell.reuseID, for: indexPath)
        let checked = service.isChecked(date, item.id)
        let target = self.target(for: item)
        var detail = Self.metaLine(item, cards: hub.cards)
        if !item.reason.isEmpty { detail += (detail.isEmpty ? "" : "\n") + item.reason }
        if !item.problemError.isEmpty { detail += (detail.isEmpty ? "" : "\n") + "問題ノートを作れませんでした: \(item.problemError)" }
        (cell as? AgendaCheckCell)?.configure(
            .init(title: item.task, detail: detail.isEmpty ? nil : detail, checked: checked, tint: tint,
                  prominent: prominent, actionTitle: target?.short, actionSymbol: target?.symbol,
                  actionTint: target?.tint ?? .tintColor, extras: extras(for: item, primary: target)),
            onToggle: { [weak self] in self?.toggle(item) },
            onAction: target?.open
        )
        cell.accessoryType = .none
        return cell
    }

    /// 「数学 ・ 20分 ・ すき間時間 ・ 締切 12/5 ・ ターゲット No.1–50」。
    static func metaLine(_ item: AgendaItem, cards: CardLibrary?) -> String {
        var parts: [String] = []
        if !item.subject.isEmpty { parts.append(item.subject) }
        if item.minutes > 0 { parts.append("\(item.minutes)分") }
        if !item.when.isEmpty { parts.append(item.when) }
        if !item.due.isEmpty { parts.append("締切 \(AgendaTime.monthDay(item.due))") }
        if let range = item.cards { parts.append(range.describe(cards?.store.decks[range.deck])) }
        return parts.joined(separator: " ・ ")
    }

    private func configurePlain(_ cell: UITableViewCell, _ row: Row) {
        var config = UIListContentConfiguration.subtitleCell()
        config.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none
        switch row {
        case .change(let change):
            config.image = UIImage(systemName: "exclamationmark.circle.fill")
            config.imageProperties.tintColor = .systemOrange
            config.text = "学校からの連絡で予定に影響がありそうです"
            config.secondaryText = change.reason
            config.textProperties.font = .preferredFont(forTextStyle: .headline)
            cell.accessoryView = smallButton("作り直す") { [weak self] in self?.askRegenerate() }
        case .generating(let stage):
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
            config.text = stage
            config.secondaryText = "家のサーバーで予定を作っています"
        case .error(let message):
            config.image = UIImage(systemName: "wifi.exclamationmark")
            config.imageProperties.tintColor = .secondaryLabel
            config.text = "サーバーから読めませんでした"
            config.secondaryText = message
        case .empty:
            config.image = UIImage(systemName: "calendar")
            config.text = service.loading ? "読み込んでいます…" : "まだ予定がありません"
            config.secondaryText = "毎朝6:50ごろに自動で作られます。「予定を作る」で今すぐ作れます。"
            cell.accessoryView = smallButton("予定を作る") { [weak self] in self?.askRegenerate() }
        case .allDone(let text):
            config.image = UIImage(systemName: "checkmark.seal.fill")
            config.imageProperties.tintColor = .systemGreen
            config.text = text
            config.textProperties.font = .preferredFont(forTextStyle: .headline)
        case .progress(let p):
            let ring = ProgressRingView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
            ring.progress = p.fraction
            ring.text = p.allDone ? "✓" : "\(p.percent)%"
            cell.accessoryView = ring
            config.text = "\(p.done) / \(p.total) 完了"
            config.textProperties.font = UIFontMetrics(forTextStyle: .title2)
                .scaledFont(for: .monospacedDigitSystemFont(ofSize: 22, weight: .semibold))
            config.secondaryText = "\(p.doneMinutes) / \(p.totalMinutes) 分"
        case .notes(let text):
            config.image = UIImage(systemName: "exclamationmark.circle")
            config.imageProperties.tintColor = .systemOrange
            config.text = text
            config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        case .diaryChanged:
            config.image = UIImage(systemName: "book")
            config.text = "予定を作った後に日記が書き足されました"
            config.secondaryText = "今の気分や予定に合わせて作り直せます。"
            cell.accessoryView = smallButton("作り直す") { [weak self] in self?.askRegenerate() }
        case .diaryLine(let label, let value):
            config = UIListContentConfiguration.valueCell()
            config.text = label
            config.secondaryText = value
            config.prefersSideBySideTextAndSecondaryText = !value.contains("\n")
            config.secondaryTextProperties.numberOfLines = 0
        case .diaryNote(let text):
            config.text = text
            config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        case .dated(let d, let title, let sub):
            let isToday = d == service.today
            config.image = UIImage(systemName: "calendar")
            config.imageProperties.tintColor = isToday ? .tintColor : .secondaryLabel
            config.text = title
            var subParts: [String] = []
            if let day = AgendaTime.day(d) {
                subParts.append(isToday ? "今日" : AgendaTime.longDate(day).replacingOccurrences(of: #"^\d+年"#, with: "", options: .regularExpression))
            } else if !d.isEmpty {
                subParts.append(d)
            }
            if !sub.isEmpty { subParts.append(sub) }
            config.secondaryText = subParts.joined(separator: " ・ ")
            config.secondaryTextProperties.color = isToday ? .tintColor : .secondaryLabel
        case .sapuriAllVerified:
            config.text = "今週の講義は、すべてスタサプで確認できました。"
        case .question(let q):
            config.image = UIImage(systemName: "questionmark.circle")
            config.imageProperties.tintColor = .systemOrange
            config.text = q.text
            var sub: [String] = []
            if !q.subject.isEmpty { sub.append(q.subject) }
            if q.date.count >= 10 { sub.append(AgendaTime.monthDay(q.date)) }
            if !q.noteID.isEmpty { sub.append("ノート" + (q.page.map { " \($0 + 1)ページ" } ?? "") + "を開く") }
            config.secondaryText = sub.isEmpty ? nil : sub.joined(separator: " ・ ")
            cell.accessoryView = smallButton("わかった") { [weak self] in self?.hub.classQuestions.setResolved(q.id, true) }
            if !q.noteID.isEmpty { cell.selectionStyle = .default }
        case .recordQuestion:
            config = UIListContentConfiguration.cell()
            config.image = UIImage(systemName: "plus.circle.fill")
            config.text = "記録する"
            config.textProperties.color = .tintColor
            cell.selectionStyle = .default
        default:
            break
        }
        cell.contentConfiguration = config
    }

    private func smallButton(_ title: String, action: @escaping @MainActor () -> Void) -> UIButton {
        var config = LiquidGlass.tinted()
        config.title = title
        config.buttonSize = .small
        config.cornerStyle = .capsule
        let button = LiquidGlass.button(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        button.sizeToFit()
        return button
    }

    private func item(at indexPath: IndexPath) -> AgendaItem? {
        switch sections[indexPath.section].rows[indexPath.row] {
        case .now(let item, _), .item(let item): return item
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        if item(at: indexPath) != nil { return true }
        switch sections[indexPath.section].rows[indexPath.row] {
        case .change, .recordQuestion: return true
        case .question(let q): return !q.noteID.isEmpty
        default: return false
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let item = item(at: indexPath) {
            showDetail(item)
        } else if case .change(let change) = sections[indexPath.section].rows[indexPath.row] {
            let alert = UIAlertController(title: "学校からの連絡", message: change.reason, preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "予定を作り直す", style: .default) { [weak self] _ in self?.askRegenerate() })
            alert.addAction(UIAlertAction(title: "閉じる", style: .destructive) { [weak self] _ in self?.hub.briefs.dismiss() })
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            // iPad: 押した行から出す（行が画面の外でも、表の中の位置から）。
            if let popover = alert.popoverPresentationController {
                popover.sourceView = tableView
                popover.sourceRect = tableView.rectForRow(at: indexPath)
            }
            present(alert, animated: true)
        } else if case .recordQuestion = sections[indexPath.section].rows[indexPath.row] {
            recordQuestion()
        } else if case .question(let q) = sections[indexPath.section].rows[indexPath.row] {
            openQuestion(q)
        }
    }

    // リマインダーと同じ: 右スワイプで完了、左スワイプで削除。
    override func tableView(_ tableView: UITableView,
                            leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let item = item(at: indexPath) else { return nil }
        let checked = service.isChecked(date, item.id)
        let action = UIContextualAction(style: .normal, title: checked ? "未完了" : "完了") { [weak self] _, _, done in
            self?.toggle(item)
            done(true)
        }
        action.image = UIImage(systemName: checked ? "arrow.uturn.backward" : "checkmark")
        action.backgroundColor = .systemGreen
        return UISwipeActionsConfiguration(actions: [action])
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        if let item = item(at: indexPath) {
            let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
                self?.removeWithUndo(item)
                done(true)
            }
            delete.image = UIImage(systemName: "trash")
            return UISwipeActionsConfiguration(actions: [delete])
        }
        if case .change = sections[indexPath.section].rows[indexPath.row] {
            let close = UIContextualAction(style: .normal, title: "閉じる") { [weak self] _, _, done in
                self?.hub.briefs.dismiss()
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [close])
        }
        if case .question(let q) = sections[indexPath.section].rows[indexPath.row] {
            let resolve = UIContextualAction(style: .normal, title: "わかった") { [weak self] _, _, done in
                self?.hub.classQuestions.setResolved(q.id, true)
                done(true)
            }
            resolve.image = UIImage(systemName: "checkmark")
            resolve.backgroundColor = .systemGreen
            return UISwipeActionsConfiguration(actions: [resolve])
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard let item = item(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            let checked = self.service.isChecked(self.date, item.id)
            var children: [UIMenuElement] = [
                UIAction(title: "詳細", image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.showDetail(item) },
                UIAction(title: checked ? "未完了に戻す" : "完了にする",
                         image: UIImage(systemName: checked ? "circle" : "checkmark.circle")) { [weak self] _ in self?.toggle(item) },
            ]
            if let target = self.target(for: item) {
                children.append(UIAction(title: target.label, image: UIImage(systemName: target.symbol)) { _ in target.open() })
            }
            children.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.removeWithUndo(item)
                },
            ]))
            return UIMenu(children: children)
        })
    }

    // MARK: 操作

    private func toggle(_ item: AgendaItem) {
        hub.toggleItem(date, item)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func removeWithUndo(_ item: AgendaItem) {
        let date = self.date
        let service = self.service
        service.hide(date, item.id)
        UndoToast.show(in: self, message: "「\(item.task)」を削除しました") { service.unhide(date, item.id) }
    }

    private func showDetail(_ item: AgendaItem) {
        let detail = AgendaItemDetailViewController(item: item, meta: Self.metaLine(item, cards: hub.cards),
                                                    isChecked: { [weak self] in
                                                        guard let self else { return false }
                                                        return self.service.isChecked(self.date, item.id)
                                                    },
                                                    toggle: { [weak self] in self?.toggle(item) },
                                                    target: target(for: item).map { ($0.label, $0.open) },
                                                    delete: { [weak self] in self?.removeWithUndo(item) })
        let nav = UINavigationController(rootViewController: detail)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    // MARK: 開く先

    private struct Target {
        var label: String
        var short: String
        var symbol: String
        var tint: UIColor
        var open: @MainActor @Sendable () -> Void
    }

    /// 項目の「開く」先（授業の振り返り・カード・問題・ノート）。
    private func target(for item: AgendaItem) -> Target? {
        // 授業でわからなかったことの振り返り: 記録したノートのそのページを開く。
        if !item.classQuestion.isEmpty, let q = hub.classQuestions.byID(item.classQuestion), !q.noteID.isEmpty,
           hub.documents?.exists(id: q.noteID) == true {
            return Target(label: "振り返る", short: "振り返る", symbol: "arrow.turn.up.left", tint: .systemOrange) { [weak self] in
                self?.openQuestion(q)
            }
        }
        if let range = item.cards, hub.cards != nil {
            return Target(label: "カードで覚える", short: "カード", symbol: "rectangle.stack.fill", tint: .systemIndigo) { [weak self] in
                self?.openCards(item, range)
            }
        }
        let hasNote = !item.noteId.isEmpty && (hub.documents?.exists(id: item.noteId) ?? false)
        if !item.assignmentId.isEmpty {
            return Target(label: "問題を開く", short: "問題", symbol: "pencil", tint: .tintColor) { [weak self] in
                self?.openAssignment(item.assignmentId)
            }
        }
        if hasNote {
            return Target(label: "ノートを開く", short: "ノート", symbol: "book.fill", tint: .tintColor) { [weak self] in
                self?.openNote(item.noteId)
            }
        }
        return nil
    }

    // MARK: ノート・スタサプのボタン（12/22「カードみたいに、ノートとスタサプの講義を開くボタンを全部に」）

    /// 予定の1項目の右に並べる、主のボタン（カード・問題など）以外の開くボタン。
    private func extras(for item: AgendaItem, primary: Target?) -> [AgendaCheckCell.Extra] {
        var out: [AgendaCheckCell.Extra] = []
        let course = sapuriCourse(for: item)
        // スタサプの項目は、その講座の専用テキスト（ノートアプリに入っているもの）を、その講のページで開く。
        if let course, let textID = sapuriTextID(course: course) {
            let lecture = SapuriTextFinder.lectureNumber(in: item.task)
            out.append(.init(title: "テキスト", symbol: "book.fill") { [weak self] in
                self?.openText(textID, lecture: lecture)
            })
            if course.canOpen { out.append(sapuriExtra(course)) }
            return out
        }
        // ノート: 予定に付いたノート。無ければ、スタサプの講座のノート（題名に講座名とスタサプ）。
        var noteID = ""
        if !item.noteId.isEmpty, hub.documents?.exists(id: item.noteId) == true { noteID = item.noteId }
        if noteID.isEmpty, let course { noteID = sapuriNoteID(course: course, subject: item.subject) ?? "" }
        let primaryIsNote = primary?.short == "ノート"
        if !noteID.isEmpty, !(primaryIsNote && noteID == item.noteId) {
            let id = noteID
            out.append(.init(title: "ノート", symbol: "book.fill") { [weak self] in self?.openNote(id) })
        } else if noteID.isEmpty, let course, course.canOpen {
            // スタサプのボタンがある行には、ノートが見つからなくてもノートのボタンを出す（押すと講座のノートを作って開く）。
            out.append(sapuriNewNoteExtra(course))
        }
        if let course, course.canOpen {
            out.append(sapuriExtra(course))
        }
        return out
    }

    /// 講座のノートがまだ無い時のノートのボタン。押すと「<講座名> スタサプ」のノートを作って開く
    /// （次からは題名で見つかるので、同じノートが開く）。
    private func sapuriNewNoteExtra(_ course: SapuriCourse) -> AgendaCheckCell.Extra {
        let title = "\(course.displayLabel) スタサプ"
        let key = course.key
        return .init(title: "ノート", symbol: "book") { [weak self] in
            guard let self, let store = self.hub.documents else { return }
            // 押すまでの間に別の端末から届いていれば、それを開く。
            self.sapuriNoteCache[key] = nil
            if let id = self.sapuriNoteID(course: course, subject: "") {
                self.openNote(id)
                return
            }
            do {
                let doc = try store.create(title: title)
                self.sapuriNoteCache[key] = doc.id
                self.openNote(doc.id)
            } catch {
                self.message("ノートを作れませんでした")
            }
        }
    }

    /// 今週の受講の行の右に並べるボタン（講座のノートとスタサプ）。
    private func lectureExtras(course: SapuriCourse, subject: String, lecture: Int? = nil) -> [AgendaCheckCell.Extra] {
        var out: [AgendaCheckCell.Extra] = []
        if let textID = sapuriTextID(course: course) {
            out.append(.init(title: "テキスト", symbol: "book.fill") { [weak self] in self?.openText(textID, lecture: lecture) })
        } else if let id = sapuriNoteID(course: course, subject: subject) {
            out.append(.init(title: "ノート", symbol: "book.fill") { [weak self] in self?.openNote(id) })
        } else if course.canOpen {
            out.append(sapuriNewNoteExtra(course))
        }
        if course.canOpen { out.append(sapuriExtra(course)) }
        return out
    }

    private func sapuriExtra(_ course: SapuriCourse) -> AgendaCheckCell.Extra {
        let key = course.key
        return .init(title: "スタサプ", symbol: "play.rectangle.fill", tint: .systemOrange) { [weak self] in
            guard let self, let url = self.hub.sapuri.courseURL(key) else { return }
            UIApplication.shared.open(url) { [weak self] ok in
                if !ok { self?.message("スタサプを開けませんでした") }
            }
        }
    }

    /// 予定の項目がどのスタサプの講座か（「漢文スタサプ第1講」など。講座名がいちばん長く合うもの）。
    private func sapuriCourse(for item: AgendaItem) -> SapuriCourse? {
        guard let courses = hub.sapuri.schedule?.courses else { return nil }
        let text = item.task + " " + item.subject
        let looksSapuri = text.contains("スタサプ") || text.range(of: "第[0-9０-９]+講", options: .regularExpression) != nil
        guard looksSapuri else { return nil }
        var best: (course: SapuriCourse, length: Int)?
        for c in courses where !c.selfOnly {
            for name in [c.displayLabel, c.title, c.label] where !name.isEmpty && text.contains(name) {
                if name.count > (best?.length ?? 0) { best = (c, name.count) }
            }
        }
        if best == nil, !item.subject.isEmpty {
            if let c = courses.first(where: { !$0.selfOnly && ($0.displayLabel == item.subject || $0.title.contains(item.subject)) }) {
                return c
            }
        }
        return best?.course
    }

    /// 講座の専用テキスト（題名に「テキスト」があり、講座の名前に合うノート）。無ければ nil。
    private func sapuriTextID(course: SapuriCourse) -> String? {
        let cacheKey = "text:" + course.key
        if let cached = sapuriNoteCache[cacheKey] { return cached.isEmpty ? nil : cached }
        guard let store = hub.documents else { return nil }
        let candidates = store.listNotes().map { SapuriTextFinder.Candidate(id: $0.id, title: $0.title, updatedAt: $0.updatedAt) }
        let hit = SapuriTextFinder.bestText(names: [course.title, course.label, course.displayLabel], candidates: candidates)
        sapuriNoteCache[cacheKey] = hit?.id ?? ""
        return hit?.id
    }

    /// テキストを開く。講の番号が分かり、テキストが PDF から作ったノートなら、その講のページへ。
    private func openText(_ id: String, lecture: Int?) {
        guard let store = hub.documents, store.exists(id: id) else {
            message("テキストがこの端末にありません")
            return
        }
        guard let lecture, let document = try? store.load(id: id) else {
            AppNavigation.openNote(id: id, store: store, in: navigationController)
            return
        }
        let pdfURL = store.pdfURL(noteID: id)
        let pageMap = PDFPageMapFile.read(store.pageMapURL(noteID: id))
        let pageIDs = document.pages.map(\.id)
        Task { [weak self] in
            // 前に見つけた講のページは覚えておく（押すたびに PDF の文字を頭から読んでいて、開くまで待たされていた。12/26）。
            let pdfIndex = await Task.detached(priority: .userInitiated) {
                SapuriTextFinder.rememberedPDFPageIndex(of: lecture, noteID: id, pdfURL: pdfURL)
            }.value
            guard let self else { return }
            let index = pdfIndex.flatMap { SapuriTextFinder.notePageIndex(pdfIndex: $0, pageMap: pageMap, pageIDs: pageIDs) }
            AppNavigation.openNote(id: id, store: store, in: self.navigationController, pageIndex: index)
        }
    }

    /// 講座のノート（題名に「スタサプ」と講座名か教科名があるノート。いちばん新しいもの）。
    private func sapuriNoteID(course: SapuriCourse, subject: String) -> String? {
        if let cached = sapuriNoteCache[course.key] { return cached.isEmpty ? nil : cached }
        guard let store = hub.documents else { return nil }
        let names = [course.displayLabel, course.title, course.label, subject].filter { !$0.isEmpty }
        let hit = store.listNotes().first { doc in
            doc.title.contains("スタサプ") && names.contains { doc.title.contains($0) }
        }
        sapuriNoteCache[course.key] = hit?.id ?? ""
        return hit?.id
    }

    /// 授業でわからなかったことを記録したノートの、そのページを開く。
    private func openQuestion(_ q: ClassQuestion) {
        guard !q.noteID.isEmpty else { return }
        guard let store = hub.documents, store.exists(id: q.noteID) else {
            message("ノートがこの端末にありません")
            return
        }
        AppNavigation.openNote(id: q.noteID, store: store, in: navigationController, pageIndex: q.page)
    }

    /// 授業でわからなかったことを記録する（ノートを付けずに）。
    private func recordQuestion() {
        present(ClassQuestionSheetViewController.make(store: hub.classQuestions), animated: true)
    }

    private func openNote(_ id: String) {
        guard let store = hub.documents, store.exists(id: id), let doc = try? store.load(id: id) else {
            message("ノートがこの端末にありません")
            return
        }
        push(NoteEditorViewController(store: store, document: doc))
    }

    private func openAssignment(_ id: String) {
        guard let a = hub.assignments.assignment(id: id) else {
            Task { [weak self] in
                guard let self else { return }
                await self.hub.assignments.refresh()
                if let a = self.hub.assignments.assignment(id: id) {
                    self.openAssignment(a)
                } else {
                    self.message("問題がまだサーバーにありません")
                }
            }
            return
        }
        openAssignment(a)
    }

    private func openAssignment(_ a: Assignment) {
        if !a.noteId.isEmpty, hub.documents?.exists(id: a.noteId) == true {
            openNote(a.noteId)
        } else {
            push(AssignmentDetailViewController(hub: hub, assignment: a))
        }
    }

    /// カードの項目: 指定の範囲のカードをめくる。一度正解して次の復習日が先のカードは出さない。
    private func openCards(_ item: AgendaItem, _ range: CardRange) {
        guard let library = hub.cards else { return }
        let store = library.store
        guard let info = store.decks[range.deck] else {
            message("カードがまだありません（単語帳に「\(range.deck)」の束を入れてください）")
            return
        }
        let all = store.select(range)
        if all.isEmpty {
            let noPages = range.by == .page && !info.parts.isEmpty && info.parts.allSatisfy { $0.by == "no" }
            message(noPages
                ? "「\(info.title)」のカードには本のページが入っていないので、ページの範囲では出せません。束の画面から番号で選んでください"
                : "出すカードがありません(\(range.describe(info)))")
            return
        }
        let left = store.unfinished(range.deck, all)
        let date = self.date
        let start: @MainActor @Sendable ([Flashcard]) -> Void = { [weak self] cards in
            guard let self else { return }
            self.pendingCards = (date, item)
            let session = StudySession(deck: range.deck, cards: cards)
            self.push(StudyViewController(library: library, title: range.describe(info), session: session))
        }
        if left.isEmpty {
            // 範囲は済んでいる。めくり直すか、終わったことにするか。
            let alert = UIAlertController(title: "この範囲は覚え終わっています",
                                          message: "次の復習日まで待つカードだけです。もう一度めくりますか？",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "めくり直す", style: .default) { _ in start(all) })
            alert.addAction(UIAlertAction(title: "完了にする", style: .cancel) { [weak self] _ in
                self?.service.setChecked(date, item.id, true)
            })
            present(alert, animated: true)
        } else {
            start(left)
        }
    }

    /// カードから戻ったとき、範囲が全部済んでいれば項目を完了にする。
    private func finishPendingCards() {
        guard let pending = pendingCards, let range = pending.item.cards, let store = hub.cards?.store else { return }
        pendingCards = nil
        let all = store.select(range)
        if !all.isEmpty, store.unfinished(range.deck, all).isEmpty {
            service.setChecked(pending.date, pending.item.id, true)
        }
    }

    private func message(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: 作り直す

    private func askRegenerate() {
        guard service.generating == nil else { return }
        let date = self.date
        let form = AgendaRequestViewController(
            title: isToday ? "今日の予定を作り直す" : "明日の予定を作る",
            draft: Self.requestDraft
        ) { [weak self] text in
            Self.requestDraft = ""
            self?.regenerate(date, request: text)
        } onCancel: { text in
            Self.requestDraft = text
        }
        let nav = UINavigationController(rootViewController: form)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func regenerate(_ date: String, request: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.hub.agenda.regenerate(date, request: request.trimmingCharacters(in: .whitespacesAndNewlines))
                await self.hub.assignments.refresh()
                UndoToast.show(in: self, message: "予定を作りました") {}
            } catch {
                self.message(error.localizedDescription)
            }
        }
    }

    // MARK: 時間帯まで送る

    private func scrollToFocusBlockOnce() {
        guard let wanted = focusBlock, let agenda = service.agenda(for: date) else { return }
        focusBlock = nil
        var id = wanted
        if id.isEmpty || !agenda.blocks.contains(where: { $0.id == id }) {
            let c = Calendar.current.dateComponents([.hour, .minute], from: hub.agenda.now())
            let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            id = agenda.focusBlockID(nowMinutes: minutes) { [service, date] in service.isChecked(date, $0) } ?? id
        }
        guard let section = sections.firstIndex(where: { $0.blockID == id }), !sections[section].rows.isEmpty else { return }
        tableView.scrollToRow(at: IndexPath(row: 0, section: section), at: .top, animated: true)
    }
}

/// 項目の詳細（リマインダーの詳細と同じ位置づけ）。
final class AgendaItemDetailViewController: UITableViewController {
    private let item: AgendaItem
    private let meta: String
    private let isChecked: @MainActor () -> Bool
    private let toggle: @MainActor () -> Void
    private let target: (String, @MainActor @Sendable () -> Void)?
    private let delete: @MainActor @Sendable () -> Void
    private var info: [(String, String)] = []

    init(item: AgendaItem, meta: String, isChecked: @escaping @MainActor () -> Bool, toggle: @escaping @MainActor () -> Void,
         target: (String, @MainActor @Sendable () -> Void)?, delete: @escaping @MainActor @Sendable () -> Void) {
        self.item = item
        self.meta = meta
        self.isChecked = isChecked
        self.toggle = toggle
        self.target = target
        self.delete = delete
        super.init(style: .insetGrouped)
        title = "詳細"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        if !item.subject.isEmpty { info.append(("教科", item.subject)) }
        if item.minutes > 0 { info.append(("時間", "\(item.minutes)分")) }
        if !item.when.isEmpty { info.append(("向いている時間", item.when)) }
        if !item.due.isEmpty { info.append(("締切", AgendaTime.monthDay(item.due))) }
        if !item.material.isEmpty { info.append(("教材", item.material)) }
        if !item.range.isEmpty { info.append(("範囲", item.range)) }
        if !item.reason.isEmpty { info.append(("理由", item.reason)) }
        if !item.problemError.isEmpty { info.append(("問題ノート", "作れませんでした: \(item.problemError)")) }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: 1 + info.count
        case 1: target == nil ? 1 : 2
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var config = UIListContentConfiguration.cell()
        cell.selectionStyle = .default
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            config = .subtitleCell()
            config.text = item.task
            config.textProperties.font = .preferredFont(forTextStyle: .title2)
            config.secondaryText = meta.isEmpty ? nil : meta
            config.secondaryTextProperties.color = .secondaryLabel
            cell.selectionStyle = .none
        case (0, let r):
            config = .valueCell()
            config.text = info[r - 1].0
            config.secondaryText = info[r - 1].1
            config.secondaryTextProperties.numberOfLines = 0
            config.prefersSideBySideTextAndSecondaryText = info[r - 1].1.count < 24
            cell.selectionStyle = .none
        case (1, 0):
            let checked = isChecked()
            config.text = checked ? "未完了に戻す" : "完了にする"
            config.image = UIImage(systemName: checked ? "circle" : "checkmark.circle.fill")
            config.textProperties.color = .tintColor
        case (1, _):
            config.text = target?.0
            config.image = UIImage(systemName: "arrow.up.forward.app")
            config.textProperties.color = .tintColor
        default:
            config.text = "削除"
            config.image = UIImage(systemName: "trash")
            config.imageProperties.tintColor = .systemRed
            config.textProperties.color = .systemRed
        }
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch (indexPath.section, indexPath.row) {
        case (1, 0):
            toggle()
            tableView.reloadRows(at: [indexPath], with: .automatic)
        case (1, _):
            let open = target?.1
            dismiss(animated: true) { open?() }
        case (2, _):
            let delete = self.delete
            dismiss(animated: true) { delete() }
        default:
            break
        }
    }
}

/// 予定を作り直すときの要望欄（閉じても下書きを残す）。
final class AgendaRequestViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let textView = UITextView()
    private let onSubmit: @MainActor (String) -> Void
    private let onCancel: @MainActor (String) -> Void
    private var submitted = false

    init(title: String, draft: String, onSubmit: @escaping @MainActor (String) -> Void, onCancel: @escaping @MainActor (String) -> Void) {
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
        self.title = title
        textView.text = draft
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.close(submit: false) }
        )
        let make = UIBarButtonItem(title: "作る", primaryAction: UIAction { [weak self] _ in self?.close(submit: true) })
        make.style = .done
        navigationItem.rightBarButtonItem = make

        let explain = UILabel()
        explain.text = "Obsidian の日記（前日の気分・体調・やりたいこと・予定）と Study Record を読み、成績・課題の提出日・小テスト・時間割と合わせて、家のサーバーの Claude が予定を作ります（数分かかります）。"
        explain.numberOfLines = 0
        explain.font = .preferredFont(forTextStyle: .footnote)
        explain.textColor = .secondaryLabel
        explain.adjustsFontForContentSizeCategory = true

        let label = UILabel()
        label.text = "要望（任意）"
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel

        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .secondarySystemGroupedBackground
        textView.layer.cornerRadius = 10
        textView.layer.cornerCurve = .continuous
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.accessibilityLabel = "要望"
        textView.accessibilityHint = "例: 今日は部活で帰りが19時になる／数学の課題を優先したい"

        let hint = UILabel()
        hint.text = "例: 今日は部活で帰りが19時になる／数学の課題を優先したい"
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .caption1)
        hint.textColor = .tertiaryLabel

        let stack = UIStackView(arrangedSubviews: [explain, label, textView, hint])
        stack.axis = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(16, after: explain)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: g.topAnchor, constant: 16),
            textView.heightAnchor.constraint(equalToConstant: 110),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
        textView.becomeFirstResponder()
    }

    private func close(submit: Bool) {
        submitted = true
        let text = textView.text ?? ""
        if submit { onSubmit(text) } else { onCancel(text) }
        dismiss(animated: true)
    }

    /// スワイプで閉じたときも下書きを残す。
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if !submitted { onCancel(textView.text ?? "") }
    }
}
