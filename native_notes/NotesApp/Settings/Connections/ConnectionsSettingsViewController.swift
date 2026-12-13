import UIKit

// 「つなぐ先（家のサーバー）」の画面。設定アプリのような角丸のリスト。
//
// 上: 家のサーバー（共通のアドレス・予備・合言葉・AIの合言葉・証明書）と「接続を確かめる」。
// 下: 機能ごと（同期・AI・秘書・朝の音声/Podcast）の様子。開くと「共通の設定を使う」の切り替えと、
//     個別に入れるための今までの画面（詳細）がある。
// 書いたら（欄を離れたら）すぐ保存し、共通の設定を使う機能へ配って、同期と秘書はつなぎ直す。
// 合言葉は「•」で出し、目のボタンを押した間だけ見せる。記録（print など）には出さない。

/// 保存のあとのつなぎ直し（同期は設定を読み直し、秘書は通り道を作り直す。AI と朝の音声は使うたびに読む）。
@MainActor
enum ConnectionReconnector {
    static func reconnect(_ changed: Set<ConnectionService>) {
        guard let services = AppServices.shared else { return }
        if changed.contains(.sync) {
            services.sync.reconfigure(HomeSyncConfig.load(), syncKey: nil)
        }
        if changed.contains(.secretary) {
            services.secretary.reconnect()
        }
    }
}

/// 合言葉の欄（「•」で出す。右の目のボタンで見せる・隠す）。
@MainActor
enum ConnectionFields {
    static func plain(placeholder: String, identifier: String) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textAlignment = .natural
        field.accessibilityIdentifier = identifier
        return field
    }

    static func address(placeholder: String, identifier: String) -> UITextField {
        let field = plain(placeholder: placeholder, identifier: identifier)
        field.keyboardType = .URL
        field.textContentType = .URL
        return field
    }

    static func secret(placeholder: String, identifier: String, label: String) -> UITextField {
        let field = plain(placeholder: placeholder, identifier: identifier)
        field.isSecureTextEntry = true
        field.textContentType = .password
        field.clearButtonMode = .never
        field.accessibilityLabel = label
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "eye")
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 0)
        button.configuration = configuration
        button.accessibilityLabel = "\(label)を表示"
        button.addAction(UIAction { [weak field, weak button] _ in
            guard let field, let button else { return }
            let text = field.text
            field.isSecureTextEntry.toggle()
            field.text = text  // 切り替えのあとに打つと消える問題を避ける
            button.configuration?.image = UIImage(systemName: field.isSecureTextEntry ? "eye" : "eye.slash")
            button.accessibilityLabel = field.isSecureTextEntry ? "\(label)を表示" : "\(label)を隠す"
        }, for: .primaryActionTriggered)
        button.sizeToFit()
        field.rightView = button
        field.rightViewMode = .always
        return field
    }

    /// 左に名前、右に欄を置いた行（大きな文字でも崩れない）。
    static func cell(label: String, field: UITextField) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let title = UILabel()
        title.text = label
        title.font = .preferredFont(forTextStyle: .body)
        title.adjustsFontForContentSizeCategory = true
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [title, field])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            title.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
            row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            row.topAnchor.constraint(equalTo: margins.topAnchor),
            row.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
        ])
        return cell
    }

    /// 設定アプリと同じ、色の角丸の中に白い記号。
    static func icon(_ symbol: String, color: UIColor) -> UIImage {
        let size = CGSize(width: 29, height: 29)
        return UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            if let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                glyph.draw(at: CGPoint(x: (size.width - glyph.size.width) / 2, y: (size.height - glyph.size.height) / 2))
            }
        }
    }

    static func color(_ service: ConnectionService) -> UIColor {
        switch service {
        case .sync: .systemTeal
        case .ai: .systemPurple
        case .secretary: .systemIndigo
        case .homeServer: .systemOrange
        }
    }

    /// ✓/✕ の印（確かめた結果）。確かめている間はくるくる。
    static func resultAccessory(checking: Bool, result: ConnectionCheckResult?) -> UIView? {
        if checking {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            return spinner
        }
        guard let result else { return nil }
        let image = UIImageView(image: UIImage(systemName: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill"))
        image.tintColor = result.ok ? .systemGreen : .systemRed
        image.accessibilityLabel = result.ok ? "つながりました" : "つながりません"
        return image
    }

    /// 印の右に「>」を足す（accessoryView を使うと「>」が消えるため）。
    static func withChevron(_ mark: UIView) -> UIView {
        let chevron = UIImageView(image: UIImage(systemName: "chevron.forward",
                                                 withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)))
        chevron.tintColor = .tertiaryLabel
        let stack = UIStackView(arrangedSubviews: [mark, chevron])
        stack.axis = .horizontal
        stack.spacing = 10
        stack.alignment = .center
        stack.frame = CGRect(origin: .zero, size: stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        return stack
    }
}

/// 閉じたら知らせるナビゲーション（今までの設定の画面はシートで出し、自分で閉じるため）。
final class ConnectionDetailNavigationController: UINavigationController {
    var onClose: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            let close = onClose
            onClose = nil
            close?()
        }
    }
}

