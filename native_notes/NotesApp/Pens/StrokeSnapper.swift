import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// ペンシルの動きを見るだけのジェスチャー（何も認識しない。PencilKit の描き方の邪魔をしない）。
/// 線の終わりでペン先を止めたまま 0.35 秒たつと onHold を呼ぶ（今のアプリの _armHold と同じ間）。
@MainActor
final class StrokeHoldGestureRecognizer: UIGestureRecognizer {
    /// 止めたとみなすまでの時間。
    static let holdDelay: Duration = .milliseconds(350)
    /// これより動かなければ止めているとみなす（画面の pt）。
    var stillTolerance: CGFloat = 4

    /// 止めた時。描いてきた点（このジェスチャーの載っている view の座標）。
    var onHold: (([CGPoint]) -> Void)?
    /// 止めて図形を出したあと、また動かした時。
    var onMoveAfterHold: (() -> Void)?
    /// ペン先を離した時（cancelled は線が取り消された時）。
    var onEnd: ((_ cancelled: Bool) -> Void)?

    private weak var tracked: UITouch?
    private var points: [CGPoint] = []
    private var stillAnchor: CGPoint = .zero
    private var generation = 0
    private var held = false

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard tracked == nil, let touch = touches.first, let view else { return }
        tracked = touch
        let location = touch.location(in: view)
        points = [location]
        stillAnchor = location
        held = false
        scheduleHold()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = tracked, touches.contains(touch), let view else { return }
        let samples = event.coalescedTouches(for: touch) ?? [touch]
        for sample in samples {
            points.append(sample.location(in: view))
        }
        let location = touch.location(in: view)
        if hypot(location.x - stillAnchor.x, location.y - stillAnchor.y) > stillTolerance {
            stillAnchor = location
            if held {
                held = false
                onMoveAfterHold?()
            }
            scheduleHold()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = tracked, touches.contains(touch) else { return }
        onEnd?(false)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        guard let touch = tracked, touches.contains(touch) else { return }
        onEnd?(true)
        state = .failed
    }

    override func reset() {
        super.reset()
        tracked = nil
        points = []
        held = false
        generation += 1
    }

    private func scheduleHold() {
        generation += 1
        let current = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.holdDelay)
            guard let self, self.generation == current, self.tracked != nil, !self.held else { return }
            self.held = true
            self.onHold?(self.points)
        }
    }
}

/// 「描いて少し止める」で、描いたばかりの線を図形に直す（今のアプリの editor_canvas の onNativeHold と同じ流れ）。
///
/// - ペン先を止めると、図形を判定して、ページの上に図形の輪郭を薄く出す（手ごたえも返す）。
/// - そのまま離すと、PencilKit が書いた線を図形の線（輪郭の点の並び。普通の Stroke として保存される）に置き換える。
///   置き換えは元に戻すの1回の操作（戻すと手描きの線に戻り、もう一度戻すと線が消える）。
/// - 止めたあとに動かすと、図形はやめる（もう一度止めれば判定し直す）。
/// - 蛍光ペンの「直線で引く」がオンなら、止めなくても、描き終えた線を始点と終点を結ぶ直線にする。
@MainActor
final class StrokeSnapper {
    let holdGesture = StrokeHoldGestureRecognizer()
    private weak var page: PageCanvasView?
    private let recognizer = StrokeShapeRecognizer()
    private let previewLayer = CAShapeLayer()
    private let feedback = UISelectionFeedbackGenerator()
    /// 描き終えた線のあとの処理（線の種類・こすって消す・丸で囲んで選ぶ。EditorTools/InkGestures.swift）。
    weak var effects: (any InkStrokeEffectsHandling)?

    /// いま描いている線の、描き始めのキャンバスの線の数。
    private var strokeCountAtBegin: Int?
    /// 止めて判定した図形（今のアプリの形の Stroke。画像座標）。
    private var pendingShape: Stroke?
    /// ペン先を離したか。
    private var strokeEnded = false

    init(page: PageCanvasView) {
        self.page = page
        previewLayer.fillColor = nil
        previewLayer.lineCap = .round
        previewLayer.lineJoin = .round
        previewLayer.zPosition = 50
        previewLayer.isHidden = true
        page.layer.addSublayer(previewLayer)
        holdGesture.onHold = { [weak self] points in self?.held(viewPoints: points) }
        holdGesture.onMoveAfterHold = { [weak self] in self?.cancelShape() }
        holdGesture.onEnd = { [weak self] cancelled in self?.ended(cancelled: cancelled) }
    }

    /// 指でも描くテスト（-UITestFingerInk）のときは、指の動きも見る。
    func setAcceptsFinger(_ accepts: Bool) {
        let types: [UITouch.TouchType] = accepts ? [.pencil, .direct] : [.pencil]
        holdGesture.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
    }

    /// いまのペン（ペンの道具でなければ nil）。
    private var pen: PenSettings? {
        guard let page, case .pen(let pen) = page.tool else { return nil }
        return pen
    }

    // MARK: PencilKit から

    func strokeBegan() {
        strokeCountAtBegin = page?.canvas?.drawing.strokes.count
        pendingShape = nil
        strokeEnded = false
        hidePreview()
        if pen?.snapsToShape == true { feedback.prepare() }
    }

    /// キャンバスの線が変わった時（PencilKit が線を書き終えた時もここ）。
    /// 図形に置き換えるなら true（置き換えは少し後。いまの線はふだんどおり読んでよい）。
    @discardableResult
    func drawingDidChange() -> Bool {
        applyIfReady()
    }

    // MARK: ペンシルの動きから

