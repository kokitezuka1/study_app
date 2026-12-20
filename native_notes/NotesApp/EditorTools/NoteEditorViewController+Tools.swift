import PencilKit
import UIKit
import UniformTypeIdentifiers

// エディタの道具のつなぎ（EditorTools/ の部品を編集画面に載せる）。
// - 道具の面の道具: レーザーペン・図形・あとで質問・囲んで選ぶ（この間 PencilKit のキャンバスは触れない。InkTool.overlay）。
// - 選んだもののコピー・切り取り・削除・画像としてコピー、貼り付け（このアプリの形・クリップボードの画像）。
// - 2本指タップで元に戻す・3本指タップでやり直す、1文字のショートカット。
// - ページを右に90°回す、ナイト表示、あとで質問の印。
// 編集画面（NoteEditorViewController.swift）からは、この controller の入口だけを呼ぶ。

/// 道具の面が受け持つ道具。
enum OverlayTool: String, Equatable, Sendable {
    case laser, shape, question, select

    var title: String {
        switch self {
        case .laser: "レーザーペン"
        case .shape: "図形"
        case .question: "あとで質問"
        case .select: "囲んで選ぶ"
        }
    }

    var symbolName: String {
        switch self {
        case .laser: "wand.and.rays"
        case .shape: "square.on.circle"
        case .question: "questionmark.bubble"
        case .select: "square.dashed"
        }
    }
}

@MainActor
final class EditorToolsController: NSObject {
    /// 図形のつまみをつかめる半径（画面の pt）。
    static let handleRadius: CGFloat = 22
    /// 図形を動かすつまみの、図形の上からの距離（画面の pt）。
    static let moveHandleOffset: CGFloat = 30
    /// これより動かなければ、ドラッグではなくタップとみなす（画面の pt）。
    static let tapSlop: CGFloat = 8

    private weak var editor: NoteEditorViewController?
    /// いま使っている道具の面の道具（nil ならふつうの道具）。
    private(set) var overlayTool: OverlayTool?
    /// 図形の道具の種類（前に選んだもの）。
    private(set) var shapeKind = ShapeToolKind.load()
    private var isNight = NightViewSettings.isOn()

    private let laserView = LaserOverlayView()
    private var overlayPan: ImagePanGestureRecognizer?
    private var twoFingerTap: UITapGestureRecognizer?
    private var threeFingerTap: UITapGestureRecognizer?
    private let pencilWatcher = PencilActivityRecognizer()
    /// 指のタップで元に戻した・やり直した時の小さな知らせ（EditorTools/UndoFeedback.swift）。
    private let undoToast = EditorToastPresenter()
    private let fingerWatcher = PencilActivityRecognizer(touchTypes: [.direct])
    /// 指が触れ始めた時の線の数（指で描く設定で、タップの指が点を描いてしまったかを見る）。
    private var strokeCountAtFingerDown = 0
    private var editMenu: UIEditMenuInteraction?
    /// こすって消す・丸で囲んで選ぶ・線の種類（InkGestures.swift）。
    private var inkGestures: InkGestureController?
    /// 文字をなぞって選ぶ（Live Text。LiveTextSelection.swift）。
    private(set) var liveText: LiveTextController?
    /// ペン先を浮かせた時の位置（PencilHoverIndicator.swift）。
    private var hoverIndicator: PencilHoverIndicator?
    /// ツールバーに出す道具の面の道具のボタン（EditorToolbarLayout.swift で選ぶ）。
    private var overlayBarItems: [OverlayTool: UIBarButtonItem] = [:]
    /// 囲んで選ぶの設定（形・選ぶもの。LassoSettings.swift）。
    private var lassoSettings = LassoSettings.load()
    /// 色を作る画面の受け手（画面が閉じるまで持っておく）。
    private var colorRelay: ColorPickRelay?
    /// ページの上に置く定規（目盛りの定規・三角定規・分度器。RulerOverlay.swift）。
    private(set) var ruler: RulerController?
    /// 「描いて止める」で直した図形のつまみ（SnappedShapeEditing.swift）。
    private var snappedShapes: SnappedShapeEditor?

    /// ドラッグの途中の形。
    private enum Drag {
        case laser
        case shape(pageID: String, start: CGPoint, end: CGPoint)
        case shapeEdit(grab: ShapeEditGeometry.Grab, origin: ShapeEditGeometry, current: ShapeEditGeometry)
        case question(pageID: String, start: CGPoint, end: CGPoint)
        case select(pageID: String, points: [CGPoint])
    }
    private var drag: Drag?

    /// 置いた直後の図形（つまみで動かせる）。`index` はキャンバスの線の位置、`created` はその線の作った時刻（取り違えない印）。
    private struct EditingShape {
        var pageID: String
        var geometry: ShapeEditGeometry
        var base: Stroke
        var index: Int
        var created: Date
    }
    private var editingShape: EditingShape?

    /// 囲んで選んだもの（画像座標の外接矩形つき）。
    private struct CurrentSelection {
        var pageID: String
        var selection: NoteSelection
        var bounds: CGRect
    }
    private var selection: CurrentSelection?

    /// 描いている途中の見本（ページの絵の上に載せる）。
    private let draftLayer = CAShapeLayer()
    /// 置いた図形のつまみ。
    private let handleLayer = CAShapeLayer()
    /// 選んだ所の枠。
    private let selectionLayer = CAShapeLayer()

