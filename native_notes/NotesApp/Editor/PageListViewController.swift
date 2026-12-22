import UIKit

/// ページ一覧（編集画面から出すシート）。プレビューやファイルの「ページを表示」と同じ、サムネイルの格子。
///
/// 今のアプリのページ一覧（page_sidebar.dart）と同じ働き:
/// - 開いたとき、いまのページへスクロールする。タップでそのページへ移る
/// - 長押しのメニュー: 前に追加・後ろに追加・複製・しおり・削除
/// - ドラッグで並べ替え
/// - 「選択」で複数のページを選んで、まとめて複製・削除
/// - しおりの付いたページだけに絞る
///
/// ノートの中身は持たず、変更は delegate（編集画面）に頼む。編集画面は変えた後に `reload(_:)` を呼ぶ。
@MainActor
protocol PageListDelegate: AnyObject {
    func pageList(_ list: PageListViewController, open index: Int)
    func pageList(_ list: PageListViewController, insertBlankAt index: Int)
    func pageList(_ list: PageListViewController, duplicate pageIDs: [String])
    func pageList(_ list: PageListViewController, move pageID: String, to index: Int)
    func pageList(_ list: PageListViewController, delete pageIDs: Set<String>)
    func pageList(_ list: PageListViewController, toggleBookmark pageID: String)
    func pageList(_ list: PageListViewController, applyTemplate style: PageTemplateStyle, to pageIDs: [String])
    func pageList(_ list: PageListViewController, restoreOriginal pageID: String)
}

