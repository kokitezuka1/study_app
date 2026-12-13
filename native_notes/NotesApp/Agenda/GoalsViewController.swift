import UIKit

/// 目標の日（試験日など）の一覧。星を付けた目標をウィジェットとダッシュボードに出す。今のアプリの GoalsScreen の移植。
final class GoalsViewController: UITableViewController {
    private let hub: AgendaHub

    private enum Section {
        case upcoming([StudyGoal])
        case coach(StudyGoal)
        case past([StudyGoal])
    }

    private var sections: [Section] = []

    init(hub: AgendaHub) {
        self.hub = hub
        super.init(style: .insetGrouped)
        title = "目標の日"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var goals: StudyGoals { hub.goals }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .add, primaryAction: UIAction { [weak self] _ in self?.edit(nil) }
        )
        navigationItem.rightBarButtonItem?.accessibilityLabel = "目標を追加"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        rebuild()
    }

    @objc private func dataChanged() { rebuild() }

    private func rebuild() {
        var out: [Section] = []
        let today = goals.today
        let upcoming = goals.upcoming
        if !upcoming.isEmpty { out.append(.upcoming(upcoming)) }
        for g in upcoming where g.daysLeft(from: today) <= 180 { out.append(.coach(g)) }
        let past = goals.past
        if !past.isEmpty { out.append(.past(past)) }
        sections = out
        if out.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "flag")
            config.text = "目標の日がありません"
            config.secondaryText = "試験日などを入れると、ウィジェットに「あと何日」が出ます。"
            var button = UIButton.Configuration.filled()
            button.title = "目標を追加"
            button.image = UIImage(systemName: "plus")
            button.imagePadding = 6
            button.cornerStyle = .capsule
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.edit(nil) }
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
        tableView.reloadData()
    }

    // MARK: 家庭教師のメモの行

    private func coachLines(_ goal: StudyGoal) -> [(String, String, String)] {
        let coach = goals.coach(for: goal.id) ?? GoalCoach(json: nil)
        var lines: [(String, String, String)] = []
        if !coach.summary.isEmpty { lines.append(("text.alignleft", "", coach.summary)) }
        if !coach.level.isEmpty {
            lines.append(("chart.bar.fill", "実力", coach.level))
        } else {
            lines.append(("hourglass", "実力", "実力診断の結果を待っています。診断を解いて提出すると、弱点と1日の勉強時間のめやすを出します。"))
        }
        if !coach.sections.isEmpty { lines.append(("list.number", "分野", coach.sections)) }
        if !coach.weak.isEmpty { lines.append(("exclamationmark.triangle", "弱点", coach.weak.joined(separator: "\n"))) }
        if let minutes = coach.dailyMinutes {
            lines.append(("timer", "1日のめやす", "\(minutes)分" + (coach.dailyMenu.isEmpty ? "" : "\n" + coach.dailyMenu.joined(separator: "\n"))))
        }
        if !coach.weekFocus.isEmpty { lines.append(("scope", "今週", coach.weekFocus)) }
        return lines
    }

    private func practice(for goal: StudyGoal) -> [Assignment] {
        hub.assignments.items.filter { $0.todo && $0.goalId == goal.id }
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .upcoming(let list), .past(let list): list.count
        case .coach(let g): coachLines(g).count + practice(for: g).count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .upcoming:
            return "これから"
        case .past:
            return "終わった目標"
        case .coach(let g):
            let exam = goals.coach(for: g.id)?.exam ?? ""
            return "家庭教師のメモ ・ \(exam.isEmpty ? g.title : exam)（あと\(g.daysLeft(from: goals.today))日）"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .upcoming: "星を付けた目標をウィジェットとダッシュボードに出します（付けなければ、いちばん近い目標）。"
        case .coach: "毎朝の予定づくりが、このメモに合わせて目標の勉強を今日のタスクに入れます。"
        case .past: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .default
        switch sections[indexPath.section] {
        case .upcoming(let list), .past(let list):
            configureGoal(cell, list[indexPath.row])
        case .coach(let g):
            let lines = coachLines(g)
            if indexPath.row < lines.count {
                let (symbol, label, text) = lines[indexPath.row]
                var config = UIListContentConfiguration.subtitleCell()
                config.image = UIImage(systemName: symbol)
                config.imageProperties.tintColor = .secondaryLabel
                if label.isEmpty {
                    config.text = text
                } else {
                    config.text = label
                    config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
                    config.textProperties.color = .secondaryLabel
                    config.secondaryText = text
                    config.secondaryTextProperties.font = .preferredFont(forTextStyle: .body)
                    config.secondaryTextProperties.color = .label
                }
                cell.contentConfiguration = config
                cell.selectionStyle = .none
            } else {
                let a = practice(for: g)[indexPath.row - lines.count]
                var config = UIListContentConfiguration.cell()
                config.image = UIImage(systemName: a.kind == "diagnostic" ? "gauge.with.needle" : "pencil")
                config.text = a.kind == "diagnostic" ? "実力診断を受ける（\(a.displayTitle)）" : "練習問題を解く（\(a.displayTitle)）"
                config.textProperties.color = .tintColor
                cell.contentConfiguration = config
                cell.accessoryType = .disclosureIndicator
            }
        }
        return cell
    }

    private func configureGoal(_ cell: UITableViewCell, _ g: StudyGoal) {
        let days = g.daysLeft(from: goals.today)
        let past = days < 0
        var config = UIListContentConfiguration.valueCell()
        config.text = g.title
        config.secondaryText = AgendaTime.day(g.date).map { AgendaTime.longDate($0) } ?? g.date
        config.prefersSideBySideTextAndSecondaryText = false
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config

        let count = UILabel()
        let big = UIFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        let small = UIFont.preferredFont(forTextStyle: .caption1)
        let text = NSMutableAttributedString()
        if days == 0 {
            text.append(NSAttributedString(string: "今日", attributes: [.font: UIFont.preferredFont(forTextStyle: .headline),
                                                                      .foregroundColor: UIColor.tintColor]))
        } else {
            if !past { text.append(NSAttributedString(string: "あと ", attributes: [.font: small, .foregroundColor: UIColor.secondaryLabel])) }
            text.append(NSAttributedString(string: "\(abs(days))", attributes: [
                .font: big, .foregroundColor: past ? UIColor.tertiaryLabel : UIColor.label,
            ]))
            text.append(NSAttributedString(string: past ? " 日前" : " 日", attributes: [.font: small, .foregroundColor: UIColor.secondaryLabel]))
        }
        count.attributedText = text
        count.sizeToFit()

        if past {
            cell.accessoryView = count
            return
        }
        let shown = g.id == goals.main?.id
        var star = UIButton.Configuration.plain()
        star.image = UIImage(systemName: g.pinned ? "star.fill" : "star")
        star.baseForegroundColor = g.pinned || shown ? .tintColor : .tertiaryLabel
        let pin = UIButton(configuration: star)
        pin.accessibilityLabel = g.pinned ? "ウィジェットに出すのをやめる" : "ウィジェットに出す"
        let id = g.id
        pin.addAction(UIAction { [weak self] _ in self?.goals.pin(id) }, for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [count, pin])
        stack.spacing = 4
        stack.alignment = .center
        stack.frame = CGRect(origin: .zero, size: stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        cell.accessoryView = stack
    }

    private func goal(at indexPath: IndexPath) -> StudyGoal? {
        switch sections[indexPath.section] {
        case .upcoming(let list), .past(let list): list[indexPath.row]
        case .coach: nil
        }
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        if goal(at: indexPath) != nil { return true }
        if case .coach(let g) = sections[indexPath.section] { return indexPath.row >= coachLines(g).count }
        return false
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let g = goal(at: indexPath) {
            edit(g)
        } else if case .coach(let g) = sections[indexPath.section] {
            let a = practice(for: g)[indexPath.row - coachLines(g).count]
            navigationController?.pushViewController(AssignmentDetailViewController(hub: hub, assignment: a), animated: true)
        }
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let g = goal(at: indexPath) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.removeWithUndo(g)
            done(true)
        }
        delete.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard let g = goal(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            var children: [UIMenuElement] = [
                UIAction(title: "編集", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.edit(g) },
            ]
            if g.daysLeft(from: self.goals.today) >= 0 {
                children.append(UIAction(title: g.pinned ? "ウィジェットに出すのをやめる" : "ウィジェットに出す",
                                         image: UIImage(systemName: g.pinned ? "star.slash" : "star")) { [weak self] _ in
                    self?.goals.pin(g.id)
                })
            }
            children.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.removeWithUndo(g)
                },
            ]))
            return UIMenu(children: children)
        })
    }

    /// 確認なしで消し、「元に戻す」を出す。
    private func removeWithUndo(_ g: StudyGoal) {
        let goals = self.goals
        goals.remove(g.id)
        UndoToast.show(in: self, message: "「\(g.title)」を削除しました") { goals.restore(g) }
    }

    private func edit(_ goal: StudyGoal?) {
        let calendar = hub.goals.calendar
        let initial = goal.flatMap { AgendaTime.day($0.date, calendar: calendar) }
            ?? calendar.date(byAdding: .day, value: 30, to: hub.goals.now()) ?? Date()
        let form = GoalEditViewController(goal: goal, date: initial) { [weak self] result in
            guard let self else { return }
            switch result {
            case .save(let title, let date):
                if var g = goal {
                    g.title = title
                    g.date = AgendaTime.dateKey(date, calendar: calendar)
                    self.goals.update(g)
                } else {
                    self.goals.add(title: title, date: date)
                }
            case .delete:
                if let g = goal { self.removeWithUndo(g) }
            }
        }
        let nav = UINavigationController(rootViewController: form)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }
}

