import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

// 「描いて止める」で図形に直した線を、その後つまみで動かす・大きさを変える・回す（Pens/StrokeSnapper.swift から知らせを受ける）。
// 図形の道具で置いた直後の図形（ShapeTool.swift の ShapeEditGeometry）と同じ見た目・同じ置き換え方:
// - 角（直線・矢印は両端）のつまみで大きさ・向き、上の真ん中の少し上のつまみで動かす。四角・円・多角形は右の真ん中の少し右のつまみで回す（15°ごとに吸い付く）。
// - つまみはペンシルでも指でもつかめる。つまみの外をペンシルで描き始めたら（指で描く設定なら指でも）、つまみを消す。
// - 置き換えは元に戻すの1回の操作（PencilKit の線を差し替える）。線の色・太さ・書き味は描いた線のまま。
// - 四角・円・三角を回すと、保存の形は多角形（角の点の並び）になる（今のアプリの形で回った四角・円を表せないため）。

/// 図形に直した線の、つまみの位置と動かし方（画像座標）。値の型なので、テストで確かめる。
struct ShapeTransformGeometry: Equatable, Sendable {
    var kind: StrokeShapeKind
    /// 保存の形の点（直線・矢印は2点、四角・円・三角・座標軸は外接矩形の2点、多角形・曲線は点の並び）。
    var points: [CGPoint]
    /// つまみの枠の向き（回した分。ラジアン）。
    var angle: CGFloat
    /// 線の太さと、ページの幅（矢印・座標軸の矢じりの形に使う。回した時に形を点の並びに直す時だけ）。
    var strokeWidth: Double
    var imageWidth: Double

    /// 大きさの最小（画像座標）。
    static let minimumSize: CGFloat = 4

    /// つかんだもの。
    enum Grab: Equatable, Sendable {
        /// 大きさのつまみ（handles の番号）。
        case handle(Int)
        /// 動かすつまみ。
        case move
        /// 回すつまみ。
        case rotate
    }

    init(kind: StrokeShapeKind, points: [CGPoint], angle: CGFloat = 0, strokeWidth: Double = 2, imageWidth: Double = StudyPage.blankWidth) {
        self.kind = kind
        self.points = points
        self.angle = angle
        self.strokeWidth = strokeWidth
        self.imageWidth = imageWidth
    }

    /// 図形の線（今のアプリの形）から。図形でない・点が足りない時は nil。
    init?(shape: Stroke, imageWidth: Double) {
        guard let name = shape.shape, let kind = StrokeShapeKind(rawValue: name), shape.points.count >= 2 else { return nil }
        self.init(kind: kind, points: shape.points, angle: 0, strokeWidth: shape.width, imageWidth: imageWidth)
    }

    /// 端の2点で決まる線（直線・矢印）か。
    var isSegment: Bool { (kind == .line || kind == .arrow) && points.count >= 2 }

    /// 外接矩形の2点で決まる形（回すと多角形の点に直す）か。
    var isBoxed: Bool {
        switch kind {
        case .rectangle, .ellipse, .triangle, .axes: points.count == 2
        default: false
        }
    }

    // MARK: 向きをそろえた座標（つまみの枠の向きを水平にした座標）