@MainActor
final class PageListViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    weak var delegate: PageListDelegate?

    private var document: StudyDocument
    private var currentIndex: Int
    private let thumbnails: PageThumbnailRenderer
    private var bookmarkedOnly = false
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let filterControl = UISegmentedControl(items: ["すべて", "しおり"])
    private var didScrollToCurrent = false

    init(document: StudyDocument, currentIndex: Int, thumbnails: PageThumbnailRenderer) {
        self.document = document
        self.currentIndex = currentIndex
        self.thumbnails = thumbnails
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = "ページ"
        configureCollectionView()
        configureBars()
        applySnapshot(animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didScrollToCurrent, collectionView.bounds.height > 0 else { return }
        didScrollToCurrent = true
        let id = document.pages.indices.contains(currentIndex) ? document.pages[currentIndex].id : nil
        if let id, let path = dataSource.indexPath(for: id) {
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
    }

    // MARK: 中身を入れ替える（編集画面が変えた後）

    func reload(_ document: StudyDocument, currentIndex: Int? = nil) {
        self.document = document
        if let currentIndex { self.currentIndex = currentIndex }
        self.currentIndex = min(self.currentIndex, max(document.pages.count - 1, 0))
        applySnapshot(animated: true)
        // 中身が変わったページ（複製・回転など）の絵も描き直す。
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        updateBars()
    }

    // MARK: 格子

    private func configureCollectionView() {
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: Self.layout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.accessibilityIdentifier = "pageGrid"
        view.addSubview(collectionView)

        let registration = UICollectionView.CellRegistration<PageThumbnailCell, String> { [weak self] cell, _, pageID in
            guard let self, let index = self.document.pages.firstIndex(where: { $0.id == pageID }) else { return }
            let page = self.document.pages[index]
            cell.configure(
                number: index + 1,
                total: self.document.pages.count,
                aspect: page.imageHeight > 0 ? page.imageWidth / page.imageHeight : 1 / 1.414,
                isCurrent: index == self.currentIndex,
                isBookmarked: self.document.isBookmarked(pageID: pageID)
            )
            cell.pageID = pageID
            self.thumbnails.image(for: page, noteID: self.document.id) { [weak cell] image in
                guard let cell, cell.pageID == pageID else { return }
                cell.setImage(image)
            }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, pageID in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: pageID)
        }
    }

    /// 幅に合わせて、1枚 150〜190 点ほどの列にする。
    ///
    /// 1枚の幅は列の数から決めて、はっきり渡す（12/23 シミュレーター確認: サムネイルが一覧の幅いっぱいの1枚になり、
    /// 2列目が画面の外にはみ出していた。`repeatingSubitem:count:` は、旧い `subitem:count:` と違って
    /// 部品の幅（ここでは fractionalWidth(1) = 列の幅いっぱい）をそのまま使うため）。
    private static func layout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let columns = max(2, Int((width - 32) / 170))
            let spacing: CGFloat = 16
            let usable = max(width - 40 - spacing * CGFloat(columns - 1), CGFloat(columns) * 60)
            let itemWidth = (usable / CGFloat(columns)).rounded(.down)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(itemWidth), heightDimension: .estimated(240)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240)),
                repeatingSubitem: item,
                count: columns
            )
            group.interItemSpacing = .fixed(spacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 20
            section.contentInsets = .init(top: 16, leading: 20, bottom: 24, trailing: 20)
            return section
        }
    }

    private var shownPageIDs: [String] {
        document.pages.filter { !bookmarkedOnly || document.isBookmarked(pageID: $0.id) }.map(\.id)
    }

    private func applySnapshot(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(shownPageIDs)
        dataSource.apply(snapshot, animatingDifferences: animated)
        updateEmptyState()
    }

    private func updateEmptyState() {
        if bookmarkedOnly && shownPageIDs.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "bookmark")
            config.text = "しおりはまだありません"
            config.secondaryText = "ページを長押しして「しおりを付ける」を選ぶと、ここに出ます。"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    // MARK: バー

    private func configureBars() {
        filterControl.selectedSegmentIndex = 0
        filterControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.bookmarkedOnly = self.filterControl.selectedSegmentIndex == 1
            self.applySnapshot(animated: true)
        }, for: .valueChanged)
        filterControl.accessibilityIdentifier = "pageFilter"
        navigationItem.titleView = filterControl
        updateBars()
    }

    private func updateBars() {
        if isEditing {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.setEditing(false, animated: true)
            })
            let selected = selectedPageIDs
            let duplicate = UIBarButtonItem(title: "複製", image: UIImage(systemName: "plus.square.on.square"), primaryAction: UIAction { [weak self] _ in
                self?.duplicateSelected()
            })
            duplicate.isEnabled = !selected.isEmpty
            let delete = UIBarButtonItem(title: "削除", image: UIImage(systemName: "trash"), primaryAction: UIAction { [weak self] _ in
                self?.confirmDeleteSelected()
            })
            delete.tintColor = .systemRed
            // 全部は消せない（ノートには1ページは残す）。
            delete.isEnabled = !selected.isEmpty && selected.count < document.pages.count
            delete.accessibilityIdentifier = "deleteSelectedPages"
            // 消す操作は右端に置き、複製とは別のまとまりに離す（押し間違えない。docs/DESIGN-RULES.md）。
            navigationItem.rightBarButtonItems = [delete, UIBarButtonItem.fixedSpace(0), duplicate]
        } else {
            let select = UIBarButtonItem(title: "選択", primaryAction: UIAction { [weak self] _ in
                self?.setEditing(true, animated: true)
            })
            select.accessibilityIdentifier = "selectPages"
            navigationItem.leftBarButtonItem = select
            let done = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
            navigationItem.rightBarButtonItems = [done]
        }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        collectionView.isEditing = editing
        if !editing {
            for path in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: path, animated: animated)
            }
        }
        updateBars()
    }

    private var selectedPageIDs: [String] {
        let chosen = Set((collectionView.indexPathsForSelectedItems ?? []).compactMap { dataSource.itemIdentifier(for: $0) })
        return document.pages.map(\.id).filter { chosen.contains($0) }
    }

    private func duplicateSelected() {
        let ids = selectedPageIDs
        setEditing(false, animated: true)
        delegate?.pageList(self, duplicate: ids)
    }

    private func confirmDeleteSelected() {
        let ids = Set(selectedPageIDs)
        guard !ids.isEmpty else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "\(ids.count)ページを削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.setEditing(false, animated: true)
            self.delegate?.pageList(self, delete: ids)
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
        present(sheet, animated: true)
    }

    // MARK: タップ・メニュー

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if isEditing {
            updateBars()
            return
        }
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath),
              let index = document.pages.firstIndex(where: { $0.id == id }) else { return }
        delegate?.pageList(self, open: index)
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if isEditing { updateBars() }
    }

    // 2本指でなぞると、選ぶ状態になって続けて選べる（写真・ファイル・ライブラリの一覧と同じ）。

    func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        true
    }

    func collectionView(_ collectionView: UICollectionView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        if !isEditing { setEditing(true, animated: true) }
    }

    /// 長押しで持ち上げるのはページの紙だけ（下の番号は入れない）。角の丸みも合わせる。
    func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
                        highlightPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
        contextMenuPreview(at: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
                        dismissalPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
        contextMenuPreview(at: indexPath)
    }

    private func contextMenuPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? PageThumbnailCell else { return nil }
        let paper = cell.paperView
        guard paper.window != nil, !paper.bounds.isEmpty else { return nil }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: paper.bounds, cornerRadius: paper.layer.cornerRadius)
        return UITargetedPreview(view: paper, parameters: parameters)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard !isEditing, indexPaths.count == 1, let id = dataSource.itemIdentifier(for: indexPaths[0]),
              let index = document.pages.firstIndex(where: { $0.id == id }) else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let bookmarked = self.document.isBookmarked(pageID: id)
            let add = UIMenu(options: .displayInline, children: [
                UIAction(title: "前にページを追加", image: UIImage(systemName: "arrow.up.doc")) { [weak self] _ in
                    guard let self else { return }
                    self.delegate?.pageList(self, insertBlankAt: index)
                },
                UIAction(title: "後ろにページを追加", image: UIImage(systemName: "arrow.down.doc")) { [weak self] _ in
                    guard let self else { return }
                    self.delegate?.pageList(self, insertBlankAt: index + 1)
                },
                UIAction(title: "複製", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                    guard let self else { return }
                    self.delegate?.pageList(self, duplicate: [id])
                },
            ])
            let mark = UIAction(
                title: bookmarked ? "しおりを外す" : "しおりを付ける",
                image: UIImage(systemName: bookmarked ? "bookmark.slash" : "bookmark")
            ) { [weak self] _ in
                guard let self else { return }
                self.delegate?.pageList(self, toggleBookmark: id)
            }
            let delete = UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                self.delegate?.pageList(self, delete: [id])
            }
            if self.document.pages.count <= 1 { delete.attributes = [.destructive, .disabled] }
            let page = self.document.pages[index]
            var background: [UIMenuElement] = PageTemplateStyle.allCases.map { style in
                UIAction(title: style.label, image: UIImage(systemName: style.symbolName), state: page.templateStyle == style ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.delegate?.pageList(self, applyTemplate: style, to: [id])
                }
            }
            if page.originalImageKey != nil {
                background.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: "元のページに戻す", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                        guard let self else { return }
                        self.delegate?.pageList(self, restoreOriginal: id)
                    },
                ]))
            }
            let template = UIMenu(title: "テンプレートを変更", image: UIImage(systemName: "doc.richtext"), children: background)
            return UIMenu(children: [add, UIMenu(options: .displayInline, children: [mark, template]), UIMenu(options: .displayInline, children: [delete])])
        }
    }

    // MARK: 並べ替え（ドラッグ）

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        // しおりで絞っている時・選んでいる時は並べ替えない（どこへ入るか分かりにくいため）。
        guard !isEditing, !bookmarkedOnly, let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = id
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil, !bookmarkedOnly else { return UICollectionViewDropProposal(operation: .forbidden) }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first, let source = item.sourceIndexPath,
              let id = item.dragItem.localObject as? String else { return }
        let count = collectionView.numberOfItems(inSection: 0)
        let destination = min(coordinator.destinationIndexPath?.item ?? count - 1, count - 1)
        guard destination != source.item else { return }
        // 先に見た目を動かし、それからノートを変える（編集画面が reload を呼ぶ）。
        var snapshot = dataSource.snapshot()
        let ids = snapshot.itemIdentifiers
        if destination < ids.count, ids[destination] != id {
            if destination > source.item {
                snapshot.moveItem(id, afterItem: ids[destination])
            } else {
                snapshot.moveItem(id, beforeItem: ids[destination])
            }
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        coordinator.drop(item.dragItem, toItemAt: IndexPath(item: destination, section: 0))
        delegate?.pageList(self, move: id, to: destination)
    }
}

