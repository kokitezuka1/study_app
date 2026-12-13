import PencilKit
import UIKit

// ページの上に置く定規（定規・三角定規・分度器）。決まり（形・目盛り・沿わせ方）は RulerTools.swift。
// - 定規は編集画面の view の上（スクロールの外）に置く。指1本で動かし、2本指で回す（15°ごとに吸い付く）。ダブルタップで水平に戻す。
//   長押しで種類・単位・しまう。
// - 定規の上に触れた指だけを受ける。定規の外の指（スクロール・拡大）とペンシル（描く）は、そのまま下へ通す。
// - ペンで辺に沿って描き終えると、線を辺にぴったり沿わせる（InkGestures.swift の strokeFinished から呼ぶ）。沿わせた長さを少し出す。
// - 目盛りの長さは、いちばん見えているページの大きさから決める（拡大すると目盛りも広がる。紙の上の定規と同じ）。

/// 定規を載せる透明な板。定規の上でなければ、触れたものを下へ通す。
@MainActor
final class RulerOverlayView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// 定規の本体（中の座標は外接矩形の真ん中が原点。回すのは transform）。目盛りと角度を描く。
@MainActor
final class RulerBodyView: UIView {
    var placement: RulerPlacement? {
        didSet {
            guard let placement else { return }
            let bounds = placement.localBounds
            if self.bounds != bounds { self.bounds = bounds }
            if placement.kind != oldValue?.kind || placement.size != oldValue?.size
                || AngleSnap.degrees(placement.angle) != oldValue.map({ AngleSnap.degrees($0.angle) }) {
                setNeedsDisplay()
            }
        }
    }
    /// 画面の 1mm の長さ（pt）。
    var pointsPerMillimeter: CGFloat = 0 {
        didSet { if oldValue != pointsPerMillimeter { setNeedsDisplay() } }
    }
    var unit: RulerUnit = .cm {
        didSet { if oldValue != unit { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityIdentifier = "rulerBody"
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 定規の形の中だけ触れられる（三角定規・分度器の外側は下へ通す）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let placement else { return false }
        return RulerPlacement.polygon(placement.localOutline, contains: point)
    }

    private static let fill = UIColor(white: 0.94, alpha: 0.82)
    private static let border = UIColor(white: 0.45, alpha: 0.7)
    private static let ink = UIColor(white: 0.18, alpha: 0.9)

    override func draw(_ rect: CGRect) {
        guard let placement, let context = UIGraphicsGetCurrentContext() else { return }
        let outline = placement.localOutline
        guard let first = outline.first else { return }
        let shape = UIBezierPath()
        shape.move(to: first)
        for p in outline.dropFirst() { shape.addLine(to: p) }
        shape.close()
        Self.fill.setFill()
        shape.fill()
        Self.border.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        context.saveGState()
        shape.addClip()
        Self.ink.setStroke()
        let ticks = UIBezierPath()
        ticks.lineWidth = 1
        switch placement.kind {
        case .straight, .apple:
            drawStraight(placement, ticks: ticks)
        case .setSquare45, .setSquare60:
            drawSetSquare(placement, ticks: ticks)
        case .protractor:
            drawProtractor(placement, ticks: ticks)
        }
        ticks.stroke()
        context.restoreGState()
    }

    private func tickLength(_ level: Int) -> CGFloat {
        switch level {
        case 2: 18
        case 1: 12
        default: 7
        }
    }

    private func drawLabel(_ text: String, at center: CGPoint, size: CGFloat = 10, weight: UIFont.Weight = .medium) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: Self.ink,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let s = string.size()
        string.draw(at: CGPoint(x: center.x - s.width / 2, y: center.y - s.height / 2))
    }

    /// 辺 a→b に沿って目盛りを描く。`inward` は辺から定規の内側への向き（長さ1）。
    private func drawTicks(from a: CGPoint, to b: CGPoint, inward: CGPoint, ticks path: UIBezierPath, labels: Bool) {
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length > RulerPlacement.tickMargin * 2 else { return }
        let u = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
        let start = CGPoint(x: a.x + u.x * RulerPlacement.tickMargin, y: a.y + u.y * RulerPlacement.tickMargin)
        for tick in unit.ticks(length: length - RulerPlacement.tickMargin * 2, pointsPerMillimeter: pointsPerMillimeter) {
            let p = CGPoint(x: start.x + u.x * tick.offset, y: start.y + u.y * tick.offset)
            let l = tickLength(tick.level)
            path.move(to: p)
            path.addLine(to: CGPoint(x: p.x + inward.x * l, y: p.y + inward.y * l))
            if labels, let label = tick.label {
                drawLabel(label, at: CGPoint(x: p.x + inward.x * (l + 9), y: p.y + inward.y * (l + 9)))
            }
        }
    }

    private func drawStraight(_ placement: RulerPlacement, ticks: UIBezierPath) {
        let b = placement.localBounds
        // 上の辺に目盛りと数字、下の辺に目盛りだけ（どちらの辺に沿って描いても測れる）。
        drawTicks(from: CGPoint(x: b.minX, y: b.minY), to: CGPoint(x: b.maxX, y: b.minY),
                  inward: CGPoint(x: 0, y: 1), ticks: ticks, labels: true)
        drawTicks(from: CGPoint(x: b.minX, y: b.maxY), to: CGPoint(x: b.maxX, y: b.maxY),
                  inward: CGPoint(x: 0, y: -1), ticks: ticks, labels: false)
        drawLabel("\(AngleSnap.degrees(placement.angle, halfTurn: true))°", at: CGPoint(x: 0, y: b.midY + 6), size: 15, weight: .semibold)
    }

    private func drawSetSquare(_ placement: RulerPlacement, ticks: UIBezierPath) {
        guard let t = placement.triangleCorners else { return }
        // 直角の角から、横の辺と縦の辺に目盛り（0 が直角の角）。
        drawTicks(from: t.right, to: t.horizontal, inward: CGPoint(x: 0, y: -1), ticks: ticks, labels: true)
        drawTicks(from: t.right, to: t.vertical, inward: CGPoint(x: 1, y: 0), ticks: ticks, labels: true)
        let b = placement.localBounds
        let label = CGPoint(x: b.minX + b.width * 0.3, y: b.maxY - b.height * 0.3)
        drawLabel("\(AngleSnap.degrees(placement.angle))°", at: label, size: 15, weight: .semibold)
    }

    private func drawProtractor(_ placement: RulerPlacement, ticks path: UIBezierPath) {
        let c = placement.protractorCenter
        let r = placement.size
        // 角度の目盛り（右の端が 0°、上を回って左の端が 180°）。1°・5°・10° ごと。
        for degree in 0...180 {
            let theta = 2 * CGFloat.pi - CGFloat(degree) * .pi / 180
            let l: CGFloat = degree % 10 == 0 ? 16 : (degree % 5 == 0 ? 11 : 6)
            let outer = CGPoint(x: c.x + r * cos(theta), y: c.y + r * sin(theta))
            let inner = CGPoint(x: c.x + (r - l) * cos(theta), y: c.y + (r - l) * sin(theta))
            path.move(to: outer)
            path.addLine(to: inner)
            if degree % 10 == 0, r >= 120 || degree % 30 == 0 {
                drawLabel("\(degree)", at: CGPoint(x: c.x + (r - 28) * cos(theta), y: c.y + (r - 28) * sin(theta)), size: 9)
            }
        }
        // 直径の上の長さの目盛り（中心が 0、左右へ）。
        for direction in [CGFloat(1), -1] {
            drawTicks(from: c, to: CGPoint(x: c.x + direction * r, y: c.y), inward: CGPoint(x: 0, y: -1), ticks: path, labels: false)
        }
        // 中心の印。
        path.move(to: CGPoint(x: c.x, y: c.y))
        path.addLine(to: CGPoint(x: c.x, y: c.y - 22))
        drawLabel("\(AngleSnap.degrees(placement.angle))°", at: CGPoint(x: c.x, y: c.y - r * 0.45), size: 14, weight: .semibold)
    }
}

/// 定規を出す・動かす・回す・線を沿わせる。EditorToolsController が持つ。
@MainActor
final class RulerController: NSObject, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    /// 辺からこれだけ離れていても沿わせる（pt。線の太さの半分を足す）。
    static let snapTolerance: CGFloat = 14

