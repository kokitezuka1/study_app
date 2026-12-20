import UIKit

/// 「時間割と授業のノート」の設定（本棚の「⋯」から）。授業に合わせてノートを前に出すか・次の授業を何分前から出すか・
/// カレンダーの授業も使うか、1週の時間割（曜日ごとの教科・コマの時刻）、教科ごとに使うノート（自動の合わせ方より先に使う）。
/// 値は HomeClassPreference（Library/ClassTimetableStore.swift）に置き、変えるとホームがすぐ描き直す。
@MainActor
final class ClassNotesSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case options, timetable, subjects
    }

    private let library: LibraryController
    private let enabledSwitch = UISwitch()
    private let calendarSwitch = UISwitch()

    init(library: LibraryController) {
        self.library = library
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "時間割と授業のノート"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        ClassSettingsStyle.applyBackground(tableView)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        enabledSwitch.addAction(UIAction { [weak self] _ in self?.enabledToggled() }, for: .valueChanged)
        calendarSwitch.addAction(UIAction { [weak self] _ in self?.calendarToggled() }, for: .valueChanged)
        enabledSwitch.accessibilityIdentifier = "classNotesEnabled"
        calendarSwitch.accessibilityIdentifier = "classNotesCalendar"
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: HomeClassPreference.didChange, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    @objc private func preferencesChanged() {
        tableView.reloadData()
    }

    // MARK: 操作

    private func enabledToggled() {
        HomeClassPreference.setEnabled(enabledSwitch.isOn)
    }

    private func calendarToggled() {
        guard calendarSwitch.isOn else {
            HomeClassPreference.setUsesCalendar(false)
            return
        }
        let source = ClassCalendarSource.shared
        if source.isAuthorized {
            HomeClassPreference.setUsesCalendar(true)
            fillFromCalendar(quiet: true)
            return
        }
        guard source.canAsk else {
            calendarSwitch.setOn(false, animated: true)
            showCalendarDenied()
            return
        }
        source.requestAccess { [weak self] granted in
            HomeClassPreference.setUsesCalendar(granted)
            if !granted {
                self?.calendarSwitch.setOn(false, animated: true)
                self?.showCalendarDenied()
            } else {
                self?.fillFromCalendar(quiet: true)
            }
        }
    }

    /// カレンダーの授業の予定から、時間割を今すぐ作って入れる。
    private func fillFromCalendar(quiet: Bool) {
        let filled = TimetableCalendarFill.run()
        tableView.reloadData()
        guard !filled || !quiet else { return }
        let alert = UIAlertController(
            title: filled ? "時間割を入れました" : "授業の予定が見つかりません",
            message: filled
                ? "カレンダーの授業の予定から、曜日ごとの時間割とコマの時刻を入れました。カレンダーが変わると、自動で入れ直します。"
                : "この iPad の「カレンダー」に、授業の予定が見つかりませんでした。Google カレンダーを使っている時は、設定アプリの「カレンダー › アカウント」に Google のアカウントを入れてください。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func showCalendarDenied() {
        let alert = UIAlertController(
            title: "カレンダーを読めません",
            message: "設定アプリで、このアプリのカレンダーへのアクセスを「フルアクセス」にしてください。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        present(alert, animated: true)
    }

    private static func leadText(_ lead: Int) -> String {
        lead == 0 ? "休み時間はいつも" : "\(lead)分前から"
    }

    private func leadMenu() -> UIMenu {
        let current = HomeClassPreference.leadMinutes()
        let actions = HomeClassClock.leadChoices.map { lead in
            UIAction(title: Self.leadText(lead), state: lead == current ? .on : .off) { _ in
                HomeClassPreference.setLeadMinutes(lead)
            }
        }
        return UIMenu(options: .singleSelection, children: actions)
    }

    /// 教科ごとに使うノートの行に出す教科（時間割の教科と、ノートを決めてある教科）。
    private var subjectRows: [String] {
        var out = HomeClassPreference.timetable().subjects
        var seen = Set(out.map { SubjectName.canonical($0) })
        for key in HomeClassPreference.mapping().entries.keys.sorted() {
            if seen.insert(key).inserted { out.append(key) }
        }
        return out
    }

    /// 今どの授業に合わせているか（設定の下の説明）。
    private func statusText() -> String {
        guard HomeClassPreference.isEnabled() else { return "切っています。" }
        let documents = library.documents
        let periods = HomeClassCollector.todayPeriods(documents: documents)
        guard !periods.isEmpty else {
            return HomeClassPreference.timetable().isEmpty
                ? "時間割を入れると、今の授業・次の授業のノートを本棚のホームのいちばん上に出します。"
                : "今日は授業がありません（ホームはいつもの並びです）。"
        }
        if let pick = HomeClassCollector.pick(documents: documents, openedAt: NoteOpenedMemory.all()) {
            let titles = pick.noteIDs.compactMap { library.document(id: $0)?.title }.map { $0.isEmpty ? "無題のノート" : $0 }
            return "今: \(pick.focus.label)（\(pick.focus.period.timeText)）・\(titles.joined(separator: "、"))"
        }
        let minutes = HomeNow.minutes(of: Date())
        if let focus = HomeClassClock.focus(periods: periods, nowMinutes: minutes, leadMinutes: HomeClassPreference.leadMinutes()) {
            return "今: \(focus.label)。合うノートが見つかりません（下の「教科ごとに使うノート」で決められます）。"
        }
        return "今は授業の時間ではありません（ホームはいつもの並びです）。"
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .options: return HomeClassPreference.usesCalendar() && ClassCalendarSource.shared.isAuthorized ? 4 : 3
        case .timetable: return WeeklyTimetable.weekdayNames.count + 1
        case .subjects: return max(1, subjectRows.count)
        case nil: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let title: String
        switch Section(rawValue: section) {
        case .options: title = "授業に合わせる"
        case .timetable: title = "時間割"
        case .subjects: title = "教科ごとに使うノート"
        case nil: return nil
        }
        return ClassSettingsStyle.header(title, index: section)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .options:
            return statusText()
        case .timetable:
            return HomeClassPreference.usesCalendar()
                ? "カレンダーの授業の予定（秘書が入れている「総数」「古探」などの予定）から、曜日ごとの時間割を自動で入れます。その日のカレンダーに授業の予定があれば、そちらを先に使います。"
                : "「カレンダーから時間割を入れる」をオンにすると、カレンダーの授業の予定から自動で入ります。"
        case .subjects:
            return "決めていない教科は自動で選びます: ノートの教科 → フォルダの名前 → 題名 → その授業の時間に開いた記録の順。"
                + "「数学Ⅱ・数II・数学2」「英コミュ・英語コミュニケーション」「世界史探究・世界史」などは同じ教科とみなします。"
        case nil:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        cell.accessoryType = .none
        cell.accessoryView = nil
        cell.selectionStyle = .default
        switch Section(rawValue: indexPath.section) {
        case .options:
            cell.selectionStyle = .none
            switch indexPath.row {
            case 0:
                content.text = "授業のノートを前に出す"
                enabledSwitch.isOn = HomeClassPreference.isEnabled()
                cell.accessoryView = enabledSwitch
            case 1:
                content.text = "次の授業を出す時"
                var config = UIButton.Configuration.plain()
                config.title = Self.leadText(HomeClassPreference.leadMinutes())
                config.image = UIImage(systemName: "chevron.up.chevron.down")
                config.imagePlacement = .trailing
                config.imagePadding = 4
                config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1)
                let button = UIButton(configuration: config)
                button.menu = leadMenu()
                button.showsMenuAsPrimaryAction = true
                button.sizeToFit()
                button.accessibilityIdentifier = "classNotesLead"
                cell.accessoryView = button
            case 2:
                content.text = "カレンダーから時間割を入れる"
                calendarSwitch.isOn = HomeClassPreference.usesCalendar() && ClassCalendarSource.shared.isAuthorized
                cell.accessoryView = calendarSwitch
            default:
                content.text = "今すぐカレンダーから入れ直す"
                content.textProperties.color = .tintColor
                cell.selectionStyle = .default
                cell.accessibilityIdentifier = "classNotesFillNow"
            }
        case .timetable:
            let table = HomeClassPreference.timetable()
            if indexPath.row < WeeklyTimetable.weekdayNames.count {
                let day = indexPath.row
                content = UIListContentConfiguration.subtitleCell()
                content.text = "\(WeeklyTimetable.weekdayNames[day])曜日"
                let subjects = (0..<table.bells.count).map { table.subject(day: day, period: $0) }
                content.secondaryText = subjects.allSatisfy(\.isEmpty)
                    ? "授業なし"
                    : subjects.map { $0.isEmpty ? "−" : $0 }.joined(separator: "・")
                cell.accessibilityIdentifier = "classNotesDay-\(day)"
            } else {
                content.text = "コマの時刻"
                content.secondaryText = "\(table.bells.count)コマ"
                cell.accessibilityIdentifier = "classNotesBells"
            }
            cell.accessoryType = .disclosureIndicator
        case .subjects:
            let rows = subjectRows
            if rows.isEmpty {
                content.text = "時間割を入れると、ここに教科が並びます"
                cell.selectionStyle = .none
            } else {
                let subject = rows[indexPath.row]
                content = UIListContentConfiguration.subtitleCell()
                content.text = subject
                content.secondaryText = mappingSummary(subject)
                cell.accessoryType = .disclosureIndicator
                cell.accessibilityIdentifier = "classNotesSubject-\(subject)"
            }
        case nil:
            break
        }
        ClassSettingsStyle.style(cell, content: &content)
        cell.contentConfiguration = content
        return cell
    }

    private func mappingSummary(_ subject: String) -> String {
        guard let entry = HomeClassPreference.mapping().entry(for: subject) else { return "自動" }
        var names = entry.folders.map { "フォルダ「\(FolderTree.nameOf($0))」" }
        names += entry.noteIDs.compactMap { library.document(id: $0)?.title }.map { $0.isEmpty ? "無題のノート" : $0 }
        return names.isEmpty ? "自動" : names.joined(separator: "、")
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .options where indexPath.row == 3:
            fillFromCalendar(quiet: false)
        case .timetable:
            if indexPath.row < WeeklyTimetable.weekdayNames.count {
                navigationController?.pushViewController(TimetableDayViewController(day: indexPath.row), animated: true)
            } else {
                navigationController?.pushViewController(TimetableBellsViewController(), animated: true)
            }
        case .subjects:
            let rows = subjectRows
            guard rows.indices.contains(indexPath.row) else { return }
            navigationController?.pushViewController(
                SubjectNotesPickerViewController(subject: rows[indexPath.row], library: library), animated: true
            )
        default:
            break
        }
    }
}

