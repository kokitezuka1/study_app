import UIKit

/// ノートの画面。ページを縦に並べ、指1本でスクロール、2本指で拡大縮小(0.5〜5倍)。
/// Apple Pencil で書く(指では書かない)。
final class NoteViewController: UIViewController {
  private var editor: NoteEditor
  private let store: NoteStore
  private let environment: AppEnvironment
  private var tools: ToolSelection

  private let scrollView = UIScrollView()
  private let contentView = UIView()
  private var pageViews: [PageView] = []
  private let addPageButton = UIButton(type: .system)
  private var layoutWidth: CGFloat = 0

  /// ページ間のすき間(仕様: 6pt)。
  static let pageGap: CGFloat = 6
  static let sideMargin: CGFloat = 16
  static let topMargin: CGFloat = 12
  static let addButtonHeight: CGFloat = 52

  private var undoItem: UIBarButtonItem!
  private var redoItem: UIBarButtonItem!
  private var toolItems: [ToolKind: UIBarButtonItem] = [:]

  init(document: StudyDocument, store: NoteStore, environment: AppEnvironment) {
    self.editor = NoteEditor(document: document)
    self.store = store
    self.environment = environment
    self.tools = ToolStorage.load()
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  // MARK: - 画面

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.title = editor.document.title
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = UIColor(white: 0.93, alpha: 1)

    scrollView.frame = view.bounds
    scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scrollView.delegate = self
    scrollView.minimumZoomScale = 0.5
    scrollView.maximumZoomScale = 5
    scrollView.delaysContentTouches = false
    scrollView.alwaysBounceVertical = true
    scrollView.backgroundColor = .clear
    scrollView.accessibilityIdentifier = "noteScroll"
    // 指だけでスクロール・拡大する(Pencil は書くのに使う)。
    let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    scrollView.panGestureRecognizer.allowedTouchTypes = fingers
    scrollView.pinchGestureRecognizer?.allowedTouchTypes = fingers
    if environment.fingerDrawing {
      // 指で書けるときは、スクロールを2本指にする。
      scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
    }
    view.addSubview(scrollView)
    scrollView.addSubview(contentView)

    var config = UIButton.Configuration.gray()
    config.title = "ページを追加"
    config.image = UIImage(systemName: "plus")
    config.imagePadding = 6
    config.cornerStyle = .large
    addPageButton.configuration = config
    addPageButton.accessibilityIdentifier = "addPageButton"
    addPageButton.addAction(UIAction { [weak self] _ in self?.addPage() }, for: .primaryActionTriggered)
    contentView.addSubview(addPageButton)

    setUpToolbar()
    let pencil = UIPencilInteraction()
    pencil.delegate = self
    view.addInteraction(pencil)

    syncPageViews()

    NotificationCenter.default.addObserver(
      self, selector: #selector(appDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
  }

  @objc private func appDidEnterBackground() {
    saveNow()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    saveNow()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if abs(scrollView.bounds.width - layoutWidth) > 0.5 {
      layoutWidth = scrollView.bounds.width
      layoutPages()
    }
  }

  // MARK: - ページの並び

  /// ページの画面を、ノートのページと同じ数・同じ順にそろえる。
  private func syncPageViews() {
    let pages = editor.document.pages
    var byId: [String: PageView] = [:]
    for v in pageViews {
      if let id = v.accessibilityValue { byId[id] = v }
    }
    var next: [PageView] = []
    for (i, page) in pages.enumerated() {
      let v = byId.removeValue(forKey: page.id) ?? makePageView(for: page)
      v.pageIndex = i
      v.accessibilityIdentifier = "page-\(i)"
      v.setStrokes(page.strokes, dirty: nil)
      next.append(v)
    }
    for leftover in byId.values { leftover.removeFromSuperview() }
    pageViews = next
    layoutPages()
  }

  private func makePageView(for page: StudyPage) -> PageView {
    let v = PageView(pageSize: CGSize(width: page.width, height: page.height))
    v.delegate = self
    v.allowsFingerDrawing = environment.fingerDrawing
    v.accessibilityValue = page.id
    v.isAccessibilityElement = true
    v.accessibilityLabel = "ページ"
    v.setRenderZoom(scrollView.zoomScale)
    contentView.addSubview(v)
    return v
  }

  /// 倍率1のときの座標で並べ、今の倍率を掛けた大きさを contentSize にする。
  private func layoutPages() {
    let width = max(layoutWidth, 320)
    let pageWidth = width - Self.sideMargin * 2
    var y = Self.topMargin
    for (i, v) in pageViews.enumerated() {
      let page = editor.document.pages[i]
      let h = (pageWidth * CGFloat(page.height / max(page.width, 1))).rounded()
      v.frame = CGRect(x: Self.sideMargin, y: y, width: pageWidth, height: h)
      y += h + Self.pageGap
    }
    y += 12
    addPageButton.frame = CGRect(x: (width - 220) / 2, y: y, width: 220, height: Self.addButtonHeight)
    y += Self.addButtonHeight + 40

    let zoom = scrollView.zoomScale
    let base = CGSize(width: width, height: y)
    contentView.bounds = CGRect(origin: .zero, size: base)
    contentView.center = CGPoint(x: base.width * zoom / 2, y: base.height * zoom / 2)
    scrollView.contentSize = CGSize(width: base.width * zoom, height: base.height * zoom)
    centerContent()
  }

  /// 縮小して画面より狭くなったら、左右の真ん中に置く。
  private func centerContent() {
    let inset = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
    scrollView.contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
  }

  // MARK: - 編集

  private func addPage() {
    let index = editor.addPage()
    syncPageViews()
    changed()
    // 足したページが見えるところまで送る。
    if pageViews.indices.contains(index) {
      let frame = contentView.convert(pageViews[index].frame, to: scrollView)
      scrollView.scrollRectToVisible(frame.insetBy(dx: 0, dy: -20), animated: true)
    }
  }

  private func undo() {
    guard let edit = editor.undo() else { return }
    reflect(edit)
  }

  private func redo() {
    guard let edit = editor.redo() else { return }
    reflect(edit)
  }

  /// 元に戻す／やり直すの結果を画面に出す(変わった範囲だけ描き直す)。
  private func reflect(_ edit: NoteEdit) {
    switch edit {
    case .addPage:
      syncPageViews()
    case .addStroke(let page, let stroke):
      refreshPage(page, dirty: StrokeGeometry.drawBounds(of: stroke))
    case .erase(let page, let removed):
      let dirty = removed.reduce(CGRect.null) { $0.union(StrokeGeometry.drawBounds(of: $1.stroke)) }
      refreshPage(page, dirty: dirty)
    }
    changed()
  }

  private func refreshPage(_ index: Int, dirty: CGRect?) {
    guard pageViews.indices.contains(index), editor.document.pages.indices.contains(index) else { return }
    pageViews[index].setStrokes(editor.document.pages[index].strokes, dirty: dirty)
  }

  /// 中身が変わった: ボタンを更新して、0.5秒後に保存する。
  private func changed() {
    undoItem.isEnabled = editor.canUndo
    redoItem.isEnabled = editor.canRedo
    store.scheduleSave(editor.document)
  }

  private func saveNow() {
    editor.finishErase()
    store.saveNow(editor.document)
  }

  // MARK: - ツールバー

  private func setUpToolbar() {
    undoItem = UIBarButtonItem(primaryAction: UIAction(
      image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in self?.undo() })
    undoItem.accessibilityIdentifier = "undoButton"
    undoItem.accessibilityLabel = "元に戻す"
    redoItem = UIBarButtonItem(primaryAction: UIAction(
      image: UIImage(systemName: "arrow.uturn.forward")) { [weak self] _ in self?.redo() })
    redoItem.accessibilityIdentifier = "redoButton"
    redoItem.accessibilityLabel = "やり直す"
    undoItem.isEnabled = false
    redoItem.isEnabled = false

    for tool in ToolKind.allCases {
      let item = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in self?.selectTool(tool) })
      item.accessibilityIdentifier = "\(tool.rawValue)Button"
      toolItems[tool] = item
    }
    // 右から並ぶ。
    navigationItem.rightBarButtonItems = [
      toolItems[.eraser]!, toolItems[.pen2]!, toolItems[.pen1]!,
      .fixedSpace(24), redoItem, undoItem,
    ]
    refreshToolItems()
  }

  private func selectTool(_ tool: ToolKind) {
    tools.select(tool)
    toolsChanged()
  }

  private func toolsChanged() {
    ToolStorage.save(tools)
    refreshToolItems()
  }

  private func refreshToolItems() {
    for (tool, item) in toolItems {
      let selected = tools.current == tool
      switch tool {
      case .eraser:
        item.image = UIImage(systemName: selected ? "eraser.fill" : "eraser")
        item.accessibilityLabel = "消しゴム"
        item.menu = nil
      case .pen1, .pen2:
        let settings = tools.settings(for: tool) ?? PenSettings(color: 0xFF00_0000, widthFactor: 1)
        let symbol = selected ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle"
        item.image = UIImage(systemName: symbol)?
          .withTintColor(StrokeRenderer.uiColor(argb: settings.color), renderingMode: .alwaysOriginal)
        item.accessibilityLabel = tool == .pen1 ? "ペン1" : "ペン2"
        // 長押しで色と太さを選ぶ。
        item.menu = penMenu(for: tool, settings: settings)
      }
      item.isSelected = selected
    }
  }

  private func penMenu(for tool: ToolKind, settings: PenSettings) -> UIMenu {
    let colors = PenPalette.colors.map { entry in
      UIAction(
        title: entry.name,
        image: Self.swatch(argb: entry.argb),
        state: settings.color == entry.argb ? .on : .off
      ) { [weak self] _ in
        guard let self else { return }
        self.tools.update(tool) { $0.color = entry.argb }
        self.tools.select(tool)
        self.toolsChanged()
      }
    }
    let widths = PenPalette.widths.map { entry in
      UIAction(
        title: entry.name,
        image: Self.widthSample(factor: entry.factor),
        state: abs(settings.widthFactor - entry.factor) < 0.01 ? .on : .off
      ) { [weak self] _ in
        guard let self else { return }
        self.tools.update(tool) { $0.widthFactor = entry.factor }
        self.tools.select(tool)
        self.toolsChanged()
      }
    }
    return UIMenu(children: [
      UIMenu(title: "色", options: .displayInline, children: colors),
      UIMenu(title: "太さ", options: .displayInline, children: widths),
    ])
  }

  private static func swatch(argb: Int) -> UIImage {
    let size = CGSize(width: 20, height: 20)
    return UIGraphicsImageRenderer(size: size).image { ctx in
      StrokeRenderer.uiColor(argb: argb).setFill()
      ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
    }.withRenderingMode(.alwaysOriginal)
  }

  private static func widthSample(factor: Double) -> UIImage {
    let size = CGSize(width: 28, height: 20)
    return UIGraphicsImageRenderer(size: size).image { ctx in
      UIColor.label.setStroke()
      let path = UIBezierPath()
      path.move(to: CGPoint(x: 3, y: size.height / 2))
      path.addLine(to: CGPoint(x: size.width - 3, y: size.height / 2))
      path.lineWidth = CGFloat(1.5 * factor)
      path.lineCapStyle = .round
      path.stroke()
    }
  }
}

