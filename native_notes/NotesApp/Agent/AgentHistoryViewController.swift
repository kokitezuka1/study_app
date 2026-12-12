import UIKit

/// エージェントの変更の履歴。依頼ごとに区切り、1つずつ「元に戻す」、依頼をまとめて戻す、戻したものを「やり直す」。
@MainActor
final class AgentHistoryViewController: UITableViewController {
    private let history: AgentHistoryStore
    private let repo: SecretaryNoteRepository
    private var runs: [AgentHistoryRun] = []
    private var observers: [NSObjectProtocol] = []
    /// 戻す直前に呼ぶ（編集画面の、まだ書いていない保存を書き切る）。
    var prepare: @MainActor () -> Void = { _ = AppServices.shared?.store.flushAndWait() }
    /// シートで単独で出すとき、右上に完了ボタンを付ける。
    var showsCloseButton = false
    var clock: () -> Date = { Date() }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.timeZone = TimeZone.current
        f.dateFormat = "M月d日 H:mm"
        return f
    }()

    init(history: AgentHistoryStore, repo: SecretaryNoteRepository) {
        self.history = history
        self.repo = repo
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "変更の履歴"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "undoAll")

        var items: [UIBarButtonItem] = []
        if showsCloseButton {
            items.append(UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            }))
        }
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [
            UIAction(title: "履歴を消す", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmClear()
            },
        ]))
        more.accessibilityLabel = "その他"
        items.append(more)
        navigationItem.rightBarButtonItems = items

        observers.append(NotificationCenter.default.addObserver(forName: AgentHistoryStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        reload()
    }

    private func reload() {
        runs = history.runs
        tableView.reloadData()
        if runs.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "clock.arrow.circlepath")
            config.text = "変更の履歴はありません"
            config.secondaryText = "エージェントがノートを変えると、ここに記録され、いつでも元に戻せます。"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        runs.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let run = runs[section]
        return run.entries.count + (run.canUndoAll ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let run = runs[section]
        return "「\(AgentPrompt.clip(run.request, 40))」・\(Self.timeFormatter.string(from: run.at))"
    }

    private func historyEntry(at indexPath: IndexPath) -> AgentHistoryEntry? {
        let run = runs[indexPath.section]
        return run.entries.indices.contains(indexPath.row) ? run.entries[indexPath.row] : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let entry = historyEntry(at: indexPath) else {
            let cell = tableView.dequeueReusableCell(withIdentifier: "undoAll", for: indexPath)
            var content = UIListContentConfiguration.cell()
            content.text = "この依頼をまとめて戻す"
            content.textProperties.color = .tintColor
            content.image = UIImage(systemName: "arrow.uturn.backward.circle")
            cell.contentConfiguration = content
            cell.accessibilityIdentifier = "agent-history-undo-run"
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = entry.title
        var lines: [String] = []
        if !entry.detail.isEmpty && entry.detail != entry.summary { lines.append(entry.detail) }
        var status = entry.summary
        if entry.undone {
            status += "（元に戻しました）"
        } else if entry.snapshots.isEmpty {
            status += "（戻せない変更）"
        }
        lines.append("\(status) · \(Self.timeFormatter.string(from: entry.at))")
        content.secondaryText = lines.joined(separator: "\n")
        content.secondaryTextProperties.color = entry.failed ? .systemRed : .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 4
        if entry.undone {
            content.image = UIImage(systemName: "arrow.uturn.backward")
            content.imageProperties.tintColor = .secondaryLabel
            content.textProperties.color = .secondaryLabel
        } else {
            content.image = UIImage(systemName: AgentSymbols.symbol(for: entry.action, readOnly: false, destructive: false))
        }
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard historyEntry(at: indexPath) == nil else { return }
        confirmUndoRun(runs[indexPath.section])
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        historyEntry(at: indexPath) == nil
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let entry = historyEntry(at: indexPath) else { return nil }
        let id = entry.id
        if entry.canUndo {
            let action = UIContextualAction(style: .normal, title: "元に戻す") { [weak self] _, _, done in
                self?.undo(id)
                done(true)
            }
            action.image = UIImage(systemName: "arrow.uturn.backward")
            action.backgroundColor = .systemOrange
            return UISwipeActionsConfiguration(actions: [action])
        }
        if entry.canRedo {
            let action = UIContextualAction(style: .normal, title: "やり直す") { [weak self] _, _, done in
                self?.redo(id)
                done(true)
            }
            action.image = UIImage(systemName: "arrow.uturn.forward")
            action.backgroundColor = .systemBlue
            return UISwipeActionsConfiguration(actions: [action])
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard let entry = historyEntry(at: indexPath) else { return nil }
        let run = runs[indexPath.section]
        let id = entry.id
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var children: [UIMenuElement] = []
            if entry.canUndo {
                children.append(UIAction(title: "元に戻す", image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                    self?.undo(id)
                })
            }
            if entry.canRedo {
                children.append(UIAction(title: "やり直す", image: UIImage(systemName: "arrow.uturn.forward")) { _ in
                    self?.redo(id)
                })
            }
            if run.canUndoAll {
                children.append(UIAction(title: "この依頼をまとめて戻す", image: UIImage(systemName: "arrow.uturn.backward.circle")) { _ in
                    self?.confirmUndoRun(run)
                })
            }
            return children.isEmpty ? nil : UIMenu(children: children)
        })
    }

    // MARK: 戻す

    private func undo(_ id: String) {
        let perform: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            do {
                self.prepare()
                try self.history.undo(id, repo: self.repo, now: self.clock())
            } catch {
                self.showError(AgentEngine.message(for: error))
            }
        }
        guard history.hasLaterChanges(after: id) else {
            perform()
            return
        }
        let alert = UIAlertController(
            title: "この変更だけを戻しますか？",
            message: "このあとにも同じノートへの変更があります。この変更だけを戻すと、あとの変更の一部も前の状態に戻ることがあります。"
                + "依頼の変更をすべて戻すときは「この依頼をまとめて戻す」を使ってください。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "元に戻す", style: .destructive) { _ in perform() })
        present(alert, animated: true)
    }

    private func redo(_ id: String) {
        do {
            prepare()
            try history.redo(id, repo: repo, now: clock())
        } catch {
            showError(AgentEngine.message(for: error))
        }
    }

    private func confirmUndoRun(_ run: AgentHistoryRun) {
        let count = run.entries.filter(\.canUndo).count
        guard count > 0 else { return }
        let alert = UIAlertController(
            title: "この依頼の変更をまとめて戻しますか？",
            message: "「\(AgentPrompt.clip(run.request, 40))」でエージェントがした変更（\(count)件）を、新しい順に元に戻します。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "まとめて戻す", style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                self.prepare()
                try self.history.undoRun(run.runID, repo: self.repo, now: self.clock())
            } catch {
                self.showError(AgentEngine.message(for: error))
            }
        })
        present(alert, animated: true)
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

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "元に戻せませんでした", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
