import UIKit

/// 設定 > 外からの操作。書き込みの許し方・外からの変更の記録・ショートカットとリンクの使い方。
@MainActor
final class ExternalAccessSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case policy, log, shortcuts, links
    }

    /// リンクの例（見せる文・コピーする本物）。
    private struct Example {
        var title: String
        var shown: String
        var url: String
    }

    private let settings: ExternalAccessSettings
    private let runnerProvider: @MainActor () -> ExternalActionRunner

    private lazy var examples: [Example] = Self.makeExamples()

    init(settings: ExternalAccessSettings? = nil, runner: (@MainActor () -> ExternalActionRunner)? = nil) {
        self.settings = settings ?? ExternalAccessSettings.shared
        self.runnerProvider = runner ?? { ExternalActionRunner.shared }
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// ナビゲーション付き（シートで出すとき）。
    static func make() -> UIViewController {
        let nav = UINavigationController(rootViewController: ExternalAccessSettingsViewController())
        nav.navigationBar.prefersLargeTitles = false
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "外からの操作"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        if navigationController?.viewControllers.first === self, presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        for name in [ExternalAccessSettings.didChange, ExternalActionLog.didChange] {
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

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .policy: ExternalWritePolicy.allCases.count
        case .log: 1
        case .shortcuts: 2
        case .links: examples.count
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .policy: "外からの書き込み"
        case .log: nil
        case .shortcuts: "ショートカット・Siri"
        case .links: "リンク（printnote://）"
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .policy:
            settings.writePolicy.explanation
                + " 読むだけの命令（一覧・検索・中身を読む）はいつでも動きます。ロックしたノートは外から読んだり変えたりしません。"
        case .log:
            "外から変えたことは、1件ずつ元に戻せます。"
        case .shortcuts:
            "ショートカットアプリの「ノート試作」に、ノートを作る・文字を足す・探す・読む・開く・単語カードや予定を足す、と「ノートの命令を実行」（秘書と同じ命令を名前と JSON で）が並びます。Siri には「（アプリ名）でノートを作る」のように話しかけます。"
        case .links:
            "タップでコピー。args は JSON（リンクの中では%で逃がす）。x-success・x-error・x-cancel に返し先を書くと、結果を result・data（JSON）として足して開きます。リンクからの書き込みは、設定にかかわらず毎回確かめます。"
        case nil:
            nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.accessoryType = .none
        cell.accessoryView = nil
        cell.selectionStyle = .default
        switch Section(rawValue: indexPath.section) {
        case .policy:
            let policy = ExternalWritePolicy.allCases[indexPath.row]
            var content = UIListContentConfiguration.cell()
            content.text = policy.label
            cell.contentConfiguration = content
            cell.accessoryType = policy == settings.writePolicy ? .checkmark : .none
        case .log:
            var content = UIListContentConfiguration.valueCell()
            content.text = "外からの変更"
            content.image = UIImage(systemName: "clock.arrow.circlepath")
            let count = runnerProvider().log.entries.filter { $0.source != .undo }.count
            content.secondaryText = count == 0 ? "なし" : "\(count) 件"
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
        case .shortcuts:
            var content = UIListContentConfiguration.cell()
            if indexPath.row == 0 {
                content.text = "ショートカットを開く"
                content.image = UIImage(systemName: "square.stack.3d.up")
            } else {
                content.text = "命令の一覧（JSON）をコピー"
                content.image = UIImage(systemName: "doc.on.doc")
            }
            cell.contentConfiguration = content
        case .links:
            let example = examples[indexPath.row]
            var content = UIListContentConfiguration.subtitleCell()
            content.text = example.title
            content.secondaryText = example.shown
            content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            content.secondaryTextProperties.color = .secondaryLabel
            cell.contentConfiguration = content
        case nil:
            break
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .policy:
            settings.writePolicy = ExternalWritePolicy.allCases[indexPath.row]
            tableView.reloadSections(IndexSet(integer: Section.policy.rawValue), with: .none)
        case .log:
            navigationController?.pushViewController(ExternalActionLogViewController(runner: runnerProvider()), animated: true)
        case .shortcuts:
            if indexPath.row == 0 {
                if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
            } else {
                let registry = runnerProvider().makeRegistry()
                let usable = registry.definitions.filter { !$0.needsDevice && !ExternalActionRunner.blockedNames.contains($0.name) }
                UIPasteboard.general.string = String(decoding: SecretaryJSON.array(usable.map(\.catalogJSON)).canonicalData,
                                                     as: UTF8.self)
                flashCopied(at: indexPath)
            }
        case .links:
            UIPasteboard.general.string = examples[indexPath.row].url
            flashCopied(at: indexPath)
        case nil:
            break
        }
    }

    private func flashCopied(at indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        cell.accessoryView = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        cell.accessoryView?.tintColor = .systemGreen
        Task { @MainActor [weak cell] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            cell?.accessoryView = nil
        }
    }

    // MARK: 例

    private static func makeExamples() -> [Example] {
        var list: [Example] = []
        func add(_ title: String, _ shown: String, _ url: URL?) {
            guard let url else { return }
            list.append(Example(title: title, shown: shown, url: url.absoluteString))
        }
        add("ノートを開く（2ページ目）", "printnote://open?note=ノートのid&page=2",
            ExternalURL.openLink(note: "ノートのid", page: 2))
        add("ノートの一覧", "printnote://action?name=notes_list",
            ExternalURL.actionLink(name: "notes_list"))
        add("ノートを作る", #"printnote://action?name=note_create&args={"title":"英単語"}"#,
            ExternalURL.actionLink(name: "note_create", args: ["title": "英単語"]))
        add("文字を足して、ショートカットへ戻る", #"printnote://action?name=text_add&args={"note":"ノートのid","text":"メモ"}&x-success=shortcuts://"#,
            ExternalURL.actionLink(name: "text_add", args: ["note": "ノートのid", "text": "メモ"], success: "shortcuts://"))
        return list
    }
}
