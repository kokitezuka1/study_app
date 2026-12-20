import UIKit

// ノートのタブの帯（今のアプリの NoteTabBar と同じ）。編集画面のナビゲーションバーのすぐ下に、細い帯で出す。
// - タブが2つ以上ある時だけ出す（1つだけなら出さない。Goodnotes・今のアプリと同じ）。狭い画面（iPhone・Slide Over）では出さない。
// - タップでそのノートへ（本棚に戻らず、編集画面を入れ替える）。×で閉じる。長押しで「新しいウインドウで開く」「他のタブを閉じる」「閉じる」。
// - 長押ししてドラッグで並べ替え。画面の端まで運ぶと、そのノートの新しいウインドウになる（本棚のドラッグと同じ）。
// - 並びはウインドウごと（Windows/NoteTabs.swift の NoteTabStore）。設定の「書く › ノートのタブ」で出さないようにできる。

/// タブ1つの見た目に使う中身。
struct NoteTabItem: Equatable, Sendable {
    var id: String
    var title: String
}

/// タブの帯（横に流れる一覧）。中身と操作は NoteTabsCoordinator が渡す。
@MainActor
final class NoteTabStripView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
    UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    /// 帯の高さ（pt）。
    static let height: CGFloat = 44
    /// 「タブが上」の時に、ナビゲーションバーの上に空ける高さ（帯 44 と、上下の 6 ずつのすき間）。
    /// すき間が無いと、帯のガラスとバーのボタンのガラスが付いて重なって見えた（12/21）。
    static let aboveGap: CGFloat = 6
    static var aboveRowHeight: CGFloat { height + aboveGap * 2 }
    /// タブ1つの幅（今のアプリと同じ 180）。
    static let tabWidth: CGFloat = 180
    /// 左に縦に並べる時の帯の幅（pt）。
    static let sideWidth: CGFloat = 200
    /// 数に合わせて縮める時の、タブ1つの一番小さい幅（pt）。
    static let minShrunkWidth: CGFloat = 96

    /// 最後のスクロールの位置（タブを押すと編集画面ごと入れ替わり、帯も作り直されるので、ここで覚えて引き継ぐ）。
    private static var lastOffset: CGPoint = .zero
    /// 中身を入れ替えた後、帯の大きさが決まったら開いているタブを見える所へ出す。
    private var needsRevealActive = false

    var onSelect: ((String) -> Void)?
    var onClose: ((String) -> Void)?
    var onCloseOthers: ((String) -> Void)?
    /// 開いているタブの「名前を変更」（タブをバーに入れると題名がバーに出ないため）。
    var onRename: ((String) -> Void)?
    /// 並べ替えた（動かしたノート, 外した後の並びでの位置）。
    var onMove: ((String, Int) -> Void)?
    /// 新しいウインドウで開く（開けない時は nil）。
    var onOpenInNewWindow: ((String) -> Void)?

    private(set) var items: [NoteTabItem] = []
    private(set) var activeID: String?
    private let collectionView: UICollectionView
    private let flowLayout: UICollectionViewFlowLayout
    // iPadOS 26 は Liquid Glass（横の帯は、まわりのボタンと同じカプセル形）。それより前は今までのすりガラス。
    private let background = UIVisualEffectView(effect: LiquidGlass.effect(fallback: .systemChromeMaterial))
    private let hairline = UIView()

    /// 左に縦に並べるか（false なら上に横に並べる）。
    var isVertical = false {
        didSet {
            guard isVertical != oldValue else { return }
            flowLayout.scrollDirection = isVertical ? .vertical : .horizontal
            collectionView.alwaysBounceHorizontal = !isVertical
            collectionView.alwaysBounceVertical = isVertical
            collectionView.showsVerticalScrollIndicator = false
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        flowLayout = layout
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: Self.tabWidth, height: 34)
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        accessibilityIdentifier = "noteTabs"
        addSubview(background)
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.register(NoteTabCell.self, forCellWithReuseIdentifier: NoteTabCell.reuseID)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        addSubview(collectionView)
        hairline.backgroundColor = .separator
        addSubview(hairline)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        let sizeChanged = collectionView.frame.size != bounds.size
        collectionView.frame = bounds
        // 横の帯のガラスは、まわりのボタンと同じカプセル形にし、タブもその中で切る。縁の線は要らない。
        let capsule = LiquidGlass.isAvailable && !isVertical
        let radius: CGFloat = capsule ? bounds.height / 2 : 0
        for view in [background, collectionView] as [UIView] {
            view.layer.cornerRadius = radius
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = capsule
        }
        hairline.isHidden = capsule
        let line = 1 / max(traitCollection.displayScale, 1)
        if isVertical {
            // 左の帯: 縁の線は右に。
            hairline.frame = CGRect(x: bounds.width - line, y: 0, width: line, height: bounds.height)
        } else {
            hairline.frame = CGRect(x: 0, y: bounds.height - line, width: bounds.width, height: line)
        }
        if sizeChanged {
            flowLayout.invalidateLayout()
            // 幅が変わった（バーに入って縮んだ・回転など）後は、位置を合わせ直す（左端のタブが半分切れないよう）。
            needsRevealActive = true
        }
        // バーに入れた直後は、縮む前のとても広い幅で一度並ぶ。その時は位置を決めない（覚えた位置が 0 に潰れるため）。
        if needsRevealActive, bounds.width > 0, bounds.width < 4_000, bounds.height > 0 {
            needsRevealActive = false
            revealActive()
        }
    }

    /// タブ1つの大きさ。左の帯は帯の幅いっぱい。上の帯は一定（180）か、設定で数に合わせて縮める。
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if isVertical { return CGSize(width: max(bounds.width - 16, 60), height: 34) }
        guard NoteTabsSettings.shrinks(), !items.isEmpty, bounds.width > 0 else {
            return CGSize(width: Self.tabWidth, height: 34)
        }
        let count = CGFloat(items.count)
        let available = bounds.width - 16 - flowLayout.minimumLineSpacing * (count - 1)
        let width = min(Self.tabWidth, max(Self.minShrunkWidth, floor(available / count)))
        return CGSize(width: width, height: 34)
    }

    /// タブの幅の設定が変わった: 並べ直す。
    func tabSizeSettingDidChange() {
        flowLayout.invalidateLayout()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView, bounds.width > 0, bounds.width < 4_000, !needsRevealActive else { return }
        Self.lastOffset = scrollView.contentOffset
    }

    /// 前の帯のスクロールの位置を引き継ぎ、開いているタブが隠れている時だけ、見える所まで動かす（左端へ戻さない）。
    private func revealActive() {
        collectionView.layoutIfNeeded()
        let size = collectionView.contentSize
        let maxX = max(0, size.width - collectionView.bounds.width)
        let maxY = max(0, size.height - collectionView.bounds.height)
        let previous = Self.lastOffset
        collectionView.contentOffset = isVertical
            ? CGPoint(x: 0, y: min(max(previous.y, 0), maxY))
            : CGPoint(x: min(max(previous.x, 0), maxX), y: 0)
        guard let activeID, let index = items.firstIndex(where: { $0.id == activeID }),
              let attributes = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { return }
        let visible = CGRect(origin: collectionView.contentOffset, size: collectionView.bounds.size)
        if !visible.contains(attributes.frame) {
            collectionView.scrollRectToVisible(attributes.frame.insetBy(dx: -8, dy: -4), animated: false)
        }
        snapToTabStart()
        Self.lastOffset = collectionView.contentOffset
    }

    /// 一番左（上）のタブが途中で切れて、名前の見えない欠片だけ残らないよう、そのタブの始まりへ合わせる。
    /// （帯の幅が変わった後に前の位置を引き継ぐと、左端のタブが切れて空のタブのように見えていた。）
    private func snapToTabStart() {
        let offset = collectionView.contentOffset
        let position = isVertical ? offset.y : offset.x
        guard position > 0.5 else { return }
        let visible = CGRect(origin: offset, size: collectionView.bounds.size)
        let firstCut = collectionView.indexPathsForVisibleItems
            .compactMap { collectionView.layoutAttributesForItem(at: $0)?.frame }
            .filter { isVertical ? ($0.minY < visible.minY && $0.maxY > visible.minY)
                                 : ($0.minX < visible.minX && $0.maxX > visible.minX) }
            .first
        guard let cut = firstCut else { return }
        let start = max(0, (isVertical ? cut.minY : cut.minX) - (isVertical ? 0 : flowLayout.sectionInset.left))
        collectionView.contentOffset = isVertical ? CGPoint(x: 0, y: start) : CGPoint(x: start, y: 0)
    }

    /// 最後に帯を置いた場所（"bar" / "top" / "side"）。
    private static var lastPlacement: String?

    /// 帯の置き場所（バーの中・上・左）が前と変わった時だけ、前の位置は当てにならないので左端から数え直す。
    /// （タブを移るたびに帯は作り直されるので、同じ置き場所なら位置は引き継ぐ。）
    static func placementChanged(to placement: String) {
        if let last = lastPlacement, last != placement { lastOffset = .zero }
        lastPlacement = placement
    }

    /// 中身を入れ替える（同じなら何もしない）。開いているタブが見えるようにスクロールする。
    func setItems(_ items: [NoteTabItem], activeID: String?) {
        guard items != self.items || activeID != self.activeID else { return }
        self.items = items
        self.activeID = activeID
        collectionView.reloadData()
        flowLayout.invalidateLayout()
        // 帯の大きさがまだ決まっていない（作ったばかり・隠れている）こともあるので、並べた後に見える所へ出す。
        needsRevealActive = true
        setNeedsLayout()
        if bounds.width > 0, bounds.height > 0 {
            needsRevealActive = false
            revealActive()
        }
    }

    // MARK: UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NoteTabCell.reuseID, for: indexPath)
        guard let tab = cell as? NoteTabCell, items.indices.contains(indexPath.item) else { return cell }
        let item = items[indexPath.item]
        tab.configure(item, active: item.id == activeID)
        tab.onClose = { [weak self] in self?.onClose?(item.id) }
        return tab
    }

    // MARK: UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard items.indices.contains(indexPath.item) else { return }
        let id = items[indexPath.item].id
        if id != activeID { onSelect?(id) }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, items.indices.contains(indexPath.item) else { return nil }
        let id = items[indexPath.item].id
        let count = items.count
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIMenuElement] = []
            if self?.onOpenInNewWindow != nil {
                actions.append(UIAction(title: "新しいウインドウで開く", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                    self?.onOpenInNewWindow?(id)
                })
            }
            if id == self?.activeID, self?.onRename != nil {
                actions.append(UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { _ in
                    self?.onRename?(id)
                })
            }
            if count > 1 {
                actions.append(UIAction(title: "他のタブを閉じる", image: UIImage(systemName: "xmark.square")) { _ in
                    self?.onCloseOthers?(id)
                })
            }
            actions.append(UIAction(title: "閉じる", image: UIImage(systemName: "xmark")) { _ in
                self?.onClose?(id)
            })
            return UIMenu(children: actions)
        }
    }

    // MARK: ドラッグで並べ替え

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard items.indices.contains(indexPath.item) else { return [] }
        let item = items[indexPath.item]
        let provider = NSItemProvider(object: item.title as NSString)
        // 画面の端へ運ぶと、そのノートを開いた新しいウインドウになる（本棚のドラッグと同じ）。
        if UIApplication.shared.supportsMultipleScenes {
            provider.registerObject(NoteWindowScene.activity(noteID: item.id, title: item.title), visibility: .all)
        }
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = item.id
        return [dragItem]
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil, session.items.count == 1 else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard coordinator.proposal.operation == .move,
              let dropped = coordinator.items.first,
              let source = dropped.sourceIndexPath,
              items.indices.contains(source.item),
              let id = dropped.dragItem.localObject as? String else { return }
        let last = max(items.count - 1, 0)
        let target = min(coordinator.destinationIndexPath?.item ?? last, last)
        let destination = IndexPath(item: target, section: 0)
        let moved = items.remove(at: source.item)
        items.insert(moved, at: target)
        collectionView.performBatchUpdates {
            collectionView.moveItem(at: source, to: destination)
        }
        coordinator.drop(dropped.dragItem, toItemAt: destination)
        onMove?(id, target)
    }
}

