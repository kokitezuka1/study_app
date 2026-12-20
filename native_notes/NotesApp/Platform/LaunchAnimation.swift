import UIKit

// 起動の時のアニメーション（12/20「起動が遅く感じないよう、かっこいいアニメーションを」）。
// アイコンと同じ絵: 黒い点の背景に、少し傾いたプリントが浮かび、手書きの線が走り、オレンジの丸と緑のマーカーが付く。
// 本棚が出てすぐ上にかぶせ、1秒ほどで大きくなりながら消えて本棚が見える（その間に裏で読み込みが進む）。
// 「視差効果を減らす」の時は、動かさずにふっと消すだけ。

@MainActor
final class LaunchAnimationView: UIView {
    private static var didRun = false

    /// 1回の起動で1度だけ、window の上で流す。
    static func runOnce(in window: UIWindow?) {
        guard !didRun, let window else { return }
        didRun = true
        let view = LaunchAnimationView(frame: window.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(view)
        view.play()
    }

    private let paper = UIView()
    private let ink = CAShapeLayer()
    private let circle = CAShapeLayer()
    private let marker = CAShapeLayer()
    private let dots = CAReplicatorLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = DotTheme.isOn ? DotTheme.background : .systemBackground
        isUserInteractionEnabled = false
        buildDots()
        buildPaper()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: 組み立て

    private func buildDots() {
        let dot = CALayer()
        dot.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 2.5)
        dot.cornerRadius = 1.25
        dot.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.35).cgColor
        dot.position = CGPoint(x: 12, y: 12)
        let row = CAReplicatorLayer()
        row.instanceCount = 80
        row.instanceTransform = CATransform3DMakeTranslation(26, 0, 0)
        row.addSublayer(dot)
        dots.instanceCount = 60
        dots.instanceTransform = CATransform3DMakeTranslation(0, 26, 0)
        dots.addSublayer(row)
        dots.opacity = 0
        layer.addSublayer(dots)
    }

    private func buildPaper() {
        paper.backgroundColor = UIColor(red: 0.98, green: 0.97, blue: 0.93, alpha: 1)
        paper.layer.cornerRadius = 6
        paper.layer.shadowColor = UIColor.black.cgColor
        paper.layer.shadowOpacity = 0.35
        paper.layer.shadowRadius = 18
        paper.layer.shadowOffset = CGSize(width: 0, height: 10)
        addSubview(paper)
        for shape in [marker, ink, circle] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.strokeEnd = 0
            paper.layer.addSublayer(shape)
        }
        ink.strokeColor = UIColor(white: 0.35, alpha: 1).cgColor
        ink.lineWidth = 2.2
        circle.strokeColor = UIColor(red: 0.93, green: 0.48, blue: 0.25, alpha: 1).cgColor
        circle.lineWidth = 2.4
        marker.strokeColor = UIColor(red: 0.45, green: 0.78, blue: 0.48, alpha: 0.55).cgColor
        marker.lineWidth = 12
        marker.lineCap = .butt
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dots.frame = bounds
        let width = min(bounds.width, bounds.height) * 0.26
        let size = CGSize(width: width, height: width * 1.25)
        paper.bounds = CGRect(origin: .zero, size: size)
        paper.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let w = size.width, h = size.height
        // 手書きの線（ゆるい波を4行）。
        let lines = UIBezierPath()
        for row in 0..<4 {
            let y = h * (0.22 + CGFloat(row) * 0.16)
            let x0 = w * 0.14, x1 = w * (row == 3 ? 0.62 : 0.86)
            lines.move(to: CGPoint(x: x0, y: y))
            var x = x0
            var up = true
            while x < x1 {
                let next = min(x + w * 0.06, x1)
                lines.addQuadCurve(to: CGPoint(x: next, y: y), controlPoint: CGPoint(x: (x + next) / 2, y: y + (up ? -h * 0.02 : h * 0.02)))
                x = next
                up.toggle()
            }
        }
        ink.path = lines.cgPath
        circle.path = UIBezierPath(ovalIn: CGRect(x: w * 0.10, y: h * 0.32, width: w * 0.30, height: h * 0.12)).cgPath
        let bar = UIBezierPath()
        bar.move(to: CGPoint(x: w * 0.12, y: h * 0.70))
        bar.addLine(to: CGPoint(x: w * 0.74, y: h * 0.70))
        marker.path = bar.cgPath
    }

    // MARK: 流す

    private func play() {
        layoutIfNeeded()
        if UIAccessibility.isReduceMotionEnabled {
            ink.strokeEnd = 1; circle.strokeEnd = 1; marker.strokeEnd = 1; dots.opacity = 1
            UIView.animate(withDuration: 0.35, delay: 0.25, options: [], animations: { self.alpha = 0 }) { _ in
                self.removeFromSuperview()
            }
            return
        }
        // プリントが下から少し傾いて浮かぶ。
        paper.transform = CGAffineTransform(translationX: 0, y: 40).rotated(by: -0.02).scaledBy(x: 0.92, y: 0.92)
        paper.alpha = 0
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4) {
            self.paper.transform = CGAffineTransform(rotationAngle: -0.06)
            self.paper.alpha = 1
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.5
        dots.opacity = 1
        dots.add(fade, forKey: "fade")
        draw(ink, from: 0.10, duration: 0.55)
        draw(circle, from: 0.50, duration: 0.25)
        draw(marker, from: 0.62, duration: 0.22)
        // 大きくなりながら消えて、本棚が見える。
        UIView.animate(withDuration: 0.38, delay: 0.95, options: [.curveEaseIn], animations: {
            self.paper.transform = CGAffineTransform(rotationAngle: -0.06).scaledBy(x: 2.4, y: 2.4)
            self.alpha = 0
        }) { _ in
            self.removeFromSuperview()
        }
    }

    private func draw(_ shape: CAShapeLayer, from start: CFTimeInterval, duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.beginTime = CACurrentMediaTime() + start
        animation.duration = duration
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.strokeEnd = 1
        shape.add(animation, forKey: "draw")
    }
}