/// 「つなぐ先（家のサーバー）」の画面。
@MainActor
final class ConnectionsSettingsViewController: UITableViewController, UITextFieldDelegate {
    private enum Section: Int, CaseIterable {
        case server, check, services
    }

    private enum ServerRow: Int, CaseIterable {
        case address, backup, serverKey, aiToken, certificate
    }

    private let store: ConnectionSettingsStore
    private var settings: ConnectionSettings
    private var results: [ConnectionService: ConnectionCheckResult] = [:]
    private var checking: Set<ConnectionService> = []
    private var errorText: String?

    private let addressField = ConnectionFields.address(placeholder: "https://…", identifier: "connectionsAddress")
    private let backupField = ConnectionFields.address(placeholder: "任意（VPN などのアドレス）", identifier: "connectionsBackup")
    private let serverKeyField = ConnectionFields.secret(placeholder: "未設定", identifier: "connectionsServerKey", label: "合言葉")
    private let aiTokenField = ConnectionFields.secret(placeholder: "未設定", identifier: "connectionsAIToken", label: "AIの合言葉")
    private lazy var fieldCells: [ServerRow: UITableViewCell] = [
        .address: ConnectionFields.cell(label: "アドレス", field: addressField),
        .backup: ConnectionFields.cell(label: "予備", field: backupField),
        .serverKey: ConnectionFields.cell(label: "合言葉", field: serverKeyField),
        .aiToken: ConnectionFields.cell(label: "AIの合言葉", field: aiTokenField),
    ]

    /// シートで出すとき（ナビゲーション付き）。設定の中から出すなら `ConnectionsSettingsViewController()` を push。
    static func make() -> UIViewController {
        let navigation = UINavigationController(rootViewController: ConnectionsSettingsViewController())
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }

