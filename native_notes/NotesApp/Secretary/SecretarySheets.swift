import UIKit

/// 承認待ちの一覧（今のアプリの _ApprovalsSheet）。OK / やめる は、確認のあとで付ける。
@MainActor
final class SecretaryApprovalsViewController: UITableViewController {
    private let service: SecretaryService
    private var items: [SecretaryApproval] = []

    init(service: SecretaryService) {
        self.service = service
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "text")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "buttons")
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: SecretaryService.didChange, object: nil)
        reload()
    }

    @objc private func reload() {
        items = service.pendingApprovals().filter { !$0.isConnectorLogin }
        title = "承認待ち \(items.count)件"
        tableView.reloadData()
        if items.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "checkmark.seal")
            config.text = "承認待ちはありません"
            tableView.backgroundView = UIContentUnavailableView(configuration: config)
        } else {
            tableView.backgroundView = nil
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { items.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        items[section].kind.isEmpty ? nil : items[section].kind
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let a = items[indexPath.section]
        let cell = tableView.dequeueReusableCell(withIdentifier: indexPath.row == 0 ? "text" : "buttons", for: indexPath)
        if indexPath.row == 0 {
            var c = UIListContentConfiguration.subtitleCell()
            c.text = a.title
            c.textProperties.font = .preferredFont(forTextStyle: .headline)
            c.secondaryText = a.detail.isEmpty ? nil : a.detail
            c.secondaryTextProperties.color = .secondaryLabel
            c.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = c
            cell.selectionStyle = .none
        } else {
            let no = SecretaryStyle.button("やめる", prominent: false) { [weak self] in self?.confirm(a, ok: false) }
            let ok = SecretaryStyle.button("OK", prominent: true) { [weak self] in self?.confirm(a, ok: true) }
            let row = SecretaryStyle.hstack([no, ok], spacing: 10, alignment: .fill)
            row.distribution = .fillEqually
            row.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.subviews.forEach { $0.removeFromSuperview() }
            cell.contentView.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
                row.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            ])
            cell.selectionStyle = .none
        }
        return cell
    }

    private func confirm(_ a: SecretaryApproval, ok: Bool) {
        let alert = UIAlertController(
            title: ok ? "OKにしますか？" : "やめますか？",
            message: ok ? "「\(a.title)」を、秘書が実行します。" : "「\(a.title)」は実行しません。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: ok ? "OK" : "やめる", style: ok ? .default : .destructive) { [weak self] _ in
            guard let self else { return }
            Task { await self.service.decide(a.id, ok: ok) }
        })
        alert.preferredAction = alert.actions.last
        present(alert, animated: true)
    }
}

/// 秘書のサーバーの設定（場所・合言葉は本人が入れる。既定は空）。秘書ボタンを出すか。
@MainActor
final class SecretarySettingsViewController: UITableViewController, UITextFieldDelegate {
    private let environment: SecretaryEnvironment
    private let urlField = UITextField()
    private let keyField = UITextField()
    private let dockSwitch = UISwitch()
    private let autoRunSwitch = UISwitch()

    init(environment: SecretaryEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "秘書のサーバー"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "field")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "switch")
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in self?.save() })

        urlField.placeholder = "https://"
        urlField.text = SecretaryConnectionSettings.serverURL
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.clearButtonMode = .whileEditing
        urlField.textContentType = .URL
        urlField.delegate = self

        keyField.placeholder = "合言葉"
        keyField.text = SecretaryConnectionSettings.passphrase
        keyField.isSecureTextEntry = true
        keyField.autocapitalizationType = .none
        keyField.autocorrectionType = .no
        keyField.clearButtonMode = .whileEditing
        keyField.textContentType = .password
        keyField.delegate = self

        dockSwitch.isOn = SecretaryDockButton.enabled
        dockSwitch.addAction(UIAction { [weak self] _ in
            SecretaryDockButton.enabled = self?.dockSwitch.isOn ?? true
        }, for: .valueChanged)
        autoRunSwitch.isOn = SecretaryAutoRunSettings.shared.enabled
        autoRunSwitch.addAction(UIAction { [weak self] _ in
            SecretaryAutoRunSettings.shared.enabled = self?.autoRunSwitch.isOn ?? true
        }, for: .valueChanged)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["つなぎ先", "表示", "Duet・秘書の操作"][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return "ふだんは設定の「つなぐ先」で入れます（同期と同じサーバーと「合言葉」）。ここは、秘書だけ別の値を使うときの欄です。"
                + "秘書とのやりとり（会話・承認・依頼）は、ここに入れたサーバーを通ります。空のままなら、端末の中の写しだけを見られます。合言葉はキーチェーンに保存します。この端末の名前: \(SecretaryConnectionSettings.deviceID)"
        }
        if section == 1 { return "画面の右下に秘書のボタンを出します。" }
        return "Duetや秘書に頼んだ変更（ノート・カード・予定など）を、「実行」を押さなくても動かします。変える前の版を毎回残し、"
            + "画面の知らせの「元に戻す」か、秘書の画面の「秘書がやったこと」から戻せます。"
            + "前の版を残せない変更と、ロックしたノートの変更は、これまでどおり確かめます。切ると、毎回確かめます。この端末だけの設定です。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section > 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "switch", for: indexPath)
            cell.selectionStyle = .none
            var c = UIListContentConfiguration.valueCell()
            c.text = indexPath.section == 1 ? "秘書のボタンを表示" : "確認なしで実行"
            cell.contentConfiguration = c
            cell.accessoryView = indexPath.section == 1 ? dockSwitch : autoRunSwitch
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: indexPath)
        cell.selectionStyle = .none
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let field = indexPath.row == 0 ? urlField : keyField
        let title = SecretaryStyle.label(indexPath.row == 0 ? "サーバー" : "合言葉", style: .body)
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        let row = SecretaryStyle.hstack([title, field], spacing: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
        ])
        return cell
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === urlField { keyField.becomeFirstResponder() } else { save() }
        return true
    }

    private func save() {
        let url = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.isEmpty && SecretaryConnectionSettings.validURL(url) == nil {
            let alert = UIAlertController(title: "サーバーの場所が正しくありません", message: "https:// で始まる場所を入れてください。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        SecretaryConnectionSettings.serverURL = url
        SecretaryConnectionSettings.passphrase = keyField.text ?? ""
        environment.reconnect()
        view.endEditing(true)
        navigationController?.popViewController(animated: true)
    }
}
