import UIKit

/// 点を輪に並べた表示。progress の割合だけ強調の色で光らせる。
/// isThinking の間は、光る点の尾が輪を回る（「動きを減らす」の時は回さずに明滅だけ）。
final class DotRingView: UIView {
    var dotCount = 48 {
        didSet { setNeedsLayout() }
    }

    /// 0〜1。
    var progress: CGFloat = 0 {
        didSet { if progress != oldValue { setNeedsLayout() } }
    }

    var dotDiameter: CGFloat = 3 {
        didSet { setNeedsLayout() }
    }

    var neutralColor: UIColor = DotTheme.dotDim {
        didSet { setNeedsLayout() }
    }

    var accentColor: UIColor = DotTheme.accent {
        didSet { setNeedsLayout() }
    }

    var isThinking = false {
        didSet { if isThinking != oldValue { updateAnimation() } }
    }

    private let baseLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let comet = CAReplicatorLayer()
    private let cometDot = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.addSublayer(baseLayer)
        layer.addSublayer(progressLayer)
        comet.addSublayer(cometDot)
        layer.addSublayer(comet)
        comet.isHidden = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(reduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    @objc private func reduceMotionChanged() {
        updateAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let count = max(dotCount, 1)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = max(0, min(bounds.width, bounds.height) / 2 - dotDiameter / 2)
        let litCount = Int((min(max(progress, 0), 1) * CGFloat(count)).rounded())
        let base = CGMutablePath()
        let lit = CGMutablePath()
        for index in 0..<count {
            let angle = -CGFloat.pi / 2 + 2 * CGFloat.pi * CGFloat(index) / CGFloat(count)
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            let dot = CGRect(x: point.x - dotDiameter / 2, y: point.y - dotDiameter / 2, width: dotDiameter, height: dotDiameter)
            if index < litCount { lit.addEllipse(in: dot) } else { base.addEllipse(in: dot) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseLayer.frame = bounds
        baseLayer.path = base
        baseLayer.fillColor = neutralColor.cgColor
        progressLayer.frame = bounds
        progressLayer.path = lit
        progressLayer.fillColor = accentColor.cgColor

        // 回る尾: 輪の上の1点を、少しずつ薄くしながら後ろへ並べる。
        comet.bounds = bounds
        comet.position = center
        let tail = min(count, min(10, max(3, count / 4)))
        comet.instanceCount = tail
        comet.instanceTransform = CATransform3DMakeRotation(-2 * CGFloat.pi / CGFloat(count), 0, 0, 1)
        comet.instanceAlphaOffset = -1 / Float(tail)
        cometDot.frame = CGRect(x: bounds.midX - dotDiameter / 2, y: bounds.midY - radius - dotDiameter / 2,
                                width: dotDiameter, height: dotDiameter)
        cometDot.cornerRadius = dotDiameter / 2
        cometDot.backgroundColor = accentColor.cgColor
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    private func updateAnimation() {
        comet.removeAllAnimations()
        comet.isHidden = !isThinking
        guard isThinking, window != nil else { return }
        if UIAccessibility.isReduceMotionEnabled {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.35
            pulse.toValue = 1
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.isRemovedOnCompletion = false
            comet.add(pulse, forKey: "pulse")
        } else {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = 2 * CGFloat.pi
            spin.duration = 1.6
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            comet.add(spin, forKey: "spin")
        }
    }
}

/// 点を縦に積んだ棒グラフ。values の高さだけ白く、accentValues の分（下から）は強調の色。
final class DotBarsView: UIView {
    var values: [Double] = [] {
        didSet { setNeedsDisplay() }
    }

    /// 強調する分（values と同じ数。下から重ねる）。
    var accentValues: [Double]? {
        didSet { setNeedsDisplay() }
    }

    var rows = 7 {
        didSet { setNeedsDisplay() }
    }

    var neutralColor: UIColor = DotTheme.dotNeutral {
        didSet { setNeedsDisplay() }
    }

    var dimColor: UIColor = DotTheme.dotDim {
        didSet { setNeedsDisplay() }
    }

    var accentColor: UIColor = DotTheme.accent {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), !values.isEmpty, rows > 0 else { return }
        let columns = values.count
        let pitchX = bounds.width / CGFloat(columns)
        let pitchY = bounds.height / CGFloat(rows)
        let diameter = min(pitchX, pitchY) * 0.62
        let top = values.max() ?? 0
        let counts = DotBarsLayout.litCounts(values: values, rows: rows)
        let accents = accentValues.map { DotBarsLayout.litCounts(values: $0, rows: rows, maxValue: top) }
        let dim = CGMutablePath()
        let lit = CGMutablePath()
        let hot = CGMutablePath()
        for column in 0..<columns {
            let accentCount = accents.flatMap { $0.indices.contains(column) ? $0[column] : nil } ?? 0
            for row in 0..<rows {
                let center = CGPoint(x: (CGFloat(column) + 0.5) * pitchX, y: bounds.height - (CGFloat(row) + 0.5) * pitchY)
                let dot = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
                if row < min(accentCount, counts[column]) {
                    hot.addEllipse(in: dot)
                } else if row < counts[column] {
                    lit.addEllipse(in: dot)
                } else {
                    dim.addEllipse(in: dot)
                }
            }
        }
        for (path, color) in [(dim, dimColor), (lit, neutralColor), (hot, accentColor)] {
            context.setFillColor(color.cgColor)
            context.addPath(path)
            context.fillPath()
        }
    }
}

/// つや消しの角丸タイル（少し浮いた影と、上の縁のかすかな光）。中に部品を足して使う。
class DotTileView: UIView {
    private let surface = UIView()
    private let highlight = CAGradientLayer()
    /// ガラスの面（usesGlass の時だけ）。
    private var glass: UIVisualEffectView?

    /// iPadOS 26 の Liquid Glass の面にする（使えない端末では今までの塗りのまま）。
    var usesGlass = false {
        didSet {
            guard usesGlass != oldValue else { return }
            glass?.removeFromSuperview()
            glass = nil
            if usesGlass, let view = LiquidGlass.makeView(cornerRadius: cornerRadius) {
                insertSubview(view, at: 0)
                glass = view
                surface.isHidden = true
                layer.shadowOpacity = 0
            } else {
                surface.isHidden = false
            }
            setNeedsLayout()
        }
    }

    var fillColor: UIColor = DotTheme.tile {
        didSet { surface.backgroundColor = fillColor }
    }

    var cornerRadius: CGFloat = DotTheme.tileCornerRadius {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        surface.backgroundColor = fillColor
        surface.isUserInteractionEnabled = false
        surface.layer.cornerCurve = .continuous
        surface.layer.masksToBounds = true
        surface.layer.borderWidth = 0.5
        surface.layer.borderColor = DotTheme.hairline.cgColor
        highlight.colors = [UIColor(white: 1, alpha: 0.06).cgColor, UIColor(white: 1, alpha: 0).cgColor]
        highlight.startPoint = CGPoint(x: 0.5, y: 0)
        highlight.endPoint = CGPoint(x: 0.5, y: 1)
        surface.layer.addSublayer(highlight)
        insertSubview(surface, at: 0)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.55
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 10)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        surface.layer.cornerRadius = cornerRadius
        if let glass {
            glass.frame = bounds
            LiquidGlass.shape(glass, cornerRadius: cornerRadius)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(64, bounds.height * 0.5))
        CATransaction.commit()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
    }
}