    private weak var editor: NoteEditorViewController?
    private let overlay = RulerOverlayView()
    private let body = RulerBodyView()
    private let lengthLabel = UILabel()
    private var placement: RulerPlacement?
    private(set) var isShown = false
    private var rotationStart: CGFloat = 0
    private var lastSnappedAngle: CGFloat?
    private let feedback = UISelectionFeedbackGenerator()
    private var labelGeneration = 0

    init(editor: NoteEditorViewController) {
        self.editor = editor
        super.init()
    }

    /// 編集画面に載せる（EditorToolsController.install から1回）。最初は隠しておく。
    func install() {
        guard let editor else { return }
        overlay.frame = editor.view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isHidden = true
        overlay.accessibilityIdentifier = "rulerOverlay"
        editor.view.insertSubview(overlay, aboveSubview: editor.scrollView)
        overlay.addSubview(body)

        lengthLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        lengthLabel.textColor = .label
        lengthLabel.backgroundColor = .secondarySystemBackground.withAlphaComponent(0.92)
        lengthLabel.textAlignment = .center
        lengthLabel.layer.cornerRadius = 12
        lengthLabel.layer.masksToBounds = true
        lengthLabel.alpha = 0
        lengthLabel.isUserInteractionEnabled = false
        overlay.addSubview(lengthLabel)

        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = direct
        pan.delegate = self
        body.addGestureRecognizer(pan)
        let rotation = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
        rotation.allowedTouchTypes = direct
        rotation.delegate = self
        body.addGestureRecognizer(rotation)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.allowedTouchTypes = direct
        body.addGestureRecognizer(doubleTap)
        body.addInteraction(UIContextMenuInteraction(delegate: self))

        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: RulerSettings.didChange, object: nil)
        body.unit = RulerSettings.unit()
    }

    /// 出す・しまう（道具を全ページに伝えた後に呼ぶ）。種類が変わっていれば、真ん中に置き直す。
    func setShown(_ shown: Bool) {
        guard let editor else { return }
        let kind = RulerSettings.kind()
        let show = shown && kind != .apple
        if show {
            if placement?.kind != kind {
                placement = RulerPlacement.initial(kind: kind, in: overlay.bounds.isEmpty ? editor.view.bounds : overlay.bounds)
            }
            if !isShown { editor.view.insertSubview(overlay, aboveSubview: editor.scrollView) }
            overlay.isHidden = false
            apply()
            updateScale()
        } else {
            overlay.isHidden = true
        }
        isShown = show
    }

    /// 目盛りの細かさを、いちばん見えているページの今の大きさに合わせる（スクロール・拡大の後に呼ぶ）。
    func updateScale() {
        guard isShown, let page = editor?.mostVisiblePage(), page.bounds.width > 0 else { return }
        let rect = overlay.convert(page.bounds, from: page)
        let ppm = RulerScale.pointsPerMillimeter(pageSizeOnScreen: rect.size)
        // 拡大の途中は細かく変わるので、少し変わった時だけ描き直す。
        if body.pointsPerMillimeter == 0 || abs(ppm - body.pointsPerMillimeter) / body.pointsPerMillimeter > 0.01 {
            body.pointsPerMillimeter = ppm
        }
    }

    private func apply() {
        guard let placement else { return }
        body.placement = placement
        body.transform = .identity
        body.center = placement.center
        body.transform = CGAffineTransform(rotationAngle: placement.angle)
        body.accessibilityLabel = placement.kind.label
        body.accessibilityValue = "\(AngleSnap.degrees(placement.angle))度"
    }

    @objc private func settingsChanged() {
        body.unit = RulerSettings.unit()
    }

    // MARK: 指の操作

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard var placement, gesture.state == .began || gesture.state == .changed else { return }
        let t = gesture.translation(in: overlay)
        gesture.setTranslation(.zero, in: overlay)
        let b = overlay.bounds
        // 画面の外へ行ききらないよう、真ん中は画面の中に留める。
        placement.center = CGPoint(x: min(max(placement.center.x + t.x, b.minX), b.maxX),
                                   y: min(max(placement.center.y + t.y, b.minY), b.maxY))
        self.placement = placement
        apply()
    }

    @objc private func handleRotation(_ gesture: UIRotationGestureRecognizer) {
        guard var placement else { return }
        switch gesture.state {
        case .began:
            rotationStart = placement.angle
            lastSnappedAngle = nil
            feedback.prepare()
        case .changed:
            let raw = rotationStart + gesture.rotation
            let snapped = AngleSnap.snapped(raw)
            // 刻みに吸い付いた時だけ手ごたえを返す。
            if snapped != raw, snapped != lastSnappedAngle {
                feedback.selectionChanged()
                lastSnappedAngle = snapped
            } else if snapped == raw {
                lastSnappedAngle = nil
            }
            placement.angle = snapped
            self.placement = placement
            apply()
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard var placement else { return }
        placement.angle = 0
        self.placement = placement
        UIView.animate(withDuration: 0.2) { self.apply() }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 2本指で動かしながら回す。
        gestureRecognizer.view === body && otherGestureRecognizer.view === body
    }

    // MARK: 長押しのメニュー

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: self?.menuElements() ?? [])
        }
    }

    /// 定規のボタンの長押し・定規の長押しのメニュー（種類・単位・しまう）。
    func menuElements() -> [UIMenuElement] {
        let current = RulerSettings.kind()
        let on = editor?.systemPickerRulerOn ?? false
        let kinds: [UIMenuElement] = RulerKind.allCases.map { kind in
            UIAction(title: kind.label, image: UIImage(systemName: kind.symbolName),
                     state: on && kind == current ? .on : .off) { [weak self] _ in
                self?.choose(kind)
            }
        }
        let unit = RulerSettings.unit()
        let units: [UIMenuElement] = RulerUnit.allCases.map { item in
            UIAction(title: item.label, state: item == unit ? .on : .off) { _ in
                RulerSettings.setUnit(item)
            }
        }
        var elements: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: kinds),
            UIMenu(title: "定規の単位", image: UIImage(systemName: "ruler"), children: units),
        ]
        if on {
            elements.append(UIAction(title: "定規をしまう", image: UIImage(systemName: "xmark")) { [weak self] _ in
                self?.editor?.systemPickerSetRuler(false)
            })
        }
        return elements
    }

    /// 定規の種類を選んで出す。
    private func choose(_ kind: RulerKind) {
        guard let editor else { return }
        RulerSettings.setKind(kind)
        if editor.systemPickerRulerOn {
            // 出したまま種類だけ変える（Apple の定規と入れ替える時も、道具を伝え直す）。
            editor.refreshTool()
        } else {
            editor.systemPickerSetRuler(true)
        }
    }

    // MARK: 線を沿わせる

    /// 描き終えた線（キャンバスの `index` 番目＝最後の線）が定規の辺に沿っていれば、辺にぴったり沿わせる。沿わせたら true。
    func snapStrokeIfNeeded(_ stroke: PKStroke, at index: Int, pen: PenSettings, on page: PageCanvasView) -> Bool {
        guard isShown, !overlay.isHidden, let placement,
              page.inkScale > 0, page.imageSize.width > 0, page.bounds.width > 0 else { return false }
        // キャンバスの座標 → 画像の座標 → ページの pt → 定規の板の pt。
        // ページの外に広げたページでは、キャンバスの原点はページの左上ではない（PageCanvasView.canvasTransform）。
        let k = page.bounds.width / page.imageSize.width
        let toPage = k / page.inkScale
        guard toPage > 0 else { return false }
        let world = stroke.path.map { sample -> CGPoint in
            let p = page.imagePoint(fromCanvas: sample.location.applying(stroke.transform))
            return overlay.convert(CGPoint(x: p.x * k, y: p.y * k), from: page)
        }
        let origin = overlay.convert(CGPoint.zero, from: page)
        let unitX = overlay.convert(CGPoint(x: 100, y: 0), from: page)
        let pageToOverlay = hypot(unitX.x - origin.x, unitX.y - origin.y) / 100
        let widths = stroke.path.map(\.size.width).sorted()
        let width = widths.isEmpty ? 2 : widths[widths.count / 2]
        let halfWidth = width * toPage * pageToOverlay / 2
        guard let snap = placement.snap(world, tolerance: Self.snapTolerance + halfWidth, offset: halfWidth) else { return false }

        // 定規の板の pt → キャンバスの座標。
        let canvasPoints = snap.points.map { p -> CGPoint in
            let q = page.convert(p, from: overlay)
            return page.canvasPoint(CGPoint(x: q.x / k, y: q.y / k))
        }
        let dense = StrokeShapeGeometry.densify(canvasPoints, spacing: Double(4 * page.inkScale))
        guard dense.count >= 2 else { return false }
        let shaped = StrokeSnapper.pkStroke(points: dense, like: stroke)
        let pieces = PKStrokesBox(strokes: InkPatternSplitter.split(shaped, pattern: InkPatternStore.pattern(forPen: pen.id)))
        let created = stroke.path.creationDate
        // PencilKit の知らせが終わってから（次の回り）、その間に線が変わっていなければ置き換える（元に戻せる1回の操作）。
        Task { @MainActor [weak page] in
            guard let page, let canvas = page.canvas else { return }
            var drawing = canvas.drawing
            guard drawing.strokes.count == index + 1, let last = drawing.strokes.last,
                  last.path.creationDate == created else { return }
            drawing.strokes.replaceSubrange(index..., with: pieces.strokes)
            page.replaceDrawing(drawing, actionName: "定規に沿わせる")
        }
        if body.pointsPerMillimeter > 0 {
            let mm = Double(snap.length / body.pointsPerMillimeter)
            showLength(RulerSettings.unit().format(millimeters: mm), near: snap.points)
        }
        return true
    }

    /// 沿わせた線の長さを、線の近くに少しだけ出す（今のアプリの _rulerLabel と同じ中身）。
    private func showLength(_ text: String, near points: [CGPoint]) {
        guard let first = points.first, let last = points.last else { return }
        lengthLabel.text = "  \(text)  "
        lengthLabel.sizeToFit()
        lengthLabel.bounds.size = CGSize(width: lengthLabel.bounds.width + 8, height: 26)
        let middle = points[points.count / 2]
        let mid = points.count > 2 ? middle : CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
        lengthLabel.center = CGPoint(x: min(max(mid.x, 60), overlay.bounds.width - 60),
                                     y: min(max(mid.y - 36, 40), overlay.bounds.height - 40))
        overlay.bringSubviewToFront(lengthLabel)
        labelGeneration += 1
        let generation = labelGeneration
        UIView.animate(withDuration: 0.15) { self.lengthLabel.alpha = 1 }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self, self.labelGeneration == generation else { return }
            UIView.animate(withDuration: 0.3) { self.lengthLabel.alpha = 0 }
        }
    }
}
