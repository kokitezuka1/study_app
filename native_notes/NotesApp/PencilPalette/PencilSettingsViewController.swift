import UIKit

/// Apple Pencil の設定（「握ったときの動き」「ダブルタップの動き」）。設定アプリのような角丸のリスト。
@MainActor
final class PencilSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case squeeze, tap
    }

    private let defaults: UserDefaults
    private var settings: PencilPaletteSettings
    /// システムの設定（テストで差し替える）。
    var systemSqueezeAction: @MainActor () -> PencilSystemAction = { PencilSystemAction(UIPencilInteraction.preferredSqueezeAction) }
    var systemTapAction: @MainActor () -> PencilSystemAction = { PencilSystemAction(UIPencilInteraction.preferredTapAction) }

    /// ナビゲーション付きで作る（エディタの「⋯」からシートで出す時）。
    static func make() -> UIViewController {
        let navigation = UINavigationController(rootViewController: PencilSettingsViewController())
        navigation.modalPresentationStyle = .formSheet
        return navigation
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = PencilPaletteSettings.load(from: defaults)
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Apple Pencil"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        if navigationController?.viewControllers.first === self, presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// 設定アプリでシステムの設定を変えて戻ってきた時、説明の「いまのシステムの設定」を直す。
    @objc private func appBecameActive() {
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .squeeze?: PencilSqueezeSetting.allCases.count
        case .tap?: PencilTapSetting.allCases.count
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .squeeze?: "握ったときの動き（Apple Pencil Pro）"
        case .tap?: "ダブルタップの動き"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .squeeze?:
            Self.squeezeFooter(system: systemSqueezeAction())
        case .tap?:
            Self.tapFooter(system: systemTapAction())
        case nil:
            nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.cell()
        let selected: Bool
        switch Section(rawValue: indexPath.section) {
        case .squeeze?:
            let option = PencilSqueezeSetting.allCases[indexPath.row]
            content.text = option.label
            content.secondaryText = Self.squeezeDetail(option)
            selected = settings.squeeze == option
        case .tap?:
            let option = PencilTapSetting.allCases[indexPath.row]
            content.text = option.label
            selected = settings.tap == option
        case nil:
            selected = false
        }
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = selected ? .checkmark : .none
        if selected {
            cell.accessibilityTraits.insert(.selected)
        } else {
            cell.accessibilityTraits.remove(.selected)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .squeeze?: settings.squeeze = PencilSqueezeSetting.allCases[indexPath.row]
        case .tap?: settings.tap = PencilTapSetting.allCases[indexPath.row]
        case nil: return
        }
        settings.save(to: defaults)
        NotificationCenter.default.post(name: PencilPaletteSettings.didChange, object: nil)
        tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
    }

    // MARK: 説明の文

    nonisolated static func squeezeDetail(_ option: PencilSqueezeSetting) -> String? {
        switch option {
        case .freeform: SystemToolPickerBridge.isSupported
            ? "フリーボード・メモと同じ道具の弧をペン先に出す"
            : "iPadOS 26 から使えます（いまはシステムの設定と同じ動き）"
        case .system: "設定アプリの Apple Pencil の「スクイーズ」と同じ動き"
        case .alwaysPalette: "ペン先の近くに道具のパレットを出す"
        case .eraser: "今の道具と消しゴムを切り替える"
        case .previous: "今の道具と、ひとつ前に使った道具を切り替える"
        }
    }

    nonisolated static func squeezeFooter(system: PencilSystemAction) -> String {
        var text = "システムの設定は 設定 > Apple Pencil の「スクイーズ」で変えられます。いまのシステムの設定: \(system.label)。"
        if system == .runSystemShortcut {
            text += "「ショートカットを実行」のときはシステムがショートカットを動かすので、このアプリは握っても何もしません。"
        }
        text += "パレットはもう一度握るか、外をタップするか、描き始めると閉じます。"
        return text
    }

    nonisolated static func tapFooter(system: PencilSystemAction) -> String {
        "システムの設定は 設定 > Apple Pencil の「ダブルタップ」で変えられます。いまのシステムの設定: \(system.label)。"
    }
}
