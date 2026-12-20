import UIKit

/// 設定（設定アプリのような角丸のリスト）。テーマ・通知・朝の学校連絡・つなぐ先（家のサーバー）・省電力の様子をまとめる。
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
        for name in [ThemeService.didChange, NotificationService.didChange, PowerSaver.didChange, ExternalAccessSettings.didChange, AgentSettings.didChange, PencilPaletteSettings.didChange, FingerDrawingSettings.didChange,
                     RulerSettings.didChange, NoteTabsSettings.didChange, LibrarySidebarSettings.didChange] {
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
                    value: { ThemeService.shared.preferences.summary },
                    action: { $0.navigationController?.pushViewController(ThemeSettingsViewController(), animated: true) }),
                Row(title: "サイドバーの位置", symbol: "sidebar.left", color: .systemBlue,
                    value: { LibrarySidebarSettings.edge().label },
                    action: { $0.chooseSidebarEdge() }),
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
            Group(title: "接続", footer: "同期・AI・秘書・朝の音声とPodcastがつなぐ家のサーバーを、ここ1か所で設定します。機能ごとの細かい設定も、この中にあります。", rows: [
                Row(title: "つなぐ先", symbol: "server.rack", color: .systemGray,
                    value: {
                        guard ConnectionSettingsStore().load().shared.address.isEmpty else { return "設定済み" }
                        return HomeServerDefaults.bundled.hasAddress ? "組み込み" : "未設定"
                    },
                    action: { $0.navigationController?.pushViewController(ConnectionsSettingsViewController(), animated: true) }),
                Row(title: "外からの操作", symbol: "square.stack.3d.up.fill", color: .systemPink,
                    value: { ExternalAccessSettings.shared.writePolicy.label },
                    action: { $0.navigationController?.pushViewController(ExternalAccessSettingsViewController(), animated: true) }),
            ]),
            Group(title: "AI", footer: "エージェントにどこまで任せるか、AIの答え方（囲んで質問の送り先・返事の速さ）、Apple Pencil を握ったときの動きを決めます。", rows: [
                Row(title: "エージェント", symbol: "sparkles", color: .systemPurple,
                    value: { AgentSettings.mode().label },
                    action: { $0.present(NoteAgent.makeSettings(), animated: true) }),
                Row(title: "AIの答え方", symbol: "slider.horizontal.3", color: .systemPurple,
                    value: { nil },
                    action: { $0.navigationController?.pushViewController(AISettingsViewController(preferencesOnly: true), animated: true) }),
                Row(title: "Apple Pencil", symbol: "applepencil", color: .systemGray,
                    value: { PencilPaletteSettings.load().squeeze.label },
                    action: { $0.navigationController?.pushViewController(PencilSettingsViewController(), animated: true) }),
            ]),
            Group(title: "書く", footer: "Apple Pencil の無い iPhone・Mac では、指（マウス・トラックパッド）で描きます。描く時は2本指（トラックパッド）でスクロールします。", rows: [
                Row(title: FingerDrawingSettings.title(on: DevicePlatform.kind), symbol: "hand.draw.fill", color: .systemIndigo,
                    value: { FingerDrawingSettings.label(for: FingerDrawingSettings.load()) },
                    action: { $0.chooseFingerDrawing() }),
                Row(title: "文字の読み取りの言語", symbol: "text.viewfinder", color: .systemTeal,
                    value: { RecognitionLanguage.load().title },
                    action: { $0.chooseRecognitionLanguage() }),
                Row(title: "定規の単位", symbol: "ruler.fill", color: .systemOrange,
                    value: { RulerSettings.unit().shortLabel },
                    action: { $0.chooseRulerUnit() }),
                Row(title: "ノートのタブ", symbol: "rectangle.topthird.inset.filled", color: .systemGray,
                    value: { NoteTabsSettings.summary() },
                    action: { $0.chooseNoteTabs() }),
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

// MARK: - 指で描く（Platform/CompactLayout.swift）

extension SettingsViewController {
    /// 自動・オン・オフを選ぶ（iPad でも吹き出しの置き場所が要らないよう、真ん中の選択肢にする）。
    fileprivate func chooseFingerDrawing() {
        let kind = DevicePlatform.kind
        let current = FingerDrawingSettings.load()
        let alert = UIAlertController(title: FingerDrawingSettings.title(on: kind), message: nil, preferredStyle: .alert)
        for mode in FingerDrawingMode.allCases {
            let title = FingerDrawingSettings.label(for: mode) + (mode == current ? " ✓" : "")
            alert.addAction(UIAlertAction(title: title, style: .default) { _ in
                FingerDrawingSettings.save(mode)
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - 文字の読み取りの言語（Model/RecognitionLanguage.swift）

extension SettingsViewController {
    /// ページの写真・手書きを読むときの言語を選ぶ（今のアプリの「文書の言語」）。
    fileprivate func chooseRecognitionLanguage() {
        let current = RecognitionLanguage.load()
        let alert = UIAlertController(title: "文字の読み取りの言語",
                                      message: "ページの写真・手書き・スキャンした PDF を読むときの言語です。次に読むページから効きます。",
                                      preferredStyle: .alert)
        for language in RecognitionLanguage.allCases {
            let title = language.title + (language == current ? " ✓" : "")
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                RecognitionLanguage.save(language)
                self?.tableView.reloadData()
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - 定規の単位・ノートのタブ・サイドバーの位置

extension SettingsViewController {
    /// 定規の目盛りの単位（今のアプリの「定規の単位」。こちらは cm と mm を分ける）。
    fileprivate func chooseRulerUnit() {
        let current = RulerSettings.unit()
        let alert = UIAlertController(title: "定規の単位",
                                      message: "ページの上に置く定規の目盛りと、定規に沿って引いた線の長さの単位です。",
                                      preferredStyle: .alert)
        for unit in RulerUnit.allCases {
            alert.addAction(UIAlertAction(title: unit.label + (unit == current ? " ✓" : ""), style: .default) { _ in
                RulerSettings.setUnit(unit)
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }

    /// ノートのタブ（開いたノートを編集画面の上にタブで並べる）を出すか。
    fileprivate func chooseNoteTabs() {
        let visible = NoteTabsSettings.isVisible()
        let left = NoteTabsSettings.isLeft()
        let alert = UIAlertController(title: "ノートのタブ",
                                      message: "開いたノートを、編集画面の上か左にタブで並べます（2つ以上開いた時。iPad などの広い画面）。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "上に並べる" + (visible && !left ? " ✓" : ""), style: .default) { _ in
            NoteTabsSettings.setLeft(false)
            NoteTabsSettings.setVisible(true)
        })
        alert.addAction(UIAlertAction(title: "左に並べる" + (visible && left ? " ✓" : ""), style: .default) { _ in
            NoteTabsSettings.setLeft(true)
            NoteTabsSettings.setVisible(true)
        })
        alert.addAction(UIAlertAction(title: "表示しない" + (visible ? "" : " ✓"), style: .default) { _ in
            NoteTabsSettings.setVisible(false)
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }

    /// 本棚のサイドバーを左右どちらに出すか。
    fileprivate func chooseSidebarEdge() {
        let current = LibrarySidebarSettings.edge()
        let alert = UIAlertController(title: "サイドバーの位置", message: "本棚のサイドバー（フォルダの一覧）を出す側です。",
                                      preferredStyle: .alert)
        for edge in LibrarySidebarEdge.allCases {
            alert.addAction(UIAlertAction(title: edge.label + (edge == current ? " ✓" : ""), style: .default) { _ in
                LibrarySidebarSettings.setEdge(edge)
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }
}
