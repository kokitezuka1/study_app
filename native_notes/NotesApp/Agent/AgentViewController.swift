import UIKit

/// エージェントの画面（メッセージのような会話。実行した命令は小さな行、確認は「実行 / やめる」の行）。
/// 上のバー: 左に閉じる、題名のメニューで権限のモードと新しい会話、右に履歴と設定。
@MainActor
final class AgentViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    let engine: AgentEngine

    private enum Row {
        case item(Int)
        case status
    }

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let inputBar = AgentInputBar()
    private let titleButton = UIButton(type: .system)
    private var rows: [Row] = []
    private var observers: [NSObjectProtocol] = []
    private var lastRowCount = 0
    /// ドットのテーマの時だけ上に出す、今の様子のタイル。
    private let dotStatus = AgentDotStatusView()
    private var tableTopStandard: NSLayoutConstraint!
    private var tableTopDot: NSLayoutConstraint!

    init(engine: AgentEngine) {
        self.engine = engine
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "エージェント"
        navigationItem.titleView = titleButton
        titleButton.showsMenuAsPrimaryAction = true
        titleButton.accessibilityIdentifier = "agent-mode-menu"

        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let history = UIBarButtonItem(image: UIImage(systemName: "clock.arrow.circlepath"), primaryAction: UIAction { [weak self] _ in
            self?.showHistory()
        })
        history.accessibilityLabel = "変更の履歴"
        let settings = UIBarButtonItem(image: UIImage(systemName: "gearshape"), primaryAction: UIAction { [weak self] _ in
            self?.showSettings()
        })
        settings.accessibilityLabel = "エージェントの設定"
        navigationItem.rightBarButtonItems = [settings, history]

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.contentInset.top = 8
        tableView.register(AgentBubbleCell.self, forCellReuseIdentifier: AgentBubbleCell.reuseID)
        tableView.register(AgentStepCell.self, forCellReuseIdentifier: AgentStepCell.reuseID)
        tableView.register(AgentConfirmCell.self, forCellReuseIdentifier: AgentConfirmCell.reuseID)
        tableView.register(AgentNoticeCell.self, forCellReuseIdentifier: AgentNoticeCell.reuseID)
        view.addSubview(tableView)

        inputBar.translatesAutoresizingMaskIntoConstraints = false
        inputBar.placeholder = engine.context.noteID == nil ? "やってほしいことを書く" : "このノートでやってほしいことを書く"
        inputBar.suggestions = engine.context.noteID == nil
            ? ["ノートをフォルダに整理して", "最近のノートを教科ごとに分けて", "明日の予定に課題を入れて"]
            : ["このノートを整理して", "大事なところをカードにして", "明日の予定に課題を入れて"]
        inputBar.onSend = { [weak self] in self?.send() }
        inputBar.onStop = { [weak self] in self?.engine.stop() }
        inputBar.onSuggestion = { [weak self] text in self?.send(text) }
        view.addSubview(inputBar)

        dotStatus.translatesAutoresizingMaskIntoConstraints = false
        dotStatus.isHidden = true
        view.addSubview(dotStatus)
        let standardTop = tableView.topAnchor.constraint(equalTo: view.topAnchor)
        tableTopStandard = standardTop
        tableTopDot = tableView.topAnchor.constraint(equalTo: dotStatus.bottomAnchor, constant: 6)

        NSLayoutConstraint.activate([
            standardTop,
            dotStatus.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            dotStatus.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            dotStatus.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: inputBar.topAnchor),
            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])

        engine.onChange = { [weak self] in self?.engineChanged() }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AgentSettings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTitle() }
        })
        observers.append(center.addObserver(forName: AgentHistoryStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tableView.reloadData() }
        })
        observers.append(center.addObserver(forName: ThemeService.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTheme() }
        })
        // AI の設定を入れたら、「設定されていません」をすぐ消す。
        observers.append(center.addObserver(forName: AISettingsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateEmptyState() }
        })
        updateTitle()
        applyTheme()
        engineChanged()
    }

    /// テーマ（ドット・標準）に合わせる。ドットの時は黒い背景と、上の様子のタイル。
    private func applyTheme() {
        let dot = DotTheme.isOn
        view.backgroundColor = dot ? DotTheme.background : .systemBackground
        tableView.backgroundColor = dot ? .clear : .systemBackground
        dotStatus.isHidden = !dot
        if let standardTop = tableTopStandard, let dotTop = tableTopDot {
            standardTop.isActive = false
            dotTop.isActive = false
            (dot ? dotTop : standardTop).isActive = true
        }
        updateDotStatus()
        tableView.reloadData()
    }

    private func updateDotStatus() {
        guard DotTheme.isOn else { return }
        let phase: AgentDotStatusView.Phase
        if engine.isRunning {
            phase = engine.isWaitingForAnswer ? .waiting : .thinking
        } else {
            phase = engine.items.isEmpty ? .ready : .done
        }
        dotStatus.update(phase: phase, status: engine.isRunning ? engine.status : nil,
                         counts: .from(engine.items))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // シートを閉じたら、動いている依頼も止める（確認待ちのまま残さない）。
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            engine.stop()
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers.removeAll()
        }
    }

    private func updateTitle() {
        let mode = engine.context.mode()
        var config = UIButton.Configuration.plain()
        config.title = "エージェント"
        config.subtitle = mode.label
        config.image = UIImage(systemName: "chevron.down.circle.fill")
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        config.titleAlignment = .center
        config.baseForegroundColor = .label
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .headline)
            return outgoing
        }
        config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .caption1)
            outgoing.foregroundColor = UIColor.secondaryLabel
            return outgoing
        }
        titleButton.configuration = config
        titleButton.accessibilityLabel = "エージェント、権限: \(mode.label)"
        titleButton.menu = makeTitleMenu(current: mode)
        updateEmptyState()
    }

    private func makeTitleMenu(current: AgentPermissionMode) -> UIMenu {
        let modes = AgentPermissionMode.allCases.map { mode in
            UIAction(title: mode.label, subtitle: mode.explanation, image: UIImage(systemName: mode.symbolName),
                     state: mode == current ? .on : .off) { [weak self] _ in
                self?.choose(mode)
            }
        }
        let newChat = UIAction(title: "新しい会話", image: UIImage(systemName: "square.and.pencil"),
                               attributes: engine.isRunning || engine.items.isEmpty ? [.disabled] : []) { [weak self] _ in
            self?.engine.reset()
        }
        return UIMenu(children: [
            UIMenu(title: "任せる範囲", options: .displayInline, children: modes),
            UIMenu(options: .displayInline, children: [newChat]),
        ])
    }

    private func choose(_ mode: AgentPermissionMode) {
        AgentSettingsViewController.confirmModeChange(to: mode, from: self)
    }

    // MARK: 表示

    private func engineChanged() {
        guard isViewLoaded else { return }
        var result = engine.items.indices.map { Row.item($0) }
        if engine.isRunning && !engine.isWaitingForAnswer { result.append(.status) }
        rows = result
        tableView.reloadData()
        inputBar.isRunning = engine.isRunning
        inputBar.showsSuggestions = engine.items.isEmpty && !engine.isRunning
        // 動いている間は、下へ引いて閉じない（閉じるボタンなら止めて閉じる）。
        isModalInPresentation = engine.isRunning
        navigationController?.isModalInPresentation = engine.isRunning
        titleButton.menu = makeTitleMenu(current: engine.context.mode())
        updateEmptyState()
        updateDotStatus()
        if rows.count != lastRowCount || engine.isRunning {
            lastRowCount = rows.count
            scrollToBottom()
        }
    }

    private func updateEmptyState() {
        guard engine.items.isEmpty else {
            tableView.backgroundView = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        if !engine.context.model.isConfigured {
            config.image = UIImage(systemName: "server.rack")
            config.text = ConnectionService.ai.notReadyTitle
            config.secondaryText = ConnectionService.ai.notReadyMessage + "\n入れると、エージェントが使えます。"
            var button = UIButton.Configuration.filled()
            button.title = ConnectionsEntry.buttonTitle
            button.cornerStyle = .capsule
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.present(NoteAI.makeSettings(), animated: true)
            }
        } else {
            let mode = engine.context.mode()
            config.image = UIImage(systemName: "sparkles")
            config.text = "アプリの操作を頼む"
            config.secondaryText = "ノート・ページ・テキスト・カード・予定・フォルダの整理や作成を、エージェントが実際に操作します。\n"
                + "いまの権限:「\(mode.label)」— \(mode.explanation)\nすべての変更は履歴から元に戻せます。"
        }
        tableView.backgroundView = UIContentUnavailableView(configuration: config)
    }

    private func scrollToBottom() {
        let count = tableView.numberOfRows(inSection: 0)
        guard count > 0 else { return }
        tableView.scrollToRow(at: IndexPath(row: count - 1, section: 0), at: .bottom, animated: true)
    }

    // MARK: 送る

    private func send(_ suggestion: String? = nil) {
        let text = suggestion ?? inputBar.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !engine.isRunning else { return }
        if suggestion == nil { inputBar.text = "" }
        engine.send(text)
    }

    // MARK: 履歴・設定

    private func showHistory() {
        let controller = AgentHistoryViewController(history: engine.history, repo: engine.repo)
        controller.prepare = engine.context.prepare
        navigationController?.pushViewController(controller, animated: true)
    }

    private func showSettings() {
        navigationController?.pushViewController(AgentSettingsViewController(history: engine.history, repo: engine.repo), animated: true)
    }

    private func undo(_ historyID: String) {
        let perform: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            do {
                try self.engine.undo(historyID: historyID)
            } catch {
                self.showError(AgentEngine.message(for: error))
            }
        }
        guard engine.history.hasLaterChanges(after: historyID) else {
            perform()
            return
        }
        let alert = UIAlertController(
            title: "この変更だけを戻しますか？",
            message: "このあとにも同じノートへの変更があります。この変更だけを戻すと、あとの変更の一部も前の状態に戻ることがあります。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "元に戻す", style: .destructive) { _ in perform() })
        present(alert, animated: true)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "元に戻せませんでした", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: 表

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.row] {
        case .status:
            let cell = tableView.dequeueReusableCell(withIdentifier: AgentNoticeCell.reuseID, for: indexPath) as! AgentNoticeCell
            cell.configure(text: engine.status ?? "考えています…", isError: false, busy: true)
            return cell
        case .item(let index):
            let item = engine.items[index]
            switch item.kind {
            case .user(let text), .assistant(let text):
                let cell = tableView.dequeueReusableCell(withIdentifier: AgentBubbleCell.reuseID, for: indexPath) as! AgentBubbleCell
                if case .user = item.kind {
                    cell.configure(text: text, fromUser: true)
                } else {
                    cell.configure(text: text, fromUser: false)
                }
                return cell
            case .step(let step):
                let cell = tableView.dequeueReusableCell(withIdentifier: AgentStepCell.reuseID, for: indexPath) as! AgentStepCell
                let undone = step.historyID.flatMap { engine.history.entry($0) }?.undone ?? false
                cell.configure(step, undone: undone)
                return cell
            case .confirm(let info):
                let cell = tableView.dequeueReusableCell(withIdentifier: AgentConfirmCell.reuseID, for: indexPath) as! AgentConfirmCell
                cell.configure(info)
                let id = item.id
                cell.onAnswer = { [weak self] approve in self?.engine.answer(id, approve: approve) }
                return cell
            case .notice(let text, let isError):
                let cell = tableView.dequeueReusableCell(withIdentifier: AgentNoticeCell.reuseID, for: indexPath) as! AgentNoticeCell
                // 家のサーバーにつながらない・合言葉が違うなどは、その場から「つなぐ先」を開ける。
                let opensConnections = isError && HomeServerProblem.isConnectionMessage(text)
                cell.configure(text: text, isError: isError, busy: false,
                               actionTitle: opensConnections ? ConnectionsEntry.buttonTitle : nil)
                if opensConnections {
                    cell.onAction = { [weak self] in self?.present(ConnectionsEntry.makeSheet(), animated: true) }
                } else {
                    cell.onAction = nil
                }
                return cell
            }
        }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .item(let index) = rows[indexPath.row], engine.items.indices.contains(index) else { return nil }
        switch engine.items[index].kind {
        case .user(let text), .assistant(let text):
            return UIContextMenuConfiguration(actionProvider: { _ in
                UIMenu(children: [UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = text
                }])
            })
        case .step(let step):
            guard let historyID = step.historyID, let entry = engine.history.entry(historyID) else { return nil }
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
                var children: [UIMenuElement] = []
                if entry.canUndo {
                    children.append(UIAction(title: "元に戻す", image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                        self?.undo(historyID)
                    })
                }
                children.append(UIAction(title: "履歴を見る", image: UIImage(systemName: "clock.arrow.circlepath")) { _ in
                    self?.showHistory()
                })
                return UIMenu(children: children)
            })
        default:
            return nil
        }
    }
}