/// タブ1つ（左に×、右に題名）。開いているタブは浮かせて太字にする。
@MainActor
final class NoteTabCell: UICollectionViewCell {
    static let reuseID = "noteTab"

    var onClose: (() -> Void)?
    private let closeButton = UIButton(type: .system)
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 10
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 1
        let symbol = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: symbol), for: .normal)
        closeButton.tintColor = .secondaryLabel
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)
        contentView.addSubview(closeButton)
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        titleLabel.adjustsFontForContentSizeCategory = false
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        // ×は押しやすいよう、見た目より広く取る。
        closeButton.frame = CGRect(x: 0, y: 0, width: 34, height: b.height)
        titleLabel.frame = CGRect(x: 32, y: 0, width: max(b.width - 32 - 10, 0), height: b.height)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onClose = nil
    }

    func configure(_ item: NoteTabItem, active: Bool) {
        let title = item.title.isEmpty ? "名称未設定" : item.title
        titleLabel.text = title
        titleLabel.font = active
            ? .systemFont(ofSize: 14, weight: .semibold)
            : .systemFont(ofSize: 14, weight: .regular)
        titleLabel.textColor = active ? .label : .secondaryLabel
        // 開いているタブ: ガラスの上では薄い面（カプセル）、それより前は今までの白い面。
        if LiquidGlass.isAvailable {
            contentView.backgroundColor = active ? UIColor.label.withAlphaComponent(0.12) : .clear
            contentView.layer.cornerRadius = 17
        } else {
            contentView.backgroundColor = active ? .systemBackground.withAlphaComponent(0.85) : .clear
        }
        contentView.layer.borderColor = (active && !LiquidGlass.isAvailable ? UIColor.separator : UIColor.clear).cgColor
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityLabel = title
        titleLabel.accessibilityTraits = active ? [.button, .selected] : [.button]
        titleLabel.accessibilityIdentifier = "tab-\(item.id)"
        closeButton.accessibilityLabel = "\(title)のタブを閉じる"
        closeButton.accessibilityIdentifier = "tab-close-\(item.id)"
    }
}