// MARK: - 1枚のセル

final class PageThumbnailCell: UICollectionViewCell {
    var pageID: String?
    private let frameView = UIView()
    /// ページの紙（長押しで持ち上げる所）。
    var paperView: UIView { frameView }
    private let imageView = UIImageView()
    private let numberLabel = UILabel()
    private let bookmarkView = UIImageView(image: UIImage(systemName: "bookmark.fill"))
    private let checkView = UIImageView()
    private var aspectConstraint: NSLayoutConstraint?
    private var isCurrentPage = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        frameView.backgroundColor = .white
        frameView.layer.cornerRadius = 6
        frameView.layer.cornerCurve = .continuous
        frameView.layer.shadowColor = UIColor.black.cgColor
        frameView.layer.shadowOpacity = 0.12
        frameView.layer.shadowRadius = 4
        frameView.layer.shadowOffset = CGSize(width: 0, height: 1)
        frameView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.layer.cornerRadius = 6
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        // 絵の大きさ（何千点もある）でセルの高さが決まらないよう、形はページの縦横比に任せる。
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentHuggingPriority(.defaultLow, for: .vertical)
        imageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        frameView.addSubview(imageView)

        numberLabel.font = .preferredFont(forTextStyle: .footnote)
        numberLabel.adjustsFontForContentSizeCategory = true
        numberLabel.textAlignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false

