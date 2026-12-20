import UIKit

/// 設定（設定アプリのような角丸のリスト）。テーマ・通知・朝の学校連絡・つなぐ先（家のサーバー）・省電力の様子をまとめる。
/// iPad では iPad の「設定」アプリと同じく、左に項目の一覧、右に選んだ項目の中身を出す。上に検索の欄と、アプリの名前の欄。
@MainActor
final class SettingsViewController: UITableViewController, UISearchResultsUpdating {
    private struct Row {
        var title: String
        var symbol: String
        var color: UIColor
        var value: @MainActor () -> String?
        var action: @MainActor (SettingsViewController) -> Void
        /// 検索で引っかける言葉（題名のほかに）。
        var keywords: String = ""
        /// いちばん上のアプリの欄（大きな記号と2行）。
        var isHeader = false
        /// 押すとシートが出る（右の欄には出さない）行。
        var presents = false
    }

    private struct Group {
        var title: String?
        var footer: String?
        var rows: [Row]
    }

    private var allGroups: [Group] = []
    /// 検索で絞った後のまとまり。
    private var groups: [Group] = []
    private var query = ""
    /// 右の欄に出している行（iPad の2列のとき、選んだ印を残す）。
    private var shownTitle: String?

    /// ナビゲーション付きで作る（シートで出す・どこかへ push するなら `SettingsViewController()` をそのまま）。
    /// iPad では、iPad の「設定」アプリと同じ2列（左に一覧、右に中身）にして、画面いっぱいに出す。
    static func make() -> UIViewController {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            let navigation = UINavigationController(rootViewController: SettingsViewController())
            navigation.navigationBar.prefersLargeTitles = true
            return navigation
        }
        let split = UISplitViewController(style: .doubleColumn)
        let list = SettingsViewController()
        list.shownTitle = "テーマ"
        split.setViewController(list, for: .primary)
        split.setViewController(ThemeSettingsViewController(), for: .secondary)
        split.preferredDisplayMode = .oneBesideSecondary
        split.preferredSplitBehavior = .tile
        split.presentsWithGesture = false
        split.displayModeButtonVisibility = .never
        split.preferredPrimaryColumnWidthFraction = 0.36
        split.minimumPrimaryColumnWidth = 320
        split.maximumPrimaryColumnWidth = 420
        split.modalPresentationStyle = .fullScreen
        return split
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
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "設定を検索"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        if navigationController?.viewControllers.first === self, presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        allGroups = makeGroups()
        groups = allGroups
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

    // MARK: 検索

