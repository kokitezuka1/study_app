import UIKit

/// 設定の「どれか1つを選ぶ」画面（設定アプリと同じ、角丸のリストに✓）。
/// 選ぶとすぐ効く。まとまりごとに見出しと、下に短い説明（フッター）を付けられる。
@MainActor
final class SettingsChoiceViewController: UITableViewController {
    struct Option {
        var title: String
        var subtitle: String?
        var isSelected: @MainActor () -> Bool
        var select: @MainActor () -> Void
    }

    struct Section {
        var header: String?
        var footer: String?
        var options: [Option]
    }

    private let sections: [Section]

    init(title: String, sections: [Section]) {
        self.sections = sections
        super.init(style: .insetGrouped)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "choice")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].options.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].header
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let option = sections[indexPath.section].options[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "choice", for: indexPath)
        var content = option.subtitle == nil ? UIListContentConfiguration.cell() : UIListContentConfiguration.subtitleCell()
        content.text = option.title
        content.secondaryText = option.subtitle
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = option.isSelected() ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].options[indexPath.row].select()
        tableView.reloadData()
    }
}