    init(store: ConnectionSettingsStore = ConnectionSettingsStore()) {
        self.store = store
        settings = store.load()
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "つなぐ先"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.keyboardDismissMode = .interactive
        if navigationController?.viewControllers.first === self, presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.view.endEditing(true)
                self?.dismiss(animated: true)
            })
        }
        for field in [addressField, backupField, serverKeyField, aiTokenField] {
            field.delegate = self
        }
        // 空の欄は組み込みの値を使う（秘書は使わない）。値そのものは出さず、そう書くだけ。
        let builtIn = HomeServerDefaults.bundled
        addressField.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasAddress, otherwise: "https://…")
        backupField.placeholder = HomeServerDefaults.fieldPlaceholder(
            builtIn.knownURLs.count > 1, otherwise: "任意（VPN などのアドレス）")
        serverKeyField.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasSyncKey, otherwise: "未設定")
        aiTokenField.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasAIToken, otherwise: "未設定")
        adoptExistingValuesIfNeeded()
        fillFields()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromStore()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        view.endEditing(true)
    }

    /// 初めて開いたとき: 今までの画面で入れた値から作った共通の設定を保存し、共通にした機能の空いている欄を埋める
    /// （共通になるのは、値が空か同じ機能だけ。違う値の機能は個別のまま触らない）。
    private func adoptExistingValuesIfNeeded() {
        guard !store.hasSavedShared else { return }
        let changed = store.save(settings)
        ConnectionReconnector.reconnect(changed)
        settings = store.load()
    }

    private func fillFields() {
        addressField.text = settings.shared.address
        backupField.text = settings.shared.backupAddress
        serverKeyField.text = settings.shared.serverKey
        aiTokenField.text = settings.shared.aiToken
    }

    /// 詳細の画面から戻ったときなど。入力中の欄があれば、欄はそのまま。
    private func reloadFromStore() {
        settings = store.load()
        let editing = [addressField, backupField, serverKeyField, aiTokenField].contains(where: \.isFirstResponder)
        if !editing { fillFields() }
        tableView.reloadData()
    }

    // MARK: 保存

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        commit()
    }

    /// 欄の値で共通の設定を保存する。アドレスの形が違えば保存しない。保存できたら true。
    @discardableResult
    private func commit() -> Bool {
        var shared = settings.shared
        shared.address = addressField.text ?? ""
        shared.backupAddress = backupField.text ?? ""
        shared.serverKey = serverKeyField.text ?? ""
        shared.aiToken = aiTokenField.text ?? ""
        if let invalid = shared.invalidAddress {
            errorText = "アドレスの形が正しくありません（\(invalid)）。https:// から入れてください。まだ保存していません。"
            reloadFooters()
            return false
        }
        errorText = nil
        guard shared.normalized != settings.shared.normalized else {
            reloadFooters()
            return true
        }
        settings.shared = shared
        let changed = store.save(settings)
        ConnectionReconnector.reconnect(changed)
        settings = store.load()
        results = [:]
        reloadFooters()
        tableView.reloadSections(IndexSet(integer: Section.services.rawValue), with: .none)
        return true
    }

    /// 欄を作り直さずに、説明の文だけ書き直す。
    private func reloadFooters() {
        UIView.performWithoutAnimation {
            tableView.beginUpdates()
            for section in Section.allCases {
                tableView.footerView(forSection: section.rawValue)?.textLabel?.text =
                    self.tableView(tableView, titleForFooterInSection: section.rawValue)
                tableView.footerView(forSection: section.rawValue)?.textLabel?.sizeToFit()
            }
            tableView.endUpdates()
        }
    }

    private func editCertificate() {
        view.endEditing(true)
        let editor = ConnectionCertificateViewController(text: settings.shared.rootCertificatePEM) { [weak self] text in
            guard let self else { return }
            self.settings.shared.rootCertificatePEM = text
            let changed = self.store.save(self.settings)
            ConnectionReconnector.reconnect(changed)
            self.settings = self.store.load()
            self.results = [:]
            self.tableView.reloadData()
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    // MARK: 確かめる

    private func checkAll() {
        view.endEditing(true)
        guard commit(), checking.isEmpty else { return }
        results = [:]
        for service in ConnectionService.allCases {
            checking.insert(service)
            let values = settings.valuesInUse(for: service)
            Task { [weak self] in
                let result = await ConnectionChecker.check(service, values: values)
                guard let self else { return }
                self.results[service] = result
                self.checking.remove(service)
                self.reloadServiceRow(service)
                if self.checking.isEmpty {
                    self.tableView.reloadSections(IndexSet(integer: Section.check.rawValue), with: .none)
                }
            }
        }
        tableView.reloadSections(IndexSet([Section.check.rawValue, Section.services.rawValue]), with: .none)
    }

    private func reloadServiceRow(_ service: ConnectionService) {
        guard let row = ConnectionService.allCases.firstIndex(of: service) else { return }
        tableView.reloadRows(at: [IndexPath(row: row, section: Section.services.rawValue)], with: .none)
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .server: ServerRow.allCases.count
        case .check: 1
        case .services: ConnectionService.allCases.count
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .server: "家のサーバー"
        case .services: "使う機能"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .server:
            var text = "ここに入れたアドレスと合言葉を、「共通の設定」にした機能がみんな使います。"
                + "「合言葉」は同期・秘書・朝の音声に、「AIの合言葉」はAIとPodcastに使います。"
                + "合言葉はこの端末のキーチェーンにだけ保存し、目のボタンを押した時だけ見えます。"
            if !HomeServerDefaults.bundled.isEmpty {
                text += "空の欄は、アプリに組み込んだ値を使います（秘書を除く。欄を空にすると組み込みの値に戻ります）。"
            }
            if let errorText { text = errorText + "\n\n" + text }
            return text
        case .check:
            if !checking.isEmpty { return "確かめています…" }
            guard !results.isEmpty else { return "家のWi-FiかVPNにつながっている時に押してください。" }
            let ok = results.values.filter(\.ok).count
            return "\(results.count)つのうち\(ok)つがつながりました。✕の機能は、開くと理由が見られます。"
        case .services:
            return "機能ごとに別のサーバーや合言葉を使いたいときは、その機能を開いて「共通の設定を使う」を切り、詳細で入れてください。"
        case nil:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .server:
            let row = ServerRow(rawValue: indexPath.row) ?? .address
            if let cell = fieldCells[row] { return cell }
            let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            var content = UIListContentConfiguration.valueCell()
            content.text = "ルート証明書"
            content.secondaryText = settings.shared.rootCertificatePEM.isEmpty
                ? (HomeServerDefaults.bundled.hasCertificate ? "組み込み" : "なし") : "あり"
            cell.contentConfiguration = content
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "connectionsCertificate"
            return cell
        case .check:
            let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            var content = UIListContentConfiguration.cell()
            content.text = checking.isEmpty ? "接続を確かめる" : "確かめています…"
            content.textProperties.color = checking.isEmpty ? .tintColor : .secondaryLabel
            cell.contentConfiguration = content
            cell.accessoryType = .none
            cell.accessoryView = checking.isEmpty ? nil : ConnectionFields.resultAccessory(checking: true, result: nil)
            cell.selectionStyle = checking.isEmpty ? .default : .none
            cell.accessibilityIdentifier = "connectionsCheck"
            return cell
        case .services, nil:
            let service = ConnectionService.allCases[indexPath.row]
            let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            var content = UIListContentConfiguration.subtitleCell()
            content.text = service.title
            content.secondaryText = statusLine(service)
            content.secondaryTextProperties.color = results[service]?.ok == false ? .systemRed : .secondaryLabel
            content.image = ConnectionFields.icon(service.symbol, color: ConnectionFields.color(service))
            cell.contentConfiguration = content
            let mark = ConnectionFields.resultAccessory(checking: checking.contains(service), result: results[service])
            cell.accessoryView = mark.map { ConnectionFields.withChevron($0) }
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "connectionsService.\(service.rawValue)"
            return cell
        }
    }

    /// 「共通の設定 · つながりました」など。
    private func statusLine(_ service: ConnectionService) -> String {
        var parts = [settings.mode(for: service).label]
        let missing = settings.missing(for: service, builtIn: .bundled)
        if settings.isOutOfSync(service) {
            parts.append("ほかの画面で別の値が入っています")
        } else if let result = results[service] {
            parts.append(result.message)
        } else if !missing.isEmpty {
            parts.append(missing.joined(separator: "・") + "がありません")
        }
        return parts.joined(separator: " · ")
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        switch Section(rawValue: indexPath.section) {
        case .server: indexPath.row == ServerRow.certificate.rawValue
        case .check: checking.isEmpty
        default: true
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .server:
            if indexPath.row == ServerRow.certificate.rawValue { editCertificate() }
        case .check:
            checkAll()
        case .services:
            view.endEditing(true)
            let service = ConnectionService.allCases[indexPath.row]
            let detail = ConnectionServiceViewController(service: service, store: store, result: results[service])
            navigationController?.pushViewController(detail, animated: true)
        case nil:
            break
        }
    }
}