    func updateSearchResults(for searchController: UISearchController) {
        query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            groups = allGroups
        } else {
            groups = allGroups.compactMap { group in
                guard !group.rows.contains(where: \.isHeader) else { return nil }
                let rows = group.rows.filter { row in
                    [row.title, row.keywords, group.title ?? "", group.footer ?? ""]
                        .contains { $0.localizedCaseInsensitiveContains(query) }
                }
                return rows.isEmpty ? nil : Group(title: group.title, footer: nil, rows: rows)
            }
        }
        tableView.reloadData()
        let empty = !query.isEmpty && groups.isEmpty
        if empty {
            var config = UIContentUnavailableConfiguration.search()
            config.text = "「\(query)」に合う設定はありません"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    // MARK: 右の欄に出す

    /// iPad の2列のときは右の欄に、そうでなければ次の画面に出す。
    func showSetting(_ controller: UIViewController, title: String? = nil) {
        if let split = splitViewController, !split.isCollapsed {
            shownTitle = title ?? shownTitle
            split.setViewController(controller, for: .secondary)
            tableView.reloadData()
        } else {
            navigationController?.pushViewController(controller, animated: true)
        }
    }

    private var isTwoColumn: Bool { splitViewController.map { !$0.isCollapsed } ?? false }

    private func makeGroups() -> [Group] {
        [
            Group(title: nil, footer: nil, rows: [
                Row(title: "プリントノート", symbol: "note.text", color: .systemOrange,
                    value: {
                        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                        let server = ConnectionSettingsStore().load().shared.address.isEmpty
                            ? (HomeServerDefaults.bundled.hasAddress ? "家のサーバー: 組み込み" : "家のサーバー: 未設定")
                            : "家のサーバー: 設定済み"
                        return version.isEmpty ? server : "バージョン \(version) ・ \(server)"
                    },
                    action: { $0.showSetting(ConnectionsSettingsViewController(), title: "プリントノート") },
                    keywords: "つなぐ先 サーバー 同期", isHeader: true),
            ]),
            Group(title: "外観", footer: "色や明るさと、本棚のサイドバーを出す側です。", rows: [
                Row(title: "テーマ", symbol: "paintpalette.fill", color: .systemBlue,
                    value: { ThemeService.shared.preferences.summary },
                    action: { $0.showSetting(ThemeSettingsViewController()) }),
                Row(title: "サイドバーの位置", symbol: "sidebar.left", color: .systemBlue,
                    value: { LibrarySidebarSettings.edge().label },
                    action: { $0.chooseSidebarEdge() }),
            ]),
            Group(title: "通知", footer: "今日の予定や復習を知らせる時刻です。", rows: [
                Row(title: "通知", symbol: "bell.badge.fill", color: .systemRed,
                    value: {
                        let s = NotificationService.shared.settings
                        return s.enabled ? String(format: "%d:%02d", s.hour, s.minute) : "オフ"
                    },
                    action: { $0.showSetting(NotificationSettingsViewController()) }),
            ]),
            Group(title: "音声", footer: nil, rows: [
                Row(title: "朝の学校連絡", symbol: "headphones", color: .systemOrange,
                    value: { nil },
                    action: { MorningAudioViewController.present(from: $0) }, presents: true),
            ]),
            Group(title: "接続", footer: "同期・AI・秘書・朝の音声とPodcastがつなぐ家のサーバーを、ここ1か所で設定します。機能ごとの細かい設定も、この中にあります。", rows: [
                Row(title: "つなぐ先", symbol: "server.rack", color: .systemGray,
                    value: {
                        guard ConnectionSettingsStore().load().shared.address.isEmpty else { return "設定済み" }
                        return HomeServerDefaults.bundled.hasAddress ? "組み込み" : "未設定"
                    },
                    action: { $0.showSetting(ConnectionsSettingsViewController()) }),
                Row(title: "外からの操作", symbol: "square.stack.3d.up.fill", color: .systemPink,
                    value: { ExternalAccessSettings.shared.writePolicy.label },
                    action: { $0.showSetting(ExternalAccessSettingsViewController()) }),
            ]),
            Group(title: "AI", footer: "エージェントにどこまで任せるか、AIの答え方（囲んで質問の送り先・返事の速さ）、Apple Pencil を握ったときの動きを決めます。", rows: [
                Row(title: "エージェント", symbol: "sparkles", color: .systemPurple,
                    value: { AgentSettings.mode().label },
                    action: { $0.present(NoteAgent.makeSettings(), animated: true) }, keywords: "任せる 確認", presents: true),
                Row(title: "AIの答え方", symbol: "slider.horizontal.3", color: .systemPurple,
                    value: { nil },
                    action: { $0.showSetting(AISettingsViewController(preferencesOnly: true)) }),
                Row(title: "Apple Pencil", symbol: "applepencil", color: .systemGray,
                    value: { PencilPaletteSettings.load().squeeze.label },
                    action: { $0.showSetting(PencilSettingsViewController()) }),
            ]),
            Group(title: "書く", footer: "ノートに書く時の動きと、開いたノートのタブの出し方です。", rows: [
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
        if row.isHeader {
            // 設定アプリのいちばん上（名前の欄）と同じ、大きな記号と2行。
            var content = UIListContentConfiguration.subtitleCell()
            content.text = row.title
            content.textProperties.font = .preferredFont(forTextStyle: .title2)
            content.secondaryText = row.value()
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = Self.icon(row.symbol, color: row.color, size: 60, pointSize: 30, radius: 14)
            content.imageToTextPadding = 14
            content.directionalLayoutMargins = .init(top: 12, leading: 0, bottom: 12, trailing: 0)
            cell.contentConfiguration = content
        } else {
            var content = UIListContentConfiguration.valueCell()
            content.text = row.title
            content.secondaryText = row.value()
            content.image = Self.icon(row.symbol, color: row.color)
            cell.contentConfiguration = content
        }
        let tappable = row.title != "省電力"
        // 2列のときは、右の欄に出している行を選んだ色にして、「>」は出さない（iPad の「設定」と同じ）。
        cell.accessoryType = tappable && !isTwoColumn ? .disclosureIndicator : .none
        cell.selectionStyle = tappable ? .default : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        let row = groups[indexPath.section].rows[indexPath.row]
        if isTwoColumn, !row.presents, row.title == shownTitle {
            tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let row = groups[indexPath.section].rows[indexPath.row]
        if !isTwoColumn || row.presents || row.title == "省電力" {
            tableView.deselectRow(at: indexPath, animated: true)
        }
        shownTitle = row.presents ? shownTitle : row.title
        row.action(self)
    }

    /// 設定アプリと同じ、色の角丸の中に白い記号。
    private static func icon(_ symbol: String, color: UIColor, size side: CGFloat = 29,
                             pointSize: CGFloat = 16, radius: CGFloat = 7) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size)
            color.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            if let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let origin = CGPoint(x: (size.width - glyph.size.width) / 2, y: (size.height - glyph.size.height) / 2)
                glyph.draw(at: origin)
            }
        }
    }
}

// MARK: - 選ぶ画面（設定アプリと同じく、押すと次の画面で ✓ を付けて選ぶ）

extension SettingsViewController {
    private func pushChoice(_ title: String, _ sections: [SettingsChoiceViewController.Section]) {
        showSetting(SettingsChoiceViewController(title: title, sections: sections), title: shownTitle)
    }