/// 設定の表の見た目（ドットのテーマでは黒い地と面、見出しに番号）。
@MainActor
enum ClassSettingsStyle {
    static func applyBackground(_ tableView: UITableView) {
        tableView.backgroundColor = DotTheme.isOn ? DotTheme.background : .systemGroupedBackground
    }

    static func header(_ title: String, index: Int) -> String {
        DotTheme.isOn ? "\(DotHeading.number(index + 1)) ・\(title)" : title
    }

    static func style(_ cell: UITableViewCell, content: inout UIListContentConfiguration) {
        let dot = DotTheme.isOn
        if dot {
            content.textProperties.color = DotTheme.text
            content.secondaryTextProperties.color = DotTheme.textSecondary
        }
        var background = UIBackgroundConfiguration.listGroupedCell()
        if dot { background.backgroundColor = DotTheme.tile }
        cell.backgroundConfiguration = background
    }
}

/// 1つの曜日の時間割（コマごとに教科を書く）。
@MainActor
final class TimetableDayViewController: UITableViewController, UITextFieldDelegate {
    private let day: Int
    private var table = HomeClassPreference.timetable()

    init(day: Int) {
        self.day = day
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "\(WeeklyTimetable.weekdayNames[day])曜日"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.keyboardDismissMode = .interactive
        ClassSettingsStyle.applyBackground(tableView)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 書きかけの欄も確定する。
        view.endEditing(true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { table.bells.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "教科名は、ノートの教科・フォルダの名前と同じ書き方でなくても大丈夫です（数Ⅱ・数学2 なども同じ教科とみなします）。空きコマは空のまま。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        var content = UIListContentConfiguration.subtitleCell()
        let bell = table.bells[indexPath.row]
        content.text = "\(indexPath.row + 1)限"
        content.secondaryText = "\(ClassPeriod.clock(bell.start))〜\(ClassPeriod.clock(bell.end))"
        ClassSettingsStyle.style(cell, content: &content)
        cell.contentConfiguration = content

        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 34))
        field.text = table.subject(day: day, period: indexPath.row)
        field.placeholder = "空き"
        field.textAlignment = .right
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .next
        field.autocorrectionType = .no
        field.tag = indexPath.row
        field.delegate = self
        field.font = UIFont.preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        if DotTheme.isOn { field.textColor = DotTheme.text }
        field.accessibilityLabel = "\(indexPath.row + 1)限の教科"
        field.accessibilityIdentifier = "classNotesPeriod-\(indexPath.row)"
        cell.accessoryView = field
        return cell
    }

