import UIKit

/// 家のサーバーとの同期の設定（アドレス・合言葉・ルート証明書・接続の確認・最終同期・前もって保存）。
/// シートで出す: `present(HomeSyncSettingsViewController.make(controller: c), animated: true)`。
@MainActor
final class HomeSyncSettingsViewController: UITableViewController, UITextFieldDelegate {
    private enum Row {
        case address, backup, key, certificate
        case enabled
        case test, syncNow
        case lastSync, waiting, pending, error
        case prefetch, coverage, fillNow
        case realtime
    }

    private let controller: HomeSyncController
    private let addressField = UITextField()
    private let backupField = UITextField()
    private let keyField = UITextField()
    private let certificateField = UITextField()
    private let enabledSwitch = UISwitch()
    /// 変わったらすぐ受け取る（押したらすぐ当てる。つなぎ直さない）。
    private let realtimeSwitch = UISwitch()
    private var testing = false
    private var testResult: (ok: Bool, message: String)?
    private var syncing = false
    /// 端末に入っている画像の数と、まだの PDF の数（数えている間は nil）。
    private var coverage: (blobs: HomeSyncBlobCoverage, waitingPDFs: Int)?
    private var coverageTask: Task<Void, Never>?

    static func make(controller: HomeSyncController) -> UIViewController {
        UINavigationController(rootViewController: HomeSyncSettingsViewController(controller: controller))
    }

    init(controller: HomeSyncController) {
        self.controller = controller
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var sections: [[Row]] {
        var list: [[Row]] = [[.address, .backup, .key, .certificate], [.enabled], [.test]]
        var status: [Row] = [.lastSync]
        if controller.snapshot.waitingNoteCount > 0 { status.append(.waiting) }
        status.append(.pending)
        if controller.snapshot.lastError != nil { status.append(.error) }
        if controller.engine != nil { status.append(.syncNow) }
        list.append(status)
        list.append(controller.engine == nil ? [.prefetch] : [.prefetch, .coverage, .fillNow])
        list.append([.realtime])
        return list
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "家のサーバーと同期"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        let save = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in self?.save() })
        save.style = .done
        navigationItem.rightBarButtonItem = save
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.keyboardDismissMode = .interactive

