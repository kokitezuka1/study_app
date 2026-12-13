import UIKit

/// エージェントの設定（任せる範囲・履歴・AI サーバー）。設定アプリと同じ角丸のリスト。
@MainActor
final class AgentSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case mode
        case history
        case server
    }

    private let history: AgentHistoryStore
    private let repo: SecretaryNoteRepository
    private var observers: [NSObjectProtocol] = []
    /// シートで単独で出すとき、左上に閉じるボタンを付ける。
    var showsCloseButton = false

    init(history: AgentHistoryStore? = nil, repo: SecretaryNoteRepository? = nil) {
        self.history = history ?? AgentHistoryStore.shared
        self.repo = repo ?? AgentContext.defaultRepository()
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "エージェントの設定"
        navigationItem.largeTitleDisplayMode = .never
        if showsCloseButton {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AgentSettings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tableView.reloadData() }
        })
        observers.append(center.addObserver(forName: AgentHistoryStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tableView.reloadData() }
        })
    }

    // MARK: モードを変える

    /// モードを変える（全部任せるにするときだけ、ひと言確かめる）。
    static func confirmModeChange(to mode: AgentPermissionMode, from presenter: UIViewController) {
        guard mode == .full, AgentSettings.mode() != .full else {
            AgentSettings.setMode(mode)
            return
        }
        let alert = UIAlertController(
            title: "「全部任せる」にしますか？",
            message: "消す操作も含めて、確認なしで進みます（消す操作が入るときは、依頼ごとに1回だけ警告します）。変更はすべて、履歴から元に戻せます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "全部任せる", style: .default) { _ in
            AgentSettings.setMode(.full)
        })
        presenter.present(alert, animated: true)
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .mode: AgentPermissionMode.allCases.count
        case .history: 2
        case .server: 1
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .mode: "任せる範囲"
        case .history: "変更の履歴"
        case .server: "AI"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .mode:
            AgentSettings.mode().explanation + "\n読むだけの操作（ノートを読む・探す）は、どのモードでも確認なしで動きます。"
        case .history:
            "エージェントが変えたものは、変える前の状態を最大\(AgentHistoryStore.maxEntries)件まで記録し、いつでも元に戻せます。履歴を消しても、ノートは変わりません。"
        case .server:
            "エージェントは、設定の「つなぐ先」の家のサーバー（「AIの合言葉」）を使います。"
        case nil:
            nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.cell()
        cell.accessoryType = .none
        switch Section(rawValue: indexPath.section) {
        case .mode:
            let mode = AgentPermissionMode.allCases[indexPath.row]
            content.text = mode.label
            content.image = UIImage(systemName: mode.symbolName)
            cell.accessoryType = mode == AgentSettings.mode() ? .checkmark : .none
            cell.accessibilityIdentifier = "agent-mode-\(mode.rawValue)"
        case .history:
            if indexPath.row == 0 {
                content.text = "変更の履歴"
                content.image = UIImage(systemName: "clock.arrow.circlepath")
                content.secondaryText = "\(history.entries.count)件"
                content = content.withValueStyle()
                cell.accessoryType = .disclosureIndicator
            } else {
                content.text = "履歴を消す"
                content.textProperties.color = history.entries.isEmpty ? .secondaryLabel : .systemRed
                content.image = UIImage(systemName: "trash")
                content.imageProperties.tintColor = history.entries.isEmpty ? .secondaryLabel : .systemRed
            }
        case .server:
            content.text = "つなぐ先（家のサーバー）"
            content.image = UIImage(systemName: "server.rack")
            cell.accessoryType = .disclosureIndicator
        case nil:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .mode:
            Self.confirmModeChange(to: AgentPermissionMode.allCases[indexPath.row], from: self)
        case .history:
            if indexPath.row == 0 {
                navigationController?.pushViewController(AgentHistoryViewController(history: history, repo: repo), animated: true)
            } else {
                confirmClear()
            }
        case .server:
            present(NoteAI.makeSettings(), animated: true)
        case nil:
            break
        }
    }

    private func confirmClear() {
        guard !history.entries.isEmpty else { return }
        let alert = UIAlertController(
            title: "履歴を消しますか？",
            message: "これまでのエージェントの変更は、元に戻せなくなります（ノートそのものは変わりません）。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "履歴を消す", style: .destructive) { [weak self] _ in
            self?.history.clear()
        })
        present(alert, animated: true)
    }
}

private extension UIListContentConfiguration {
    /// 右に値を出す形（文字と画像はそのまま）。
    func withValueStyle() -> UIListContentConfiguration {
        var value = UIListContentConfiguration.valueCell()
        value.text = text
        value.secondaryText = secondaryText
        value.image = image
        return value
    }
}
