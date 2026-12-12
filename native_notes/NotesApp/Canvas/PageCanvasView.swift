import PencilKit
import UIKit

/// ペン1・ペン2それぞれの色と太さ。
struct PenSettings: Codable, Equatable, Sendable {
    var color: Int
    var width: Double
}

/// いまの道具。
enum InkTool: Equatable, Sendable {
    case pen(PenSettings)
    case eraser
    /// 投げ縄（囲んだ線を選んで、動かす・コピー・削除。PencilKit の標準の操作）。
    case lasso
}

@MainActor
protocol PageCanvasDelegate: AnyObject {
    /// 線が変わった時（書き終わった時、消しゴムの操作が終わった時、元に戻す・やり直した時）に呼ぶ。
    func pageCanvas(_ page: PageCanvasView, didChangeStrokes strokes: [Stroke])
    /// 画像が変わった時（動かした・大きさを変えた・消した・前後を変えた・貼った）に呼ぶ。
    /// before は変わる前。変わった後の値は page.imageNotes。
    func pageCanvas(_ page: PageCanvasView, didChangeImagesFrom before: [ImageNote])
    /// 画像を選んだ時（ほかのページの選択は外してほしい）。
    func pageCanvasDidSelectImage(_ page: PageCanvasView)
}

/// PencilKit の描く面。元に戻す履歴は、ノート全体で1つの UndoManager を共有する
/// （ページをまたいで、描いた順に戻れるように）。
final class InkCanvasView: PKCanvasView {
    var sharedUndoManager: UndoManager?

    override var undoManager: UndoManager? {
        sharedUndoManager ?? super.undoManager
    }
}

/// 指のドラッグ。どこから始まったか（始めの点）を覚えておき、画像をつかんだかを判断する。
final class ImagePanGestureRecognizer: UIPanGestureRecognizer {
    private(set) var startLocation: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if let touch = touches.first, let view {
            startLocation = touch.location(in: view)
        }
    }
}

/// 画像の読み込みで、CGImage / UIImage を裏から表に運ぶための箱。
private struct LoadedImage: @unchecked Sendable {
    let image: UIImage
}

/// 1ページ分の枠。線は PencilKit のキャンバス（InkCanvasView）に描かせる。
///
/// - キャンバスは、そのページが画面に見えている間だけ載せる（見えないページは作らない）。
/// - 元に戻す／やり直しの対象になったページは、キャンバスを外さない（PencilKit の履歴の指す先を消さないため）。
/// - 線の正は、キャンバスの線（PKDrawing）を Stroke に直したもの。変わったら delegate に知らせる。
/// - 画像は線の下に置く（線は画像の上に描ける）。画像の操作（選ぶ・動かす・大きさ・長押しメニュー）は指だけ。
///   画像を選んだ時だけ、角とドラッグで動かせる。ペンシルで描く線は、いつも通りキャンバスへ行く。
@MainActor
final class PageCanvasView: UIView, PKCanvasViewDelegate {
    /// 画像の角をつかめる半径（画面の pt）。
    static let cornerGrabRadius: CGFloat = 28
    /// 画像の大きさの最小（画像座標）。
    static let minImageWidth: CGFloat = 24

    let pageID: String
    let imageSize: CGSize
    private(set) var strokes: [Stroke]
    var tool: InkTool {
        didSet { canvas?.tool = makePKTool() }
    }
    /// 定規（PencilKit の isRulerActive）。載せるキャンバスにも、載せた後の切り替えにも効く。
    var isRulerOn = false {
        didSet { canvas?.isRulerActive = isRulerOn }
    }
    /// テスト用。指の動きも描く（DEBUG ビルドで起動引数 -UITestFingerInk のときだけ true にする）。
    var acceptsFingerInk = false
    /// 画像のファイルを置いてある場所（読み込みに使う）。
    var imageStore: ImageStore?
    weak var delegate: PageCanvasDelegate?

    /// 元に戻す／やり直しの対象になったページ（キャンバスを外さない）。
    private(set) var isPinned = false
    private(set) var canvas: InkCanvasView?
    var isAttached: Bool { canvas != nil }