    private func held(viewPoints: [CGPoint]) {
        guard let page, let pen, pen.snapsToShape, viewPoints.count >= 3, page.bounds.width > 0 else { return }
        let k = page.bounds.width / page.imageSize.width
        let probe = Stroke(
            id: "",
            color: pen.inkColor,
            width: pen.width(onPageWidth: page.imageSize.width),
            isMarker: pen.type.isMarker,
            points: viewPoints.map { CGPoint(x: $0.x / k, y: $0.y / k) }
        )
        guard let shape = recognizer.correct(probe, minimumLength: page.imageSize.width * 0.045) else { return }
        pendingShape = shape
        feedback.selectionChanged()
        showPreview(shape, scale: k, pen: pen)
    }

    private func cancelShape() {
        pendingShape = nil
        hidePreview()
    }

    private func ended(cancelled: Bool) {
        if cancelled {
            reset()
            return
        }
        strokeEnded = true
        applyIfReady()
    }

    // MARK: 置き換え

    /// 離した後で、PencilKit が線を1本足していれば置き換える（置き換えるなら true）。
    /// 置き換えそのものは、PencilKit の知らせが終わってから（次の回り）行う。
    @discardableResult
    private func applyIfReady() -> Bool {
        guard strokeEnded, let begin = strokeCountAtBegin, let page, let canvas = page.canvas else { return false }
        let drawing = canvas.drawing
        guard drawing.strokes.count == begin + 1, let last = drawing.strokes.last else {
            // まだ書き終わっていない（PencilKit が後で知らせる）。線が増えずに減ったなら、やめる。
            if drawing.strokes.count != begin { reset() }
            return false
        }
        let shape = pendingShape
        let pen = self.pen
        reset()

        let replacement: Stroke?
        if let shape {
            replacement = shape
        } else if let pen, pen.type == .highlighter, pen.straightLine {
            replacement = StrokeShapeRecognizer.straightLine(InkBridge.stroke(from: page.imageStroke(last), id: ""))
        } else {
            replacement = nil
        }
        guard let replacement else {
            // 図形にしない線は、線の種類・こすって消す・丸で囲んで選ぶに回す（ペンの時だけ）。
            guard let pen, let effects else { return false }
            return effects.strokeFinished(last, at: begin, pen: pen, on: page)
        }
        // 図形は画像の座標で作るので、キャンバスの座標（PageCanvasView.inkScale）に直して置く。
        let points = StrokeShapeGeometry.densePolyline(replacement, imageWidth: page.imageSize.width).map { page.canvasPoint($0) }
        guard points.count >= 2 else { return false }
        let shaped = Self.pkStroke(points: points, like: last)
        // 破線・点線のペンなら、図形の線も分ける。
        let snapped = PKStrokesBox(strokes: effects?.patterned(shaped, pen: pen) ?? [shaped])
        let created = last.path.creationDate
        let actionName = shape == nil ? "直線" : "図形"
        Task { @MainActor [weak self, weak page] in
            // その間に線が変わっていたら（元に戻した・次の線を描いた）置き換えない。
            guard let page, let canvas = page.canvas else { return }
            var updated = canvas.drawing
            guard updated.strokes.count == begin + 1,
                  let current = updated.strokes.last, current.path.creationDate == created else { return }
            updated.strokes.replaceSubrange((updated.strokes.count - 1)..., with: snapped.strokes)
            page.replaceDrawing(updated, actionName: actionName)
            // 1本の線のままの図形なら、つまみで動かせるようにする（EditorTools/SnappedShapeEditing.swift）。
            if snapped.strokes.count == 1 {
                self?.effects?.shapeSnapped(replacement, at: begin, created: created, on: page)
            }
        }
        return true
    }

    private func reset() {
        strokeCountAtBegin = nil
        pendingShape = nil
        strokeEnded = false
        hidePreview()
    }

    /// 描いた線と同じインク・太さ・書き味で、点の並びだけを変えた線。
    static func pkStroke(points: [CGPoint], like original: PKStroke) -> PKStroke {
        let samples = Array(original.path)
        let middle = samples.isEmpty ? nil : samples[samples.count / 2]
        let widths = samples.map(\.size.width).sorted()
        let width = widths.isEmpty ? 2 : widths[widths.count / 2]
        let size = CGSize(width: width, height: width)
        let controlPoints = points.enumerated().map { index, point in
            PKStrokePoint(
                location: point,
                timeOffset: TimeInterval(index) * 0.005,
                size: size,
                opacity: middle?.opacity ?? 1,
                force: middle?.force ?? 0.5,
                azimuth: middle?.azimuth ?? 0,
                altitude: middle?.altitude ?? .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: original.path.creationDate)
        return PKStroke(ink: original.ink, path: path, transform: .identity, mask: nil)
    }

    // MARK: 見本

    private func showPreview(_ shape: Stroke, scale k: CGFloat, pen: PenSettings) {
        guard let page else { return }
        let (outline, closed) = StrokeShapeGeometry.polyline(shape, imageWidth: page.imageSize.width)
        guard let first = outline.first else { return }
        let path = UIBezierPath()
        path.move(to: CGPoint(x: first.x * k, y: first.y * k))
        for point in outline.dropFirst() {
            path.addLine(to: CGPoint(x: point.x * k, y: point.y * k))
        }
        if closed { path.close() }
        previewLayer.frame = page.bounds
        previewLayer.path = path.cgPath
        previewLayer.lineWidth = max(1.5, CGFloat(shape.width) * k)
        previewLayer.strokeColor = InkBridge.uiColor(pen.color).withAlphaComponent(0.55).cgColor
        page.layer.addSublayer(previewLayer)
        previewLayer.isHidden = false
    }

    private func hidePreview() {
        previewLayer.isHidden = true
        previewLayer.path = nil
    }
}
