import UIKit

/// 通知の設定（今のアプリの NotificationSettingsSheet ＋ 予定の通知）。変えるとすぐ反映する。
@MainActor
final class NotificationSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case review, agenda
    }

    private let service: NotificationService
    private let reviewSwitch = UISwitch()
    private let agendaSwitch = UISwitch()
    private let timePicker = UIDatePicker()

    init(service: NotificationService = .shared) {
        self.service = service
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "通知"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        timePicker.datePickerMode = .time
        timePicker.preferredDatePickerStyle = .compact
        timePicker.minuteInterval = 1
        timePicker.addAction(UIAction { [weak self] _ in self?.timeChanged() }, for: .valueChanged)
        reviewSwitch.addAction(UIAction { [weak self] _ in self?.reviewToggled() }, for: .valueChanged)
        agendaSwitch.addAction(UIAction { [weak self] _ in self?.agendaToggled() }, for: .valueChanged)
        reviewSwitch.accessibilityIdentifier = "reviewReminderSwitch"
        NotificationCenter.default.addObserver(self, selector: #selector(serviceChanged), name: NotificationService.didChange, object: nil)
        syncControls()
    }

    @objc private func serviceChanged() {
        syncControls()
        tableView.reloadData()
    }

    private func syncControls() {
        let settings = service.settings
        reviewSwitch.isOn = settings.enabled
        agendaSwitch.isOn = settings.agenda
        let calendar = ReminderSchedule.localCalendar()
        var parts = calendar.dateComponents([.year, .month, .day], from: Date())
        parts.hour = settings.hour
        parts.minute = settings.minute
        if let date = calendar.date(from: parts) { timePicker.setDate(date, animated: false) }
        timePicker.isEnabled = settings.enabled
    }

    // MARK: 操作

    private func reviewToggled() {
        let on = reviewSwitch.isOn
        let settings = service.settings
        Task {
            let ok = await service.updateReminder(enabled: on, hour: settings.hour, minute: settings.minute)
            if !ok { showPermissionAlert() }
            syncControls()
        }
    }

    private func timeChanged() {
        let parts = ReminderSchedule.localCalendar().dateComponents([.hour, .minute], from: timePicker.date)
        Task {
            await service.updateReminder(enabled: service.settings.enabled, hour: parts.hour ?? 20, minute: parts.minute ?? 0)
        }
    }

    private func agendaToggled() {
        let on = agendaSwitch.isOn
        Task {
            let ok = await service.setAgendaEnabled(on)
            if !ok { showPermissionAlert() }
            syncControls()
        }
    }

    private func showPermissionAlert() {
        let alert = UIAlertController(
            title: "通知が許可されていません",
            message: "設定アプリで、このアプリの通知を許可してください。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { _ in
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        present(alert, animated: true)
    }

    private func leadMenu() -> UIMenu {
        let current = service.settings.agendaLead
        let actions = ReminderSchedule.leadChoices.map { lead in
            UIAction(title: Self.leadText(lead), state: lead == current ? .on : .off) { [weak self] _ in
                self?.service.setAgendaLead(lead)
            }
        }
        return UIMenu(options: .singleSelection, children: actions)
    }

    private static func leadText(_ lead: Int) -> String {
        lead == 0 ? "始まる時刻ちょうど" : "\(lead)分前"
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.setLocalizedDateFormatFromTemplate("MdEjmm")
        return formatter.string(from: date)
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .review: "復習リマインダー"
        case .agenda: "学習マネージャーの予定"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .review:
            return "毎日決まった時間に「今日の復習」をお知らせします。"
        case .agenda:
            var text = "時間帯が始まるときに、やることを知らせます。済ませた時間帯は知らせません。"
            if let next = service.nextAgendaAlert {
                text += "\n次の通知: \(Self.timeText(next.date)) \(next.title)"
            }
            return text
        case nil:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.accessoryView = nil
        cell.accessoryType = .none
        var content = UIListContentConfiguration.valueCell()
        switch (Section(rawValue: indexPath.section) ?? .review, indexPath.row) {
        case (.review, 0):
            content.text = "通知を有効にする"
            cell.accessoryView = reviewSwitch
        case (.review, _):
            content.text = "通知する時刻"
            content.image = UIImage(systemName: "clock")
            content.textProperties.color = service.settings.enabled ? .label : .secondaryLabel
            timePicker.sizeToFit()
            cell.accessoryView = timePicker
        case (.agenda, 0):
            content.text = "予定の通知"
            cell.accessoryView = agendaSwitch
        case (.agenda, _):
            content.text = "知らせる時"
            content.image = UIImage(systemName: "bell.badge")
            content.textProperties.color = service.settings.agenda ? .label : .secondaryLabel
            var configuration = UIButton.Configuration.plain()
            configuration.title = Self.leadText(service.settings.agendaLead)
            configuration.image = UIImage(systemName: "chevron.up.chevron.down")
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 4
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
            let button = UIButton(configuration: configuration)
            button.menu = leadMenu()
            button.showsMenuAsPrimaryAction = true
            button.isEnabled = service.settings.agenda
            button.sizeToFit()
            cell.accessoryView = button
        }
        cell.contentConfiguration = content
        return cell
    }
}