        bookmarkView.tintColor = .systemRed
        bookmarkView.preferredSymbolConfiguration = .init(pointSize: 15, weight: .semibold)
        bookmarkView.translatesAutoresizingMaskIntoConstraints = false
        frameView.addSubview(bookmarkView)

        checkView.preferredSymbolConfiguration = .init(pointSize: 22, weight: .regular)
        checkView.translatesAutoresizingMaskIntoConstraints = false
        frameView.addSubview(checkView)

        contentView.addSubview(frameView)
        contentView.addSubview(numberLabel)
        NSLayoutConstraint.activate([
            frameView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            frameView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            frameView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            imageView.topAnchor.constraint(equalTo: frameView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: frameView.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: frameView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: frameView.trailingAnchor),
            bookmarkView.topAnchor.constraint(equalTo: frameView.topAnchor, constant: -2),
            bookmarkView.trailingAnchor.constraint(equalTo: frameView.trailingAnchor, constant: -8),
            checkView.bottomAnchor.constraint(equalTo: frameView.bottomAnchor, constant: -6),
            checkView.trailingAnchor.constraint(equalTo: frameView.trailingAnchor, constant: -6),
            numberLabel.topAnchor.constraint(equalTo: frameView.bottomAnchor, constant: 6),
            numberLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            numberLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    func configure(number: Int, total: Int, aspect: Double, isCurrent: Bool, isBookmarked: Bool) {
        aspectConstraint?.isActive = false
        aspectConstraint = frameView.heightAnchor.constraint(equalTo: frameView.widthAnchor, multiplier: CGFloat(1 / max(aspect, 0.1)))
        aspectConstraint?.priority = .init(999)
        aspectConstraint?.isActive = true
        isCurrentPage = isCurrent
        numberLabel.text = "\(number)"
        bookmarkView.isHidden = !isBookmarked
        imageView.image = nil
        accessibilityLabel = "ページ \(number) / \(total)" + (isBookmarked ? "、しおり" : "")
        accessibilityIdentifier = "pageThumb\(number)"
        updateLook()
    }

    func setImage(_ image: UIImage) {
        imageView.image = image
    }

    override var isSelected: Bool {
        didSet { updateLook() }
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        updateLook(editing: state.isEditing)
    }

    private func updateLook(editing: Bool? = nil) {
        let isEditing = editing ?? (configurationState.isEditing)
        // いまのページは、プレビューと同じく枠を色で囲み、番号を色付きの丸にする。
        frameView.layer.borderWidth = isCurrentPage || isSelected ? 3 : 0
        frameView.layer.borderColor = UIColor.tintColor.cgColor
        numberLabel.textColor = isCurrentPage ? .tintColor : .secondaryLabel
        numberLabel.font = isCurrentPage
            ? UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .semibold))
            : .preferredFont(forTextStyle: .footnote)
        checkView.isHidden = !isEditing
        checkView.image = UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        checkView.tintColor = isSelected ? .tintColor : .systemGray2
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}

// MARK: - ページのサムネイル

/// ページ一覧の小さな絵を、裏の直列キューで描いて覚えておく。ノートを開いている間だけ使う。
/// 鍵は「ページの id と中身の指紋」なので、中身が変われば描き直す。
///
/// - 指紋（ページの JSON から作る）は裏のキューで計算する（前はセルごとにメインスレッドで JSON にしていた）。
///   その間は、そのページで前に出した絵をすぐ出し、中身が変わっていたら描き直した絵に差し替える。
/// - 描いた絵は Caches/Thumbnails/pages にも置き、開き直した時は描かずに読む。
/// - PDF と対応表は、ファイルが変わる（同期で届き直す）まで使い回す。
final class PageThumbnailRenderer: @unchecked Sendable {
    /// 絵の幅（ピクセル）。ページ一覧の1枚は 160〜200 点なので、2〜3倍の画面で引き伸ばさない大きさ。
    static let pixelWidth: Double = 540

