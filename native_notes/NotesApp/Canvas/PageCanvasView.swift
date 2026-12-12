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
}

/// PencilKit の描く面。元に戻す履歴は、ノート全体で1つの UndoManager を共有する
/// （ページをまたいで、描いた順に戻れるように）。
final class InkCanvasView: PKCanvasView {
    var sharedUndoManager: UndoManager?

    override var undoManager: UndoManager? {
        sharedUndoManager ?? super.undoManager
    }
}

/// 1ページ分の枠。線は PencilKit のキャンバス（InkCanvasView）に描かせる。
///
/// - キャンバスは、そのページが画面に見えている間だけ載せる（見えないページは作らない）。
/// - 元に戻す／やり直しの対象になったページは、キャンバスを外さない（PencilKit の履歴の指す先を消さないため）。
/// - 線の正は、キャンバスの線（PKDrawing）を Stroke に直したもの。変わったら delegate に知らせる。
@MainActor
final class PageCanvasView: UIView, PKCanvasViewDelegate {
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
    weak var delegate: PageCanvasDelegate?

    /// 元に戻す／やり直しの対象になったページ（キャンバスを外さない）。
    private(set) var isPinned = false
    private(set) var canvas: InkCanvasView?
    var isAttached: Bool { canvas != nil }

    private var isUsingTool = false
    private let bridge = InkBridge()

    init(pageID: String, imageSize: CGSize, strokes: [Stroke], tool: InkTool) {
        self.pageID = pageID
        self.imageSize = imageSize
        self.strokes = strokes
        self.tool = tool
        super.init(frame: .zero)

        backgroundColor = .white
        layer.borderColor = UIColor.systemGray4.cgColor
        layer.borderWidth = 0.5
        isAccessibilityElement = true
        accessibilityLabel = "ページ"
        accessibilityIdentifier = "page"
        accessibilityValue = "\(strokes.count)"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCanvas()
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
        addSubview(canvas)
        self.canvas = canvas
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
        accessibilityValue = "\(strokes.count)"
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