/// 編集画面にタブの帯を載せ、タブの操作（切り替え・閉じる・並べ替え）を受け持つ。編集画面が1つ持つ。
@MainActor
final class NoteTabsCoordinator: NSObject {
    private weak var editor: NoteEditorViewController?
    private let strip = NoteTabStripView()
    private let store: NoteTabStore
    private var shown = false
    /// 上に横に並べる時の帯の置き場所。
    private var topConstraints: [NSLayoutConstraint] = []
    /// 左に縦に並べる時の帯の置き場所。
    private var leftConstraints: [NSLayoutConstraint] = []
    /// 最後に見たナビゲーションバーの隠れ具合（プレゼンテーションで隠れたら帯も隠す）。
    private var barWasHidden = false
    /// タブの帯を、ナビゲーションバーのいちばん上の段（道具の代わり）に置いているか。
    /// このとき道具は、その下の段（編集画面の toolRow）に並ぶ。
    private(set) var tabsInBar = false
    /// ナビゲーションバーに置く時の入れ物。
    private let barHolder = NoteTabBarHolder()

    init(editor: NoteEditorViewController, store: NoteTabStore = .shared) {
        self.editor = editor
        self.store = store
        super.init()
    }

    /// 帯を載せる（viewDidLoad から1回）。出すかは refresh で決める。
    func install() {
        guard let editor else { return }
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.isHidden = true
        editor.view.addSubview(strip)
        // 上: 帯は、安全な範囲の上（ナビゲーションバーのすぐ下）に置き、その分だけ安全な範囲を下げる（additionalSafeAreaInsets）。
        // 左（設定で選んだ時）: 帯は、安全な範囲の左に縦に置き、その分だけ安全な範囲を右へ寄せる。
        topConstraints = [
            strip.leadingAnchor.constraint(equalTo: editor.view.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: editor.view.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: editor.view.safeAreaLayoutGuide.topAnchor),
            strip.heightAnchor.constraint(equalToConstant: NoteTabStripView.height),
        ]
        leftConstraints = [
            strip.trailingAnchor.constraint(equalTo: editor.view.safeAreaLayoutGuide.leadingAnchor),
            strip.topAnchor.constraint(equalTo: editor.view.safeAreaLayoutGuide.topAnchor),
            strip.bottomAnchor.constraint(equalTo: editor.view.bottomAnchor),
            strip.widthAnchor.constraint(equalToConstant: NoteTabStripView.sideWidth),
        ]
        applyPlacement()
        strip.onSelect = { [weak self] id in self?.switchTo(id) }
        strip.onClose = { [weak self] id in self?.close(id) }
        strip.onCloseOthers = { [weak self] id in self?.closeOthers(keeping: id) }
        strip.onRename = { [weak self] _ in self?.editor?.promptRename() }
        strip.onMove = { [weak self] id, index in
            guard let self, let window = self.windowID else { return }
            self.store.update(window: window) { $0.move(id, to: index) }
        }
        // 知らせは selector で受ける（この画面が消えれば外れる）。
        for name in [NoteTabsSettings.didChange, Notification.Name.libraryDidChange, NoteTabStore.didChange,
                     Notification.Name.documentStoreDidDeleteNote] {
            NotificationCenter.default.addObserver(self, selector: #selector(somethingChanged), name: name, object: nil)
        }
        editor.registerForTraitChanges([UITraitHorizontalSizeClass.self]) { [weak self] (_: NoteEditorViewController, _: UITraitCollection) in
            self?.refresh()
        }
    }

    @objc private func somethingChanged() {
        applyPlacement()
        refresh()
        // 隠すモード・並びの設定が変わったら、道具の置き場所も直す。
        editor?.applyBarLayout()
    }

    /// 設定に合わせて、帯を上か左に置く。
    private func applyPlacement() {
        let left = NoteTabsSettings.isLeft()
        strip.isVertical = left
        strip.tabSizeSettingDidChange()
        if strip.superview === editor?.view {
            NSLayoutConstraint.deactivate(left ? topConstraints : leftConstraints)
            NSLayoutConstraint.activate(left ? leftConstraints : topConstraints)
        }
        if shown { setShown(true) }
    }

    /// 編集画面が出た: 開いているノートをタブに加え、帯を描き直す。
    func editorDidAppear() {
        guard let editor, let window = windowID else {
            refresh()
            return
        }
        editorIsShown = true
        store.update(window: window) { $0.open(editor.document.id) }
        refresh()
    }

    /// 画面の並びが変わった（プレゼンテーションでバーを隠した時など。viewDidLayoutSubviews から）。
    func layoutDidChange() {
        let hidden = editor?.navigationController?.isNavigationBarHidden ?? false
        guard hidden != barWasHidden else { return }
        barWasHidden = hidden
        refresh()
    }

    // MARK: 中身

    /// このウインドウの id（シーンの persistentIdentifier）。画面に出る前は nil。
    private var windowID: String? {
        editor?.view.window?.windowScene?.session.persistentIdentifier
    }

    /// このウインドウの本棚（題名を引く。本棚の外で開いた編集画面では nil で、帯を出さない）。
    private var library: LibraryController? {
        (editor?.splitViewController as? LibrarySplitViewController)?.library
    }

    private func title(of id: String) -> String? {
        guard let editor else { return nil }
        if id == editor.document.id { return editor.document.title }
        guard let document = library?.document(id: id), !document.isTrashed else { return nil }
        return document.title
    }

    /// 編集画面が今出ているか（editorDidAppear〜editorWillDisappear）。
    /// 出ていない時は帯を出さない。本棚へ戻った後に届いた「本棚が変わった」の知らせで帯をバーの上へ戻してしまい、
    /// ホームにタブの帯が残っていた（12/21）。
    private var editorIsShown = false

    /// 帯を今のタブの並びで描き直し、出すか隠すかを決める。
    func refresh() {
        guard let editor, editor.isViewLoaded else { return }
        guard editorIsShown, editor.navigationController?.topViewController === editor else {
            setShown(false)
            return
        }
        guard let window = windowID, library != nil else {
            setShown(false)
            return
        }
        let active = editor.document.id
        // 本棚に無くなったノート（消した・ゴミ箱）のタブは外す。
        store.update(window: window) { list in
            list.retain(where: { self.title(of: $0) != nil }, active: active)
        }
        let list = store.tabs(forWindow: window)
        let items = list.ids.map { NoteTabItem(id: $0, title: title(of: $0) ?? "") }
        if NotesWindowRouter.shared.canOpenNewWindows {
            strip.onOpenInNewWindow = { [weak self] id in self?.openInNewWindow(id) }
        } else {
            strip.onOpenInNewWindow = nil
        }
        strip.setItems(items, activeID: active)
        let presenting = editor.pageModes.isPresenting || (editor.navigationController?.isNavigationBarHidden ?? false)
        let show = NoteTabsSettings.isVisible()
            && editor.traitCollection.horizontalSizeClass != .compact
            && list.count > 1
            && !presenting
        setShown(show)
    }

    private func setShown(_ requested: Bool) {
        guard let editor else { return }
        // 「タブと道具を隠す」の間は、タブも出さない。
        let show = requested && !NoteTabsSettings.chromeHidden()
        let left = strip.isVertical
        let inBar = show && !left && NoteTabsSettings.tabsOnTop()
        moveStrip(toBar: inBar)
        strip.isHidden = !show
        if show && !inBar { editor.view.bringSubviewToFront(strip) }
        // 上（バーの下）に置く時は帯1段ぶん下げる。バーの上に置く時は、ナビゲーションの方を下げる（moveStrip）。
        let top: CGFloat = show && !left && !inBar ? NoteTabStripView.height : 0
        let side: CGFloat = show && left ? NoteTabStripView.sideWidth : 0
        if editor.additionalSafeAreaInsets.top != top {
            editor.additionalSafeAreaInsets.top = top
        }
        if editor.additionalSafeAreaInsets.left != side {
            editor.additionalSafeAreaInsets.left = side
        }
        shown = show
        if inBar != tabsInBar {
            tabsInBar = inBar
            editor.applyBarLayout()
        }
    }

    /// 「タブが上」の時に、ナビゲーションバーの上へ帯を置くための制約。
    private var aboveConstraints: [NSLayoutConstraint] = []
    /// 帯をナビゲーションバーの上に置いているナビゲーション（外す時に余白を戻す）。
    private weak var aboveNavigation: UINavigationController?

    /// 帯を、ナビゲーションバーの上（「タブが上」。前のアプリと同じく、いちばん上の段はタブだけ、
    /// その下のバーに戻る・元に戻す・題名・ページ数などのボタン）か、編集画面の上（ナビゲーションバーの下）へ移す。
    /// バーの上に置く時は、ナビゲーションの安全な範囲を帯1段ぶん下げて、バーをその下へずらす。
    private func moveStrip(toBar: Bool) {
        guard let editor else { return }
        if toBar, let navigation = editor.navigationController {
            if strip.superview !== navigation.view {
                NoteTabStripView.placementChanged(to: "above")
                NSLayoutConstraint.deactivate(topConstraints + leftConstraints + aboveConstraints)
                strip.removeFromSuperview()
                navigation.view.addSubview(strip)
                let inset: CGFloat = LiquidGlass.isAvailable ? 12 : 0
                aboveConstraints = [
                    strip.leadingAnchor.constraint(equalTo: navigation.view.safeAreaLayoutGuide.leadingAnchor, constant: inset),
                    strip.trailingAnchor.constraint(equalTo: navigation.view.safeAreaLayoutGuide.trailingAnchor, constant: -inset),
                    strip.bottomAnchor.constraint(equalTo: navigation.navigationBar.topAnchor, constant: -NoteTabStripView.aboveGap),
                    strip.heightAnchor.constraint(equalToConstant: NoteTabStripView.height),
                ]
                NSLayoutConstraint.activate(aboveConstraints)
                aboveNavigation = navigation
            }
            if navigation.additionalSafeAreaInsets.top != NoteTabStripView.aboveRowHeight {
                navigation.additionalSafeAreaInsets.top = NoteTabStripView.aboveRowHeight
            }
            navigation.view.bringSubviewToFront(strip)
            if editor.navigationItem.titleView === barHolder { editor.navigationItem.titleView = nil }
            editor.applyTitleVisibility()
        } else {
            releaseAbove()
            guard strip.superview !== editor.view else { return }
            NoteTabStripView.placementChanged(to: strip.isVertical ? "side" : "top")
            strip.removeFromSuperview()
            editor.view.addSubview(strip)
            NSLayoutConstraint.activate(strip.isVertical ? leftConstraints : topConstraints)
            if editor.navigationItem.titleView === barHolder { editor.navigationItem.titleView = nil }
            editor.applyTitleVisibility()
        }
    }

    /// ナビゲーションバーの上の帯を外し、ずらした分を戻す（本棚へ戻る時・置き場所を変えた時）。
    private func releaseAbove() {
        NSLayoutConstraint.deactivate(aboveConstraints)
        aboveConstraints = []
        if let navigation = aboveNavigation {
            if strip.superview === navigation.view { strip.removeFromSuperview() }
            if navigation.additionalSafeAreaInsets.top == NoteTabStripView.aboveRowHeight {
                navigation.additionalSafeAreaInsets.top = 0
            }
        }
        aboveNavigation = nil
    }

    /// 編集画面が消える: ナビゲーションバーの上の帯を外す（本棚の上にタブが残らないように）。
    func editorWillDisappear() {
        editorIsShown = false
        guard aboveNavigation != nil else { return }
        releaseAbove()
        strip.isHidden = true
        if let editor {
            editor.view.addSubview(strip)
            NSLayoutConstraint.activate(strip.isVertical ? leftConstraints : topConstraints)
        }
        shown = false
        tabsInBar = false
    }

    // MARK: 操作

    /// そのノートのタブへ移る（本棚へ戻らず、ナビゲーションの中の編集画面を入れ替える）。
    func switchTo(_ id: String) {
        guard let editor, id != editor.document.id, let navigation = editor.navigationController else { return }
        let store = editor.store
        guard let document = try? store.load(id: id) else {
            // 読めない（消えた）ノートのタブは外す。
            if let window = windowID { self.store.update(window: window) { $0.close(id, active: nil) } }
            return
        }
        NoteLockFlow.openIfAllowed(noteID: id, presenter: navigation) { [weak navigation, weak editor] in
            guard let navigation, let editor,
                  let index = navigation.viewControllers.firstIndex(of: editor) else { return }
            editor.commitPendingEdits()
            let next = NoteEditorViewController(store: store, document: document)
            var stack = navigation.viewControllers
            stack[index] = next
            // さっと切り替える（押して入る動きは付けない）。
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            navigation.view.layer.add(fade, forKey: "noteTabSwitch")
            navigation.setViewControllers(stack, animated: false)
        }
    }

    /// タブを閉じる。開いているノートなら、残ったタブ（右から）へ移る。残っていなければ本棚へ戻る。
    func close(_ id: String) {
        guard let editor, let window = windowID else { return }
        var next: String?
        store.update(window: window) { next = $0.close(id, active: editor.document.id) }
        guard id == editor.document.id else { return }
        if let next {
            switchTo(next)
        } else {
            editor.navigationController?.popViewController(animated: true)
        }
    }

    /// `keep` 以外のタブを閉じる。`keep` が開いているノートでなければ、そこへ移る。
    func closeOthers(keeping keep: String) {
        guard let editor, let window = windowID else { return }
        // 開いているノートを閉じる前に移る（移った先の画面がタブを加え直さないよう、先に並びを決める）。
        store.update(window: window) { $0.closeOthers(keeping: keep) }
        if keep != editor.document.id { switchTo(keep) }
    }

    private func openInNewWindow(_ id: String) {
        NotesWindowRouter.shared.openInNewWindow(noteID: id)
    }
}

/// ナビゲーションバーの真ん中にタブの帯を置く入れ物。空いている幅いっぱいに広がる。
final class NoteTabBarHolder: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        // とても広い幅を頼み、縮みやすくしておくと、バーが左右のボタンの間いっぱいに広げてくれる
        // （検索バーを titleView に置く時と同じやり方）。幅を自分で測ると iOS ごとに狂うのでやめた。
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: 10_000, height: 40) }
}