    private func local(_ p: CGPoint) -> CGPoint {
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: p.x * c + p.y * s, y: -p.x * s + p.y * c)
    }

    private func world(_ p: CGPoint) -> CGPoint {
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: p.x * c - p.y * s, y: p.x * s + p.y * c)
    }

    /// 向きをそろえた座標での外接矩形。
    var localBox: CGRect {
        let pts = points.map(local)
        guard let first = pts.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 回す中心（つまみの枠の真ん中）。
    var center: CGPoint {
        let b = localBox
        return world(CGPoint(x: b.midX, y: b.midY))
    }

    /// 向きをそろえた座標での四隅（左上・右上・右下・左下）。
    private var localCorners: [CGPoint] {
        let b = localBox
        return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY),
                CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)]
    }

    /// 大きさ・向きのつまみ。直線・矢印は両端、ほかはつまみの枠の四隅。
    var handles: [CGPoint] {
        if isSegment, let first = points.first, let last = points.last { return [first, last] }
        return localCorners.map(world)
    }

    /// つまみの枠（画面に点線で出す。四隅を順に）。直線・矢印は nil。
    var frameCorners: [CGPoint]? {
        isSegment ? nil : localCorners.map(world)
    }

    /// 動かすつまみ。直線・矢印は真ん中から線と直角に `offset`、ほかは枠の上の真ん中から `offset` 上。
    func moveHandle(offset: CGFloat) -> CGPoint {
        if isSegment, let a = points.first, let b = points.last {
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 0 else { return CGPoint(x: mid.x, y: mid.y - offset) }
            var n = CGPoint(x: -(b.y - a.y) / length, y: (b.x - a.x) / length)
            if n.y > 0 { n = CGPoint(x: -n.x, y: -n.y) }
            return CGPoint(x: mid.x + n.x * offset, y: mid.y + n.y * offset)
        }
        let b = localBox
        return world(CGPoint(x: b.midX, y: b.minY - offset))
    }

    /// 動かすつまみの付け根（枠の上の真ん中。直線・矢印は線の真ん中）。
    var moveHandleBase: CGPoint {
        if isSegment, let a = points.first, let b = points.last {
            return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        let b = localBox
        return world(CGPoint(x: b.midX, y: b.minY))
    }

    /// 回すつまみ（枠の右の真ん中から `offset` 右）。直線・矢印は両端のつまみで回るので無い。
    func rotateHandle(offset: CGFloat) -> CGPoint? {
        guard !isSegment else { return nil }
        let b = localBox
        return world(CGPoint(x: b.maxX + offset, y: b.midY))
    }

    /// 回すつまみの付け根（枠の右の真ん中）。
    var rotateHandleBase: CGPoint? {
        guard !isSegment else { return nil }
        let b = localBox
        return world(CGPoint(x: b.maxX, y: b.midY))
    }

    /// 点（画像座標）の近くのつまみ。`radius`・`offset` も画像座標。
    func grab(at p: CGPoint, radius: CGFloat, offset: CGFloat) -> Grab? {
        func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) <= radius }
        if let index = handles.firstIndex(where: near) { return .handle(index) }
        if near(moveHandle(offset: offset)) { return .move }
        if let rotate = rotateHandle(offset: offset), near(rotate) { return .rotate }
        return nil
    }

    /// つかんだものを、ドラッグの量（画像座標）だけ動かした後の形。`offset` は回すつまみの距離（画像座標）。
    func dragged(_ grab: Grab, by delta: CGPoint, offset: CGFloat, pageSize: CGSize) -> ShapeTransformGeometry {
        var out = self
        switch grab {
        case .move:
            // ページの外へ出ないよう、動かす量を抑える（点の外接矩形で見る）。
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return self }
            let dx = min(max(delta.x, -minX), max(pageSize.width - maxX, -minX))
            let dy = min(max(delta.y, -minY), max(pageSize.height - maxY, -minY))
            out.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        case .handle(let index):
            if isSegment {
                guard index == 0 || index == 1 else { return self }
                let current = index == 0 ? points[0] : points[points.count - 1]
                let moved = ShapeToolGeometry.clamped(CGPoint(x: current.x + delta.x, y: current.y + delta.y), pageSize: pageSize)
                if index == 0 { out.points[0] = moved } else { out.points[points.count - 1] = moved }
                return out
            }
            let corners = localCorners
            guard corners.indices.contains(index) else { return self }
            let anchor = corners[(index + 2) % 4]
            let corner = corners[index]
            let d = local(delta)
            let target = CGPoint(x: corner.x + d.x, y: corner.y + d.y)
            func factor(_ original: CGFloat, _ wanted: CGFloat) -> CGFloat {
                guard abs(original) > 0.0001 else { return 1 }
                // 小さくしすぎない（裏返すのは許す）。
                let size = abs(wanted) < Self.minimumSize ? (wanted < 0 ? -Self.minimumSize : Self.minimumSize) : wanted
                return size / original
            }
            let sx = factor(corner.x - anchor.x, target.x - anchor.x)
            let sy = factor(corner.y - anchor.y, target.y - anchor.y)
            out.points = points.map { p in
                let q = local(p)
                return world(CGPoint(x: anchor.x + (q.x - anchor.x) * sx, y: anchor.y + (q.y - anchor.y) * sy))
            }
        case .rotate:
            guard let handle = rotateHandle(offset: offset) else { return self }
            let c = center
            let a0 = atan2(handle.y - c.y, handle.x - c.x)
            let a1 = atan2(handle.y + delta.y - c.y, handle.x + delta.x - c.x)
            let wanted = AngleSnap.snapped(angle + (a1 - a0))
            let turn = wanted - angle
            // 外接矩形の2点の形は、回すと表せないので、輪郭の点の並び（多角形・曲線）に直してから回す。
            var base = self
            if isBoxed, abs(turn) > 0.0001 { base = converted() }
            let cosT = cos(turn), sinT = sin(turn)
            out = base
            out.points = base.points.map { p in
                let dx = p.x - c.x, dy = p.y - c.y
                return CGPoint(x: c.x + dx * cosT - dy * sinT, y: c.y + dx * sinT + dy * cosT)
            }
            out.angle = wanted
        }
        return out
    }

    /// 外接矩形の2点の形を、輪郭の点の並びの形に直す（四角・三角・円は多角形、座標軸は曲線）。
    func converted() -> ShapeTransformGeometry {
        guard isBoxed else { return self }
        let probe = Stroke(id: "", color: 0, width: strokeWidth, isMarker: false, points: points,
                           pressures: nil, shape: kind.rawValue, kind: nil)
        let (outline, closed) = StrokeShapeGeometry.polyline(probe, imageWidth: imageWidth)
        var out = self
        out.kind = closed ? .polygon : .curve
        out.points = outline
        return out
    }

    /// 点を `delta` だけずらした形（向き・種類はそのまま）。
    func translated(by delta: CGPoint) -> ShapeTransformGeometry {
        var out = self
        out.points = points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
        return out
    }

    /// この形の図形の線（今のアプリの形）。色・太さは `base` から。
    func stroke(like base: Stroke) -> Stroke {
        var stroke = base
        stroke.points = points
        stroke.shape = kind.rawValue
        stroke.pressures = nil
        return stroke
    }
}