/// 目標の追加・編集（名前と日付）。
final class GoalEditViewController: UITableViewController {
    enum Result: Sendable {
        case save(title: String, date: Date)
        case delete
    }

    private let goal: StudyGoal?
    private let onDone: @MainActor @Sendable (Result) -> Void
    private let titleField = UITextField()
    private let datePicker = UIDatePicker()
    private var saveItem: UIBarButtonItem?
    /// 書きかけのまま下へなぞって閉じようとしたら確かめる（Platform/UnsavedChangesGuard.swift）。
    private lazy var unsavedGuard = UnsavedChangesGuard(owner: self) { [weak self] in
        guard let self else { return [] }
        return [self.titleField.text, CardDates.dateKey(self.datePicker.date)]
    }

    init(goal: StudyGoal?, date: Date, onDone: @escaping @MainActor @Sendable (Result) -> Void) {
        self.goal = goal
        self.onDone = onDone
        super.init(style: .insetGrouped)
        title = goal == nil ? "目標を追加" : "目標を編集"
        titleField.text = goal?.title
        datePicker.date = date
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        let save = UIBarButtonItem(title: goal == nil ? "追加" : "保存", primaryAction: UIAction { [weak self] _ in self?.save() })
        save.style = .done
        navigationItem.rightBarButtonItem = save
        saveItem = save

        titleField.placeholder = "例: 共通テスト"
        titleField.clearButtonMode = .whileEditing
        titleField.returnKeyType = .done
        titleField.font = .preferredFont(forTextStyle: .body)
        titleField.adjustsFontForContentSizeCategory = true
        titleField.accessibilityLabel = "名前"
        titleField.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .editingChanged)
        titleField.addAction(UIAction { [weak self] _ in self?.titleField.resignFirstResponder() }, for: .editingDidEndOnExit)
        datePicker.datePickerMode = .date
        datePicker.preferredDatePickerStyle = .compact
        updateSave()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsavedGuard.attach()
        if goal == nil { titleField.becomeFirstResponder() }
    }

    private func updateSave() {
        saveItem?.isEnabled = !(titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let text = (titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let date = datePicker.date
        let onDone = self.onDone
        dismiss(animated: true) { onDone(.save(title: text, date: date)) }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { goal == nil ? 1 : 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 2 : 1 }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.contentView.subviews.filter { $0 === titleField }.forEach { $0.removeFromSuperview() }
        cell.accessoryView = nil
        cell.selectionStyle = .none
        var config = UIListContentConfiguration.cell()
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            cell.contentConfiguration = nil
            titleField.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(titleField)
            let m = cell.contentView.layoutMarginsGuide
            NSLayoutConstraint.activate([
                titleField.leadingAnchor.constraint(equalTo: m.leadingAnchor),
                titleField.trailingAnchor.constraint(equalTo: m.trailingAnchor),
                titleField.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                titleField.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                titleField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            return cell
        case (0, _):
            config.text = "日付"
            cell.accessoryView = datePicker
            datePicker.sizeToFit()
        default:
            config.text = "削除"
            config.textProperties.color = .systemRed
            config.textProperties.alignment = .center
            cell.selectionStyle = .default
        }
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        let onDone = self.onDone
        dismiss(animated: true) { onDone(.delete) }
    }
}