    private(set) var imageNotes: [ImageNote]
    private(set) var selectedImageID: String?
    /// 画像の移動・大きさ変えの途中（終わったら1回の変更として知らせる）。
    private var imageDrag: ImageDrag?

    /// 画像を載せる層（線の下）。
    private let imageLayer = UIView()
    /// ページとして見せる（支援技術・UI テスト用）。枠の中の一番下に置く。
    /// 枠そのものを accessibility の要素にすると、中の画像が見えなくなるので、ここに分けて持つ。
    private let pageAccessibility = UIView()
    private var imageViews: [String: UIImageView] = [:]
    /// 選んだ画像の枠と角（線の上。触れない）。
    private let selectionFrame = UIView()

    /// 指で画像を動かす（ページの外側のスクロールより先に扱う。editor 側で require(toFail:) を張る）。
    private(set) var moveGesture: ImagePanGestureRecognizer!
    private var editMenu: UIEditMenuInteraction?

    private var isUsingTool = false
    private let bridge = InkBridge()

    private struct ImageDrag {
        enum Mode {
            case move
            case resize(ImageGeometry.Corner)
        }
        let noteID: String
        let mode: Mode
        let before: [ImageNote]
        let startRect: CGRect
    }

    init(pageID: String, imageSize: CGSize, strokes: [Stroke], tool: InkTool, imageNotes: [ImageNote] = []) {
        self.pageID = pageID
        self.imageSize = imageSize
        self.strokes = strokes
        self.tool = tool
        self.imageNotes = imageNotes
        super.init(frame: .zero)

        backgroundColor = .white
        layer.borderColor = UIColor.systemGray4.cgColor
        layer.borderWidth = 0.5
        pageAccessibility.isAccessibilityElement = true
        pageAccessibility.accessibilityLabel = "ページ"
        pageAccessibility.accessibilityIdentifier = "page"
        pageAccessibility.accessibilityValue = "\(strokes.count)"
        pageAccessibility.isUserInteractionEnabled = false
        addSubview(pageAccessibility)

        imageLayer.isUserInteractionEnabled = false
        addSubview(imageLayer)
        selectionFrame.isUserInteractionEnabled = false
        selectionFrame.layer.borderColor = UIColor.systemBlue.cgColor
        selectionFrame.layer.borderWidth = 1.5
        selectionFrame.isHidden = true
        addSubview(selectionFrame)
        syncImageViews()

        addGestureRecognizer(makeGesture(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))))
        let pan = ImagePanGestureRecognizer(target: self, action: #selector(handleImagePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        moveGesture = pan
        addGestureRecognizer(makeGesture(pan))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        press.minimumPressDuration = 0.5
        press.allowableMovement = 12
        addGestureRecognizer(makeGesture(press))
        let menu = UIEditMenuInteraction(delegate: self)
        addInteraction(menu)
        editMenu = menu
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 指だけを受ける（Apple Pencil は PencilKit に渡す）。
    private func makeGesture<G: UIGestureRecognizer>(_ gesture: G) -> G {
        gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        return gesture
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pageAccessibility.frame = bounds
        imageLayer.frame = bounds
        selectionFrame.frame = bounds
        layoutCanvas()
        layoutImages()
    }

    // MARK: キャンバスの出し入れ

    /// キャンバスを載せ、保存されている線を読み込む。読み込みは元に戻す履歴に入れない。
    func attachCanvas(undoManager: UndoManager) {
        guard canvas == nil else { return }

        let canvas = InkCanvasView(frame: .zero)
        canvas.sharedUndoManager = undoManager
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // キャンバス自身のスクロールは止める（ノートの外側のスクロールビューが受け持つ）。
        // 拡大は外側で行い、ここでは拡大率を1つに固定して、PencilKit に今の拡大率でくっきり描かせる（layoutCanvas）。
        canvas.isScrollEnabled = false
        canvas.bouncesZoom = false
        // 指はスクロールと拡大だけに使う。Apple Pencil だけで描く。
        canvas.drawingPolicy = acceptsFingerInk ? .anyInput : .pencilOnly
        canvas.overrideUserInterfaceStyle = .light
        canvas.isAccessibilityElement = false

        undoManager.disableUndoRegistration()
        canvas.drawing = PKDrawing(strokes: bridge.makePKStrokes(strokes))
        undoManager.enableUndoRegistration()

        canvas.tool = makePKTool()
        canvas.isRulerActive = isRulerOn
        canvas.delegate = self
        insertSubview(canvas, aboveSubview: imageLayer)
        self.canvas = canvas
        bringSubviewToFront(selectionFrame)
        layoutCanvas()
    }

    /// キャンバスを外す。元に戻す対象のページ、描いている最中のページは外さない。
    func detachCanvas() {
        guard !isPinned, !isUsingTool, let canvas else { return }
        canvas.delegate = nil
        canvas.removeFromSuperview()
        self.canvas = nil
    }

    /// キャンバスの今の線を読み、変わっていれば知らせる（描き終わり・元に戻す・やり直しの後に呼ぶ）。
    func syncStrokesFromCanvas() {
        guard let canvas else { return }
        let exported = bridge.strokes(from: canvas.drawing, previous: strokes)
        guard exported != strokes else { return }
        isPinned = true
        strokes = exported
        pageAccessibility.accessibilityValue = "\(strokes.count)"
        delegate?.pageCanvas(self, didChangeStrokes: strokes)
    }

    // MARK: 配置

    /// キャンバスを、ページの枠と同じ大きさに置く。
    ///
    /// キャンバスの座標はページの画像の座標（imageSize）のまま。拡大は transform で掛けず、
    /// キャンバス自身の zoomScale（＝画面の大きさ ÷ 画像の大きさ）で掛ける。
    /// こうすると PencilKit が今の拡大率で線を描き直すので、拡大しても線の縁がぼやけない。
    private func layoutCanvas() {
        guard let canvas, bounds.width > 0 else { return }
        let k = bounds.width / imageSize.width
        canvas.transform = .identity
        canvas.frame = CGRect(origin: .zero, size: bounds.size)
        canvas.contentSize = imageSize
        // 拡大率は固定する（キャンバス自身のピンチ拡大は使わない）。
        canvas.minimumZoomScale = min(k, canvas.minimumZoomScale)
        canvas.maximumZoomScale = max(k, canvas.maximumZoomScale)
        canvas.setZoomScale(k, animated: false)
        canvas.minimumZoomScale = k
        canvas.maximumZoomScale = k
        canvas.pinchGestureRecognizer?.isEnabled = false
    }

    private func makePKTool() -> PKTool {
        switch tool {
        case .pen(let pen):
            return PKInkingTool(.pen, color: InkBridge.uiColor(pen.color), width: CGFloat(pen.width))
        case .eraser:
            // 線ごと消す（今と同じ）。
            return PKEraserTool(.vector)
        case .lasso:
            return PKLassoTool()
        }
    }

    // MARK: 画像

    /// 画像座標の大きさを、いまの画面の大きさ（この枠の幅）に合わせた大きさへ。
    private var pointsPerImageUnit: CGFloat {
        bounds.width > 0 ? bounds.width / imageSize.width : 0
    }

    /// 画像座標の枠を、この枠の上の位置（pt）へ。
    func viewRect(for rect: CGRect) -> CGRect {
        let k = pointsPerImageUnit
        return CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
    }

    /// 画像を全部差し替える（読み込み・元に戻す・やり直しで使う。知らせない）。
    func setImageNotes(_ notes: [ImageNote]) {
        imageNotes = notes
        if let id = selectedImageID, !notes.contains(where: { $0.id == id }) {
            selectedImageID = nil
        }
        syncImageViews()
        layoutImages()
    }

    /// 画像を1枚貼る（貼った後の状態を、変更として知らせる）。貼った画像を選ぶ。
    func addImage(_ note: ImageNote) {
        let before = imageNotes
        imageNotes.append(note)
        selectedImageID = note.id
        syncImageViews()
        layoutImages()
        delegate?.pageCanvasDidSelectImage(self)
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    /// 画像を選ぶ（nil で選びを外す）。ほかのページの選びは、呼ばれた側で外す。
    func selectImage(_ id: String?) {
        guard selectedImageID != id else { return }
        selectedImageID = id
        layoutImages()
        if id != nil {
            delegate?.pageCanvasDidSelectImage(self)
        }
    }

    /// 画像の見えている枠（この枠の pt）。確かめ用。
    func displayedImageRect(id: String) -> CGRect? {
        imageViews[id]?.frame
    }

    /// 点（この枠の pt）にある一番手前の画像の id。
    func imageID(at point: CGPoint) -> String? {
        imageNotes.last(where: { viewRect(for: $0.rect).contains(point) })?.id
    }

    /// 選んだ画像を前面へ・背面へ（配列の順が前後）。
    func bringSelectedImageToFront() { reorderSelectedImage(toFront: true) }
    func sendSelectedImageToBack() { reorderSelectedImage(toFront: false) }

    func deleteSelectedImage() {
        guard let id = selectedImageID else { return }
        let before = imageNotes
        imageNotes.removeAll { $0.id == id }
        selectedImageID = nil
        syncImageViews()
        layoutImages()
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    private func reorderSelectedImage(toFront: Bool) {
        guard let id = selectedImageID, let index = imageNotes.firstIndex(where: { $0.id == id }) else { return }
        let before = imageNotes
        let note = imageNotes.remove(at: index)
        if toFront {
            imageNotes.append(note)
        } else {
            imageNotes.insert(note, at: 0)
        }
        syncImageViews()
        layoutImages()
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    /// 画像の見える部分（UIImageView）を、画像の一覧と合わせる。無いものを作り、消えたものを外す。
    private func syncImageViews() {
        let ids = Set(imageNotes.map(\.id))
        for (id, view) in imageViews where !ids.contains(id) {
            view.removeFromSuperview()
            imageViews[id] = nil
        }
        for note in imageNotes where imageViews[note.id] == nil {
            let view = UIImageView()
            view.backgroundColor = .systemGray6
            view.contentMode = .scaleToFill
            view.isAccessibilityElement = true
            view.accessibilityIdentifier = "pageImage"
            imageViews[note.id] = view
            loadImage(key: note.imageKey, into: note.id)
        }
    }

    /// 画像は裏で読む（ページの描画を止めない）。読み終わったら、まだ同じ画像なら入れる。
    private func loadImage(key: String, into id: String) {
        guard let url = imageStore?.url(for: key) else { return }
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                ImageStore.loadThumbnail(at: url).map { LoadedImage(image: UIImage(cgImage: $0)) }
            }.value
            guard let self, let loaded, let view = self.imageViews[id] else { return }
            view.image = loaded.image
            view.backgroundColor = .clear
        }
    }

    /// 画像の枠を、いまの大きさで並べ直す。選んだ画像には枠と角を出す。
    private func layoutImages() {
        guard bounds.width > 0 else { return }
        for note in imageNotes {
            guard let view = imageViews[note.id] else { continue }
            let r = viewRect(for: note.rect)
            view.bounds = CGRect(origin: .zero, size: r.size)
            view.center = CGPoint(x: r.midX, y: r.midY)
            view.transform = note.rotation == 0
                ? .identity
                : CGAffineTransform(rotationAngle: CGFloat(note.rotation * .pi / 180))
            view.accessibilityValue = note.id == selectedImageID ? "選択中" : nil
        }
        // 前後の順に、画像を層へ入れ直す（配列の後ろが前面）。
        for note in imageNotes {
            if let view = imageViews[note.id] {
                imageLayer.addSubview(view)
            }
        }
        layoutSelectionFrame()
    }

    private func layoutSelectionFrame() {
        selectionFrame.subviews.forEach { $0.removeFromSuperview() }
        guard let id = selectedImageID, let note = imageNotes.first(where: { $0.id == id }) else {
            selectionFrame.isHidden = true
            return
        }
        let r = viewRect(for: note.rect)
        selectionFrame.isHidden = false
        selectionFrame.frame = bounds
        let outline = UIView(frame: r)
        outline.isUserInteractionEnabled = false
        outline.layer.borderColor = UIColor.systemBlue.cgColor
        outline.layer.borderWidth = 1.5
        selectionFrame.addSubview(outline)
        for corner in ImageGeometry.Corner.allCases {
            let c = corner.point(in: r)
            let handle = UIView(frame: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
            handle.isUserInteractionEnabled = false
            handle.backgroundColor = .white
            handle.layer.cornerRadius = 7
            handle.layer.borderColor = UIColor.systemBlue.cgColor
            handle.layer.borderWidth = 2
            handle.accessibilityIdentifier = "imageHandle"
            selectionFrame.addSubview(handle)
        }
    }

    /// 指の点から、動かせる操作を決める（選んだ画像の角なら大きさ、中なら移動）。
    private func dragMode(at point: CGPoint) -> ImageDrag.Mode? {
        guard let id = selectedImageID, let note = imageNotes.first(where: { $0.id == id }) else { return nil }
        let r = viewRect(for: note.rect)
        if let corner = ImageGeometry.corner(of: r, near: point, radius: Self.cornerGrabRadius) {
            return .resize(corner)
        }
        return r.contains(point) ? .move : nil
    }

    private func notifyImagesChanged(from before: [ImageNote]) {
        delegate?.pageCanvas(self, didChangeImagesFrom: before)
    }

    // MARK: ジェスチャー

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        selectImage(imageID(at: gesture.location(in: self)))
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: self)
        guard let id = imageID(at: point) else { return }
        selectImage(id)
        editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    @objc private func handleImagePan(_ gesture: ImagePanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let mode = dragMode(at: gesture.startLocation),
                  let id = selectedImageID,
                  let note = imageNotes.first(where: { $0.id == id }) else { return }
            imageDrag = ImageDrag(noteID: id, mode: mode, before: imageNotes, startRect: note.rect)
        case .changed:
            guard let drag = imageDrag, let index = imageNotes.firstIndex(where: { $0.id == drag.noteID }) else { return }
            let t = gesture.translation(in: self)
            let k = pointsPerImageUnit
            guard k > 0 else { return }
            let dx = t.x / k
            let dy = t.y / k
            switch drag.mode {
            case .move:
                imageNotes[index].rect = drag.startRect.offsetBy(dx: dx, dy: dy)
            case .resize(let corner):
                let p = corner.point(in: drag.startRect)
                imageNotes[index].rect = ImageGeometry.resized(
                    drag.startRect, dragging: corner,
                    to: CGPoint(x: p.x + dx, y: p.y + dy),
                    minWidth: Self.minImageWidth
                )
            }
            layoutImages()
        case .ended:
            guard let drag = imageDrag else { return }
            imageDrag = nil
            if imageNotes != drag.before {
                notifyImagesChanged(from: drag.before)
            }
        case .cancelled, .failed:
            guard let drag = imageDrag else { return }
            imageDrag = nil
            imageNotes = drag.before
            syncImageViews()
            layoutImages()
        default:
            break
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === moveGesture else { return true }
        return dragMode(at: moveGesture.startLocation) != nil
    }

    // MARK: 長押しのメニュー（削除・前面・背面）

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: [
            UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.deleteSelectedImage()
            },
            UIAction(title: "前面へ", image: UIImage(systemName: "square.3.layers.3d.top.filled")) { [weak self] _ in
                self?.bringSelectedImageToFront()
            },
            UIAction(title: "背面へ", image: UIImage(systemName: "square.3.layers.3d.bottom.filled")) { [weak self] _ in
                self?.sendSelectedImageToBack()
            },
        ])
    }

    // MARK: PKCanvasViewDelegate

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        syncStrokesFromCanvas()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        isUsingTool = true
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        isUsingTool = false
    }
}

extension PageCanvasView: @preconcurrency UIEditMenuInteractionDelegate {}

extension PageCanvasView: @preconcurrency UIGestureRecognizerDelegate {}
