import UIKit

/// 「外からの変更」: ショートカット・Siri・リンクが変えたことの一覧。1件ずつ元に戻せる（戻したことも、さらに戻せる）。
@MainActor
final class ExternalActionLogViewController: UITableViewController {
    private let runner: ExternalActionRunner
    private var entries: [ExternalActionLogEntry] = []

    init(runner: ExternalActionRunner? = nil) {
        self.runner = runner ?? ExternalActionRunner.shared
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "外からの変更"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [
                UIAction(title: "記録をすべて消す", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmClear()
                },
            ])
        )
        NotificationCenter.default.addObserver(self, selector: #selector(logChanged),
                                               name: ExternalActionLog.didChange, object: nil)
        reload()
    }

    @objc private func logChanged() {
        reload()
    }

    private func reload() {
        entries = runner.log.entries
        tableView.reloadData()
        setNeedsUpdateContentUnavailableConfiguration()
    }

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        if entries.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "clock.arrow.circlepath")
            config.text = "外からの変更はありません"
            config.secondaryText = "ショートカット・Siri・リンクがノートを変えると、ここに残ります。1件ずつ元に戻せます。"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { entries.isEmpty ? 0 : 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "新しい順に最大 \(ExternalActionLog.maxEntries) 件。同じノートをあとで変えたときは、新しいほうから戻します。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let entry = entries[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = entry.title
        var second = [entry.summary, "\(entry.source.label)・\(entry.at.formatted(date: .abbreviated, time: .shortened))"]
        if entry.undone { second.append("元に戻しました") } else if entry.parts.isEmpty { second.append("戻せません") }
        content.secondaryText = second.joined(separator: "\n")
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = UIImage(systemName: entry.source.symbol)
        content.imageProperties.tintColor = entry.undone ? .tertiaryLabel : .tintColor
        content.textProperties.color = entry.undone ? .secondaryLabel : .label
        cell.contentConfiguration = content
        cell.selectionStyle = entry.canUndo ? .default : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries[indexPath.row]
        guard entry.canUndo else { return }
        let sheet = UIAlertController(title: entry.title, message: entry.summary, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "元に戻す", style: .destructive) { [weak self] _ in
            self?.undo(entry.id)
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = tableView
            popover.sourceRect = tableView.rectForRow(at: indexPath)
        }
        present(sheet, animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let entry = entries[indexPath.row]
        guard entry.canUndo else { return nil }
        let action = UIContextualAction(style: .normal, title: "元に戻す") { [weak self] _, _, done in
            self?.undo(entry.id)
            done(true)
        }
        action.image = UIImage(systemName: "arrow.uturn.backward")
        action.backgroundColor = .systemOrange
        return UISwipeActionsConfiguration(actions: [action])
    }

    // MARK: 操作

    private func undo(_ id: String) {
        do {
            try runner.undo(id)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            let alert = UIAlertController(title: "元に戻せません", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
        reload()
    }

    private func confirmClear() {
        let alert = UIAlertController(title: "記録をすべて消しますか？",
                                      message: "ノートはそのままです。消した記録からは元に戻せなくなります。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "消す", style: .destructive) { [weak self] _ in
            self?.runner.log.removeAll()
            self?.reload()
        })
        present(alert, animated: true)
    }
}
