import UIKit

/// ノートの画面。ページを縦に並べ、指でスクロール・2本指で拡大縮小、Apple Pencil で描く。
@MainActor
final class NoteEditorViewController: UIViewController, PageCanvasDelegate, UIPencilInteractionDelegate, UIScrollViewDelegate {
    static let pageGap: CGFloat = 6
    static let sideInset: CGFloat = 16
    static let colorPresets: [(name: String, argb: Int)] = [
        ("黒", 0xFF000000), ("青", 0xFF1E63D6), ("赤", 0xFFE53935), ("緑", 0xFF2E7D32),
    ]
    static let widthPresets: [(name: String, width: Double)] = [("細", 1.5), ("中", 3), ("太", 6)]
    static let penDefaultsKey = "notes.pens.v1"

    /// テスト用の切り替え（DEBUG ビルドで起動引数 -UITestFingerInk があるときだけ）。
    static var fingerInkForTesting: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-UITestFingerInk")
        #else
        return false
        #endif
    }

    private let store: DocumentStore
    private(set) var document: StudyDocument
    /// 全ページで1つの元に戻す履歴（ページをまたいで、描いた順に戻る）。
    private let inkUndoManager = UndoManager()
    private var pens: [PenSettings]
    private var activePen = 0
    private var isEraserOn = false

    private let toolbar = UIToolbar()
    private let scrollView = UIScrollView()
    private let pageContainer = UIView()
    private let addPageButton = UIButton(type: .system)
    private var pageViews: [PageCanvasView] = []
    private var penItems: [UIBarButtonItem] = []
    private var eraserItem = UIBarButtonItem()
    private var undoItem = UIBarButtonItem()
    private var redoItem = UIBarButtonItem()

    init(store: DocumentStore, document: StudyDocument) {
        self.store = store
        self.document = document
        self.pens = Self.loadPens()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    // MARK: 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = document.title
        navigationItem.largeTitleDisplayMode = .never

        configureToolbar()
        configureScrollView()
        for page in document.pages {
            addPageView(for: page)
        }
        configureAddPageButton()
        view.addInteraction(UIPencilInteraction(delegate: self))
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(undoManagerGroupClosed),
            name: .NSUndoManagerDidCloseUndoGroup,
            object: inkUndoManager
        )
        refreshTool()
        updateUndoButtons()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setBackSwipeEnabled(false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        store.flush()
        setBackSwipeEnabled(true)
    }

    /// 編集画面では、横ドラッグで一覧へ戻らないようにする（戻るのは左上のボタンだけ）。
    /// 端からの戻るスワイプと、iPadOS 26 以降の画面全体の戻るジェスチャーの両方を止める。
    private func setBackSwipeEnabled(_ enabled: Bool) {
        guard let nav = navigationController else { return }
        nav.interactivePopGestureRecognizer?.isEnabled = enabled
        if #available(iOS 26.0, *) {
            nav.interactiveContentPopGestureRecognizer?.isEnabled = enabled
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        relayoutPages()
    }

    private func configureToolbar() {
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolbar)

        penItems = pens.indices.map { index in
            let item = UIBarButtonItem(
                image: UIImage(systemName: index == 0 ? "pencil.tip" : "highlighter"),
                primaryAction: UIAction(title: "ペン\(index + 1)") { [weak self] _ in
                    self?.selectPen(index)
                },
                menu: penMenu(index)
            )
            item.accessibilityIdentifier = "pen\(index + 1)"
            return item
        }
        eraserItem = UIBarButtonItem(
            image: UIImage(systemName: "eraser"),
            primaryAction: UIAction(title: "消しゴム") { [weak self] _ in self?.selectEraser() }
        )
        eraserItem.accessibilityIdentifier = "eraser"
        undoItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.uturn.backward"),
            primaryAction: UIAction(title: "元に戻す") { [weak self] _ in self?.undo() }
        )
        undoItem.accessibilityIdentifier = "undo"
        redoItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.uturn.forward"),
            primaryAction: UIAction(title: "やり直す") { [weak self] _ in self?.redo() }
        )
        redoItem.accessibilityIdentifier = "redo"

        toolbar.items = penItems + [
            UIBarButtonItem.flexibleSpace(), eraserItem,
            UIBarButtonItem.flexibleSpace(), undoItem, redoItem,
        ]

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func configureScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 0.5
        scrollView.maximumZoomScale = 5
        scrollView.delaysContentTouches = false
        scrollView.alwaysBounceVertical = true
        // 指はスクロールと拡大だけに使う。Apple Pencil は描く（スクロールには渡さない）。
        let directOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.panGestureRecognizer.allowedTouchTypes = directOnly
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = directOnly
        if Self.fingerInkForTesting {
            scrollView.isScrollEnabled = false
        }
        scrollView.addSubview(pageContainer)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func configureAddPageButton() {
        addPageButton.setTitle("ページを追加", for: .normal)
        addPageButton.accessibilityIdentifier = "addPageButton"
        addPageButton.backgroundColor = .secondarySystemGroupedBackground
        addPageButton.layer.cornerRadius = 12
        addPageButton.addAction(UIAction { [weak self] _ in self?.addPage() }, for: .touchUpInside)
        pageContainer.addSubview(addPageButton)
    }

    // MARK: ページ

    /// ページを縦に並べる。幅は画面に合わせ、高さは画像の縦横比のまま。
    private func relayoutPages() {
        let width = max(scrollView.bounds.width - 2 * Self.sideInset, 50)
        var y = Self.sideInset
        for page in pageViews {
            let height = width * page.imageSize.height / page.imageSize.width
            page.frame = CGRect(x: Self.sideInset, y: y, width: width, height: height)
            y += height + Self.pageGap
        }
        addPageButton.frame = CGRect(x: Self.sideInset, y: y, width: width, height: 56)
        y += 56 + Self.sideInset
        let size = CGSize(width: scrollView.bounds.width, height: y)
        pageContainer.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        updateVisiblePages()
    }

    /// 画面に見えているページ（上下に1画面ぶんの余裕）にだけ PencilKit のキャンバスを載せる。
    private func updateVisiblePages() {
        let margin = scrollView.bounds.height
        let visible = pageContainer.convert(scrollView.bounds, from: scrollView).insetBy(dx: 0, dy: -margin)
        for page in pageViews {
            if page.frame.intersects(visible) {
                page.attachCanvas(undoManager: inkUndoManager, zoomScale: scrollView.zoomScale)
            } else {
                page.detachCanvas()
            }
        }
    }

    @discardableResult
    private func addPageView(for page: StudyPage) -> PageCanvasView {
        let view = PageCanvasView(
            pageID: page.id,
            imageSize: CGSize(width: page.imageWidth, height: page.imageHeight),
            strokes: page.strokes,
            tool: currentTool
        )
        view.delegate = self
        view.acceptsFingerInk = Self.fingerInkForTesting
        pageContainer.addSubview(view)
        pageViews.append(view)
        return view
    }

    private func addPage() {
        let page = StudyPage.blank()
        document.pages.append(page)
        let view = addPageView(for: page)
        relayoutPages()
        documentDidChange()
        // 拡大されているので、スクロールビューの座標（拡大後）に直してから見せる。
        let rect = scrollView.convert(view.bounds, from: view)
        scrollView.scrollRectToVisible(rect, animated: true)
    }

    // MARK: 道具

    private var currentTool: InkTool {
        isEraserOn ? .eraser : .pen(pens[activePen])
    }

    private func selectPen(_ index: Int) {
        activePen = index
        isEraserOn = false
        refreshTool()
    }

    private func selectEraser() {
        isEraserOn = true
        refreshTool()
    }

    /// 道具を全ページに伝え、ツールバーの色を今の道具に合わせる。
    private func refreshTool() {
        let tool = currentTool
        for page in pageViews {
            page.tool = tool
        }
        for (index, item) in penItems.enumerated() {
            item.tintColor = (!isEraserOn && activePen == index) ? .systemBlue : .label
        }
        eraserItem.tintColor = isEraserOn ? .systemBlue : .label
    }

    private func penMenu(_ index: Int) -> UIMenu {
        let colors = Self.colorPresets.map { preset in
            UIAction(title: preset.name, state: pens[index].color == preset.argb ? .on : .off) { [weak self] _ in
                self?.updatePen(index) { $0.color = preset.argb }
            }
        }
        let widths = Self.widthPresets.map { preset in
            UIAction(title: preset.name, state: pens[index].width == preset.width ? .on : .off) { [weak self] _ in
                self?.updatePen(index) { $0.width = preset.width }
            }
        }
        return UIMenu(title: "ペン\(index + 1)", children: [
            UIMenu(title: "色", options: .displayInline, children: colors),
            UIMenu(title: "太さ", options: .displayInline, children: widths),
        ])
    }

    private func updatePen(_ index: Int, _ change: (inout PenSettings) -> Void) {
        change(&pens[index])
        Self.savePens(pens)
        penItems[index].menu = penMenu(index)
        refreshTool()
    }

    private static func loadPens() -> [PenSettings] {
        let defaults = [PenSettings(color: 0xFF000000, width: 3), PenSettings(color: 0xFF1E63D6, width: 3)]
        guard let data = UserDefaults.standard.data(forKey: penDefaultsKey),
              let saved = try? JSONDecoder().decode([PenSettings].self, from: data),
              saved.count == 2 else {
            return defaults
        }
        return saved
    }

    private static func savePens(_ pens: [PenSettings]) {
        if let data = try? JSONEncoder().encode(pens) {
            UserDefaults.standard.set(data, forKey: penDefaultsKey)
        }
    }

    // MARK: 元に戻す・やり直す（PencilKit の履歴を、全ページで1つ共有する）

    private func undo() {
        guard inkUndoManager.canUndo else { return }
        inkUndoManager.undo()
        syncAfterUndoOrRedo()
    }

    private func redo() {
        guard inkUndoManager.canRedo else { return }
        inkUndoManager.redo()
        syncAfterUndoOrRedo()
    }

    /// 元に戻す・やり直しの後、見えているページの線を読み直して保存へ回す。
    private func syncAfterUndoOrRedo() {
        for page in pageViews where page.isAttached {
            page.syncStrokesFromCanvas()
        }
        updateUndoButtons()
    }

    private func updateUndoButtons() {
        undoItem.isEnabled = inkUndoManager.canUndo
        redoItem.isEnabled = inkUndoManager.canRedo
    }

    @objc private func undoManagerGroupClosed() {
        updateUndoButtons()
    }

    // MARK: 保存

    /// 内容が変わった時。更新日時を直し、保存を予定し、ボタンの状態を直す。
    private func documentDidChange() {
        document.updatedAt = Date()
        store.scheduleSave(document)
        updateUndoButtons()
    }

    // MARK: PageCanvasDelegate

    func pageCanvas(_ page: PageCanvasView, didChangeStrokes strokes: [Stroke]) {
        guard let index = document.pages.firstIndex(where: { $0.id == page.pageID }) else { return }
        document.pages[index].strokes = strokes
        documentDidChange()
    }

    // MARK: Apple Pencil のダブルタップ・スクイーズ（Apple の設定に従う）

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        performPencilAction(UIPencilInteraction.preferredTapAction)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        performPencilAction(UIPencilInteraction.preferredSqueezeAction)
    }

    private func performPencilAction(_ action: UIPencilPreferredAction) {
        switch action {
        case .switchEraser, .switchPrevious:
            // 今のペン⇔消しゴムを切り替える。
            isEraserOn.toggle()
            refreshTool()
        default:
            break
        }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        pageContainer
    }

    /// 縮小して内容が画面より小さい時は、真ん中に寄せる。
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let contentWidth = scrollView.contentSize.width * scrollView.zoomScale
        let insetX = max((scrollView.bounds.width - contentWidth) / 2, 0)
        scrollView.contentInset = UIEdgeInsets(top: 0, left: insetX, bottom: 0, right: insetX)
        updateVisiblePages()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisiblePages()
    }

    /// 拡大が止まったら、見えているページを今の倍率でくっきり描き直させる。
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        for page in pageViews {
            page.setZoomScale(scale)
        }
    }
}
