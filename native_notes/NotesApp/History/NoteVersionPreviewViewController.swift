import UIKit

/// 履歴バージョンの中身を見る画面。ページを縦に並べ、右上の「復元」で戻す（確かめてから）。
@MainActor
final class NoteVersionPreviewViewController: UICollectionViewController, UICollectionViewDelegateFlowLayout {
    private static let cellID = "page"

    private let version: NoteVersion
    private let renderer: NoteVersionRenderer
    private let onRestore: @MainActor (NoteVersion) -> Void
    private var pages: [StudyPage] = []
    private var failed = false
    private var loaded = false

    init(version: NoteVersion, renderer: NoteVersionRenderer, onRestore: @escaping @MainActor (NoteVersion) -> Void) {
        self.version = version
        self.renderer = renderer
        self.onRestore = onRestore
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 20
        layout.sectionInset = UIEdgeInsets(top: 16, left: 16, bottom: 32, right: 16)
        super.init(collectionViewLayout: layout)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NoteHistory.dateText(version.savedAt)
        navigationItem.largeTitleDisplayMode = .never
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.register(NoteVersionPageCell.self, forCellWithReuseIdentifier: Self.cellID)
        let restore = UIBarButtonItem(
            title: "復元",
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.onRestore(self.version)
            }
        )
        restore.style = .done
        restore.isEnabled = false
        restore.accessibilityIdentifier = "history-restore"
        navigationItem.rightBarButtonItem = restore

        renderer.loadDocument(version) { [weak self] document in
            guard let self else { return }
            self.loaded = true
            if let document {
                self.pages = document.pages
                self.navigationItem.rightBarButtonItem?.isEnabled = true
            } else {
                self.failed = true
            }
            self.collectionView.reloadData()
            self.setNeedsUpdateContentUnavailableConfiguration()
        }
    }

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        if !loaded {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        } else if failed || pages.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "exclamationmark.triangle")
            config.text = failed ? "このバージョンを読めませんでした" : "ページがありません"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.collectionView.collectionViewLayout.invalidateLayout()
        })
    }

    // MARK: ページ

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        pages.count
    }

    private func pageWidth() -> CGFloat {
        let available = collectionView.bounds.width - 32 - collectionView.adjustedContentInset.left - collectionView.adjustedContentInset.right
        return max(min(available, 900), 100)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let page = pages[indexPath.item]
        let width = pageWidth()
        let aspect = page.imageWidth > 0 ? page.imageHeight / page.imageWidth : 1754.0 / 1240.0
        return CGSize(width: width, height: (width * CGFloat(aspect)).rounded())
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath)
        guard let pageCell = cell as? NoteVersionPageCell else { return cell }
        let index = indexPath.item
        let pixelWidth = min(Double((pageWidth() * max(traitCollection.displayScale, 1)).rounded()), 1800)
        pageCell.pageNumber = index + 1
        pageCell.pageCount = pages.count
        pageCell.representedIndex = index
        if let image = renderer.cachedImage(for: version, pageIndex: index, pixelWidth: pixelWidth) {
            pageCell.image = image
        } else {
            pageCell.image = nil
            renderer.render(version, pageIndex: index, pixelWidth: pixelWidth) { [weak pageCell] image in
                guard let pageCell, pageCell.representedIndex == index else { return }
                pageCell.image = image
            }
        }
        return pageCell
    }
}

/// 1ページの絵（白い紙に薄い影）と、下のページ番号。
@MainActor
final class NoteVersionPageCell: UICollectionViewCell {
    private let imageView = UIImageView()
    var representedIndex = -1
    var pageNumber = 0 { didSet { updateAccessibility() } }
    var pageCount = 0 { didSet { updateAccessibility() } }

    var image: UIImage? {
        get { imageView.image }
        set { imageView.image = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .white
        contentView.layer.cornerRadius = 2
        contentView.layer.masksToBounds = true
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedIndex = -1
        imageView.image = nil
    }

    private func updateAccessibility() {
        accessibilityLabel = "ページ \(pageNumber) / \(pageCount)"
    }
}