// MARK: - スクロールと拡大

extension NoteViewController: UIScrollViewDelegate {
  func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

  func scrollViewDidZoom(_ scrollView: UIScrollView) {
    centerContent()
  }

  func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    // 拡大が止まったら、その倍率でくっきり描き直す。
    for v in pageViews { v.setRenderZoom(scale) }
  }
}

// MARK: - ページからの知らせ

extension NoteViewController: PageViewDelegate {
  func pageViewCurrentTool(_ pageView: PageView) -> ToolKind { tools.current }

  func pageViewPenStyle(_ pageView: PageView) -> (color: Int, width: Double) {
    let settings = tools.settings(for: tools.current) ?? tools.pen1
    let pageWidth = editor.document.pages.indices.contains(pageView.pageIndex)
      ? editor.document.pages[pageView.pageIndex].width : StudyPage.a4Width
    return (settings.color, settings.strokeWidth(pageWidth: pageWidth))
  }

  func pageView(_ pageView: PageView, didFinishStrokeWith points: [CGPoint], pressures: [Double]) {
    let index = pageView.pageIndex
    guard editor.document.pages.indices.contains(index) else { return }
    let style = pageViewPenStyle(pageView)
    let stroke = Stroke(color: style.color, width: style.width, points: points, pressures: pressures)
    editor.addStroke(stroke, toPage: index)
    refreshPage(index, dirty: StrokeGeometry.drawBounds(of: stroke))
    changed()
  }

