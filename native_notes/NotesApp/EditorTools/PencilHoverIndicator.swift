import UIKit
import UIKit.UIGestureRecognizerSubclass

// ペン先を浮かせた時に、書く位置を示す（今のアプリの hoverLocation と同じ考え）。
// Apple Pencil のホバー（M2 以降の iPad Pro など）で、ペン先の下にいまのペンの色・太さの丸を出す。
// 消しゴムは消す大きさの輪。ほかの道具・道具の面の道具・文字を選ぶ間は出さない。
// マウス・トラックパッドのポインタ（浮いた高さが無い）では出さない。ホバーの無い端末では何も起きない。
// 「⋯ › 書き込み › ペン先の位置を示す」で切れる（この端末だけ）。
// 書いている間・消している間も、ペン先についていく（前は書き始めた所に残っていた）。縁は付けない。

@MainActor
final class PencilHoverIndicator: NSObject {
    /// 丸の最小の大きさ（画面の pt。細いペンでも見えるように）。
    static let minimumDiameter: CGFloat = 5
    /// 線ごと消す消しゴムの輪の大きさ（pt）。
    static let strokeEraserDiameter: CGFloat = 14

    private weak var editor: NoteEditorViewController?
    private let marker = CAShapeLayer()

    init(editor: NoteEditorViewController) {
        self.editor = editor
        super.init()
        marker.zPosition = 80
        marker.isHidden = true
        marker.lineWidth = 0
    }

    func install() {
        guard let editor else { return }
        editor.pageContainer.layer.addSublayer(marker)
        #if !targetEnvironment(macCatalyst)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        editor.pageContainer.addGestureRecognizer(hover)
        #endif
        // 書いている間（ペン先が画面に触れている間）も点を動かす。ほかの操作は止めない（見るだけ）。
        let tracker = PencilTouchTracker()
        tracker.onMove = { [weak self] point in self?.follow(point) }
        tracker.onEnd = { [weak self] in self?.hide() }
        editor.pageContainer.addGestureRecognizer(tracker)
    }

    /// 触れている間のペン先の位置に、点を動かす。
    private func follow(_ point: CGPoint) {
        guard let editor, InkGestureSettings.hoverIndicator(), editor.editorTools.liveText?.isOn != true,
              let page = editor.pageViews.first(where: { $0.frame.contains(point) }) else {
            hide()
            return
        }
        let style = Self.style(for: page) ?? (diameter: Self.minimumDiameter + 2, color: UIColor.systemGray, ring: false)
        show(at: point, diameter: style.diameter, color: style.color, ring: style.ring)
    }

    func hide() {
        marker.isHidden = true
    }

    #if !targetEnvironment(macCatalyst)
    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard let editor else { return }
        switch gesture.state {
        case .began, .changed:
            // 浮いた高さがあるのは Apple Pencil だけ（ポインタは 0）。
            guard InkGestureSettings.hoverIndicator(), gesture.zOffset > 0,
                  editor.editorTools.liveText?.isOn != true else {
                hide()
                return
            }
            let point = gesture.location(in: editor.pageContainer)
            guard let page = editor.pageViews.first(where: { $0.frame.contains(point) }) else {
                hide()
                return
            }
            // ペン・消しゴム以外の道具でも、小さな点を出す（どの道具でもペン先の位置が分かるように）。
            let style = Self.style(for: page) ?? (diameter: Self.minimumDiameter + 2, color: UIColor.systemGray, ring: false)
            show(at: point, diameter: style.diameter, color: style.color, ring: style.ring)
        default:
            hide()
        }
    }
    #endif

    /// その道具の丸（ページの入れ物の座標の直径・色・輪だけか）。示さない道具なら nil。
    private static func style(for page: PageCanvasView) -> (diameter: CGFloat, color: UIColor, ring: Bool)? {
        guard page.imageSize.width > 0, page.bounds.width > 0 else { return nil }
        let k = page.bounds.width / page.imageSize.width
        switch page.tool {
        case .pen(let pen):
            let diameter = CGFloat(pen.width(onPageWidth: Double(page.imageSize.width))) * k
            return (max(diameter, minimumDiameter), InkBridge.uiColor(pen.color).withAlphaComponent(1), false)
        case .eraser:
            if page.eraserSettings.type == .stroke {
                return (strokeEraserDiameter, .systemGray, true)
            }
            let width = page.eraserSettings.width * Double(page.imageSize.width) / StudyPage.blankWidth
            return (max(CGFloat(width) * k, minimumDiameter), .systemGray, true)
        default:
            return nil
        }
    }

    private func show(at point: CGPoint, diameter: CGFloat, color: UIColor, ring: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter)
        marker.path = CGPath(ellipseIn: rect, transform: nil)
        // 縁なしの点。消しゴムは消える大きさの、薄い灰色の点。
        marker.fillColor = color.withAlphaComponent(ring ? 0.28 : 0.45).cgColor
        marker.strokeColor = nil
        marker.lineWidth = 0
        marker.isHidden = false
        CATransaction.commit()
    }
}

/// ペン先が画面に触れている間の位置を知らせるだけの認識器。自分では何も認識せず、ほかの操作を止めない。
private final class PencilTouchTracker: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onMove: ((CGPoint) -> Void)?
    var onEnd: (() -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        delegate = self
    }

    private func report(_ touches: Set<UITouch>, _ event: UIEvent) {
        guard let touch = touches.first, let view else { return }
        // 書く線と同じく、いちばん新しい位置（まとめて届いた分の最後）を使う。
        let latest = event.coalescedTouches(for: touch)?.last ?? touch
        onMove?(latest.location(in: view))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { report(touches, event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { report(touches, event) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        onEnd?()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        onEnd?()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
