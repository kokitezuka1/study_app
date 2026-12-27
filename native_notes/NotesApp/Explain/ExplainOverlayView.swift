import UIKit

/// 解説のカーソルと書き込みを、ページの上に重ねて描く面（触れない。ペン・指はそのまま下のページへ行く）。
/// ページの絵（PageCanvasView）の子として置くので、スクロール・拡大に付いて動く。
/// 書き終わったものは、ノートの線に入れ替わる（ExplainWriter）。ここはノートのデータに何も書かない。
@MainActor
final class ExplainOverlayView: UIView {
    /// ページの画像座標の大きさ。
    var imageSize: CGSize = .zero {
        didSet { if imageSize != oldValue { setNeedsLayout() } }
    }

    private var marks: [ExplainMark] = []
    private var cursor: CGPoint?
    private var layers: [Int: MarkLayer] = [:]
    private let marksView = UIView()
    private let cursorView = ExplainCursorView()

    /// 書き込み1つの層と、いま当てている中身（変わった所だけ直す）。
    private struct MarkLayer {
        var layer: CAShapeLayer
        var scale: CGFloat
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityIdentifier = "explainOverlay"
        marksView.isUserInteractionEnabled = false
        addSubview(marksView)
        cursorView.isHidden = true
        addSubview(cursorView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var scale: CGFloat { imageSize.width > 0 ? bounds.width / imageSize.width : 0 }

    func show(marks: [ExplainMark], cursor: CGPoint?) {
        self.marks = marks
        self.cursor = cursor
        render()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        marksView.frame = bounds
        render()
    }

    private func render() {
        let k = scale
        guard k > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let ids = Set(marks.map(\.id))
        for (id, item) in layers where !ids.contains(id) {
            item.layer.removeFromSuperlayer()
            layers[id] = nil
        }
        for mark in marks { update(mark, k) }
        if let cursor {
            cursorView.isHidden = false
            cursorView.place(tip: CGPoint(x: cursor.x * k, y: cursor.y * k))
        } else {
            cursorView.isHidden = true
        }
    }

    private func update(_ mark: ExplainMark, _ k: CGFloat) {
        let fresh = layers[mark.id] == nil
        var item = layers[mark.id] ?? MarkLayer(layer: CAShapeLayer(), scale: 0)
        let layer = item.layer
        let color = InkBridge.uiColor(mark.argb)
        if item.scale != k {
            let path = CGMutablePath()
            for line in mark.shape.lines where line.count > 1 {
                path.addLines(between: line.map { CGPoint(x: $0.x * k, y: $0.y * k) })
            }
            layer.path = path
            layer.fillColor = nil
            layer.lineJoin = .round
            switch mark.shape {
            case .band(_, let width):
                layer.lineCap = .butt
                layer.lineWidth = width * k
                layer.strokeColor = color.withAlphaComponent(0.32).cgColor
                layer.compositingFilter = "multiplyBlendMode"
            case .ink(_, let width):
                layer.lineCap = .round
                layer.lineWidth = max(width * k, 1)
                layer.strokeColor = color.cgColor
            }
        }
        layer.strokeEnd = mark.progress
        // 自分で作った層は、粗い絵（1倍）のままにしない。
        layer.contentsScale = max(traitCollection.displayScale, 2)
        item.scale = k
        layers[mark.id] = item
        if fresh { marksView.layer.addSublayer(layer) }
    }
}

/// Duet のカーソル（矢印と名札）。先が指す所に来る。
@MainActor
private final class ExplainCursorView: UIView {
    private let arrow = CAShapeLayer()
    private let tag = UILabel()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        let color = InkBridge.uiColor(ExplainColor.purple.argb)
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: 21))
        path.addLine(to: CGPoint(x: 5.5, y: 16))
        path.addLine(to: CGPoint(x: 14.5, y: 15.5))
        path.close()
        arrow.path = path.cgPath
        arrow.fillColor = color.cgColor
        arrow.strokeColor = UIColor.white.cgColor
        arrow.lineWidth = 1.5
        arrow.lineJoin = .round
        arrow.contentsScale = 3
        layer.addSublayer(arrow)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        tag.text = "Duet"
        tag.font = .systemFont(ofSize: 11, weight: .semibold)
        tag.textColor = .white
        tag.textAlignment = .center
        tag.backgroundColor = color
        tag.layer.cornerRadius = 8
        tag.layer.cornerCurve = .continuous
        tag.clipsToBounds = true
        tag.frame = CGRect(x: 12, y: 19, width: 36, height: 16)
        addSubview(tag)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func place(tip: CGPoint) {
        frame.origin = tip
    }
}