    // MARK: UITextFieldDelegate

    func textFieldDidEndEditing(_ textField: UITextField) {
        let period = textField.tag
        let text = textField.text ?? ""
        guard table.subject(day: day, period: period) != text.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        table.setSubject(text, day: day, period: period)
        HomeClassPreference.setTimetable(table)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let next = textField.tag + 1
        if next < table.bells.count,
           let cell = tableView.cellForRow(at: IndexPath(row: next, section: 0)),
           let field = cell.accessoryView as? UITextField {
            field.becomeFirstResponder()
        } else {
            textField.resignFirstResponder()
        }
        return true
    }
}

/// コマの時刻（全部の曜日で同じ）とコマの数。
@MainActor
final class TimetableBellsViewController: UITableViewController {
    private var table = HomeClassPreference.timetable()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "コマの時刻"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        ClassSettingsStyle.applyBackground(tableView)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : table.bells.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? "授業中はその授業のノートを、休み時間は次の授業のノートを出します。最後の授業が終わったら、いつもの並びに戻ります。" : nil
    }

    private func save() {
        HomeClassPreference.setTimetable(table)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        var content = UIListContentConfiguration.valueCell()
        if indexPath.section == 0 {
            content.text = "コマの数"
            content.secondaryText = "\(table.bells.count)"
            let stepper = UIStepper()
            stepper.minimumValue = 1
            stepper.maximumValue = Double(WeeklyTimetable.maxPeriods)
            stepper.value = Double(table.bells.count)
            stepper.addAction(UIAction { [weak self, weak stepper] _ in
                guard let self, let stepper else { return }
                self.table.setPeriodCount(Int(stepper.value))
                self.save()
                self.tableView.reloadData()
            }, for: .valueChanged)
            stepper.accessibilityIdentifier = "classNotesPeriodCount"
            cell.accessoryView = stepper
        } else {
            let period = indexPath.row
            let bell = table.bells[period]
            content.text = "\(period + 1)限"
            let start = timePicker(minutes: bell.start)
            let end = timePicker(minutes: bell.end)
            start.addAction(UIAction { [weak self, weak start, weak end] _ in
                guard let self, let start, let end else { return }
                self.changeBell(period: period, start: start, end: end)
            }, for: .valueChanged)
            end.addAction(UIAction { [weak self, weak start, weak end] _ in
                guard let self, let start, let end else { return }
                self.changeBell(period: period, start: start, end: end)
            }, for: .valueChanged)
            start.accessibilityLabel = "\(period + 1)限の始まり"
            end.accessibilityLabel = "\(period + 1)限の終わり"
            let dash = UILabel()
            dash.text = "〜"
            dash.textColor = DotTheme.isOn ? DotTheme.textSecondary : .secondaryLabel
            let row = UIStackView(arrangedSubviews: [start, dash, end])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 4
            row.frame = CGRect(origin: .zero, size: row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
            cell.accessoryView = row
        }
        ClassSettingsStyle.style(cell, content: &content)
        cell.contentConfiguration = content
        return cell
    }

    private func timePicker(minutes: Int) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = .time
        picker.preferredDatePickerStyle = .compact
        picker.minuteInterval = 5
        picker.date = Self.date(minutes: minutes)
        return picker
    }

    private func changeBell(period: Int, start: UIDatePicker, end: UIDatePicker) {
        let from = Self.minutes(of: start.date)
        let to = Self.minutes(of: end.date)
        guard to > from else {
            // 終わりが始まりより前になる時は、元の時刻に戻す。
            let bell = table.bells[period]
            start.date = Self.date(minutes: bell.start)
            end.date = Self.date(minutes: bell.end)
            return
        }
        table.setBell(WeeklyTimetable.Bell(start: from, end: to), period: period)
        save()
    }

    private static func date(minutes: Int) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .minute, value: minutes, to: today) ?? today
    }

    private static func minutes(of date: Date) -> Int {
        HomeNow.minutes(of: date)
    }
}