/// つまみの上で触れ始めた時だけ始まるジェスチャー（ペンシルでも指でも）。つまみの外なら、すぐにやめる（描く・スクロールの邪魔をしない）。
@MainActor
final class ShapeHandleGestureRecognizer: UIGestureRecognizer {
    /// 触れ始めた所がつまみの上か。
    var hitTest: ((UITouch) -> Bool)?
    /// つまみの外に触れた時。
    var onMiss: ((UITouch) -> Void)?

    private weak var tracked: UITouch?
    /// 触れ始めた所（ウインドウの座標）。
    private var startInWindow: CGPoint = .zero

    init() {
        super.init(target: nil, action: nil)
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [UITouch.TouchType.pencil, .direct].map { NSNumber(value: $0.rawValue) }
    }

    /// 始まったら、ほかのジェスチャー（PencilKit の描く・スクロール）に止められない。
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    /// 触れ始めた所（`view` の座標）。
    func startLocation(in view: UIView) -> CGPoint {
        view.convert(startInWindow, from: nil)
    }

    /// 触れ始めてから動いた量（`view` の座標）。
    func translation(in view: UIView) -> CGPoint {
        guard let tracked else { return .zero }
        let now = tracked.location(in: view)
        let start = startLocation(in: view)
        return CGPoint(x: now.x - start.x, y: now.y - start.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if tracked != nil {
            // つかんでいる間の、ほかの指・ペンシルは見ない。
            for touch in touches { ignore(touch, for: event) }
            return
        }
        guard touches.count == 1, let touch = touches.first, hitTest?(touch) == true else {
            if let touch = touches.first { onMiss?(touch) }
            state = .failed
            return
        }
        tracked = touch
        startInWindow = touch.location(in: nil)
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let tracked, touches.contains(tracked) else { return }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let tracked, touches.contains(tracked) else { return }
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        guard let tracked, touches.contains(tracked) else { return }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
    }
}

/// 図形に直した線のつまみを出して、動かす・大きさを変える・回す。EditorToolsController が持つ。
@MainActor
final class SnappedShapeEditor: NSObject, UIGestureRecognizerDelegate {
    /// つまみをつかめる半径・動かすつまみと回すつまみの距離（画面の pt。図形の道具と同じ）。
    static let handleRadius: CGFloat = 22
    static let handleOffset: CGFloat = 30

