import UIKit

// 起動の時のアニメーション（12/20「起動が遅く感じないよう、かっこいいアニメーションを」）。
// アイコンと同じ絵: 黒い点の背景に、少し傾いたプリントが浮かび、手書きの線が走り、オレンジの丸と緑のマーカーが付く。
// 起動画面（Info.plist の UILaunchScreen: 色 LaunchBackground と絵 LaunchPaper）と同じ絵から始めるので、
// 黒い画面のあとに急に絵が出ることはない。線を描いたあと、ノートの一覧が読み終わるのを待って（markReady）、
// 大きくなりながら消えて本棚が見える。読み込みが長い時は、点がゆっくり明滅して待つ（最長8秒）。
// 「視差効果を減らす」の時は、動かさずにふっと消すだけ。

@MainActor
final class LaunchAnimationView: UIView {
    private static var didRun = false
    /// ノートの一覧を読み終えた（LibraryController が知らせる）。
    private(set) static var isReady = false
    static let readyNotification = Notification.Name("LaunchAnimationReady")
    /// 起動画面の紙の大きさ（Assets の LaunchPaper と同じ。点）。
    static let paperSize = CGSize(width: 240, height: 300)
    static let paperAngle: CGFloat = -0.06

    /// ノートの一覧を読み終えた: アニメーションを終わらせてよい。
    static func markReady() {
        guard !isReady else { return }
        isReady = true
        NotificationCenter.default.post(name: readyNotification, object: nil)
    }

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
        // 起動画面と同じ色（ライトは白、ダークは #0A0A0B）。
        backgroundColor = UIColor(named: "LaunchBackground") ?? (DotTheme.isOn ? DotTheme.background : .systemBackground)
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
        let size = Self.paperSize
        paper.bounds = CGRect(origin: .zero, size: size)
        paper.center = CGPoint(x: bounds.midX, y: bounds.midY)
        paper.layer.shadowPath = UIBezierPath(roundedRect: paper.bounds, cornerRadius: 6).cgPath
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
        // 起動画面と同じ形（紙は出たまま、同じ傾き）から始める。
        paper.transform = CGAffineTransform(rotationAngle: Self.paperAngle)
        if UIAccessibility.isReduceMotionEnabled {
            ink.strokeEnd = 1; circle.strokeEnd = 1; marker.strokeEnd = 1; dots.opacity = 1
            waitUntilReady(after: 0.2) { [weak self] in
                guard let self else { return }
                UIView.animate(withDuration: 0.3, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview() }
            }
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.5
        dots.opacity = 1
        dots.add(fade, forKey: "fade")
        draw(ink, from: 0.0, duration: 0.5)
        draw(circle, from: 0.38, duration: 0.25)
        draw(marker, from: 0.5, duration: 0.22)
        waitUntilReady(after: 0.75) { [weak self] in self?.finish() }
    }

    /// 大きくなりながら消えて、本棚が見える。
    private func finish() {
        dots.removeAnimation(forKey: "breathe")
        UIView.animate(withDuration: 0.38, delay: 0, options: [.curveEaseIn], animations: {
            self.paper.transform = CGAffineTransform(rotationAngle: Self.paperAngle).scaledBy(x: 2.4, y: 2.4)
            self.alpha = 0
        }) { _ in
            self.removeFromSuperview()
        }
    }

    private var readyObserver: NSObjectProtocol?
    /// 読み終わりを待っている間の、終わったらすること（1回だけ呼ぶ）。
    private var pendingDone: (@MainActor () -> Void)?

    private func finishWaiting() {
        guard let done = pendingDone else { return }
        pendingDone = nil
        if let observer = readyObserver { NotificationCenter.default.removeObserver(observer) }
        readyObserver = nil
        done()
    }

    /// 一覧を読み終えるまで待つ（最低 delay 秒。最長8秒）。待つ間は点がゆっくり明滅する。
    private func waitUntilReady(after delay: TimeInterval, then done: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if Self.isReady {
                done()
                return
            }
            if !UIAccessibility.isReduceMotionEnabled {
                let breathe = CABasicAnimation(keyPath: "opacity")
                breathe.fromValue = 1
                breathe.toValue = 0.35
                breathe.duration = 0.9
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                self.dots.add(breathe, forKey: "breathe")
            }
            self.pendingDone = done
            self.readyObserver = NotificationCenter.default.addObserver(forName: Self.readyNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finishWaiting() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.finishWaiting() }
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