/// 1つの教科で使うノート・フォルダを選ぶ（選んだものがあれば、自動の合わせ方は使わない）。
@MainActor
final class SubjectNotesPickerViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case auto, folders, notes
    }

    private let subject: String
    private let library: LibraryController
    private var entry: ClassNoteMapping.Entry
    private var folders: [String] = []
    private var notes: [StudyDocument] = []
    private var autoIDs: [String] = []

    init(subject: String, library: LibraryController) {
        self.subject = subject
        self.library = library
        entry = HomeClassPreference.mapping().entry(for: subject) ?? ClassNoteMapping.Entry()
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = subject
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        ClassSettingsStyle.applyBackground(tableView)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "自動に戻す", primaryAction: UIAction { [weak self] _ in self?.resetToAuto() }
        )
        folders = library.allFolderPaths().sorted()
        let openedAt = NoteOpenedMemory.all()
        let distantPast = Date(timeIntervalSince1970: 0)
        // 開いた順（新しい順）、開いていないノートは更新日の順。
        notes = library.documents.filter { !$0.isTrashed }.sorted { a, b in
            let da = openedAt[a.id] ?? distantPast
            let db = openedAt[b.id] ?? distantPast
            if da != db { return da > db }
            return a.updatedAt > b.updatedAt
        }
        let events = HomeClassBoost.mergedEvents(log: NoteOpenLog.all(), openedAt: openedAt)
        autoIDs = HomeClassBoost.noteIDs(
            for: subject, documents: library.documents, mapping: ClassNoteMapping(),
            history: HomeClassBoost.historyCounts(events: events, timetable: HomeClassPreference.timetable()),
            openedAt: openedAt
        )
        updateResetButton()
    }

    private func updateResetButton() {
        navigationItem.rightBarButtonItem?.isEnabled = !entry.isEmpty
    }

    private func save() {
        var mapping = HomeClassPreference.mapping()
        mapping.set(entry, for: subject)
        HomeClassPreference.setMapping(mapping)
        updateResetButton()
    }

    private func resetToAuto() {
        entry = ClassNoteMapping.Entry()
        save()
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .auto: return max(1, autoIDs.count)
        case .folders: return folders.count
        case .notes: return notes.count
        case nil: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let title: String
        switch Section(rawValue: section) {
        case .auto: title = "自動で選ぶノート"
        case .folders:
            guard !folders.isEmpty else { return nil }
            title = "フォルダ"
        case .notes: title = "ノート"
        case nil: return nil
        }
        return ClassSettingsStyle.header(title, index: section)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .auto:
            return entry.isEmpty
                ? "今は自動で選んでいます。下でフォルダかノートを選ぶと、この教科ではそれだけを出します。"
                : "下で選んだものを使っています（自動では選びません）。"
        case .folders:
            return folders.isEmpty ? nil : "フォルダを選ぶと、中のフォルダのノートも入ります。"
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        cell.accessoryType = .none
        cell.selectionStyle = .default
        switch Section(rawValue: indexPath.section) {
        case .auto:
            cell.selectionStyle = .none
            if autoIDs.isEmpty {
                content.text = "合うノートが見つかりません"
            } else {
                let note = library.document(id: autoIDs[indexPath.row])
                content.text = (note?.title).map { $0.isEmpty ? "無題のノート" : $0 } ?? ""
                content.secondaryText = note.map { [$0.subject, $0.group].filter { !$0.isEmpty }.joined(separator: " ・ ") }
            }
        case .folders:
            let path = folders[indexPath.row]
            content.text = FolderTree.nameOf(path)
            content.secondaryText = path.contains(FolderTree.separator) ? path : nil
            content.image = UIImage(systemName: "folder")
            cell.accessoryType = entry.folders.contains(path) ? .checkmark : .none
        case .notes:
            let note = notes[indexPath.row]
            content.text = note.title.isEmpty ? "無題のノート" : note.title
            let detail = [note.subject, note.group].filter { !$0.isEmpty }.joined(separator: " ・ ")
            content.secondaryText = detail.isEmpty ? nil : detail
            content.image = UIImage(systemName: "doc.text")
            cell.accessoryType = entry.noteIDs.contains(note.id) ? .checkmark : .none
        case nil:
            break
        }
        ClassSettingsStyle.style(cell, content: &content)
        if Section(rawValue: indexPath.section) == .auto, !entry.isEmpty {
            content.textProperties.color = DotTheme.isOn ? DotTheme.textSecondary : .secondaryLabel
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .folders:
            let path = folders[indexPath.row]
            if let index = entry.folders.firstIndex(of: path) {
                entry.folders.remove(at: index)
            } else {
                entry.folders.append(path)
            }
        case .notes:
            let id = notes[indexPath.row].id
            if let index = entry.noteIDs.firstIndex(of: id) {
                entry.noteIDs.remove(at: index)
            } else {
                entry.noteIDs.append(id)
            }
        default:
            return
        }
        save()
        tableView.reloadSections(IndexSet([Section.auto.rawValue, indexPath.section]), with: .none)
    }
}