    private weak var editor: NoteEditorViewController?
    private let gesture = ShapeHandleGestureRecognizer()
    private let handleLayer = CAShapeLayer()
    private let rotateLayer = CAShapeLayer()
    private let draftLayer = CAShapeLayer()
    /// 回した枠（点線）。
    private let frameLayer = CAShapeLayer()

    /// つまみを出している図形。`index` はキャンバスの線の位置、`created` はその線の作った時刻（取り違えない印）。
    /// `layerID` は線を置いたレイヤー（書くレイヤーを替えても、そのレイヤーのキャンバスの線を直す）。
    private struct Editing {
        var pageID: String
        var layerID: String
        var geometry: ShapeTransformGeometry
        var base: Stroke
        var index: Int
        var created: Date
    }
    private var editing: Editing?
    /// つかんでいる間（つかんだもの・つかんだ時の形・今の形）。
    private var drag: (grab: ShapeTransformGeometry.Grab, origin: ShapeTransformGeometry, current: ShapeTransformGeometry)?

    /// つまみを出しているか。
    var isEditing: Bool { editing != nil }

    init(editor: NoteEditorViewController) {
        self.editor = editor
        super.init()
        for layer in [handleLayer, rotateLayer, draftLayer, frameLayer] {
            layer.zPosition = 60
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.isHidden = true
        }
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = UIColor.systemBlue.cgColor
        handleLayer.lineWidth = 2
        rotateLayer.fillColor = UIColor.systemBlue.cgColor
        rotateLayer.strokeColor = UIColor.white.cgColor
        rotateLayer.lineWidth = 2
        draftLayer.fillColor = nil
        frameLayer.fillColor = nil
        frameLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.6).cgColor
        frameLayer.lineWidth = 1
        frameLayer.lineDashPattern = [4, 3]
    }

