import UIKit

/// テーマの設定（明るさと強調の色）。選ぶとすぐ反映するので、保存のボタンは無い。
@MainActor
final class ThemeSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case mode, accent
    }

    private let theme: ThemeService

    init(theme: ThemeService = .shared) {
        self.theme = theme
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "テーマ"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .mode: AppThemeMode.allCases.count
        case .accent: AppAccent.allCases.count
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .mode: "外観"
        case .accent: "強調の色"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.cell()
        switch Section(rawValue: indexPath.section) {
        case .mode:
            let mode = AppThemeMode.allCases[indexPath.row]
            content.text = mode.label
            content.image = UIImage(systemName: mode.symbolName)
            cell.accessoryType = theme.preferences.mode == mode ? .checkmark : .none
        case .accent:
            let accent = AppAccent.allCases[indexPath.row]
            content.text = accent.label
            content.image = UIImage(systemName: "circle.fill")
            content.imageProperties.tintColor = accent.color
            cell.accessoryType = theme.preferences.accent == accent ? .checkmark : .none
        case nil:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .mode: theme.setMode(AppThemeMode.allCases[indexPath.row])
        case .accent: theme.setAccent(AppAccent.allCases[indexPath.row])
        case nil: break
        }
        tableView.reloadData()
    }
}
