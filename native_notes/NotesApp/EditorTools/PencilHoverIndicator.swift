import UIKit

// ペン先を浮かせた時に、書く位置を示す（今のアプリの hoverLocation と同じ考え）。
// Apple Pencil のホバー（M2 以降の iPad Pro など）で、ペン先の下にいまのペンの色・太さの丸を出す。
// 消しゴムは消す大きさの輪。ほかの道具・道具の面の道具・文字を選ぶ間は出さない。
// マウス・トラックパッドのポインタ（浮いた高さが無い）では出さない。ホバーの無い端末では何も起きない。
// 「⋯ › 書き込み › ペン先の位置を示す」で切れる（この端末だけ）。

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
        marker.lineWidth = 1
    }

    func install() {
        guard let editor else { return }
        editor.pageContainer.layer.addSublayer(marker)
        #if !targetEnvironment(macCatalyst)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        editor.pageContainer.addGestureRecognizer(hover)
        #endif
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
            guard let page = editor.pageViews.first(where: { $0.frame.contains(point) }),
                  let style = Self.style(for: page) else {
                hide()
                return
            }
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
        marker.fillColor = ring ? UIColor.clear.cgColor : color.withAlphaComponent(0.45).cgColor
        marker.strokeColor = color.withAlphaComponent(0.9).cgColor
        marker.isHidden = false
        CATransaction.commit()
    }
}