    /// つまみのジェスチャーを載せる（EditorToolsController.install から1回）。
    func install() {
        guard let editor else { return }
        gesture.addTarget(self, action: #selector(handleGesture(_:)))
        gesture.delegate = self
        gesture.hitTest = { [weak self] touch in self?.isOnHandle(touch) ?? false }
        gesture.onMiss = { [weak self] touch in self?.touchMissed(touch) }
        editor.pageContainer.addGestureRecognizer(gesture)
    }

    /// 図形に直した線を置いた（StrokeSnapper から）。つまみを出す。
    func begin(shape: Stroke, at index: Int, created: Date, on page: PageCanvasView) {
        guard let geometry = ShapeTransformGeometry(shape: shape, imageWidth: Double(page.imageSize.width)) else { return }
        editing = Editing(pageID: page.pageID, layerID: page.layerSettings.activeInkLayerID,
                          geometry: geometry, base: shape, index: index, created: created)
        drag = nil
        draftLayer.isHidden = true
        redraw()
    }

    /// つまみを消す。
    func end() {
        editing = nil
        drag = nil
        for layer in [handleLayer, rotateLayer, draftLayer, frameLayer] {
            layer.isHidden = true
            layer.path = nil
        }
    }

    /// ページの絵が並び直った・スクロールした時に、今の大きさで描き直す。
    func redraw() {
        guard let editing, let page = pageView(id: editing.pageID), page.isAttached else {
            handleLayer.isHidden = true
            rotateLayer.isHidden = true
            frameLayer.isHidden = true
            return
        }
        drawHandles(for: drag?.current ?? editing.geometry, on: page)
    }

    // MARK: 触れた時

    private func isOnHandle(_ touch: UITouch) -> Bool {
        guard let editing, let page = pageView(id: editing.pageID) else { return false }
        let k = scale(page)
        guard k > 0 else { return false }
        let local = touch.location(in: page)
        let point = CGPoint(x: local.x / k, y: local.y / k)
        return editing.geometry.grab(at: point, radius: Self.handleRadius / k, offset: Self.handleOffset / k) != nil
    }

    private func touchMissed(_ touch: UITouch) {
        guard editing != nil, drag == nil else { return }
        // ペンシル（指で描く設定なら指も）で、つまみの外に描き始めたら、つまみを消す。スクロールの指では消さない。
        if touch.type == .pencil || (editor?.fingerDrawingOn ?? false) { end() }
    }

    @objc private func handleGesture(_ gesture: ShapeHandleGestureRecognizer) {
        guard let editing, let page = pageView(id: editing.pageID) else {
            if gesture.state == .began { end() }
            return
        }
        let k = scale(page)
        guard k > 0 else { return }
        switch gesture.state {
        case .began:
            let start = gesture.startLocation(in: page)
            guard let grab = editing.geometry.grab(at: CGPoint(x: start.x / k, y: start.y / k),
                                                   radius: Self.handleRadius / k, offset: Self.handleOffset / k) else { return }
            drag = (grab, editing.geometry, editing.geometry)
            // つまみに触れたペンシルが描き始めた線を取り消す（描くジェスチャーを一度止めると、その線は書かれない）。
            if let drawing = page.canvas?.drawingGestureRecognizer {
                drawing.isEnabled = false
                drawing.isEnabled = true
            }
        case .changed:
            guard let drag else { return }
            let t = gesture.translation(in: page)
            let moved = dragged(drag.origin, grab: drag.grab, by: CGPoint(x: t.x / k, y: t.y / k),
                                offset: Self.handleOffset / k, on: page)
            self.drag = (drag.grab, drag.origin, moved)
            drawDraft(moved, base: editing.base, on: page)
            drawHandles(for: moved, on: page)
        case .ended:
            guard let drag else { return }
            self.drag = nil
            draftLayer.isHidden = true
            apply(drag.current, on: page)
        case .cancelled, .failed:
            drag = nil
            draftLayer.isHidden = true
            redraw()
        default:
            break
        }
    }

    /// 描く・スクロール・ページの操作とは同時に動かさない（つまみをつかんだら、こちらが受ける）。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    // MARK: 置き換え

    /// つまみで動かした形に、図形の線を置き換える（元に戻せる）。
    private func apply(_ geometry: ShapeTransformGeometry, on page: PageCanvasView) {
        guard var editing, let canvas = page.inkCanvases[editing.layerID] else {
            end()
            return
        }
        var drawing = canvas.drawing
        // その間に線が変わっていたら（元に戻した・消した）、もう動かさない。
        guard drawing.strokes.indices.contains(editing.index),
              drawing.strokes[editing.index].path.creationDate == editing.created else {
            end()
            return
        }
        guard geometry != editing.geometry else {
            redraw()
            return
        }
        let stroke = geometry.stroke(like: editing.base)
        let dense = StrokeShapeGeometry.densePolyline(stroke, imageWidth: Double(page.imageSize.width)).map { page.canvasPoint($0) }
        guard dense.count >= 2 else {
            redraw()
            return
        }
        // 描いた線と同じインク・太さ・書き味で、点の並びだけを変える（作った時刻もそのまま）。
        let replaced = StrokeSnapper.pkStroke(points: dense, like: drawing.strokes[editing.index])
        drawing.strokes[editing.index] = replaced
        page.replaceDrawing(drawing, layerID: editing.layerID, actionName: "図形の変更")
        editing.geometry = geometry
        editing.base = stroke
        editing.created = replaced.path.creationDate
        self.editing = editing
        redraw()
    }

    /// つかんだものを動かした形。ページの外に広げたページでは、広げた範囲の中で動かす
    /// （範囲の左上を原点にずらして計算し、元に戻す。広げていなければ、ずらさない）。
    private func dragged(_ geometry: ShapeTransformGeometry, grab: ShapeTransformGeometry.Grab, by delta: CGPoint,
                         offset: CGFloat, on page: PageCanvasView) -> ShapeTransformGeometry {
        let board = page.boardRect
        let origin = board.origin
        guard origin != .zero else {
            return geometry.dragged(grab, by: delta, offset: offset, pageSize: board.size)
        }
        return geometry.translated(by: CGPoint(x: -origin.x, y: -origin.y))
            .dragged(grab, by: delta, offset: offset, pageSize: board.size)
            .translated(by: origin)
    }

    // MARK: 描く

    private func pageView(id: String) -> PageCanvasView? {
        editor?.pageViews.first { $0.pageID == id }
    }

    /// 画面の pt ÷ 画像座標。
    private func scale(_ page: PageCanvasView) -> CGFloat {
        page.imageSize.width > 0 ? page.bounds.width / page.imageSize.width : 0
    }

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

    private func drawDraft(_ geometry: ShapeTransformGeometry, base: Stroke, on page: PageCanvasView) {
        let k = scale(page)
        let stroke = geometry.stroke(like: base)
        let (outline, closed) = StrokeShapeGeometry.polyline(stroke, imageWidth: Double(page.imageSize.width))
        guard let first = outline.first else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: first.x * k, y: first.y * k))
        for p in outline.dropFirst() { path.addLine(to: CGPoint(x: p.x * k, y: p.y * k)) }
        if closed { path.closeSubpath() }
        place(draftLayer, on: page)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        draftLayer.path = path
        draftLayer.lineWidth = max(1.5, CGFloat(stroke.width) * k)
        draftLayer.strokeColor = InkBridge.uiColor(stroke.color).withAlphaComponent(0.5).cgColor
        draftLayer.lineDashPattern = [6, 4]
        draftLayer.isHidden = false
        CATransaction.commit()
    }

    private func drawHandles(for geometry: ShapeTransformGeometry, on page: PageCanvasView) {
        let k = scale(page)
        guard k > 0 else { return }
        place(frameLayer, on: page)
        place(handleLayer, on: page)
        place(rotateLayer, on: page)
        func v(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }
        let r: CGFloat = 7
        let path = CGMutablePath()
        func dot(_ p: CGPoint, radius: CGFloat, in path: CGMutablePath) {
            let c = v(p)
            path.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        }
        let offset = Self.handleOffset / k
        // 四角・円などは、つまみの枠を細い点線で出す（回した向きが分かるように）。
        let framePath = CGMutablePath()
        if let corners = geometry.frameCorners, let first = corners.first {
            framePath.move(to: v(first))
            for corner in corners.dropFirst() { framePath.addLine(to: v(corner)) }
            framePath.closeSubpath()
        }
        for handle in geometry.handles { dot(handle, radius: r, in: path) }
        // 動かすつまみ（付け根から細い線でつなぐ）。
        let move = geometry.moveHandle(offset: offset)
        path.move(to: v(geometry.moveHandleBase))
        path.addLine(to: v(move))
        dot(move, radius: r + 2, in: path)
        let rotatePath = CGMutablePath()
        if let rotate = geometry.rotateHandle(offset: offset), let base = geometry.rotateHandleBase {
            path.move(to: v(base))
            path.addLine(to: v(rotate))
            dot(rotate, radius: r + 1, in: rotatePath)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.path = framePath
        frameLayer.isHidden = framePath.isEmpty
        handleLayer.path = path
        handleLayer.isHidden = false
        rotateLayer.path = rotatePath
        rotateLayer.isHidden = rotatePath.isEmpty
        CATransaction.commit()
    }
}
