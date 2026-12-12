import UIKit

/// テーマの設定（見た目の作り・明るさ・強調の色）。選ぶとすぐ反映するので、保存のボタンは無い。
/// 「ドット（黒）」の間は、明るさと強調の色は使わない（選んだ値は残り、標準に戻すと使う）。
@MainActor
final class ThemeSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case style, mode, accent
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
        case .style: AppVisualStyle.allCases.count
        case .mode: AppThemeMode.allCases.count
        case .accent: AppAccent.allCases.count
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .style: "スタイル"
        case .mode: "外観"
        case .accent: "強調の色"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard theme.preferences.style == .dot else { return nil }
        switch Section(rawValue: section) {
        case .style: return "ドットの間は、外観はダーク・強調の色は赤橙になります。書くページはそのままです。"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.cell()
        let usesSystemStyle = theme.preferences.style == .standard
        switch Section(rawValue: indexPath.section) {
        case .style:
            content = UIListContentConfiguration.subtitleCell()
            let style = AppVisualStyle.allCases[indexPath.row]
            content.text = style.label
            content.secondaryText = style.explanation
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = UIImage(systemName: style.symbolName)
            if style == .dot { content.imageProperties.tintColor = DotTheme.accent }
            cell.accessoryType = theme.preferences.style == style ? .checkmark : .none
        case .mode:
            let mode = AppThemeMode.allCases[indexPath.row]
            content.text = mode.label
            content.image = UIImage(systemName: mode.symbolName)
            cell.accessoryType = theme.preferences.mode == mode ? .checkmark : .none
            if !usesSystemStyle { content.textProperties.color = .secondaryLabel }
        case .accent:
            let accent = AppAccent.allCases[indexPath.row]
            content.text = accent.label
            content.image = UIImage(systemName: "circle.fill")
            content.imageProperties.tintColor = accent.color
            cell.accessoryType = theme.preferences.accent == accent ? .checkmark : .none
            if !usesSystemStyle { content.textProperties.color = .secondaryLabel }
        case nil:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .style: theme.setStyle(AppVisualStyle.allCases[indexPath.row])
        case .mode: theme.setMode(AppThemeMode.allCases[indexPath.row])
        case .accent: theme.setAccent(AppAccent.allCases[indexPath.row])
        case nil: break
        }
        tableView.reloadData()
    }
}
