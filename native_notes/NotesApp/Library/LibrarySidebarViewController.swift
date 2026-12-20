import UIKit

/// 本棚のサイドバー（メモ・ファイル・フリーボードと同じ、サイドバーの見た目のリスト）。
/// 並びは今のアプリ（Flutter のライブラリ）のサイドメニューと同じ（docs/OLD-HOME-LAYOUT.md）:
/// 「学習」（今日の予定・秘書・問題・カード・受講予定表・今朝の音声。Swift だけの今日の復習・苦手・エージェントは本棚の「⋯」）／
/// 「ライブラリ」（すべて・お気に入り・未分類・ゴミ箱）／「フォルダ」（見出しの「＋」で新しいフォルダ、見出しを押すとたたむ）。
/// 学習の行の右の数（残りの予定・秘書の知らせ・未提出の問題・今日のカード）は強調の色で出す（今のアプリと同じ）。
/// 上のバー: 大きな題名「プリントノート」と、右に設定（サイドバーを隠すボタンはシステムのもの）。
/// アプリ全体の検索は、一覧の検索の欄の右の印に移した（今のアプリと同じ）。
/// ノートやフォルダをドラッグして行に落とすと、移動・ゴミ箱・お気に入り。行の長押しでフォルダのメニュー。
@MainActor
final class LibrarySidebarViewController: UICollectionViewController, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    enum Section: Hashable { case study, library, folders }
    enum Item: Hashable {
        case scope(LibraryScope)
        case todayReview
        case decks
        case weakPoints
        case agenda
        case secretary
        case agent
        /// 問題（学習マネージャーの問題の画面）。
        case assignments
        /// 問題の箱（AI が毎日出す問題。ノートとは別の置き場）。
        case problemBox
        /// 受講予定表。
        case sapuri
        /// 今朝の音声（朝の学校連絡）。
        case morningAudio
        case foldersHeader
    }

    let library: LibraryController
    /// 狭い画面（iPhone・Slide Over）の時は、角丸のリストにして、行の右に「>」を出す。
    private let isCompact: Bool
    /// 行を選んだ時。
    var onSelect: @MainActor (Item) -> Void = { _ in }

    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private lazy var actions: LibraryActions = {
        let actions = LibraryActions(library: library, presenter: self)
        actions.openScope = { [weak self] scope in self?.onSelect(.scope(scope)) }
        return actions
    }()
    /// 開いているフォルダ（道筋）。
    private var expanded: Set<String> = []
    private var foldersExpanded = true
    /// 「フォルダ」の見出しの「＋」（テーマを変えた時に色を付け直す）。
    private weak var folderAddButton: UIButton?
    /// ドットのテーマで番号を付ける行の順（フォルダ以外。applySnapshots で作り直す）。
    private var numberedItems: [Item] = []
    /// 学習の行の右の数（applySnapshots・予定や秘書が変わった時に数え直す）。
    private var studyCounts = StudyCounts()

    /// 「ライブラリ」の行（今のアプリと同じ順）。
    static var libraryItems: [Item] { [.scope(.all), .scope(.favorites), .scope(.unfiled), .scope(.trash)] }

    /// 「学習」の行の順。今のアプリのサイドメニューとそのまま同じ
    /// 今日の予定 → 秘書 → 問題 → カード → 受講予定表 → 今朝の音声。
    /// Swift だけの 今日の復習・苦手・エージェントは、本棚の「⋯」（その他）に置く（本人の希望でホームを今のアプリと同じに）。
    static func studyItems(hasCards: Bool, hasAgenda: Bool, hasSecretary: Bool) -> [Item] {
        var items: [Item] = []
        if hasAgenda { items.append(.agenda) }
        if hasSecretary { items.append(.secretary) }
        if hasAgenda { items.append(.assignments) }
        if hasAgenda { items.append(.problemBox) }
        if hasCards { items.append(.decks) }
        if hasAgenda { items.append(.sapuri) }
        items.append(.morningAudio)
        return items
    }

    /// 学習の行の右に出す数（0 なら出さない）。
    struct StudyCounts: Equatable {
        /// 今日の予定のまだの数。
        var agendaLeft = 0
        /// 秘書の知らせ（未読と確認待ち）。
        var secretary = 0
        /// 未提出の問題。
        var assignments = 0
        /// 問題の箱のやること。
        var problemBox = 0
        /// 今日の復習のカード。
        var cardsDue = 0

        func count(for item: Item) -> Int {
            switch item {
            case .agenda: agendaLeft
            case .secretary: secretary
            case .assignments: assignments
            case .problemBox: problemBox
            case .decks: cardsDue
            default: 0
            }
        }
    }

    /// 数を強調の色で出す行か（学習の行。ライブラリ・フォルダの冊数は灰色）。
    static func highlightsCount(_ item: Item) -> Bool {
        switch item {
        case .agenda, .secretary, .assignments, .problemBox, .decks: true
        default: false
        }
    }

    /// 学習の行の数を数える（予定・秘書・カードの置き場から）。
    private func collectStudyCounts() -> StudyCounts {
        var counts = StudyCounts()
        if let hub = AppServices.shared?.agenda {
            let today = hub.agenda.today
            if let progress = hub.agenda.agenda(for: today)?.progress(isChecked: { hub.agenda.isChecked(today, $0) }) {
                counts.agendaLeft = progress.total - progress.done
            }
            counts.assignments = hub.assignments.todoCount
            counts.problemBox = hub.problemBox.todoCount
        }
        counts.secretary = AppServices.shared?.secretary.badgeCount ?? 0
        if let store = library.cards?.store {
            // 今のアプリの _cardsDue と同じく、全部の束の「今日の復習」を足す。
            counts.cardsDue = store.deckList.reduce(0) { $0 + store.statsOf($1.id).due }
        }
        return counts
    }

    init(library: LibraryController, compact: Bool) {
        self.library = library
        self.isCompact = compact
        super.init(collectionViewLayout: UICollectionViewFlowLayout())
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// iPadOS 26 の標準のサイドバーと同じく、画面から少し浮いたガラスの板にする（12/21）。
    /// 前は分割画面の左の列の昔の面（primaryBackgroundStyle = .sidebar）と、一覧の不透明な背景のままだった。
    private func applyGlassBackground() {
        guard LiquidGlass.isAvailable else { return }
        collectionView.backgroundColor = .clear
        let holder = UIView()
        let backdrop = LiquidBackdropView(dark: DotTheme.isOn || traitCollection.userInterfaceStyle == .dark)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(backdrop)
        if let glass = LiquidGlass.makeView(cornerRadius: 26) {
            glass.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(glass)
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: holder.topAnchor, constant: 8),
                glass.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8),
                glass.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 8),
                glass.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8),
            ])
        }
        backdrop.frame = holder.bounds
        collectionView.backgroundView = holder
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "プリントノート"
        // 今のアプリと同じく、いちばん上に太い題名（サイドバーでも大きな題名にする）。
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        collectionView.accessibilityIdentifier = "librarySidebar"
        applyGlassBackground()
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true

        // 今のアプリと同じく、設定は題名の行の右に置く（新しいフォルダは「フォルダ」の見出しの「＋」、検索は一覧へ）。
        let settings = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction(title: "設定") { [weak self] _ in
                guard let self else { return }
                AppNavigation.presentSettings(from: self)
            }
        )
        settings.accessibilityIdentifier = "settingsButton"
        settings.accessibilityLabel = "設定"
        navigationItem.rightBarButtonItem = settings

        configureDataSource()
        applySnapshots(animated: false)

        NotificationCenter.default.addObserver(self, selector: #selector(libraryDidChange), name: .libraryDidChange, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(libraryDidShowScope), name: .libraryDidShowScope, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange), name: ThemeService.didChange, object: nil)
        // 学習の行の数: 予定・問題が変わった時、秘書の知らせが来た時、日付が変わった時に数え直す。
        for name in [Notification.Name.agendaDataChanged, .problemBoxChanged, SecretaryService.didChange, SecretaryActionCenter.didChange,
                     UIApplication.significantTimeChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(studyDataDidChange), name: name, object: nil)
        }
    }

    @objc private func studyDataDidChange() {
        guard isViewLoaded else { return }
        let counts = collectStudyCounts()
        guard counts != studyCounts else { return }
        studyCounts = counts
        refreshVisibleStudyRows()
    }

    /// 見えている「学習」の行を付け直す（数だけ変わった時）。
    private func refreshVisibleStudyRows() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard dataSource?.sectionIdentifier(for: indexPath.section) == .study,
                  let item = dataSource?.itemIdentifier(for: indexPath),
                  let cell = collectionView.cellForItem(at: indexPath) as? UICollectionViewListCell else { continue }
            configure(cell, item: item)
        }
    }

    @objc private func themeDidChange() {
        guard isViewLoaded else { return }
        collectionView.collectionViewLayout.invalidateLayout()
        applySnapshots(animated: false)
        refreshSectionHeaders()
    }

    /// アプリ全体の検索。見つけたノートは、いま見えている側に開く（一覧の検索の欄の右の印と同じ）。
    func presentGlobalSearch() {
        let navigation = (splitViewController as? LibrarySplitViewController)?.currentNavigation ?? navigationController
        AppNavigation.presentGlobalSearch(from: self, store: library.store, cards: library.cards, navigation: navigation)
    }

    @objc private func libraryDidChange() {
        applySnapshots(animated: true)
    }

    @objc private func libraryDidShowScope() {
        selectShownScope(animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isCompact {
            for indexPath in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: indexPath, animated: animated)
            }
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            guard let self else { return nil }
            var config = UICollectionLayoutListConfiguration(appearance: self.isCompact ? .insetGrouped : .sidebar)
            // iPadOS 26 は、横の欄をシステムのガラスのままにする（塗ると Liquid Glass が消える）。
            if LiquidGlass.isAvailable {
                // iPadOS 26: 一覧の背景は透明にし、下に敷いた浮いたガラスの板（applyGlassBackground）を見せる。
                config.backgroundColor = .clear
            } else if DotTheme.isOn {
                config.backgroundColor = DotTheme.background
            }
            let section = self.dataSource?.sectionIdentifier(for: sectionIndex)
            // 「学習」「ライブラリ」は見出しだけ、「フォルダ」は見出しの行でたたむ（今のアプリと同じ）。
            config.headerMode = section == .folders ? .firstItemInSection : .supplementary
            config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.swipeActions(at: indexPath)
            }
            return NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
        }
    }

    // MARK: 中身

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
            self?.configure(cell, item: item)
        }
        let headerRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.contentConfiguration = self.headerContent(title: "フォルダ")
            // 今のアプリと同じく、「フォルダ」の見出しの右に「＋」（新しいフォルダ）と、たたむ印。
            // iPadOS 26 はバーのボタンと同じガラスのボタン（それより前は今までの文字だけのボタン）。
            var addConfig = LiquidGlass.plain()
            addConfig.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            addConfig.contentInsets = .zero
            let add = LiquidGlass.button(configuration: LiquidGlass.glassButton(addConfig, prominent: false))
            add.tintColor = DotTheme.isOn ? DotTheme.textSecondary : nil
            add.accessibilityIdentifier = "sidebarNewFolderButton"
            add.accessibilityLabel = "新しいフォルダ"
            add.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
            self.folderAddButton = add
            add.addAction(UIAction { [weak self] _ in
                self?.actions.askNewFolder(parent: "", openAfter: true)
            }, for: .primaryActionTriggered)
            cell.accessories = [
                .customView(configuration: .init(
                    customView: add,
                    placement: .trailing(displayed: .always),
                    maintainsFixedSize: true
                )),
                .outlineDisclosure(options: .init(style: .header)),
            ]
            cell.accessibilityIdentifier = "sidebarFoldersHeader"
        }
        let sectionHeaderRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let self else { return }
            header.contentConfiguration = self.sectionHeaderContent(at: indexPath)
        }
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { collectionView, indexPath, item in
            if item == .foldersHeader {
                return collectionView.dequeueConfiguredReusableCell(using: headerRegistration, for: indexPath, item: item)
            }
            return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: sectionHeaderRegistration, for: indexPath)
        }
        dataSource.sectionSnapshotHandlers.willExpandItem = { [weak self] item in self?.setExpanded(item, true) }
        dataSource.sectionSnapshotHandlers.willCollapseItem = { [weak self] item in self?.setExpanded(item, false) }
    }

    /// 見出しの文字（「学習」「ライブラリ」「フォルダ」）。ドットのテーマでは灰色の字。
    private func headerContent(title: String) -> UIListContentConfiguration {
        var content = isCompact ? UIListContentConfiguration.groupedHeader() : UIListContentConfiguration.sidebarHeader()
        content.text = title
        if DotTheme.isOn { content.textProperties.color = DotTheme.textSecondary }
        return content
    }

    private func sectionHeaderContent(at indexPath: IndexPath) -> UIListContentConfiguration {
        let section = dataSource?.sectionIdentifier(for: indexPath.section)
        return headerContent(title: section == .study ? "学習" : "ライブラリ")
    }

    /// 見えている「学習」「ライブラリ」の見出しを付け直す（テーマを変えた時）。
    private func refreshSectionHeaders() {
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
            guard let header = collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: indexPath)
                as? UICollectionViewListCell else { continue }
            header.contentConfiguration = sectionHeaderContent(at: indexPath)
        }
        if let indexPath = dataSource?.indexPath(for: .foldersHeader),
           let cell = collectionView.cellForItem(at: indexPath) as? UICollectionViewListCell {
            cell.contentConfiguration = headerContent(title: "フォルダ")
        }
        folderAddButton?.tintColor = DotTheme.isOn ? DotTheme.textSecondary : nil
    }

    private func setExpanded(_ item: Item, _ value: Bool) {
        switch item {
        case .foldersHeader: foldersExpanded = value
        case .scope(.folder(let path)):
            if value { expanded.insert(path) } else { expanded.remove(path) }
        default: break
        }
    }

    private func configure(_ cell: UICollectionViewListCell, item: Item) {
        var content = cell.defaultContentConfiguration()
        var accessories: [UICellAccessory] = []
        var count = 0
        switch item {
        case .scope(let scope):
            content.text = scope.title
            count = library.count(for: scope)
            switch scope {
            case .all:
                content.text = "すべて"
                content.image = UIImage(systemName: "square.grid.2x2")
            case .favorites:
                content.image = UIImage(systemName: "star")
            case .unfiled:
                content.image = UIImage(systemName: "tray")
            case .trash:
                content.image = UIImage(systemName: "trash")
            case .folder(let path):
                content.image = UIImage(systemName: "folder")
                let color = library.tree.colorOf(path)
                if color != 0 { content.imageProperties.tintColor = LibraryColors.folder(color) }
                if library.tree.isFavorite(path) {
                    accessories.append(.customView(configuration: .init(
                        customView: UIImageView(image: UIImage(systemName: "star.fill")),
                        placement: .trailing(displayed: .always),
                        tintColor: .systemYellow,
                        maintainsFixedSize: true
                    )))
                }
                if !library.childFolders(of: path).isEmpty {
                    accessories.append(.outlineDisclosure())
                }
            }
            cell.accessibilityIdentifier = "sidebar-\(scope)"
        case .todayReview:
            content.text = "今日の復習"
            content.image = UIImage(systemName: "sun.max")
            cell.accessibilityIdentifier = "sidebar-todayReview"
        case .decks:
            // 今のアプリの「カード」（今日の復習の枚数を出す）。
            content.text = "カード"
            content.image = UIImage(systemName: "rectangle.on.rectangle.angled")
            count = studyCounts.count(for: item)
            cell.accessibilityIdentifier = "sidebar-decks"
        case .weakPoints:
            content.text = "苦手"
            content.image = UIImage(systemName: "exclamationmark.triangle")
            cell.accessibilityIdentifier = "sidebar-weakPoints"
        case .agenda:
            content.text = "今日の予定"
            content.image = UIImage(systemName: "calendar")
            count = studyCounts.count(for: item)
            cell.accessibilityIdentifier = "sidebar-agenda"
        case .assignments:
            content.text = "問題"
            content.image = UIImage(systemName: "pencil.and.list.clipboard")
            count = studyCounts.count(for: item)
            cell.accessibilityIdentifier = "sidebar-assignments"
        case .problemBox:
            content.text = "問題の箱"
            content.image = UIImage(systemName: "tray.full")
            count = studyCounts.count(for: item)
            cell.accessibilityIdentifier = "sidebar-problemBox"
        case .sapuri:
            content.text = "受講予定表"
            content.image = UIImage(systemName: "tablecells")
            cell.accessibilityIdentifier = "sidebar-sapuri"
        case .morningAudio:
            content.text = "今朝の音声"
            content.image = UIImage(systemName: "headphones")
            cell.accessibilityIdentifier = "sidebar-morningAudio"
        case .secretary:
            content.text = "秘書"
            content.image = UIImage(systemName: "person.crop.circle.badge.checkmark")
            count = studyCounts.count(for: item)
            cell.accessibilityIdentifier = "sidebar-secretary"
        case .agent:
            content.text = "エージェント"
            content.image = UIImage(systemName: "sparkles")
            cell.accessibilityIdentifier = "sidebar-agent"
        case .foldersHeader:
            break
        }
        if DotTheme.isOn {
            applyDotStyle(to: cell, item: item, content: &content, accessories: &accessories, count: count)
        } else {
            if count > 0 {
                // 学習の行の数は強調の色・太字（今のアプリの highlightCount）。ライブラリの冊数は灰色。
                let highlighted = Self.highlightsCount(item)
                let size = UIFont.preferredFont(forTextStyle: .subheadline).pointSize
                accessories.insert(.label(text: "\(count)", options: .init(
                    isHidden: false,
                    reservedLayoutWidth: .actual,
                    tintColor: highlighted ? .tintColor : .secondaryLabel,
                    font: .monospacedDigitSystemFont(ofSize: size, weight: highlighted ? .semibold : .regular),
                    adjustsFontForContentSizeCategory: true
                )), at: 0)
            }
            cell.configurationUpdateHandler = nil
            cell.backgroundConfiguration = cell.defaultBackgroundConfiguration()
        }
        if isCompact {
            accessories.append(.disclosureIndicator())
        }
        cell.contentConfiguration = content
        cell.accessories = accessories
    }

    /// ドットのテーマ（黒）: 「01  すべて」のように番号を付け、数は点の数字。選んだ行は少し明るい面。
    private func applyDotStyle(
        to cell: UICollectionViewListCell, item: Item,
        content: inout UIListContentConfiguration, accessories: inout [UICellAccessory], count: Int
    ) {
        let title = content.text ?? ""
        if let index = numberedItems.firstIndex(of: item) {
            // 番号の行は記号を出さない（番号が目印）。
            content.image = nil
            let text = NSMutableAttributedString(string: DotHeading.number(index + 1) + "   ", attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: DotTheme.textSecondary,
            ])
            text.append(NSAttributedString(string: title, attributes: [
                .font: UIFont.preferredFont(forTextStyle: .body),
                .foregroundColor: DotTheme.text,
            ]))
            content.attributedText = text
        } else {
            content.textProperties.color = DotTheme.text
            content.imageProperties.tintColor = DotTheme.textSecondary
        }
        if count > 0 {
            let color: UIColor
            if Self.highlightsCount(item) {
                color = DotTheme.accent
            } else {
                color = item == .scope(.trash) ? DotTheme.textSecondary : DotTheme.dotNeutral
            }
            let label = DotMatrixLabel(pitch: 1.6, color: color)
            label.text = "\(count)"
            label.spokenText = Self.highlightsCount(item) ? "\(count)件" : "\(count)冊"
            label.frame = CGRect(origin: .zero, size: label.intrinsicContentSize)
            accessories.insert(.customView(configuration: .init(
                customView: label,
                placement: .trailing(displayed: .always),
                maintainsFixedSize: true
            )), at: 0)
        }
        let compact = isCompact
        cell.configurationUpdateHandler = { cell, state in
            var background = cell.defaultBackgroundConfiguration().updated(for: state)
            background.cornerRadius = 12
            if state.cellDropState == .targeted {
                background.backgroundColor = DotTheme.accent.withAlphaComponent(0.25)
            } else if state.isSelected || state.isHighlighted {
                // 選んでいる行は、iPadOS 26 ではガラスの面（それより前は持ち上げた面の色）。
                if let glass = LiquidGlass.makeView(cornerRadius: 12) {
                    background.customView = glass
                    background.backgroundColor = .clear
                    background.cornerRadius = 0
                } else {
                    background.backgroundColor = DotTheme.tileRaised
                }
            } else {
                background.backgroundColor = compact ? DotTheme.tile : .clear
            }
            cell.backgroundConfiguration = background
        }
    }

    private func applySnapshots(animated: Bool) {
        guard let dataSource else { return }
        // 今のアプリのサイドメニューと同じ順: 学習 → ライブラリ → フォルダ。
        let libraryItems = Self.libraryItems
        let studyItems = Self.studyItems(
            hasCards: library.cards != nil,
            hasAgenda: AppServices.shared?.agenda != nil,
            hasSecretary: AppServices.shared?.secretary != nil
        )
        numberedItems = studyItems + libraryItems
        studyCounts = collectStudyCounts()

        var studySnapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        studySnapshot.append(studyItems)
        dataSource.apply(studySnapshot, to: .study, animatingDifferences: animated)

        var librarySnapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        librarySnapshot.append(libraryItems)
        dataSource.apply(librarySnapshot, to: .library, animatingDifferences: animated)

        var folderSnapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        folderSnapshot.append([.foldersHeader])
        var existing = Set<String>()
        func addChildren(of parent: String, under parentItem: Item) {
            let children = library.childFolders(of: parent)
            folderSnapshot.append(children.map { Item.scope(.folder($0)) }, to: parentItem)
            for child in children {
                existing.insert(child)
                addChildren(of: child, under: .scope(.folder(child)))
            }
        }
        addChildren(of: "", under: .foldersHeader)
        expanded = expanded.intersection(existing)
        if foldersExpanded { folderSnapshot.expand([.foldersHeader]) }
        folderSnapshot.expand(expanded.map { Item.scope(.folder($0)) })
        dataSource.apply(folderSnapshot, to: .folders, animatingDifferences: animated)

        // 同じ行（数・色・星だけ変わった行）は差分で描き直されないので、見えている行を付け直す。
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = dataSource.itemIdentifier(for: indexPath), item != .foldersHeader,
                  let cell = collectionView.cellForItem(at: indexPath) as? UICollectionViewListCell else { continue }
            configure(cell, item: item)
        }
        selectShownScope(animated: false)
    }

    /// 一覧に出ている場所を選んだ状態にする（フォルダなら、親を開く）。
    private func selectShownScope(animated: Bool) {
        guard !isCompact, let dataSource else { return }
        let scope = library.shownScope
        if case .folder(let path) = scope {
            let ancestors = FolderTree.ancestorsAndSelf(FolderTree.parentOf(path))
            let needsHeader = !foldersExpanded
            let missing = ancestors.filter { !expanded.contains($0) }
            if needsHeader || !missing.isEmpty {
                foldersExpanded = true
                expanded.formUnion(missing)
                var snapshot = dataSource.snapshot(for: .folders)
                snapshot.expand([.foldersHeader] + missing.map { Item.scope(.folder($0)) })
                dataSource.apply(snapshot, to: .folders, animatingDifferences: animated)
            }
        }
        let item: Item = .scope(scope)
        guard let indexPath = dataSource.indexPath(for: item) else { return }
        if collectionView.indexPathsForSelectedItems?.contains(indexPath) == true { return }
        collectionView.selectItem(at: indexPath, animated: animated, scrollPosition: [])
    }

    /// 単語帳を選んだ状態にする（一覧の場所ではないので、外から呼ぶ）。
    func selectDecks() {
        select(.decks)
    }

    /// 行を選んだ状態にする（単語帳・苦手など、一覧の場所ではない行）。
    func select(_ item: Item) {
        guard let indexPath = dataSource?.indexPath(for: item) else { return }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
    }

    /// シートを出す行（予定と課題・秘書）を押した後、選んだ印を元の場所に戻す。
    func restoreSelection(to item: Item?) {
        for indexPath in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: indexPath, animated: true)
        }
        guard !isCompact else { return }
        if let item {
            select(item)
        } else {
            selectShownScope(animated: true)
        }
    }

    // MARK: 選ぶ

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath) != .foldersHeader
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        // 選んだ色を先に画面に出してから、右の画面を作る（押した瞬間に反応が見えるように）。
        CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            self?.onSelect(item)
        }
    }

    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let item = dataSource.itemIdentifier(for: indexPaths[0]) else { return nil }
        switch item {
        case .scope(.folder(let path)):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                self?.actions.folderMenu(path)
            }
        case .scope(.trash):
            guard !library.trash.isEmpty else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: "ゴミ箱を空にする", image: UIImage(systemName: "trash.slash"), attributes: .destructive) { _ in
                        self?.actions.confirmEmptyTrash()
                    },
                ])
            }
        case .foldersHeader:
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: "新しいフォルダ", image: UIImage(systemName: "folder.badge.plus")) { _ in
                        self?.actions.askNewFolder(parent: "", openAfter: true)
                    },
                ])
            }
        default:
            return nil
        }
    }

    private func swipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case .scope(.folder(let path))? = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.actions.confirmDeleteFolder(path)
            done(true)
        }
        delete.image = UIImage(systemName: "trash")
        let rename = UIContextualAction(style: .normal, title: "名前を変更") { [weak self] _, _, done in
            self?.actions.askRenameFolder(path)
            done(true)
        }
        rename.image = UIImage(systemName: "pencil")
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }

    // MARK: ドラッグ（フォルダを別のフォルダへ）

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard case .scope(.folder(let path))? = dataSource.itemIdentifier(for: indexPath) else { return [] }
        return [LibraryDragItem.folder(path).dragItem(title: FolderTree.nameOf(path))]
    }

    // MARK: ドロップ（ノート・フォルダを行に落とす）

    private func target(at indexPath: IndexPath?) -> LibraryDropTarget? {
        guard let indexPath, case .scope(let scope)? = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return LibraryDropTarget(scope: scope)
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        let items = LibraryDragItem.items(in: session)
        guard !items.isEmpty, let target = target(at: destinationIndexPath) else {
            return UICollectionViewDropProposal(operation: .cancel)
        }
        let library = library
        let allowed = LibraryDrop.canDrop(
            items,
            on: target,
            groupOf: { library.document(id: $0)?.group },
            isFavorite: { library.document(id: $0)?.isFavorite ?? false }
        )
        return allowed
            ? UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
            : UICollectionViewDropProposal(operation: .forbidden)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        let items = LibraryDragItem.items(in: coordinator.session)
        guard !items.isEmpty, let target = target(at: coordinator.destinationIndexPath) else { return }
        LibraryDrop.perform(items, on: target, library: library)
    }
}