    /// 指で描く（Platform/CompactLayout.swift）: 自動・オン・オフ。
    fileprivate func chooseFingerDrawing() {
        let kind = DevicePlatform.kind
        pushChoice(FingerDrawingSettings.title(on: kind), [
            .init(header: nil,
                  footer: "Apple Pencil の無い iPhone・Mac では、指（マウス・トラックパッド）で描きます。描く時は2本指でスクロールします。",
                  options: FingerDrawingMode.allCases.map { mode in
                      .init(title: FingerDrawingSettings.label(for: mode), subtitle: nil,
                            isSelected: { FingerDrawingSettings.load() == mode },
                            select: { FingerDrawingSettings.save(mode) })
                  }),
        ])
    }

    /// 文字の読み取りの言語（Model/RecognitionLanguage.swift。今のアプリの「文書の言語」）。
    fileprivate func chooseRecognitionLanguage() {
        pushChoice("文字の読み取りの言語", [
            .init(header: nil,
                  footer: "ページの写真・手書き・スキャンした PDF を読むときの言語です。次に読むページから効きます。",
                  options: RecognitionLanguage.allCases.map { language in
                      .init(title: language.title, subtitle: nil,
                            isSelected: { RecognitionLanguage.load() == language },
                            select: { [weak self] in
                                RecognitionLanguage.save(language)
                                self?.tableView.reloadData()
                            })
                  }),
        ])
    }

    /// 定規の目盛りの単位（今のアプリの「定規の単位」。こちらは cm と mm を分ける）。
    fileprivate func chooseRulerUnit() {
        pushChoice("定規の単位", [
            .init(header: nil,
                  footer: "ページの上に置く定規の目盛りと、定規に沿って引いた線の長さの単位です。",
                  options: RulerUnit.allCases.map { unit in
                      .init(title: unit.label, subtitle: nil,
                            isSelected: { RulerSettings.unit() == unit },
                            select: { RulerSettings.setUnit(unit) })
                  }),
        ])
    }

    /// ノートのタブ: 出す場所（上・左・出さない）と、タブの幅（一定・数に合わせて縮める）。
    fileprivate func chooseNoteTabs() {
        pushChoice("ノートのタブ", [
            .init(header: "表示する場所",
                  footer: "開いたノートを、編集画面の上か左にタブで並べます。2つ以上開いた時に、iPad などの広い画面で出ます。",
                  options: [
                      .init(title: "上に並べる", subtitle: nil,
                            isSelected: { NoteTabsSettings.isVisible() && !NoteTabsSettings.isLeft() },
                            select: {
                                NoteTabsSettings.setLeft(false)
                                NoteTabsSettings.setVisible(true)
                            }),
                      .init(title: "左に並べる", subtitle: nil,
                            isSelected: { NoteTabsSettings.isVisible() && NoteTabsSettings.isLeft() },
                            select: {
                                NoteTabsSettings.setLeft(true)
                                NoteTabsSettings.setVisible(true)
                            }),
                      .init(title: "表示しない", subtitle: nil,
                            isSelected: { !NoteTabsSettings.isVisible() },
                            select: { NoteTabsSettings.setVisible(false) }),
                  ]),
            .init(header: "タブの幅",
                  footer: "上に並べる時のタブの幅です。「数に合わせる」にすると、タブが増えるほど細くなり、たくさん並べても横にスクロールしにくくなります。",
                  options: [
                      .init(title: "一定の大きさ", subtitle: nil,
                            isSelected: { !NoteTabsSettings.shrinks() },
                            select: { NoteTabsSettings.setShrinks(false) }),
                      .init(title: "数に合わせる", subtitle: nil,
                            isSelected: { NoteTabsSettings.shrinks() },
                            select: { NoteTabsSettings.setShrinks(true) }),
                  ]),
        ])
    }

    /// 本棚のサイドバーを左右どちらに出すか。
    fileprivate func chooseSidebarEdge() {
        pushChoice("サイドバーの位置", [
            .init(header: nil,
                  footer: "本棚のサイドバー（学習・ライブラリ・フォルダの一覧）を出す側です。",
                  options: LibrarySidebarEdge.allCases.map { edge in
                      .init(title: edge.label, subtitle: nil,
                            isSelected: { LibrarySidebarSettings.edge() == edge },
                            select: { LibrarySidebarSettings.setEdge(edge) })
                  }),
        ])
    }
}
