import UIKit

// 自宅サーバー（AI 中継）の設定。URL・予備の URL・合言葉（キーチェーン）・ルート証明書（PEM）を本人が入れる。
// 空の欄は、アプリに組み込んだ値（HomeServerDefaults。無ければ空）を使う。画面には保存した値だけを出し、
// 組み込みの値は「組み込みの値を使っています」とだけ書く（合言葉は見せない）。

final class AISettingsViewController: UITableViewController, UITextFieldDelegate, UITextViewDelegate {
    private enum Field: Int {
        case baseURL, alternateURL, token
    }

    private var settings: AIServerSettings
    /// 答え方の好み（選んだらすぐ保存する。サーバーの設定の「保存」とは別）。
    private var answer: AIAnswerPreferences
    private let defaults: UserDefaults
    private let secrets: any AISecretStore
    private let builtIn: HomeServerDefaults
    /// 答え方の好み（囲んで質問の送り先・返事の速さ）だけを出す（つなぐ先 › AI から開く。サーバーの欄は出さない）。
    private let preferencesOnly: Bool

    init(defaults: UserDefaults = .standard, secrets: any AISecretStore = KeychainSecretStore.standard,
         builtIn: HomeServerDefaults = .bundled, preferencesOnly: Bool = false) {
        self.defaults = defaults
        self.secrets = secrets
        self.builtIn = builtIn
        self.preferencesOnly = preferencesOnly
        settings = AISettingsStore.loadStored(defaults: defaults, secrets: secrets)
        answer = AIAnswerPreferences.load(defaults: defaults)
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.keyboardDismissMode = .interactive
        if preferencesOnly {
            // 選んだらすぐ保存するので、保存・キャンセルは要らない（つなぐ先から push で開く）。
            title = "AIの答え方"
            return
        }
        title = "AI（自宅サーバー）"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })
    }

    private func save() {
        view.endEditing(true)
        AISettingsStore.save(settings, defaults: defaults, secrets: secrets)
        dismiss(animated: true)
    }

    /// 答え方の好みの段（サーバーの3段のあと）。
    private static let routeSection = 3
    private static let speedSection = 4

    override func numberOfSections(in tableView: UITableView) -> Int { preferencesOnly ? 2 : 5 }

    /// 表の段の番号を、中身の段（0〜4）にする（答え方だけのときは、答え方の2段だけ）。
    private func kind(_ section: Int) -> Int { preferencesOnly ? section + Self.routeSection : section }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch kind(section) {
        case 0: 2
        case Self.routeSection: CircleAskRoute.allCases.count
        case Self.speedSection: AIAnswerSpeed.allCases.count
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["サーバー", "合言葉", "ルート証明書（PEM）", "囲んで質問の送り先", "返事の速さ"][kind(section)]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch kind(section) {
        case Self.routeSection:
            "Siri を選ぶと、囲んだところ（絵と読み取った文字）をコピーし、Siri に画面の内容として見せられるようにします。"
                + "アプリから Siri に質問を送ることはできないので、Siri を呼んで「これを説明して」のように聞いてください。選ぶとすぐ反映します。"
        case Self.speedSection:
            "速さを優先にすると、ノートへの質問は見ているページのまわり（8ページまで）から答えます。"
                + "「ノート全体」「まとめて」のように聞いたときや、範囲の外のページ番号を書いたときは全体を読ませます。"
        case 0: "ふだんは設定の「つなぐ先」で入れます。ここは、AIだけ別のサーバーや合言葉を使うときの画面です。"
            + "AI 中継（/ai/generate）のアドレス。例: https://（自宅サーバーのアドレス）:（ポート）。予備のアドレスは、最初のアドレスにつながらないときに試します。"
        case 1: "AI 中継の合言葉（つなぐ先の「AIの合言葉」と同じ種類）。この端末のキーチェーンに保存します。"
            + (builtIn.isEmpty ? "" : "空の欄は、アプリに組み込んだ値を使います（欄を空にすると組み込みの値に戻ります）。")
        default: "サーバーが自己署名の証明書を使っていて、端末に証明書を入れていないときだけ貼り付けます。"
            + (builtIn.hasCertificate ? "アプリに組み込んだルート証明書も使います。" : "")
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = kind(indexPath.section)
        if section == Self.routeSection || section == Self.speedSection {
            return choiceCell(at: indexPath)
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if section == 2 {
            let textView = UITextView()
            textView.translatesAutoresizingMaskIntoConstraints = false
            textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.backgroundColor = .clear
            textView.autocorrectionType = .no
            textView.autocapitalizationType = .none
            textView.text = settings.rootCertificatePEM
            textView.delegate = self
            textView.accessibilityLabel = "ルート証明書"
            cell.contentView.addSubview(textView)
            NSLayoutConstraint.activate([
                textView.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 4),
                textView.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
                textView.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                textView.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            ])
            return cell
        }
        let field = UITextField()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.addAction(UIAction { [weak self, weak field] _ in
            guard let field else { return }
            self?.fieldChanged(field)
        }, for: .editingChanged)
        if section == 0 {
            let kind: Field = indexPath.row == 0 ? .baseURL : .alternateURL
            field.tag = kind.rawValue
            field.keyboardType = .URL
            field.textContentType = .URL
            field.placeholder = indexPath.row == 0
                ? HomeServerDefaults.fieldPlaceholder(builtIn.hasAddress, otherwise: "https://…")
                : HomeServerDefaults.fieldPlaceholder(builtIn.knownURLs.count > 1, otherwise: "予備のアドレス（なくてもよい）")
            field.text = indexPath.row == 0 ? settings.baseURL : settings.alternateURL
            field.accessibilityLabel = indexPath.row == 0 ? "サーバーのアドレス" : "予備のアドレス"
        } else {
            field.tag = Field.token.rawValue
            field.isSecureTextEntry = true
            field.textContentType = .password
            field.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasAIToken, otherwise: "合言葉")
            field.text = settings.token
            field.accessibilityLabel = "合言葉"
        }
        cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
            field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
        ])
        return cell
    }

    /// 選ぶ行（チェックの付く行）。
    private func choiceCell(at indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var config = UIListContentConfiguration.subtitleCell()
        config.secondaryTextProperties.color = .secondaryLabel
        let checked: Bool
        if kind(indexPath.section) == Self.routeSection {
            let route = CircleAskRoute.allCases[indexPath.row]
            config.text = route.title
            config.secondaryText = route.detail
            config.image = UIImage(systemName: route == .siri ? "mic.circle" : "sparkles")
            checked = answer.circleAskRoute == route
        } else {
            let speed = AIAnswerSpeed.allCases[indexPath.row]
            config.text = speed.title
            config.secondaryText = speed.detail
            config.image = UIImage(systemName: speed == .fast ? "hare" : "tortoise")
            checked = answer.speed == speed
        }
        cell.contentConfiguration = config
        cell.accessoryType = checked ? .checkmark : .none
        cell.accessibilityTraits = checked ? [.button, .selected] : [.button]
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        let section = kind(indexPath.section)
        return section == Self.routeSection || section == Self.speedSection
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch kind(indexPath.section) {
        case Self.routeSection: answer.circleAskRoute = CircleAskRoute.allCases[indexPath.row]
        case Self.speedSection: answer.speed = AIAnswerSpeed.allCases[indexPath.row]
        default: return
        }
        AIAnswerPreferences.save(answer, defaults: defaults)
        tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
    }

    private func fieldChanged(_ field: UITextField) {
        let text = field.text ?? ""
        switch Field(rawValue: field.tag) {
        case .baseURL: settings.baseURL = text
        case .alternateURL: settings.alternateURL = text
        case .token: settings.token = text
        case nil: break
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        settings.rootCertificatePEM = textView.text
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