  func pageViewDidBeginErasing(_ pageView: PageView) {
    editor.beginErase(onPage: pageView.pageIndex)
  }

  func pageView(_ pageView: PageView, eraseAt points: [CGPoint]) {
    let radius = pageViewEraserRadius(pageView)
    var dirty = CGRect.null
    for p in points {
      for s in editor.erase(at: p, radius: radius) {
        dirty = dirty.union(StrokeGeometry.drawBounds(of: s))
      }
    }
    // 触れた線があったときだけ、そのページのその範囲を描き直す。
    if !dirty.isNull { refreshPage(pageView.pageIndex, dirty: dirty) }
  }

  func pageViewDidEndErasing(_ pageView: PageView) {
    editor.finishErase()
    changed()
  }

  func pageViewEraserRadius(_ pageView: PageView) -> Double {
    let pageWidth = editor.document.pages.indices.contains(pageView.pageIndex)
      ? editor.document.pages[pageView.pageIndex].width : StudyPage.a4Width
    return ToolSelection.eraserRadius(pageWidth: pageWidth)
  }
}

// MARK: - Apple Pencil のダブルタップ／スクイーズ

extension NoteViewController: UIPencilInteractionDelegate {
  func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
    handlePencilAction(UIPencilInteraction.preferredTapAction)
  }

  func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
    guard squeeze.phase == .ended else { return }
    handlePencilAction(UIPencilInteraction.preferredSqueezeAction)
  }

  /// 「設定」アプリの Apple Pencil の設定に従う。
  private func handlePencilAction(_ action: UIPencilPreferredAction) {
    switch action {
    case .switchEraser:
      tools.toggleEraser()
    case .switchPrevious:
      tools.switchToPrevious()
    default:
      return
    }
    toolsChanged()
  }
}

/// 道具の設定(どれを持っているか・ペンの色と太さ)を覚えておく。
enum ToolStorage {
  private static let key = "toolSelection"

  static func load() -> ToolSelection {
    guard let data = UserDefaults.standard.data(forKey: key),
          let t = try? JSONDecoder().decode(ToolSelection.self, from: data) else { return ToolSelection() }
    return t
  }

  static func save(_ tools: ToolSelection) {
    if let data = try? JSONEncoder().encode(tools) {
      UserDefaults.standard.set(data, forKey: key)
    }
  }
}
