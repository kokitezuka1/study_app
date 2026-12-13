import UIKit

/// 自宅サーバーの設定（URL・AI の合言葉・同期の合言葉）。本人が入れる。空の欄は組み込みの値（HomeServerDefaults）を使う。
/// URL は端末の設定、合言葉は Keychain に保存する。
@MainActor
final class HomeServerSettingsViewController: UITableViewController, UITextFieldDelegate {
    private let urlField = UITextField()
    private let aiTokenField = UITextField()
    private let syncKeyField = UITextField()

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "自宅サーバー"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.keyboardDismissMode = .interactive
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })

        // 保存した値だけを出す。空の欄は組み込みの値を使う（値そのものは出さず、そう書くだけ）。
        let settings = NotifyServerSettings.loadStored()
        let builtIn = HomeServerDefaults.bundled
        urlField.text = settings.baseURL
        urlField.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasAddress, otherwise: "https://")
        urlField.keyboardType = .URL
        urlField.textContentType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.clearButtonMode = .whileEditing
        urlField.accessibilityIdentifier = "homeServerURL"
        for field in [aiTokenField, syncKeyField] {
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.textContentType = .password
            field.clearButtonMode = .whileEditing
            field.placeholder = "未設定"
        }
        aiTokenField.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasAIToken, otherwise: "未設定")
        syncKeyField.placeholder = HomeServerDefaults.fieldPlaceholder(builtIn.hasSyncKey, otherwise: "未設定")
        aiTokenField.text = settings.aiToken
        syncKeyField.text = settings.syncKey
        for field in [urlField, aiTokenField, syncKeyField] {
            field.delegate = self
            field.returnKeyType = .done
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func save() {
        view.endEditing(true)
        let url = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.isEmpty, URL(string: url)?.scheme.map({ ["http", "https"].contains($0.lowercased()) }) != true {
            let alert = UIAlertController(title: "URLが正しくありません", message: "https:// から始まるURLを入れてください。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        NotifyServerSettings(
            baseURL: url,
            aiToken: aiTokenField.text ?? "",
            syncKey: syncKeyField.text ?? ""
        ).save()
        if let navigation = navigationController, navigation.viewControllers.first !== self {
            navigation.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["サーバーのURL", "AIの合言葉（Podcast）", "同期の合言葉（朝の音声）"][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: "ふだんは設定の「つなぐ先」で入れます。ここは、朝の音声・Podcastだけ別の値を使うときの画面です。"
            + "家のサーバーのURL。家のWi-Fi（またはWireGuard（VPN））につながっている時に使います。"
        case 2: "合言葉は、この端末のキーチェーンにだけ保存します。"
            + (HomeServerDefaults.bundled.isEmpty ? "" : "空の欄は、アプリに組み込んだ値を使います（欄を空にすると組み込みの値に戻ります）。")
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let field = [urlField, aiTokenField, syncKeyField][indexPath.section]
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(field)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            field.topAnchor.constraint(equalTo: margins.topAnchor),
            field.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
        ])
        return cell
    }
}