    init(editor: NoteEditorViewController) {
        self.editor = editor
        super.init()
        for layer in [draftLayer, handleLayer, selectionLayer] {
            layer.zPosition = 60
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.isHidden = true
        }
        draftLayer.fillColor = nil
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = UIColor.systemBlue.cgColor
        handleLayer.lineWidth = 2
        selectionLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.06).cgColor
        selectionLayer.strokeColor = UIColor.systemBlue.cgColor
        selectionLayer.lineWidth = 1.5
        selectionLayer.lineDashPattern = [6, 4]
    }

    // MARK: 載せる（viewDidLoad から1回）

    func install() {
        guard let editor else { return }
        laserView.frame = editor.view.bounds
        laserView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        editor.view.addSubview(laserView)

        // 道具の面のなぞり（Apple Pencil。指で描く設定のときは指も）。使う道具の間だけ受ける。
        let pan = ImagePanGestureRecognizer(target: self, action: #selector(handleOverlayPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = [UITouch.TouchType.pencil, .direct].map { NSNumber(value: $0.rawValue) }
        pan.delegate = self
        pan.isEnabled = false
        editor.pageContainer.addGestureRecognizer(pan)
        overlayPan = pan

        // 2本指・3本指のタップ（指だけ。ほかの操作の邪魔をしない）。
        for fingers in [2, 3] {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleFingerTap(_:)))
            tap.numberOfTouchesRequired = fingers
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            editor.view.addGestureRecognizer(tap)
            if fingers == 2 { twoFingerTap = tap } else { threeFingerTap = tap }
        }
        editor.view.addGestureRecognizer(pencilWatcher)
        fingerWatcher.onPencilBegan = { [weak self] _ in
            guard let self else { return }
            self.strokeCountAtFingerDown = self.attachedStrokeCount()
        }
        editor.view.addGestureRecognizer(fingerWatcher)

        let menu = UIEditMenuInteraction(delegate: self)
        editor.view.addInteraction(menu)
        editMenu = menu

        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoOrRedoHappened),
                                                   name: name, object: editor.inkUndoManager)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(nightViewChanged),
                                               name: NightViewSettings.didChange, object: nil)

        let gestures = InkGestureController(editor: editor, tools: self)
        gestures.install()
        inkGestures = gestures
        let live = LiveTextController(editor: editor)
        live.onChange = { [weak self] in self?.editor?.refreshTool() }
        liveText = live
        // ペン先の位置は、PencilKit が自分で正確に出すので、アプリの点（PencilHoverIndicator）は使わない（本人の判断）。
        NotificationCenter.default.addObserver(self, selector: #selector(toolbarLayoutChanged),
                                               name: EditorToolbarLayout.didChange, object: nil)
        let ruler = RulerController(editor: editor)
        ruler.install()
        self.ruler = ruler
        let snapped = SnappedShapeEditor(editor: editor)
        snapped.install()
        snappedShapes = snapped
    }

    /// 「描いて止める」で図形に直した線を置いた（InkGestures.swift から）。つまみで動かせるようにする。
    func snappedShapeDidPlace(_ shape: Stroke, at index: Int, created: Date, on page: PageCanvasView) {
        // 図形の道具で置いた図形のつまみとは、同時に出さない。
        endShapeEditing()
        snappedShapes?.begin(shape: shape, at: index, created: created, on: page)
    }

    /// 定規のボタンの長押しの中身（種類・単位・しまう）。
    func rulerMenuElements() -> [UIMenuElement] {
        ruler?.menuElements() ?? []
    }

    @objc private func toolbarLayoutChanged() {
        editor?.applyBarLayout()
    }

    // MARK: 道具を選ぶ

    /// 道具の面の道具を選ぶ。`toggle` のとき、同じ道具をもう一度選ぶとやめる（前の道具に戻る）。
    func select(_ tool: OverlayTool, toggle: Bool = false) {
        guard let editor else { return }
        editor.endTextEditing()
        let next: OverlayTool? = toggle && overlayTool == tool ? nil : tool
        resetTransientState()
        overlayTool = next
        // 道具の面の道具と、文字をなぞって選ぶは同時に使わない。
        if next != nil { liveText?.setOn(false) }
        editor.refreshTool()
    }

    func selectShape(_ kind: ShapeToolKind) {
        shapeKind = kind
        kind.save()
        select(.shape)
    }

    /// ふつうの道具（ペン・消しゴムなど）を選んだ時（編集画面の toolKind が変わった時）。
    func regularToolSelected() {
        snappedShapes?.end()
        guard overlayTool != nil else { return }
        resetTransientState()
        overlayTool = nil
    }

    /// 道具を全ページに伝えた後（refreshTool の終わり）。「＋」のボタンで、使っている道具の面の道具を示す。
    func toolDidRefresh() {
        guard let editor else { return }
        overlayPan?.isEnabled = overlayTool != nil
        let item = editor.insertItem
        item.isSelected = overlayTool != nil
        item.image = UIImage(systemName: overlayTool.map { $0 == .shape ? shapeKind.symbolName : $0.symbolName } ?? "plus.circle")
        item.accessibilityValue = overlayTool?.title
        if overlayTool != .laser { laserView.clear() }
        for (tool, barItem) in overlayBarItems {
            barItem.isSelected = overlayTool == tool
            if tool == .shape { barItem.image = UIImage(systemName: shapeKind.symbolName) }
        }
        hoverIndicator?.hide()
        // 目盛りの定規は、定規を出していて「Apple の定規」でない時だけ出す（Apple の定規は PencilKit が出す）。
        ruler?.setShown(editor.systemPickerRulerOn)
        pagesDidUpdate()
    }

    /// 描いている途中のもの・置いた図形のつまみ・選んだ所をやめる。
    private func resetTransientState() {
        drag = nil
        draftLayer.isHidden = true
        laserView.clear()
        endShapeEditing()
        snappedShapes?.end()
        clearSelection()
    }

    // MARK: ページの絵が並び直った・スクロールした時（updateVisiblePages から）

    /// 見えているページに、ナイト表示とあとで質問の印を付け、つまみ・選んだ枠を今の大きさで描き直す。
    func pagesDidUpdate() {
        guard let editor else { return }
        var pagesByID: [String: StudyPage] = [:]
        for page in editor.document.pages where pagesByID[page.id] == nil { pagesByID[page.id] = page }
        for view in editor.pageViews where view.isAttached {
            let decoration = decorationView(for: view)
            decoration.isNight = isNight
            let markers = pagesByID[view.pageID]?.questionMarkers ?? []
            decoration.setMarkers(markers, imageSize: view.imageSize, emphasized: overlayTool == .question)
            inkGestures?.attach(to: view)
        }
        liveText?.pagesDidUpdate()
        redrawHandles()
        redrawSelection()
        ruler?.updateScale()
        snappedShapes?.redraw()
    }

    /// ページの絵の一番上の飾り（無ければ作る）。
    private func decorationView(for page: PageCanvasView) -> PageDecorationView {
        let existing = page.subviews.compactMap { $0 as? PageDecorationView }.first
        let decoration = existing ?? PageDecorationView(frame: page.bounds)
        if existing == nil {
            decoration.frame = page.bounds
            page.addSubview(decoration)
        } else if page.subviews.last !== decoration {
            page.bringSubviewToFront(decoration)
        }
        return decoration
    }

    @objc private func nightViewChanged() {
        isNight = NightViewSettings.isOn()
        pagesDidUpdate()
    }

    @objc private func undoOrRedoHappened() {
        // 元に戻すと、置いた図形や選んだものが無くなっていることがある。つまみと枠は消す。
        endShapeEditing()
        snappedShapes?.end()
        clearSelection()
    }

    // MARK: 道具の面のなぞり

    @objc private func handleOverlayPan(_ gesture: ImagePanGestureRecognizer) {
        guard let editor, let tool = overlayTool else { return }
        switch gesture.state {
        case .began:
            begin(tool: tool, gesture: gesture, editor: editor)
        case .changed:
            move(gesture: gesture, editor: editor)
        case .ended:
            finish(gesture: gesture, editor: editor, cancelled: false)
        case .cancelled, .failed:
            finish(gesture: gesture, editor: editor, cancelled: true)
        default:
            break
        }
    }

    private func begin(tool: OverlayTool, gesture: ImagePanGestureRecognizer, editor: NoteEditorViewController) {
        let container = editor.pageContainer
        let start = gesture.startLocation
        if tool == .laser {
            guard let page = hitPage(at: start, in: container) ?? editor.mostVisiblePage() else { return }
            let width = LaserFade.width(pageWidthInPoints: page.frame.width * editor.scrollView.zoomScale)
                * CGFloat(LaserSettings.widthScale())
            laserView.color = InkBridge.uiColor(LaserSettings.color())
            editor.view.bringSubviewToFront(laserView)
            laserView.begin(at: laserView.convert(start, from: container), width: width)
            laserView.move(to: gesture.location(in: laserView))
            drag = .laser
            return
        }
        guard let page = hitPage(at: start, in: container) else { return }
        let size = page.imageSize
        let point = ShapeToolGeometry.clamped(imagePoint(page.convert(start, from: container), on: page), pageSize: size)
        let current = ShapeToolGeometry.clamped(imagePoint(gesture.location(in: page), on: page), pageSize: size)
        switch tool {
        case .laser:
            break
        case .shape:
            // 置いた図形のつまみをつかんだら、その図形を動かす。そうでなければ新しい図形を描く。
            if let editing = editingShape, editing.pageID == page.pageID, scale(page) > 0 {
                let k = scale(page)
                if let grab = editing.geometry.grab(at: point, radius: Self.handleRadius / k, moveOffset: Self.moveHandleOffset / k) {
                    drag = .shapeEdit(grab: grab, origin: editing.geometry, current: editing.geometry)
                    return
                }
            }
            endShapeEditing()
            drag = .shape(pageID: page.pageID, start: point, end: current)
            drawShapeDraft()
        case .question:
            drag = .question(pageID: page.pageID, start: point, end: current)
            drawQuestionDraft()
        case .select:
            clearSelection()
            lassoSettings = LassoSettings.load()
            drag = .select(pageID: page.pageID, points: [point, current])
            drawSelectDraft()
        }
    }

    private func move(gesture: ImagePanGestureRecognizer, editor: NoteEditorViewController) {
        guard let drag else { return }
        switch drag {
        case .laser:
            laserView.move(to: gesture.location(in: laserView))
        case .shape(let pageID, let start, _):
            guard let page = pageView(id: pageID) else { return }
            let end = ShapeToolGeometry.clamped(imagePoint(gesture.location(in: page), on: page), pageSize: page.imageSize)
            self.drag = .shape(pageID: pageID, start: start, end: end)
            drawShapeDraft()
        case .shapeEdit(let grab, let origin, _):
            guard let editing = editingShape, let page = pageView(id: editing.pageID), scale(page) > 0 else { return }
            let t = gesture.translation(in: page)
            let k = scale(page)
            let moved = origin.dragged(grab, by: CGPoint(x: t.x / k, y: t.y / k), pageSize: page.imageSize)
            self.drag = .shapeEdit(grab: grab, origin: origin, current: moved)
            drawShapeEditDraft(moved, on: page)
        case .question(let pageID, let start, _):
            guard let page = pageView(id: pageID) else { return }
            let end = ShapeToolGeometry.clamped(imagePoint(gesture.location(in: page), on: page), pageSize: page.imageSize)
            self.drag = .question(pageID: pageID, start: start, end: end)
            drawQuestionDraft()
        case .select(let pageID, var points):
            guard let page = pageView(id: pageID) else { return }
            let next = ShapeToolGeometry.clamped(imagePoint(gesture.location(in: page), on: page), pageSize: page.imageSize)
            // 四角で囲む時は、始めの点と今の点だけを持つ。
            if lassoSettings.rectangle, let first = points.first {
                points = [first, next]
            } else {
                points.append(next)
            }
            self.drag = .select(pageID: pageID, points: points)
            drawSelectDraft()
        }
    }

    private func finish(gesture: ImagePanGestureRecognizer, editor: NoteEditorViewController, cancelled: Bool) {
        guard let drag else { return }
        self.drag = nil
        draftLayer.isHidden = true
        switch drag {
        case .laser:
            laserView.end()
        case .shape(let pageID, let start, let end):
            guard !cancelled, let page = pageView(id: pageID) else { return }
            placeShape(from: start, to: end, on: page)
        case .shapeEdit(_, _, let current):
            if cancelled {
                redrawHandles()
            } else {
                applyShapeEdit(current)
            }
        case .question(let pageID, let start, let end):
            guard !cancelled, let page = pageView(id: pageID) else { return }
            finishQuestion(from: start, to: end, on: page, gesture: gesture)
        case .select(let pageID, let points):
            guard !cancelled, let page = pageView(id: pageID) else { return }
            finishSelect(points: points, on: page)
        }
    }

    // MARK: 座標

    /// ページの入れ物の点にあるページの絵（すき間なら近いほう）。
    private func hitPage(at point: CGPoint, in container: UIView) -> PageCanvasView? {
        guard let editor else { return nil }
        let slop = NoteEditorViewController.pageGap * 2 + 8
        return editor.pageViews
            .filter { $0.frame.insetBy(dx: -slop, dy: -slop).contains(point) }
            .min { distance($0.frame, point) < distance($1.frame, point) }
    }

    private func distance(_ rect: CGRect, _ p: CGPoint) -> CGFloat {
        hypot(max(rect.minX - p.x, 0, p.x - rect.maxX), max(rect.minY - p.y, 0, p.y - rect.maxY))
    }

    private func pageView(id: String) -> PageCanvasView? {
        editor?.pageViews.first { $0.pageID == id }
    }

    /// 画面の pt ÷ 画像座標。
    private func scale(_ page: PageCanvasView) -> CGFloat {
        page.imageSize.width > 0 ? page.bounds.width / page.imageSize.width : 0
    }

    /// ページの絵の点（pt）→ 画像座標。
    private func imagePoint(_ local: CGPoint, on page: PageCanvasView) -> CGPoint {
        let k = scale(page)
        guard k > 0 else { return .zero }
        return CGPoint(x: local.x / k, y: local.y / k)
    }

    /// 見本の層を、そのページの絵の上に置く。
    private func place(_ layer: CAShapeLayer, on page: PageCanvasView) {
        if layer.superlayer !== page.layer {
            layer.removeFromSuperlayer()
            page.layer.addSublayer(layer)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = page.bounds
        CATransaction.commit()
    }

    private func path(_ points: [CGPoint], closed: Bool, scale k: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x * k, y: first.y * k))
        for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.x * k, y: p.y * k)) }
        if closed { path.closeSubpath() }
        return path
    }

    /// 図形に使うペン（いまのペン。ペンでない道具の後なら、ペンケースの最初のペン）。
    private var shapePen: PenSettings? {
        guard let editor else { return nil }
        if case .pen(let id) = editor.pencilCurrentTool {
            if let transient = editor.systemPickerTransientPen, transient.id == id { return transient }
            if let pen = editor.systemPickerPens.first(where: { $0.id == id }) { return pen }
        }
        return editor.systemPickerPens.first
    }

    /// いま描く図形の線（画像座標・今のアプリの形）。短すぎれば nil。
    private func shapeStroke(from start: CGPoint, to end: CGPoint, on page: PageCanvasView) -> Stroke? {
        guard let pen = shapePen else { return nil }
        let pageWidth = Double(page.imageSize.width)
        return ShapeToolGeometry.stroke(
            kind: shapeKind, from: start, to: end, color: pen.inkColor, width: pen.width(onPageWidth: pageWidth),
            isMarker: pen.type.isMarker, inkKind: InkKind.strokeKind(for: pen.type.inkType), pageWidth: pageWidth
        )
    }

    // MARK: 図形

    private func drawShapeDraft() {
        guard case .shape(let pageID, let start, let end)? = drag, let page = pageView(id: pageID) else { return }
        guard let stroke = shapeStroke(from: start, to: end, on: page) else {
            draftLayer.isHidden = true
            return
        }
        drawOutline(of: stroke, on: page, dashed: false)
    }

    private func drawShapeEditDraft(_ geometry: ShapeEditGeometry, on page: PageCanvasView) {
        guard let editing = editingShape else { return }
        drawOutline(of: geometry.stroke(like: editing.base), on: page, dashed: true)
        drawHandles(for: geometry, on: page)
    }

    private func drawOutline(of stroke: Stroke, on page: PageCanvasView, dashed: Bool) {
        let k = scale(page)
        let (outline, closed) = StrokeShapeGeometry.polyline(stroke, imageWidth: Double(page.imageSize.width))
        place(draftLayer, on: page)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        draftLayer.path = path(outline, closed: closed, scale: k)
        draftLayer.lineWidth = max(1.5, CGFloat(stroke.width) * k)
        draftLayer.strokeColor = InkBridge.uiColor(stroke.color).withAlphaComponent(dashed ? 0.5 : 0.75).cgColor
        draftLayer.lineDashPattern = dashed ? [6, 4] : nil
        draftLayer.fillColor = nil
        draftLayer.isHidden = false
        CATransaction.commit()
    }

    /// 図形の線を、キャンバスの座標（PageCanvasView.inkScale）の PencilKit の線にする（「描いて止める」と同じ置き方）。
    private func canvasStroke(_ stroke: Stroke, on page: PageCanvasView) -> PKStroke? {
        let dense = StrokeShapeGeometry.densePolyline(stroke, imageWidth: Double(page.imageSize.width)).map { page.canvasPoint($0) }
        guard dense.count >= 2 else { return nil }
        let flat = Stroke(id: "", color: stroke.color, width: stroke.width * Double(page.inkScale), isMarker: stroke.isMarker,
                          points: dense, pressures: nil, shape: nil, kind: stroke.kind)
        return InkBridge.makePKStroke(flat)
    }

    /// ドラッグの2点で図形を置く（元に戻せる）。置いたら、つまみで動かせるようにする。
    private func placeShape(from start: CGPoint, to end: CGPoint, on page: PageCanvasView) {
        guard let editor, let stroke = shapeStroke(from: start, to: end, on: page) else { return }
        if page.canvas == nil { page.attachCanvas(undoManager: editor.inkUndoManager) }
        guard let canvas = page.canvas, let pk = canvasStroke(stroke, on: page) else { return }
        var drawing = canvas.drawing
        drawing.strokes.append(pk)
        page.replaceDrawing(drawing, actionName: "図形")
        editingShape = EditingShape(
            pageID: page.pageID,
            geometry: ShapeEditGeometry(kind: shapeKind, start: start, end: end),
            base: stroke, index: drawing.strokes.count - 1, created: pk.path.creationDate
        )
        redrawHandles()
    }

    /// つまみで動かした形に、置いた図形を置き換える（元に戻せる）。
    private func applyShapeEdit(_ geometry: ShapeEditGeometry) {
        guard var editing = editingShape, let page = pageView(id: editing.pageID), let canvas = page.canvas else {
            endShapeEditing()
            return
        }
        var drawing = canvas.drawing
        // その間に線が変わっていたら（元に戻した・消した）、もう動かさない。
        guard drawing.strokes.indices.contains(editing.index),
              drawing.strokes[editing.index].path.creationDate == editing.created else {
            endShapeEditing()
            return
        }
        guard geometry != editing.geometry else {
            redrawHandles()
            return
        }
        let stroke = geometry.stroke(like: editing.base)
        guard let pk = canvasStroke(stroke, on: page) else { return }
        drawing.strokes[editing.index] = pk
        page.replaceDrawing(drawing, actionName: "図形の変更")
        editing.geometry = geometry
        editing.base = stroke
        editing.created = pk.path.creationDate
        editingShape = editing
        redrawHandles()
    }

    private func endShapeEditing() {
        editingShape = nil
        handleLayer.isHidden = true
        handleLayer.path = nil
    }

    private func redrawHandles() {
        guard let editing = editingShape, let page = pageView(id: editing.pageID) else {
            handleLayer.isHidden = true
            return
        }
        drawHandles(for: editing.geometry, on: page)
    }

    private func drawHandles(for geometry: ShapeEditGeometry, on page: PageCanvasView) {
        let k = scale(page)
        guard k > 0 else { return }
        place(handleLayer, on: page)
        let path = CGMutablePath()
        let r: CGFloat = 7
        func dot(_ p: CGPoint, radius: CGFloat) {
            path.addEllipse(in: CGRect(x: p.x * k - radius, y: p.y * k - radius, width: radius * 2, height: radius * 2))
        }
        for handle in geometry.handles { dot(handle, radius: r) }
        // 動かすつまみ（図形の上の真ん中から少し上。細い線でつなぐ）。
        let move = geometry.moveHandle(offset: Self.moveHandleOffset / k)
        let top = CGPoint(x: geometry.rect.midX * k, y: geometry.rect.minY * k)
        path.move(to: top)
        path.addLine(to: CGPoint(x: move.x * k, y: move.y * k + r + 2))
        dot(move, radius: r + 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        handleLayer.path = path
        handleLayer.isHidden = false
        CATransaction.commit()
    }

    // MARK: あとで質問

    private func drawQuestionDraft() {
        guard case .question(let pageID, let start, let end)? = drag, let page = pageView(id: pageID) else { return }
        let k = scale(page)
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        place(draftLayer, on: page)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        draftLayer.path = CGPath(roundedRect: CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k),
                                 cornerWidth: min(6, rect.width * k / 2), cornerHeight: min(6, rect.height * k / 2), transform: nil)
        draftLayer.strokeColor = UIColor.systemOrange.cgColor
        draftLayer.fillColor = UIColor.systemOrange.withAlphaComponent(0.1).cgColor
        draftLayer.lineWidth = 2
        draftLayer.lineDashPattern = [6, 4]
        draftLayer.isHidden = false
        CATransaction.commit()
    }

    /// なぞり終えた。小さければタップ（印の上なら、その印の操作）。それ以外は新しい印を付けて、わからないことを聞く。
    private func finishQuestion(from start: CGPoint, to end: CGPoint, on page: PageCanvasView, gesture: ImagePanGestureRecognizer) {
        guard let editor, let pageModel = editor.document.pages.first(where: { $0.id == page.pageID }) else { return }
        let k = scale(page)
        guard k > 0 else { return }
        let movedPoints = hypot(end.x - start.x, end.y - start.y) * k
        if movedPoints < Self.tapSlop,
           let marker = QuestionMarkerGeometry.marker(at: start, in: pageModel.questionMarkers, badgeRadius: 16 / k) {
            showMarkerActions(marker, pageID: page.pageID)
            return
        }
        let rect = QuestionMarkerGeometry.rect(from: start, to: end, pageSize: page.imageSize)
        askQuestionText(title: "あとで質問", current: "") { [weak self] text in
            guard let self else { return }
            let marker = QuestionMarker(rect: rect, question: text)
            self.changeMarkers(pageID: page.pageID, actionName: "あとで質問") { $0.append(marker) }
            self.recordClassQuestion(marker, pageID: page.pageID)
        }
    }

    /// わからないことを打ってもらう（空でもよい）。キャンセルなら何もしない。
    private func askQuestionText(title: String, current: String, done: @escaping @MainActor (String) -> Void) {
        guard let editor else { return }
        let alert = UIAlertController(title: title, message: "わからないことを書いておくと、翌朝の予定に振り返りとして出ます（空でもよい）。",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = current
            field.placeholder = "わからないこと"
            field.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "記録", style: .default) { [weak alert] _ in
            done(alert?.textFields?.first?.text ?? "")
        })
        editor.present(alert, animated: true)
    }

    private func showMarkerActions(_ marker: QuestionMarker, pageID: String) {
        guard let editor else { return }
        let title = marker.question.isEmpty ? "あとで質問" : marker.question
        let alert = UIAlertController(title: title, message: marker.resolved ? "解決した質問" : nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "質問を書き直す", style: .default) { [weak self] _ in
            self?.askQuestionText(title: "質問を書き直す", current: marker.question) { [weak self] text in
                guard let self else { return }
                var updated = marker
                updated.question = text
                self.changeMarkers(pageID: pageID, actionName: "あとで質問の変更") { markers in
                    if let i = markers.firstIndex(where: { $0.id == marker.id }) { markers[i] = updated }
                }
                self.recordClassQuestion(updated, pageID: pageID)
            }
        })
        alert.addAction(UIAlertAction(title: marker.resolved ? "まだわからない" : "わかった（解決）", style: .default) { [weak self] _ in
            guard let self else { return }
            var updated = marker
            updated.resolved.toggle()
            self.changeMarkers(pageID: pageID, actionName: "あとで質問の変更") { markers in
                if let i = markers.firstIndex(where: { $0.id == marker.id }) { markers[i] = updated }
            }
            self.recordClassQuestion(updated, pageID: pageID)
        })
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.changeMarkers(pageID: pageID, actionName: "あとで質問の削除") { markers in
                markers.removeAll { $0.id == marker.id }
            }
            // 授業でわからなかったことの記録は消せないので、解決にして予定に出さない。
            ClassQuestionStore.shared.setResolved(marker.id, true)
        })
        alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        editor.present(alert, animated: true)
    }

    /// ページのあとで質問の印を変える（ページの操作として元に戻せる）。
    private func changeMarkers(pageID: String, actionName: String, _ change: (inout [QuestionMarker]) -> Void) {
        editor?.changePages(actionName: actionName) { document in
            guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
            var markers = document.pages[index].questionMarkers
            change(&markers)
            document.pages[index].questionMarkers = markers
        }
    }

    /// 「授業でわからなかったこと」に同じ id で記録する（翌朝の予定づくりで振り返りのタスクになる）。
    private func recordClassQuestion(_ marker: QuestionMarker, pageID: String) {
        guard let editor, let pageIndex = editor.document.pages.firstIndex(where: { $0.id == pageID }) else { return }
        ClassQuestionStore.shared.record(
            id: marker.id, text: marker.classQuestionText(pageIndex: pageIndex),
            subject: editor.document.subject, noteID: editor.document.id, page: pageIndex,
            resolved: marker.resolved
        )
    }

    // MARK: 囲んで選ぶ

    private func drawSelectDraft() {
        guard case .select(let pageID, let points)? = drag, let page = pageView(id: pageID) else { return }
        place(draftLayer, on: page)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        draftLayer.path = path(lassoSettings.polygon(from: points), closed: lassoSettings.rectangle, scale: scale(page))
        draftLayer.strokeColor = UIColor.systemBlue.cgColor
        draftLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.06).cgColor
        draftLayer.lineWidth = 2
        draftLayer.lineDashPattern = [6, 4]
        draftLayer.isHidden = false
        CATransaction.commit()
    }

    /// なぞり終えた（`freeform` のときは、設定が四角でも点のとおりの囲みで選ぶ）。
    private func finishSelect(points: [CGPoint], on page: PageCanvasView, freeform: Bool = false) {
        guard let editor else { return }
        page.syncStrokesFromCanvas()
        guard let model = editor.document.pages.first(where: { $0.id == page.pageID }) else { return }
        let polygon = freeform ? points : lassoSettings.polygon(from: points)
        var picked = NoteClipboard.select(in: model, polygon: polygon, picks: lassoSettings.picks)
        // 隠した・ロックした層とレイヤーのものは選ばない（ページの絵で触れないものと同じ。Model/PageLayers.swift）。
        let layers = model.layerSettings
        picked.strokeIndices.removeAll { index in
            guard layers.isUsable(.handwriting), model.strokes.indices.contains(index),
                  let layer = layers.inkLayer(id: layers.layerID(of: model.strokes[index])) else { return true }
            return !layer.visible || layer.locked
        }
        if !layers.isUsable(.images) { picked.imageIDs = [] }
        if !layers.isUsable(.text) { picked.textIDs = [] }
        if !layers.isUsable(.studyMarks) { picked.stickerIDs = [] }
        guard !picked.isEmpty else {
            clearSelection()
            return
        }
        let bounds = NoteClipboard.content(of: picked, in: model).bounds
        selection = CurrentSelection(pageID: page.pageID, selection: picked, bounds: bounds)
        redrawSelection()
        showSelectionMenu()
    }

    /// 丸で囲んで選ぶ（InkGestures.swift）: 囲んで選ぶ道具にして、丸（画像座標の多角形）の中を選ぶ。
    func selectEnclosed(by polygon: [CGPoint], pageID: String) {
        guard let page = pageView(id: pageID) else { return }
        select(.select)
        lassoSettings = LassoSettings.load()
        // 丸は自由線の囲み（設定が四角でも、書いた丸のとおりに選ぶ）。
        finishSelect(points: polygon, on: page, freeform: true)
    }

    private func clearSelection() {
        selection = nil
        selectionLayer.isHidden = true
        selectionLayer.path = nil
        editMenu?.dismissMenu()
    }

    private func redrawSelection() {
        guard let selection, let page = pageView(id: selection.pageID) else {
            selectionLayer.isHidden = true
            return
        }
        let k = scale(page)
        let r = selection.bounds.insetBy(dx: -6 / max(k, 0.01), dy: -6 / max(k, 0.01))
        place(selectionLayer, on: page)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionLayer.path = CGPath(rect: CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k), transform: nil)
        selectionLayer.isHidden = false
        CATransaction.commit()
    }

    /// 選んだ所の上に、コピー・切り取りなどのメニューを出す。
    private func showSelectionMenu() {
        guard let editor, let selection, let page = pageView(id: selection.pageID) else { return }
        let k = scale(page)
        let anchor = page.convert(CGPoint(x: selection.bounds.midX * k, y: selection.bounds.minY * k), to: editor.view)
        editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: anchor))
    }

    private func selectionMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copySelection(cut: false) },
            UIAction(title: "切り取り", image: UIImage(systemName: "scissors")) { [weak self] _ in self?.copySelection(cut: true) },
            UIAction(title: "画像としてコピー", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.copySelectionAsImage() },
            recolorMenu(),
            UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteSelection() },
        ])
    }

    /// 「色を変える」: ペンの設定の色の並びと、色を作る（手書きとテキストの色を変える。画像・暗記マーカーは変わらない）。
    private func recolorMenu() -> UIMenu {
        var items: [UIMenuElement] = SelectionRecolor.paletteColors.map { argb in
            UIAction(title: PenPalette.name(of: argb), image: NoteEditorViewController.swatch(argb)) { [weak self] _ in
                self?.recolorSelection(to: argb)
            }
        }
        items.append(UIAction(title: "色を作る…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
            self?.presentRecolorPicker()
        })
        return UIMenu(title: "色を変える", image: UIImage(systemName: "paintpalette"), children: items)
    }

    private func presentRecolorPicker() {
        guard let editor, selection != nil else { return }
        let initial = selectionColor() ?? 0xFF00_0000
        let relay = ColorPickRelay(initial: initial) { [weak self] argb in
            self?.recolorSelection(to: argb)
            self?.colorRelay = nil
        }
        colorRelay = relay
        let picker = UIColorPickerViewController()
        picker.title = "色を変える"
        picker.supportsAlpha = false
        picker.selectedColor = InkBridge.uiColor(initial)
        picker.delegate = relay
        picker.modalPresentationStyle = .formSheet
        editor.present(picker, animated: true)
    }

    /// 選んだものの今の色（最初の手書き、無ければ最初のテキスト）。色を作る画面の初めの色。
    private func selectionColor() -> Int? {
        guard let editor, let current = selection,
              let model = editor.document.pages.first(where: { $0.id == current.pageID }) else { return nil }
        if let index = current.selection.strokeIndices.first, model.strokes.indices.contains(index) {
            return model.strokes[index].color | 0xFF00_0000
        }
        return model.textNotes.first { current.selection.textIDs.contains($0.id) }?.color
    }

    /// 選んだ手書きとテキストの色を変える（1回の操作として元に戻せる。線は元の透明度を残す。今のアプリの recolorSelection）。
    func recolorSelection(to argb: Int) {
        guard let editor, let current = selection, let page = pageView(id: current.pageID) else { return }
        if page.canvas == nil { page.attachCanvas(undoManager: editor.inkUndoManager) }
        page.syncStrokesFromCanvas()
        guard let model = editor.document.pages.first(where: { $0.id == current.pageID }) else { return }
        let picked = current.selection
        let undo = editor.inkUndoManager
        undo.beginUndoGrouping()
        // 線の番号はページの線の並び（レイヤーの順）。レイヤーごとのキャンバスの番号に直して変える（PageCanvasView+Board.swift）。
        if !picked.strokeIndices.isEmpty, page.strokes.count == model.strokes.count {
            for (layerID, indices) in page.canvasStrokeIndices(picked.strokeIndices) {
                guard let canvas = page.inkCanvases[layerID] else { continue }
                var drawing = canvas.drawing
                var changed = false
                for index in indices where drawing.strokes.indices.contains(index) {
                    let ink = drawing.strokes[index].ink
                    let old = InkBridge.argb(from: ink.color)
                    let next = SelectionRecolor.color(argb, keepingAlphaOf: old)
                    guard next != old else { continue }
                    drawing.strokes[index].ink = PKInk(ink.inkType, color: InkBridge.uiColor(next))
                    changed = true
                }
                if changed { page.replaceDrawing(drawing, layerID: layerID, actionName: "色の変更") }
            }
        }
        let texts = model.textNotes.map { note -> TextNote in
            guard picked.textIDs.contains(note.id), note.color != argb else { return note }
            var copy = note
            copy.color = argb
            return copy
        }
        if texts != model.textNotes {
            editor.changeTextNotes(pageID: model.id, from: model.textNotes, to: texts)
        }
        undo.setActionName("色の変更")
        undo.endUndoGrouping()
        redrawSelection()
    }

    // MARK: コピー・切り取り・削除

    /// 選んだもの（と、その所の PNG）をシステムのクリップボードに入れる。ページ・ノート・ほかのアプリに貼れる。
    func copySelection(cut: Bool) {
        guard let editor, let selection, let page = pageView(id: selection.pageID),
              let model = editor.document.pages.first(where: { $0.id == selection.pageID }) else { return }
        let content = NoteClipboard.content(of: selection.selection, in: model)
        guard !content.isEmpty else { return }
        NoteClipboard.write(content, png: nil)
        NoteClipboardPasteCounter.shared.reset()
        // ほかのアプリにも貼れるよう、選んだ所の絵も後から足す（その間にほかの物をコピーしていたら足さない）。
        let changeCount = UIPasteboard.general.changeCount
        let pageID = selection.pageID
        let rect = Self.imageRect(for: content.bounds, pageSize: page.imageSize)
        Task { [weak self] in
            guard let png = await self?.renderPNG(pageID: pageID, rect: rect),
                  UIPasteboard.general.changeCount == changeCount else { return }
            NoteClipboard.write(content, png: png)
        }
        if cut { deleteSelection() }
    }

    /// 選んだ所を画像としてコピーする（ほかのアプリやこのアプリに画像として貼れる）。
    func copySelectionAsImage() {
        guard let selection, let page = pageView(id: selection.pageID) else { return }
        let pageID = selection.pageID
        let rect = Self.imageRect(for: selection.bounds, pageSize: page.imageSize)
        Task { [weak self] in
            guard let png = await self?.renderPNG(pageID: pageID, rect: rect) else { return }
            NoteClipboard.writeImage(png: png)
        }
    }

    /// 画像にする範囲（少し余白を付け、ページの中に収める）。
    nonisolated static func imageRect(for bounds: CGRect, pageSize: CGSize) -> CGRect {
        let pad = max(pageSize.width * 0.01, 4)
        let rect = bounds.insetBy(dx: -pad, dy: -pad).intersection(CGRect(origin: .zero, size: pageSize))
        return rect.isNull ? bounds : rect
    }

    /// ページのその範囲を PNG にする（背景・画像・手書きを重ねる。囲んで質問と同じ描き方）。
    private func renderPNG(pageID: String, rect: CGRect) async -> Data? {
        guard let editor, rect.width > 0, rect.height > 0 else { return nil }
        guard let box = await editor.circleAskPageImage(pageID: pageID, rect: rect, maxPixel: 2048) else { return nil }
        return UIImage(cgImage: box.image).pngData()
    }

    /// 選んだものを消す（1回の操作として元に戻せる）。
    func deleteSelection() {
        guard let editor, let current = selection, let page = pageView(id: current.pageID) else { return }
        if page.canvas == nil { page.attachCanvas(undoManager: editor.inkUndoManager) }
        page.syncStrokesFromCanvas()
        guard let model = editor.document.pages.first(where: { $0.id == current.pageID }) else { return }
        let picked = current.selection
        let after = NoteClipboard.removing(picked, from: model)
        let undo = editor.inkUndoManager
        undo.beginUndoGrouping()
        // 線の番号はページの線の並び（レイヤーの順）。レイヤーごとのキャンバスの番号に直して消す（PageCanvasView+Board.swift）。
        if !picked.strokeIndices.isEmpty, page.strokes.count == model.strokes.count {
            for (layerID, indices) in page.canvasStrokeIndices(picked.strokeIndices) {
                guard let canvas = page.inkCanvases[layerID] else { continue }
                var drawing = canvas.drawing
                let remove = Set(indices)
                drawing.strokes = drawing.strokes.enumerated().filter { !remove.contains($0.offset) }.map(\.element)
                page.replaceDrawing(drawing, layerID: layerID, actionName: "削除")
            }
        }
        if after.imageNotes != model.imageNotes {
            editor.changeImages(pageID: model.id, from: model.imageNotes, to: after.imageNotes)
        }
        if after.textNotes != model.textNotes {
            editor.changeTextNotes(pageID: model.id, from: model.textNotes, to: after.textNotes)
        }
        if after.stickers != model.stickers {
            editor.changeStickers(pageID: model.id, from: model.stickers, to: after.stickers)
        }
        undo.setActionName("削除")
        undo.endUndoGrouping()
        clearSelection()
    }

    // MARK: 貼り付け

    /// 貼れるものがありそうか（中身は読まない）。
    var canPaste: Bool { NoteClipboard.hasPastableContent }

    /// このアプリの形があればそれを、無ければクリップボードの画像を、いま一番見えているページに貼る。
    func paste() {
        guard let editor else { return }
        editor.endTextEditing()
        if let content = NoteClipboard.read(), !content.isEmpty {
            pasteContent(content)
            return
        }
        // PencilKit の投げ縄でコピーした線も、ほかのノート・ページに貼れるようにする。
        if let page = editor.mostVisiblePage(),
           let content = NoteClipboard.readPencilKitDrawing(inkScale: page.inkScale), !content.isEmpty {
            pasteContent(content)
            return
        }
        let board = UIPasteboard.general
        guard board.hasImages else { return }
        let data = board.data(forPasteboardType: UTType.png.identifier)
            ?? board.data(forPasteboardType: UTType.jpeg.identifier)
            ?? board.image?.pngData()
        if let data { editor.insertImage(data: data) }
    }

    private func pasteContent(_ content: NoteClipboardContent) {
        guard let editor, let page = editor.mostVisiblePage() else { return }
        if page.canvas == nil { page.attachCanvas(undoManager: editor.inkUndoManager) }
        page.syncStrokesFromCanvas()
        guard let model = editor.document.pages.first(where: { $0.id == page.pageID }) else { return }
        let pageSize = CGSize(width: model.imageWidth, height: model.imageHeight)
        // 元の位置が見えていれば、そこから少しずらす。見えていなければ、見えている所の真ん中に貼る。
        let visible = visibleImageRect(of: page, editor: editor)
        let sourceCenter = CGPoint(x: content.bounds.midX, y: content.bounds.midY)
        let center: CGPoint? = visible.contains(sourceCenter) ? nil : CGPoint(x: visible.midX, y: visible.midY)
        let step = NoteClipboardPasteCounter.shared.nextStep(key: "\(page.pageID):\(UIPasteboard.general.changeCount)")
        var placed = NoteClipboard.placed(content, pageSize: pageSize, center: center, step: step)
        // 画像のファイルは写して新しいキーにする（ノートを消すと、そのノートの画像のファイルも消えるため）。
        placed.images = copyImageFiles(placed.images, editor: editor)

        let undo = editor.inkUndoManager
        let strokeCountBefore = page.canvas?.drawing.strokes.count ?? 0
        undo.beginUndoGrouping()
        if !placed.strokes.isEmpty, let canvas = page.canvas {
            var drawing = canvas.drawing
            drawing.strokes.append(contentsOf: page.canvasDrawing(from: placed.strokes).strokes)
            page.replaceDrawing(drawing, actionName: "貼り付け")
        }
        if !placed.images.isEmpty {
            editor.changeImages(pageID: model.id, from: model.imageNotes, to: model.imageNotes + placed.images)
        }
        if !placed.texts.isEmpty {
            editor.changeTextNotes(pageID: model.id, from: model.textNotes, to: model.textNotes + placed.texts)
        }
        if !placed.stickers.isEmpty {
            editor.changeStickers(pageID: model.id, from: model.stickers, to: model.stickers + placed.stickers)
        }
        undo.setActionName("貼り付け")
        undo.endUndoGrouping()

        // 囲んで選ぶ道具のときは、貼ったものを選んだままにする（続けて切り取り・コピーできる）。
        guard overlayTool == .select else { return }
        let strokeCountAfter = page.canvas?.drawing.strokes.count ?? strokeCountBefore
        var picked = NoteSelection()
        // 貼った線は書くレイヤーのキャンバスの後ろ。ページの線の並び（レイヤーの順）の番号に直す。
        picked.strokeIndices = page.pageStrokeIndices(layerID: page.layerSettings.activeInkLayerID,
                                                      canvasIndices: strokeCountBefore..<max(strokeCountBefore, strokeCountAfter))
        picked.imageIDs = placed.images.map(\.id)
        picked.textIDs = placed.texts.map(\.id)
        picked.stickerIDs = placed.stickers.map(\.id)
        selection = CurrentSelection(pageID: page.pageID, selection: picked, bounds: placed.bounds)
        redrawSelection()
    }

    /// そのページの、画面に見えている所（画像座標）。
    private func visibleImageRect(of page: PageCanvasView, editor: NoteEditorViewController) -> CGRect {
        let k = scale(page)
        let full = CGRect(origin: .zero, size: page.imageSize)
        guard k > 0 else { return full }
        let shown = page.convert(editor.scrollView.bounds, from: editor.scrollView).intersection(page.bounds)
        guard !shown.isNull, shown.width > 0, shown.height > 0 else { return full }
        return CGRect(x: shown.minX / k, y: shown.minY / k, width: shown.width / k, height: shown.height / k)
    }

    /// 画像のファイルを写す（写せなかった画像は貼らない）。
    private func copyImageFiles(_ notes: [ImageNote], editor: NoteEditorViewController) -> [ImageNote] {
        let images = editor.store.images
        return notes.compactMap { note in
            let key = note.imageKey
            guard !key.isEmpty, key == URL(fileURLWithPath: key).lastPathComponent else { return nil }
            let ext = URL(fileURLWithPath: key).pathExtension
            let newKey = NoteID.make() + (ext.isEmpty ? "" : "." + ext)
            do {
                try FileManager.default.copyItem(at: images.url(for: key), to: images.url(for: newKey))
            } catch {
                return nil
            }
            var copy = note
            copy.imageKey = newKey
            return copy
        }
    }

    /// 編集画面の canPerformAction から（コピー・貼り付け）。ほかは nil（標準に任せる）。
    func canPerform(_ action: Selector) -> Bool? {
        if action == #selector(UIResponderStandardEditActions.paste(_:)) { return canPaste }
        if action == #selector(UIResponderStandardEditActions.copy(_:)) { return selection != nil }
        return nil
    }

    // MARK: ページを回す

    /// 一番見えているページを時計回りに90°回す（元に戻せる）。PDF の背景のページは、そのページだけ画像にしてから回す。
    func rotateCurrentPage() {
        guard let editor, let view = editor.mostVisiblePage(),
              let page = editor.document.pages.first(where: { $0.id == view.pageID }) else { return }
        resetTransientState()
        let pageID = page.id
        let key = page.imageKey
        let directory = editor.store.images.directory
        // PDF の背景のページは、そのページだけ PDF を画像にしてから回す（PDF のページそのものは回せないため）。
        // 画像にしたページは、PDF の背景の対応から外す（ほかのページは PDF のまま）。
        let pdfIndex = page.usesTemplate ? nil : editor.pdfBackgrounds?.pdfPageIndex(pageID: page.id)
        let pdfURL = editor.store.pdfURL(noteID: editor.document.id)
        let pageMapURL = editor.store.pageMapURL(noteID: editor.document.id)
        Task { [weak self] in
            var sourceKey = key
            if let pdfIndex {
                let rendered: String? = await Task.detached(priority: .userInitiated) {
                    guard let importer = try? PDFPageImporter(url: pdfURL),
                          let image = try? importer.renderImage(pageAt: pdfIndex, pixelsPerPoint: NotePageGeometry.pixelsPerPoint * 1.5),
                          let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.9) else { return nil }
                    let newKey = NoteID.make() + ".jpg"
                    do {
                        try data.write(to: directory.appendingPathComponent(newKey), options: .atomic)
                    } catch {
                        return nil
                    }
                    PDFPageMapFile.remove(pageID: pageID, at: pageMapURL)
                    return newKey
                }.value
                guard let rendered else {
                    self?.showMessage(title: "このページは回せませんでした", message: "PDF のページを画像にできませんでした。")
                    return
                }
                self?.editor?.pdfBackgrounds?.removeMapping(pageID: pageID)
                sourceKey = rendered
                self?.editor?.changePages(actionName: "ページを回転") { document in
                    guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
                    document.pages[index].imageKey = rendered
                }
            }
            let newKey: String?
            let rotateKey = sourceKey
            if rotateKey.isEmpty {
                newKey = nil
            } else {
                newKey = await Task.detached(priority: .userInitiated) {
                    PageRotation.writeRotatedImage(key: rotateKey, in: directory)
                }.value
                guard newKey != nil else {
                    self?.showMessage(title: "このページは回せませんでした", message: "背景の画像を読めませんでした。")
                    return
                }
            }
            self?.editor?.changePages(actionName: "ページを回転") { document in
                guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
                document.pages[index] = PageRotation.rotatedClockwise(document.pages[index], newImageKey: newKey)
            }
        }
    }

    private func showMessage(title: String, message: String) {
        guard let editor else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "閉じる", style: .default))
        editor.present(alert, animated: true)
    }

    // MARK: 指のタップで元に戻す・やり直す

    /// 2本指・3本指のタップを使うか（使う間は、システムの3本指の操作を止める）。
    var usesFingerTaps: Bool { FingerTapSettings.undoEnabled() || FingerTapSettings.redoEnabled() }

    @objc private func handleFingerTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let editor else { return }
        let added = editor.fingerDrawingOn && attachedStrokeCount() > strokeCountAtFingerDown
        let steps = FingerTapPolicy.steps(
            fingers: gesture.numberOfTouchesRequired,
            undoEnabled: FingerTapSettings.undoEnabled(), redoEnabled: FingerTapSettings.redoEnabled(),
            sincePencil: pencilWatcher.sinceLastPencil, editingText: isEditingText,
            strokeAddedDuringTap: added
        )
        // 何を戻したかを一瞬出す（指のタップは目に見えないため。手のひらで戻ってしまった時にも気づける）。
        var shown: String?
        for step in steps {
            switch step {
            case .undo:
                guard editor.inkUndoManager.canUndo else { continue }
                shown = UndoFeedbackText.message(.undo, actionName: editor.inkUndoManager.undoActionName)
                editor.pencilUndo()
            case .redo:
                guard editor.inkUndoManager.canRedo else { continue }
                shown = UndoFeedbackText.message(.redo, actionName: editor.inkUndoManager.redoActionName)
                editor.pencilRedo()
            }
        }
        if let shown { undoToast.show(shown, in: editor.view) }
    }

    /// 載っているキャンバスの線の数（全ページ）。
    private func attachedStrokeCount() -> Int {
        editor?.pageViews.reduce(0) { $0 + ($1.canvas?.drawing.strokes.count ?? 0) } ?? 0
    }

    private var isEditingText: Bool {
        editor?.pageViews.contains { $0.textLayer.isEditing } ?? false
    }

    // MARK: 1文字のショートカット

    /// 1文字のショートカット（テキストを打っている間・ほかの画面を出している間は出さない）。
    var keyCommands: [UIKeyCommand] {
        guard let editor, editor.presentedViewController == nil, !isEditingText else { return [] }
        return EditorShortcut.allCases.map { shortcut in
            UIKeyCommand(title: shortcut.title, action: #selector(NoteEditorViewController.editorShortcutKeyPressed(_:)),
                         input: shortcut.input, modifierFlags: [], propertyList: shortcut.rawValue)
        }
    }

    func perform(_ shortcut: EditorShortcut) {
        guard let editor, !isEditingText else { return }
        switch shortcut {
        case .pen1: selectPen(at: 0)
        case .pen2: selectPen(at: 1)
        case .eraser: editor.pencilSelectTool(.eraser)
        case .lasso: editor.pencilSelectTool(.lasso)
        case .text: editor.pencilSelectTool(.text)
        case .marker: editor.pencilSelectTool(.marker)
        case .ruler: editor.systemPickerSetRuler(!editor.systemPickerRulerOn)
        case .photo: editor.pickPhoto()
        case .shape: select(.shape)
        case .question: select(.question)
        case .laser: select(.laser)
        }
    }

    private func selectPen(at index: Int) {
        guard let editor else { return }
        let pens = editor.systemPickerPens
        guard pens.indices.contains(index) else { return }
        editor.pencilSelectTool(.pen(pens[index].id))
    }

    // MARK: メニュー

    /// 「＋」に足すもの: 道具の面の道具と、貼り付け。leadingTools は「道具」のまとまりの前に足す（定規など）。
    func insertMenuElements(leadingTools: [UIMenuElement] = []) -> [UIMenuElement] {
        let shapes: [UIMenuElement] = ShapeToolKind.allCases.map { kind in
            UIAction(title: kind.label, image: UIImage(systemName: kind.symbolName),
                     state: overlayTool == .shape && shapeKind == kind ? .on : .off) { [weak self] _ in
                self?.selectShape(kind)
            }
        }
        let tools: [UIMenuElement] = [
            UIMenu(title: OverlayTool.shape.title, image: UIImage(systemName: OverlayTool.shape.symbolName), children: shapes),
            toolAction(.laser, subtitle: "跡は残らない（L）"),
            toolAction(.question, subtitle: "囲んだ所に印を付ける（Q）"),
            toolAction(.select, subtitle: "囲んでコピー・切り取り・色の変更"),
            lassoSettingsMenu(),
        ]
        return [
            UIMenu(title: "道具", options: .displayInline, children: leadingTools + tools),
            UIMenu(options: .displayInline, children: [pasteAction()]),
        ]
    }

    /// 投げ縄の長押しに足すもの。
    func lassoMenuElements() -> [UIMenuElement] {
        [toolAction(.select, subtitle: "画像・テキスト・暗記マーカーも一緒に"), lassoSettingsMenu(), pasteAction()]
    }

    /// 囲んで選ぶの設定（形: 自由線・四角、選ぶもの: 手書き・画像・テキスト・暗記マーカー）。
    func lassoSettingsMenu() -> UIMenu {
        let current = LassoSettings.load()
        let shapes: [UIMenuElement] = [false, true].map { rectangle in
            UIAction(title: rectangle ? "四角" : "自由線", image: UIImage(systemName: rectangle ? "rectangle.dashed" : "lasso"),
                     state: current.rectangle == rectangle ? .on : .off) { [weak self] _ in
                var settings = LassoSettings.load()
                settings.rectangle = rectangle
                settings.save()
                self?.lassoSettings = settings
            }
        }
        let picks: [UIMenuElement] = LassoPickKind.allCases.map { kind in
            UIAction(title: kind.label, image: UIImage(systemName: kind.symbolName),
                     attributes: current.includes(kind) && current.picks.count == 1 ? .disabled : [],
                     state: current.includes(kind) ? .on : .off) { [weak self] _ in
                var settings = LassoSettings.load()
                settings.toggle(kind)
                settings.save()
                self?.lassoSettings = settings
            }
        }
        return UIMenu(title: "囲んで選ぶの設定", image: UIImage(systemName: "slider.horizontal.3"), children: [
            UIMenu(title: "形", options: .displayInline, children: shapes),
            UIMenu(title: "選ぶもの", options: .displayInline, children: picks),
        ])
    }

    /// 「⋯」の「書き込み」（丸で囲んで選ぶ・こすって消す・ペン先の位置・文字をなぞって選ぶ・ツールバー。この端末だけ）。
    func inkSettingsMenu() -> UIMenu {
        var items: [UIMenuElement] = [
            UIAction(title: "丸で囲んで選ぶ", subtitle: "丸を書いたあと、その線を長押しすると中を選ぶ",
                     state: InkGestureSettings.circleToLasso() ? .on : .off) { _ in
                InkGestureSettings.setCircleToLasso(!InkGestureSettings.circleToLasso())
            },
            UIAction(title: "こすって消す", subtitle: "塗りつぶすように往復して書くと、その下の線を消す",
                     state: InkGestureSettings.scrubToErase() ? .on : .off) { _ in
                InkGestureSettings.setScrubToErase(!InkGestureSettings.scrubToErase())
            },
        ]
        if LiveTextController.isSupported {
            items.append(UIAction(title: "文字をなぞって選ぶ（Live Text）", subtitle: "プリント・PDF の文字を選んでコピー・調べる",
                                  image: UIImage(systemName: "text.viewfinder"),
                                  state: liveText?.isOn == true ? .on : .off) { [weak self] _ in
                self?.toggleLiveText()
            })
        }
        items.append(UIAction(title: "ツールバーをカスタマイズ…", image: UIImage(systemName: "slider.horizontal.below.rectangle")) { [weak self] _ in
            self?.presentToolbarSettings()
        })
        return UIMenu(title: "書き込み", image: UIImage(systemName: "pencil.and.scribble"), children: items)
    }

    /// 文字をなぞって選ぶの入れ・切り（入れる時は、道具の面の道具をやめる）。
    func toggleLiveText() {
        guard let editor, let liveText else { return }
        if !liveText.isOn, overlayTool != nil {
            resetTransientState()
            overlayTool = nil
        }
        editor.endTextEditing()
        liveText.setOn(!liveText.isOn)
    }

    private func presentToolbarSettings() {
        guard let editor else { return }
        let settings = EditorToolbarSettingsViewController(totalPens: editor.systemPickerPens.count)
        let navigation = UINavigationController(rootViewController: settings)
        navigation.modalPresentationStyle = .formSheet
        editor.present(navigation, animated: true)
    }

    /// ツールバーに出す道具の面の道具のボタン（同じ道具には同じボタン。押すと選ぶ・やめる）。
    func barItem(for tool: OverlayTool) -> UIBarButtonItem {
        if let existing = overlayBarItems[tool] { return existing }
        let item = UIBarButtonItem(
            image: UIImage(systemName: tool == .shape ? shapeKind.symbolName : tool.symbolName),
            primaryAction: UIAction(title: tool.title) { [weak self] _ in self?.select(tool, toggle: true) }
        )
        if tool == .shape {
            item.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { return completion([]) }
                completion(ShapeToolKind.allCases.map { kind in
                    UIAction(title: kind.label, image: UIImage(systemName: kind.symbolName),
                             state: self.overlayTool == .shape && self.shapeKind == kind ? .on : .off) { [weak self] _ in
                        self?.selectShape(kind)
                    }
                })
            }])
        } else if tool == .laser {
            // レーザーの長押し: 色と太さ。
            item.menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
                let color = LaserSettings.color()
                let scale = LaserSettings.widthScale()
                let colors = LaserSettings.colors.map { entry in
                    UIAction(title: entry.name, image: PenToolbox.swatch(entry.argb),
                             state: entry.argb == color ? .on : .off) { _ in LaserSettings.setColor(entry.argb) }
                }
                let widths = LaserSettings.widths.map { entry in
                    UIAction(title: entry.name, state: abs(entry.scale - scale) < 0.01 ? .on : .off) { _ in
                        LaserSettings.setWidthScale(entry.scale)
                    }
                }
                completion([
                    UIMenu(title: "色", options: .displayInline, children: colors),
                    UIMenu(title: "太さ", options: .displayInline, children: widths),
                ])
            }])
        } else if tool == .select {
            item.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { return completion([]) }
                completion([self.lassoSettingsMenu()])
            }])
        }
        item.accessibilityIdentifier = "tool.\(tool.rawValue)"
        item.accessibilityLabel = tool.title
        item.isSelected = overlayTool == tool
        overlayBarItems[tool] = item
        return item
    }

    private func toolAction(_ tool: OverlayTool, subtitle: String?) -> UIAction {
        UIAction(title: tool.title, subtitle: subtitle, image: UIImage(systemName: tool.symbolName),
                 state: overlayTool == tool ? .on : .off) { [weak self] _ in
            self?.select(tool, toggle: true)
        }
    }

    private func pasteAction() -> UIAction {
        UIAction(title: "貼り付け", image: UIImage(systemName: "doc.on.clipboard"),
                 attributes: canPaste ? [] : .disabled) { [weak self] _ in
            self?.paste()
        }
    }

    /// 「ページ」の長押しの「このページ」に足すもの: ページを回す。
    func pageActionElements() -> [UIMenuElement] {
        [
            UIAction(title: "このページを右に回す", image: UIImage(systemName: "rotate.right")) { [weak self] _ in
                self?.rotateCurrentPage()
            },
        ]
    }

    /// 「ページ」の長押しの「表示」に足すもの: ナイト表示。
    func pageDisplayElements() -> [UIMenuElement] {
        [
            UIAction(title: "ナイト表示", image: UIImage(systemName: "moon"), state: isNight ? .on : .off) { _ in
                NightViewSettings.set(!NightViewSettings.isOn())
            },
        ]
    }

    /// 「⋯」の「指のタップ」（2本指で元に戻す・3本指でやり直す。この端末だけ）。
    func fingerTapMenu() -> UIMenu {
        UIMenu(title: "指のタップ", image: UIImage(systemName: "hand.tap"), children: [
            UIAction(title: "2本指タップで元に戻す", state: FingerTapSettings.undoEnabled() ? .on : .off) { _ in
                FingerTapSettings.setUndo(!FingerTapSettings.undoEnabled())
            },
            UIAction(title: "3本指タップでやり直す", state: FingerTapSettings.redoEnabled() ? .on : .off) { _ in
                FingerTapSettings.setRedo(!FingerTapSettings.redoEnabled())
            },
        ])
    }
}

// MARK: - ジェスチャーの受け方

extension EditorToolsController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 道具の面のなぞりは、指で描く設定のときだけ指も受ける。
        if gestureRecognizer === overlayPan, touch.type == .direct {
            return editor?.fingerDrawingOn ?? false
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === overlayPan { return overlayTool != nil }
        return true
    }

    /// 指のタップと、触れた時刻を見るだけのジェスチャーは、ほかの操作（スクロール・拡大・描く）と同時に動かす。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === twoFingerTap || gestureRecognizer === threeFingerTap
    }
}

// MARK: - 選んだものの上のメニュー

extension EditorToolsController: @preconcurrency UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        selection == nil ? nil : selectionMenu()
    }
}

// MARK: - 編集画面のキーボード（keyCommands の行き先）

extension NoteEditorViewController {
    @objc func editorShortcutKeyPressed(_ command: UIKeyCommand) {
        guard let raw = command.propertyList as? String, let shortcut = EditorShortcut(rawValue: raw) else { return }
        editorTools.perform(shortcut)
    }
}