    private let queue = DispatchQueue(label: "notes.page.thumbnail", qos: .userInitiated)
    /// 指紋 → 絵。
    private let cache = NSCache<NSString, RenderedThumbnail>()
    /// ページの id → そのページで最後に出した絵（中身が変わったかを調べる間に、すぐ出す用）。
    private let latest = NSCache<NSString, RenderedThumbnail>()
    private let imageDirectory: URL
    private let pdfURL: URL
    private let pageMapURL: URL
    /// 裏のキューの中だけで使う（PDFDocument は同時に複数のスレッドで使えない）。
    private let pdfs = PDFImporterCache(documents: 1, maps: 2)
    private let disk: ThumbnailDiskCache

    init(imageDirectory: URL, pdfURL: URL, pageMapURL: URL,
         disk: ThumbnailDiskCache = ThumbnailDiskCache(name: "pages", maxFiles: 1500, keepsOnePerNote: false)) {
        self.imageDirectory = imageDirectory
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
        self.disk = disk
        cache.countLimit = 300
        cache.totalCostLimit = NoteThumbnailRenderer.cacheLimitBytes
        latest.countLimit = 300
    }

    /// 絵を返す（どちらもメインスレッド）。前に出した絵があればすぐ返し、中身が変わっていれば描き直してもう一度返す。
    @MainActor
    func image(for page: StudyPage, noteID: String, completion: @escaping @MainActor @Sendable (UIImage) -> Void) {
        let shown = latest.object(forKey: page.id as NSString)
        if let shown {
            completion(shown.image)
        }
        queue.async { [self] in
            let background = pdfBackgroundSource(page: page)
            let fingerprint = ThumbnailFingerprint.of(page, extra: "page|\(Self.pixelWidth)|\(background?.stamp ?? "")")
            let key = Self.key(pageID: page.id, fingerprint: fingerprint) as NSString
            let rendered: RenderedThumbnail
            if let cached = cache.object(forKey: key) {
                rendered = cached
            } else if let stored = disk.image(noteID: noteID, fingerprint: Self.diskName(pageID: page.id, fingerprint: fingerprint)) {
                rendered = RenderedThumbnail(image: stored)
                cache.setObject(rendered, forKey: key, cost: rendered.byteCost)
            } else {
                let backgroundImage = background.flatMap { source in
                    try? source.importer.renderImage(pageAt: source.index, pixelsPerPoint: Self.pixelWidth / source.width)
                } ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(Self.pixelWidth * 1.5))
                guard let image = NoteThumbnailRenderer.draw(page: page, background: backgroundImage, imageDirectory: imageDirectory,
                                                             pixelWidth: Self.pixelWidth, usedArea: true) else { return }
                disk.store(image, noteID: noteID, fingerprint: Self.diskName(pageID: page.id, fingerprint: fingerprint))
                rendered = RenderedThumbnail(image: image)
                cache.setObject(rendered, forKey: key, cost: rendered.byteCost)
            }
            latest.setObject(rendered, forKey: page.id as NSString)
            // すぐ出した絵と同じなら、もう一度は返さない。
            guard rendered !== shown else { return }
            Task { @MainActor in completion(rendered.image) }
        }
    }

    /// PDF から作ったページなら、その PDF のページ。対応表はファイルが変わった時だけ読み直す（ページの複製で増える）。
    private func pdfBackgroundSource(page: StudyPage) -> PDFThumbnailSource? {
        guard !page.usesTemplate,
              let index = pdfs.pageMap(at: pageMapURL)[page.id],
              let importer = pdfs.importer(at: pdfURL),
              let size = try? importer.pageSize(at: index),
              size.width > 0,
              let stamp = PDFImporterCache.stamp(of: pdfURL)
        else { return nil }
        return PDFThumbnailSource(importer: importer, index: index, width: size.width, stamp: "\(stamp)#\(index)")
    }

    /// 覚えておく鍵（ページの id と中身の指紋）。
    static func key(pageID: String, fingerprint: String) -> String {
        "\(pageID)#\(fingerprint)"
    }

    /// ディスクに置く名前（ページの id の指紋と中身の指紋。ファイル名に使えない文字を入れない）。
    static func diskName(pageID: String, fingerprint: String) -> String {
        let folder = ThumbnailDiskCache.folderName(noteID: pageID)
        return "\(folder)-\(fingerprint)"
    }
}