        let config = controller.config
        // 空の欄は組み込みの値を使う（値そのものは出さず、そう書くだけ）。
        let builtIn = controller.builtIn
        setUp(addressField, placeholder: HomeServerDefaults.fieldPlaceholder(
            builtIn.hasAddress, otherwise: "https://…（例: 家の LAN のアドレス）"), text: config.cleanAddresses.first)
        setUp(backupField, placeholder: HomeServerDefaults.fieldPlaceholder(
            builtIn.knownURLs.count > 1, otherwise: "予備（任意: VPN などのアドレス）"),
              text: config.cleanAddresses.dropFirst().joined(separator: ", "))
        for field in [addressField, backupField] {
            field.keyboardType = .URL
            field.textContentType = .URL
        }
        setUp(keyField, placeholder: HomeServerDefaults.fieldPlaceholder(builtIn.hasSyncKey, otherwise: "合言葉"),
              text: controller.savedSyncKey)
        keyField.isSecureTextEntry = true
        keyField.textContentType = .password
        setUp(certificateField, placeholder: HomeServerDefaults.fieldPlaceholder(
            builtIn.hasCertificate, otherwise: "任意: -----BEGIN CERTIFICATE-----…"), text: config.rootCertificatePEM)
        addressField.accessibilityIdentifier = "homeSyncAddress"
        keyField.accessibilityIdentifier = "homeSyncKey"
        enabledSwitch.isOn = config.enabled
        realtimeSwitch.isOn = config.realtime
        realtimeSwitch.accessibilityIdentifier = "homeSyncRealtime"
        realtimeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.controller.setRealtimeEnabled(self.realtimeSwitch.isOn)
        }, for: .valueChanged)

        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged),
                                               name: .homeSyncStatusDidChange, object: controller)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        watchCoverage()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        coverageTask?.cancel()
        coverageTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// 端末に入った数を、この画面を出している間だけ数え直す。まだ入れている途中は、画面が消えないようにする
    /// （画面が消えるとアプリが止まり、取るのも止まるため）。
    private func watchCoverage() {
        coverageTask?.cancel()
        coverageTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let controller = self?.controller else { return }
                let now = await controller.offlineCoverage()
                guard let self, !Task.isCancelled else { return }
                let changed = now?.blobs != self.coverage?.blobs || now?.waitingPDFs != self.coverage?.waitingPDFs
                self.coverage = now
                UIApplication.shared.isIdleTimerDisabled = self.isFilling
                if changed { self.statusChanged() }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// まだ手元に無い物があり、取れる条件もそろっているか。
    private var isFilling: Bool {
        guard let coverage, controller.prefetchHold == nil else { return false }
        return !coverage.blobs.isComplete || coverage.waitingPDFs > 0
    }

    private var coverageText: String {
        guard let coverage else { return "数えています…" }
        var text = coverage.blobs.isComplete ? "全部入っています" : "\(coverage.blobs.stored) / \(coverage.blobs.total)枚"
        if coverage.waitingPDFs > 0 { text += "・PDF あと\(coverage.waitingPDFs)冊" }
        return text
    }

    /// 前もって保存の説明。止まっている時は、その理由。
    private var prefetchFooter: String {
        let base = "ページの画像と文字の配置と PDF を、開く前に手元へ入れておきます。入った物は、ネットにつながらなくても開けます。"
        switch controller.prefetchHold {
        case nil: return isFilling ? base + "入れ終わるまで、この画面を開いたままにすると早く終わります。" : base
        case .off: return base
        case .needsWiFi: return base + "今は Wi-Fi につながっていないので、待っています。"
        case .needsCharging: return base + "今は充電していないので、待っています。"
        case .lowPower: return base + "低電力モードの間は、充電中だけ入れます。"
        case .noSpace: return base + "端末の空きが2GBより少ないので、止めています。"
        }
    }

    @objc private func statusChanged() {
        // 入力中の欄があるときは、表を作り直さない（打っている文字が消えないように）。
        guard ![addressField, backupField, keyField, certificateField].contains(where: \.isFirstResponder) else { return }
        tableView.reloadData()
    }

    private func setUp(_ field: UITextField, placeholder: String, text: String?) {
        field.placeholder = placeholder
        field.text = text
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.delegate = self
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    /// 入っているアドレス（主・予備の順）。
    private var enteredAddresses: [String] {
        let backups = (backupField.text ?? "").split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
        return URLSessionHomeTransport.cleanAddresses([addressField.text ?? ""] + backups)
    }

    private var enteredKey: String { (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        view.endEditing(true)
        let invalid = enteredAddresses.first { !HomeSyncConfig.isValidAddress($0) }
        if let invalid {
            testResult = (false, "アドレスの形が正しくありません: \(invalid)（https:// から入れてください）")
            tableView.reloadData()
            return
        }
        var config = controller.config
        config.addresses = enteredAddresses
        config.rootCertificatePEM = certificateField.text ?? ""
        config.enabled = enabledSwitch.isOn
        controller.reconfigure(config, syncKey: enteredKey)
        dismiss(animated: true)
    }

    private func test() {
        guard !testing else { return }
        view.endEditing(true)
        testing = true
        testResult = nil
        tableView.reloadData()
        // 空の欄は、同期で使うのと同じく組み込みの値で確かめる。
        let builtIn = controller.builtIn
        let addresses = builtIn.addresses(saved: enteredAddresses)
        let pem = builtIn.certificates(saved: certificateField.text ?? "")
        let key = builtIn.effectiveSyncKey(saved: enteredKey)
        Task { [weak self] in
            let result = await HomeSyncController.testConnection(addresses: addresses, rootCertificatePEM: pem, syncKey: key)
            guard let self else { return }
            self.testing = false
            self.testResult = result
            self.tableView.reloadData()
        }
    }

    private func syncNow() {
        guard !syncing else { return }
        syncing = true
        tableView.reloadData()
        Task { [weak self] in
            await self?.controller.syncNow(asked: true)
            guard let self else { return }
            self.syncing = false
            self.tableView.reloadData()
        }
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section].first {
        case .address: "接続"
        case .lastSync: "同期の様子"
        case .prefetch: "オフラインで使う"
        case .realtime: "ほかの端末の変更"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section].first {
        case .address:
            "ふだんは設定の「つなぐ先」で入れます。ここは、同期だけ別の値を使うときの画面です。"
                + "アドレスと合言葉は、この端末だけに保存します（合言葉はキーチェーン）。証明書は、端末にルート証明書を入れていないときだけ貼り付けます。"
                + (controller.builtIn.isEmpty ? "" : "空の欄は、アプリに組み込んだ値を使います（欄を空にすると組み込みの値に戻ります）。")
        case .test:
            testing ? "確かめています…" : testResult?.message
        case .prefetch:
            prefetchFooter
        case .realtime:
            "オンにすると、ほかの端末が書いたらすぐに受け取ります（家のサーバーの realtime）。"
                + "サーバーの設定によってはつながりません。その時も、今までどおり数十秒おきに受け取ります。"
        default:
            nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none
        cell.contentView.subviews.filter { $0 is UITextField }.forEach { $0.removeFromSuperview() }
        var content = UIListContentConfiguration.valueCell()
        let snapshot = controller.snapshot
        switch sections[indexPath.section][indexPath.row] {
        case .address: return fieldCell(cell, label: "アドレス", field: addressField)
        case .backup: return fieldCell(cell, label: "予備", field: backupField)
        case .key: return fieldCell(cell, label: "合言葉", field: keyField)
        case .certificate: return fieldCell(cell, label: "証明書", field: certificateField)
        case .enabled:
            content = .cell()
            content.text = "同期を使う"
            cell.accessoryView = enabledSwitch
        case .test:
            content = .cell()
            content.text = testing ? "確かめています…" : "接続を確かめる"
            content.textProperties.color = .tintColor
            if let result = testResult, !testing {
                content.image = UIImage(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                content.imageProperties.tintColor = result.ok ? .systemGreen : .systemOrange
            }
            cell.selectionStyle = .default
        case .syncNow:
            content = .cell()
            content.text = syncing || snapshot.busy ? "同期しています…" : "今すぐ同期"
            content.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .lastSync:
            content.text = "最終同期"
            if controller.engine == nil {
                content.secondaryText = controller.isConfigured ? "準備中" : "未設定"
            } else if let last = snapshot.lastSyncAt {
                content.secondaryText = last.formatted(date: .abbreviated, time: .standard)
            } else {
                content.secondaryText = snapshot.busy ? "同期しています…" : "まだ同期していません"
            }
        case .waiting:
            content.text = "受け取り待ち"
            content.secondaryText = "ノート \(snapshot.waitingNoteCount)冊"
        case .pending:
            content.text = "未送信"
            var text = "\(snapshot.pendingPushCount)件"
            if snapshot.pushErrorCount > 0 { text += "（うち送信失敗 \(snapshot.pushErrorCount)件）" }
            content.secondaryText = text
        case .error:
            content = .subtitleCell()
            let situation = HomeNetworkMonitor.shared.situation
            if situation.isOffline || situation.isCellularWithoutVPN {
                // 家のサーバーに届かない間は、端末にためて静かに待つ（ネットが変わったら自動で送る）。
                content.text = "つながるのを待っています"
                content.secondaryText = (situation.isOffline ? "ネットにつながっていません。" : "モバイル回線なので、家のサーバーに届きません。")
                    + "変更は端末にためてあり、家のWi-FiかWireGuard（VPN）につながったら自動で送ります。"
                content.secondaryTextProperties.color = .secondaryLabel
                content.image = UIImage(systemName: "wifi.slash")
                content.imageProperties.tintColor = .secondaryLabel
            } else {
                content.text = "エラー"
                content.secondaryText = snapshot.lastError
                content.secondaryTextProperties.color = .systemOrange
                content.image = UIImage(systemName: "exclamationmark.triangle.fill")
                content.imageProperties.tintColor = .systemOrange
            }
        case .prefetch:
            content.text = "前もって保存"
            content.secondaryText = controller.config.prefetch.label
            let button = UIButton(type: .system)
            var configuration = LiquidGlass.plain()
            configuration.title = controller.config.prefetch.label
            configuration.image = UIImage(systemName: "chevron.up.chevron.down")
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 4
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
            button.configuration = configuration
            button.menu = UIMenu(children: HomeSyncPrefetchMode.allCases.map { mode in
                UIAction(title: mode.label, state: mode == controller.config.prefetch ? .on : .off) { [weak self] _ in
                    self?.controller.setPrefetchMode(mode)
                    self?.tableView.reloadData()
                }
            })
            button.showsMenuAsPrimaryAction = true
            button.sizeToFit()
            content.secondaryText = nil
            cell.accessoryView = button
        case .coverage:
            content.text = "端末に入っている分"
            content.secondaryText = coverageText
        case .fillNow:
            content = .cell()
            content.text = isFilling ? "入れています…" : "今すぐ入れる"
            content.textProperties.color = controller.prefetchHold == nil ? .tintColor : .secondaryLabel
            cell.selectionStyle = .default
        case .realtime:
            content = .cell()
            content.text = "すぐに受け取る"
            cell.accessoryView = realtimeSwitch
        }
        cell.contentConfiguration = content
        return cell
    }

    private func fieldCell(_ cell: UITableViewCell, label: String, field: UITextField) -> UITableViewCell {
        var content = UIListContentConfiguration.cell()
        content.text = label
        cell.contentConfiguration = content
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 110),
            field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section][indexPath.row] {
        case .test: test()
        case .syncNow: syncNow()
        case .fillNow:
            controller.prefetchIfAllowed(force: true)
            watchCoverage()
        default: break
        }
    }
}
