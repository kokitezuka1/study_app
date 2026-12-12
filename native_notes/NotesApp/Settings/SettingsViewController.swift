import UIKit

/// 設定（設定アプリのような角丸のリスト）。テーマ・通知・朝の学校連絡・自宅サーバー・省電力の様子をまとめる。
@MainActor
final class SettingsViewController: UITableViewController {
    private struct Row {
        var title: String
        var symbol: String
        var color: UIColor
        var value: @MainActor () -> String?
        var action: @MainActor (SettingsViewController) -> Void
    }

    private struct Group {
        var title: String?
        var footer: String?
        var rows: [Row]
    }

    private var groups: [Group] = []

    /// ナビゲーション付きで作る（シートで出す・どこかへ push するなら `SettingsViewController()` をそのまま）。
    static func make() -> UIViewController {
        let navigation = UINavigationController(rootViewController: SettingsViewController())
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "設定"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        if navigationController?.viewControllers.first === self, presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        groups = makeGroups()
        for name in [ThemeService.didChange, NotificationService.didChange, PowerSaver.didChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(somethingChanged), name: name, object: nil)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    @objc private func somethingChanged() {
        tableView.reloadData()
    }

    private func makeGroups() -> [Group] {
        [
            Group(title: "外観", footer: nil, rows: [
                Row(title: "テーマ", symbol: "paintpalette.fill", color: .systemBlue,
                    value: { ThemeService.shared.preferences.mode.label },
                    action: { $0.navigationController?.pushViewController(ThemeSettingsViewController(), animated: true) }),
            ]),
            Group(title: "通知", footer: nil, rows: [
                Row(title: "通知", symbol: "bell.badge.fill", color: .systemRed,
                    value: {
                        let s = NotificationService.shared.settings
                        return s.enabled ? String(format: "%d:%02d", s.hour, s.minute) : "オフ"
                    },
                    action: { $0.navigationController?.pushViewController(NotificationSettingsViewController(), animated: true) }),
            ]),
            Group(title: "音声", footer: nil, rows: [
                Row(title: "朝の学校連絡", symbol: "headphones", color: .systemOrange,
                    value: { nil },
                    action: { MorningAudioViewController.present(from: $0) }),
            ]),
            Group(title: "接続", footer: "朝の音声とPodcastは、家のサーバーにつながっている時だけ使えます。同期・AI・秘書の接続先は、それぞれの画面で入れます。", rows: [
                Row(title: "自宅サーバー", symbol: "server.rack", color: .systemGray,
                    value: { NotifyServerSettings.load().cleanBaseURL.isEmpty ? "未設定" : "設定済み" },
                    action: { $0.navigationController?.pushViewController(HomeServerSettingsViewController(), animated: true) }),
                Row(title: "ノートの同期", symbol: "arrow.triangle.2.circlepath", color: .systemTeal,
                    value: { nil },
                    action: { vc in
                        guard let sync = AppServices.shared?.sync else { return }
                        vc.navigationController?.pushViewController(HomeSyncSettingsViewController(controller: sync), animated: true)
                    }),
                Row(title: "AI", symbol: "sparkles", color: .systemPurple,
                    value: { nil },
                    action: { $0.navigationController?.pushViewController(AISettingsViewController(), animated: true) }),
                Row(title: "秘書", symbol: "person.crop.circle.badge.checkmark", color: .systemIndigo,
                    value: { nil },
                    action: { vc in
                        guard let env = AppServices.shared?.secretary else { return }
                        vc.navigationController?.pushViewController(SecretarySettingsViewController(environment: env), animated: true)
                    }),
            ]),
            Group(title: "電池", footer: "低電力モードで電源につながっていない間は、文字の読み取りなどの裏の重い処理を控えます。", rows: [
                Row(title: "省電力", symbol: "battery.25percent", color: .systemGreen,
                    value: { PowerSaver.shared.saving ? "節約中" : "通常" },
                    action: { _ in }),
            ]),
        ]
    }

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].rows.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { groups[section].title }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { groups[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = groups[indexPath.section].rows[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        content.text = row.title
        content.secondaryText = row.value()
        content.image = Self.icon(row.symbol, color: row.color)
        cell.contentConfiguration = content
        let tappable = row.title != "省電力"
        cell.accessoryType = tappable ? .disclosureIndicator : .none
        cell.selectionStyle = tappable ? .default : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        groups[indexPath.section].rows[indexPath.row].action(self)
    }

    /// 設定アプリと同じ、色の角丸の中に白い記号。
    private static func icon(_ symbol: String, color: UIColor) -> UIImage {
        let size = CGSize(width: 29, height: 29)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size)
            color.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 7).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            if let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let origin = CGPoint(x: (size.width - glyph.size.width) / 2, y: (size.height - glyph.size.height) / 2)
                glyph.draw(at: origin)
            }
        }
    }
}