/// 1つの機能の画面（共通の設定を使うか・今使っている値・個別の設定の画面・確かめる）。
@MainActor
final class ConnectionServiceViewController: UITableViewController {
    private enum Row {
        case useShared, resync
        case address, backup, serverKey, aiToken, certificate
        case editCustom
        case check
    }

    private let service: ConnectionService
    private let store: ConnectionSettingsStore
    private var settings: ConnectionSettings
    private var result: ConnectionCheckResult?
    private var checking = false
    private let sharedSwitch = UISwitch()
    /// 空の欄に使う組み込みの値（秘書は使わない）。
    private var builtIn: HomeServerDefaults { service == .secretary ? .empty : .bundled }

    init(service: ConnectionService, store: ConnectionSettingsStore, result: ConnectionCheckResult?) {
        self.service = service
        self.store = store
        self.result = result
        settings = store.load()
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var sections: [[Row]] {
        var values: [Row] = [.address]
        if service.usesBackupAddress { values.append(.backup) }
        if service.usesServerKey { values.append(.serverKey) }
        if service.usesAIToken { values.append(.aiToken) }
        if service.usesCertificate { values.append(.certificate) }
        let top: [Row] = settings.isOutOfSync(service) ? [.useShared, .resync] : [.useShared]
        return [top, values, [.editCustom], [.check]]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = service.title
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        sharedSwitch.accessibilityIdentifier = "connectionsUseShared.\(service.rawValue)"
        sharedSwitch.addAction(UIAction { [weak self] _ in self?.sharedSwitchChanged() }, for: .valueChanged)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        settings = store.load()
        sharedSwitch.isOn = settings.mode(for: service) == .shared
        tableView.reloadData()
    }

    // MARK: 切り替え

    private func sharedSwitchChanged() {
        if sharedSwitch.isOn {
            let mine = (settings.stored[service] ?? ConnectionValues()).limited(to: service)
            let common = settings.shared.limited(to: service)
            if mine.address.isEmpty || mine == common {
                setMode(.shared)
                return
            }
            let alert = UIAlertController(
                title: "共通の設定に切り替えますか？",
                message: "\(service.title)だけに入れていたアドレスと合言葉は、共通の設定で置き換わります。",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { [weak self] _ in
                self?.sharedSwitch.setOn(false, animated: true)
            })
            alert.addAction(UIAlertAction(title: "切り替える", style: .default) { [weak self] _ in
                self?.setMode(.shared)
            })
            present(alert, animated: true)
        } else {
            setMode(.custom)
        }
    }

    /// 今この機能が本当に使っている値（ほかの画面で書き換えられていれば、その値）。
    private var valuesInUse: ConnectionValues { settings.valuesInUse(for: service) }

    /// ほかの画面で書き換えられた値を、共通の値に戻す。
    private func resync() {
        let changed = store.save(settings)
        ConnectionReconnector.reconnect(changed)
        result = nil
        reload()
    }

    private func setMode(_ mode: ConnectionMode) {
        settings.modes[service] = mode
        let changed = store.save(settings)
        ConnectionReconnector.reconnect(changed)
        result = nil
        reload()
    }

    // MARK: 詳細（今までの画面）

    private func openCustomScreen() {
        switch service {
        case .sync:
            guard let sync = AppServices.shared?.sync else { return }
            presentDetail(HomeSyncSettingsViewController(controller: sync))
        case .ai:
            presentDetail(AISettingsViewController())
        case .secretary:
            guard let environment = AppServices.shared?.secretary else { return }
            navigationController?.pushViewController(SecretarySettingsViewController(environment: environment), animated: true)
        case .homeServer:
            navigationController?.pushViewController(HomeServerSettingsViewController(), animated: true)
        }
    }

    /// 自分で閉じる画面（保存・キャンセルで dismiss する）はシートで出し、閉じたら読み直す。
    private func presentDetail(_ controller: UIViewController) {
        let navigation = ConnectionDetailNavigationController(rootViewController: controller)
        navigation.onClose = { [weak self] in
            self?.result = nil
            self?.reload()
        }
        present(navigation, animated: true)
    }

    private var canOpenCustomScreen: Bool {
        guard settings.mode(for: service) == .custom else { return false }
        switch service {
        case .sync, .secretary: return AppServices.shared != nil
        case .ai, .homeServer: return true
        }
    }

    // MARK: 確かめる

    private func check() {
        guard !checking else { return }
        checking = true
        result = nil
        tableView.reloadData()
        let values = valuesInUse
        let service = self.service
        Task { [weak self] in
            let outcome = await ConnectionChecker.check(service, values: values)
            guard let self else { return }
            self.checking = false
            self.result = outcome
            self.tableView.reloadData()
        }
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "今使っている値" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section].first {
        case .useShared:
            var text = service.purpose + "。オンにすると「つなぐ先」の家のサーバーの値を使います。"
            if settings.isOutOfSync(service) {
                text += "\n今は、ほかの画面で入れた別の値が使われています。共通の値にそろえるには「共通の値にそろえる」を押してください。"
            }
            return text
        case .editCustom:
            return settings.mode(for: service) == .shared
                ? "「共通の設定を使う」を切ると、\(service.title)だけのアドレスや合言葉を入れられます。"
                : "\(service.title)だけのアドレス・合言葉などを、今までの画面で入れます。"
        case .check:
            if checking { return "確かめています…" }
            return result.map { ($0.ok ? "✓ " : "✕ ") + $0.message }
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none
        let values = valuesInUse
        var content = UIListContentConfiguration.valueCell()
        switch sections[indexPath.section][indexPath.row] {
        case .useShared:
            content = .cell()
            content.text = "共通の設定を使う"
            cell.accessoryView = sharedSwitch
        case .resync:
            content = .cell()
            content.text = "共通の値にそろえる"
            content.textProperties.color = .tintColor
            cell.selectionStyle = .default
        case .address:
            content.text = "アドレス"
            content.secondaryText = values.address.isEmpty ? (builtIn.hasAddress ? "組み込み" : "未設定") : values.address
            content.prefersSideBySideTextAndSecondaryText = true
        case .backup:
            content.text = "予備"
            content.secondaryText = values.backupAddress.isEmpty
                ? (builtIn.knownURLs.count > 1 ? "組み込み" : "なし") : values.backupAddress
        case .serverKey:
            content.text = "合言葉"
            content.secondaryText = values.serverKey.isEmpty ? (builtIn.hasSyncKey ? "組み込み" : "未設定") : "設定済み"
        case .aiToken:
            content.text = "AIの合言葉"
            content.secondaryText = values.aiToken.isEmpty ? (builtIn.hasAIToken ? "組み込み" : "未設定") : "設定済み"
        case .certificate:
            content.text = "ルート証明書"
            content.secondaryText = values.rootCertificatePEM.isEmpty ? (builtIn.hasCertificate ? "組み込み" : "なし") : "あり"
        case .editCustom:
            content = .cell()
            content.text = "個別の設定（詳細）"
            let enabled = canOpenCustomScreen
            content.textProperties.color = enabled ? .label : .tertiaryLabel
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = enabled ? .default : .none
        case .check:
            content = .cell()
            content.text = checking ? "確かめています…" : "接続を確かめる"
            content.textProperties.color = checking ? .secondaryLabel : .tintColor
            cell.accessoryView = ConnectionFields.resultAccessory(checking: checking, result: result)
            cell.selectionStyle = checking ? .none : .default
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        switch sections[indexPath.section][indexPath.row] {
        case .editCustom: canOpenCustomScreen
        case .resync: true
        case .check: !checking
        default: false
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section][indexPath.row] {
        case .editCustom where canOpenCustomScreen: openCustomScreen()
        case .resync: resync()
        case .check: check()
        default: break
        }
    }
}

/// 共通のルート証明書（PEM）を貼り付ける画面。
@MainActor
final class ConnectionCertificateViewController: UIViewController {
    private let textView = UITextView()
    private let initialText: String
    private let onSave: (String) -> Void

    init(text: String, onSave: @escaping (String) -> Void) {
        initialText = text
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ルート証明書"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        let save = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in self?.save() })
        save.style = .done
        navigationItem.rightBarButtonItem = save

        let note = UILabel()
        note.text = "サーバーが自分で作った証明書を使っていて、端末にルート証明書を入れていないときだけ貼り付けます（-----BEGIN CERTIFICATE----- から）。同期とAIが使います。"
        note.numberOfLines = 0
        note.font = .preferredFont(forTextStyle: .footnote)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = .secondaryLabel

        textView.text = initialText
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.backgroundColor = .secondarySystemGroupedBackground
        textView.layer.cornerRadius = 10
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.accessibilityLabel = "ルート証明書"

        let stack = UIStackView(arrangedSubviews: [textView, note])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -16),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
        ])
    }

    private func save() {
        view.endEditing(true)
        onSave(textView.text ?? "")
        navigationController?.popViewController(animated: true)
    }
}
