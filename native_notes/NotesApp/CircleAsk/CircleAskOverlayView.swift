import UIKit

// 「囲んで質問」の面。編集画面のページの上に透明に重ね、指かペンシルで聞きたい所を囲んでもらう。
//
// - 囲む線は、Apple Intelligence のような色の流れる光る線（「視差効果を減らす」がオンなら流さない）。
// - 囲み終えると外側を暗くする。何もない所をタップするか esc でやめる。
// - 出すのは、囲んだ点の並び（この面の座標）だけ。ページの座標に直すのは CircleAsk（host に頼む）。

@MainActor
final class CircleAskOverlayView: UIView {
    /// 囲み終えた時（点はこの面の座標）。受け取った側が lock() か reject(message:) を呼ぶ。
    var onLoop: (([CGPoint]) -> Void)?
    /// やめた時（タップ・esc・閉じるボタン）。
    var onCancel: (() -> Void)?

    static let hintText = "聞きたいところを囲んでください"

    /// 上に出す案内の文字（読み取りの時は変える）。
    var hint: String = CircleAskOverlayView.hintText {
        didSet { hintLabel.text = hint }
    }

    private enum Phase {
        case drawing
        case locked
        case closing
    }

    private var phase: Phase = .drawing
    private var activeTouch: UITouch?
    private(set) var points: [CGPoint] = []

    /// Apple Intelligence に似た色（橙・桃・紫・青・水色）。
    private static let glowColors: [UIColor] = [
        UIColor(red: 1.00, green: 0.62, blue: 0.04, alpha: 1),
        UIColor(red: 1.00, green: 0.22, blue: 0.37, alpha: 1),
        UIColor(red: 0.75, green: 0.35, blue: 0.95, alpha: 1),
        UIColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1),
        UIColor(red: 0.39, green: 0.82, blue: 1.00, alpha: 1),
    ]

    private let dimLayer = CAShapeLayer()
    // 囲む線: 色の流れる面（円錐のグラデーション）を、線の形で切り抜く。外側の層の影で光らせる。
    private let strokeGlow = CALayer()
    private let strokeGradient = CAGradientLayer()
    private let strokeMask = CAShapeLayer()
    // 画面の縁の光（この面が出ている間）。
    private let edgeGlow = CALayer()
    private let edgeGradient = CAGradientLayer()
    private let edgeMask = CAShapeLayer()

    private let hintView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let hintLabel = UILabel()
    private let hintIcon = UIImageView(image: UIImage(systemName: "sparkles"))
    private let closeButton = UIButton(type: .system)
    private var resetHintTask: Task<Void, Never>?

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        accessibilityViewIsModal = true

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = UIColor.black.withAlphaComponent(0.08).cgColor
        layer.addSublayer(dimLayer)

        let colors = Self.glowColors.map(\.cgColor)
        for gradient in [strokeGradient, edgeGradient] {
            gradient.type = .conic
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.colors = colors + [colors[0]]
        }

        edgeMask.fillColor = nil
        edgeMask.strokeColor = UIColor.white.cgColor
        edgeMask.lineWidth = 5
        edgeGradient.mask = edgeMask
        edgeGlow.addSublayer(edgeGradient)
        edgeGlow.shadowColor = Self.glowColors[2].cgColor
        edgeGlow.shadowRadius = 14
        edgeGlow.shadowOpacity = 0.9
        edgeGlow.shadowOffset = .zero
        edgeGlow.opacity = 0
        layer.addSublayer(edgeGlow)

        strokeMask.fillColor = nil
        strokeMask.strokeColor = UIColor.white.cgColor
        strokeMask.lineWidth = 5
        strokeMask.lineCap = .round
        strokeMask.lineJoin = .round
        strokeGradient.mask = strokeMask
        strokeGlow.addSublayer(strokeGradient)
        strokeGlow.shadowColor = Self.glowColors[1].cgColor
        strokeGlow.shadowRadius = 10
        strokeGlow.shadowOpacity = 1
        strokeGlow.shadowOffset = .zero
        layer.addSublayer(strokeGlow)

        configureHint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configureHint() {
        hintView.translatesAutoresizingMaskIntoConstraints = false
        hintView.layer.cornerRadius = 22
        hintView.layer.cornerCurve = .continuous
        hintView.clipsToBounds = true
        addSubview(hintView)

        hintIcon.translatesAutoresizingMaskIntoConstraints = false
        hintIcon.tintColor = Self.glowColors[2]
        hintIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)
        hintIcon.setContentHuggingPriority(.required, for: .horizontal)

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.text = Self.hintText
        hintLabel.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = .label
        hintLabel.numberOfLines = 2

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.tintColor = .secondaryLabel
        closeButton.accessibilityLabel = "やめる"
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.addAction(UIAction { [weak self] _ in self?.cancel() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [hintIcon, hintLabel, closeButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        hintView.contentView.addSubview(row)

        NSLayoutConstraint.activate([
            hintView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12),
            hintView.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintView.leadingAnchor.constraint(greaterThanOrEqualTo: layoutMarginsGuide.leadingAnchor),
            hintView.trailingAnchor.constraint(lessThanOrEqualTo: layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: hintView.contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: hintView.contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: hintView.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: hintView.contentView.trailingAnchor, constant: -10),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
        ])
        hintView.isAccessibilityElement = false
        hintLabel.accessibilityTraits = .staticText
    }

    // MARK: 出す・しまう

    /// 面を出す（光を灯し、esc を受けられるようにする）。
    func present() {
        alpha = 0
        let show: @MainActor @Sendable () -> Void = { [weak self] in self?.alpha = 1 }
        if reduceMotion {
            show()
        } else {
            UIView.animate(withDuration: 0.25, animations: show)
        }
        edgeGlow.opacity = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = reduceMotion ? 0 : 0.4
        edgeGlow.add(fade, forKey: "fadeIn")
        startFlowing()
        becomeFirstResponder()
        UIAccessibility.post(notification: .screenChanged, argument: hintLabel)
    }

    /// 面を外す。
    func dismiss(animated: Bool) {
        guard phase != .closing else { return }
        phase = .closing
        resetHintTask?.cancel()
        if isFirstResponder { resignFirstResponder() }
        let remove: @MainActor @Sendable () -> Void = { [weak self] in
            self?.layer.sublayers?.forEach { $0.removeAllAnimations() }
            self?.removeFromSuperview()
        }
        guard animated, !reduceMotion else {
            remove()
            return
        }
        UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }, completion: { _ in remove() })
    }

    /// 受け付けた囲み: 外側を暗くし、線を残す（答えの吹き出しを出している間）。
    func lock() {
        guard phase != .closing else { return }
        phase = .locked
        hintView.isHidden = true
        // esc は答えの画面が受ける（面が受けると、吹き出しを残したまま面だけが消える）。
        if isFirstResponder { resignFirstResponder() }
        let path = UIBezierPath(rect: bounds)
        if let loop = loopPath(closed: true) { path.append(loop) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.path = path.cgPath
        CATransaction.commit()
        let dark = UIColor.black.withAlphaComponent(0.32).cgColor
        let animation = CABasicAnimation(keyPath: "fillColor")
        animation.fromValue = dimLayer.fillColor
        animation.toValue = dark
        animation.duration = reduceMotion ? 0 : 0.3
        dimLayer.fillColor = dark
        dimLayer.add(animation, forKey: "dim")
        // 縁の光は消し、囲みの線だけ残す。
        edgeGlow.opacity = 0
    }

    /// 受け付けなかった囲み: 線を消して、理由を出す（もう一度囲める）。
    func reject(message: String) {
        guard phase != .closing else { return }
        phase = .drawing
        points = []
        updateStroke()
        showHint(message, emphasize: true)
    }

    /// 囲んだ線を囲む枠（この面の座標。吹き出しの向き先に使う）。
    var loopBounds: CGRect {
        let box = CircleAskGeometry.boundingRect(points)
        guard !box.isNull else { return CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) }
        return box.insetBy(dx: -8, dy: -8)
    }

    private func cancel() {
        guard phase != .closing else { return }
        onCancel?()
    }

    // MARK: 触れる

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard phase == .drawing, activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        points = [touch.preciseLocation(in: self)]
        resetHintTask?.cancel()
        UIView.animate(withDuration: reduceMotion ? 0 : 0.2) { self.hintView.alpha = 0.35 }
        updateStroke()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard phase == .drawing, let active = activeTouch, touches.contains(active) else { return }
        let samples = event?.coalescedTouches(for: active) ?? [active]
        for sample in samples {
            let p = sample.preciseLocation(in: self)
            if let last = points.last, hypot(p.x - last.x, p.y - last.y) < 1.5 { continue }
            points.append(p)
        }
        updateStroke()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        activeTouch = nil
        guard phase == .drawing else { return }
        UIView.animate(withDuration: reduceMotion ? 0 : 0.2) { self.hintView.alpha = 1 }
        if CircleAskGeometry.isTap(points) {
            // 何もない所をタップ → やめる。
            points = []
            updateStroke()
            cancel()
            return
        }
        guard CircleAskGeometry.isUsableLoop(points) else {
            reject(message: "もう少し大きく囲んでください")
            return
        }
        phase = .locked
        if CircleAskGeometry.isClosedLoop(points) {
            updateStroke(closed: true)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onLoop?(points)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        activeTouch = nil
        guard phase == .drawing else { return }
        points = []
        updateStroke()
        UIView.animate(withDuration: reduceMotion ? 0 : 0.2) { self.hintView.alpha = 1 }
    }

    // MARK: キーボード・読み上げ

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(title: "やめる", action: #selector(escapePressed), input: UIKeyCommand.inputEscape, modifierFlags: [])
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func escapePressed() {
        cancel()
    }

    override func accessibilityPerformEscape() -> Bool {
        cancel()
        return true
    }

    // MARK: 見た目

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.frame = bounds
        if phase != .locked { dimLayer.path = UIBezierPath(rect: bounds).cgPath }
        for layer in [strokeGlow, strokeGradient, strokeMask, edgeGlow, edgeGradient, edgeMask] {
            layer.frame = bounds
        }
        let radius: CGFloat = traitCollection.userInterfaceIdiom == .pad ? 18 : 40
        edgeMask.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 2.5, dy: 2.5), cornerRadius: radius).cgPath
        CATransaction.commit()
    }

    /// 点の並びをなめらかな線にする（点と点の中点を通る2次曲線）。
    private func loopPath(closed: Bool) -> UIBezierPath? {
        guard let first = points.first else { return nil }
        let path = UIBezierPath()
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y))
            return path
        }
        for i in 1..<points.count {
            let previous = points[i - 1], current = points[i]
            let mid = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
            path.addQuadCurve(to: mid, controlPoint: previous)
        }
        if let last = points.last { path.addLine(to: last) }
        if closed { path.close() }
        return path
    }

    private func updateStroke(closed: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokeMask.path = loopPath(closed: closed)?.cgPath
        CATransaction.commit()
    }

    /// 色を流す（視差効果を減らす設定なら止めたまま）。
    private func startFlowing() {
        guard !reduceMotion, let base = strokeGradient.colors, base.count > 1 else { return }
        // 最後の色は最初の色と同じ（円の継ぎ目を消すため）。その手前までをずらしていく。
        let ring = Array(base.dropLast())
        var frames: [[Any]] = []
        for shift in 0...ring.count {
            let rotated = Array(ring[(shift % ring.count)...] + ring[..<(shift % ring.count)])
            frames.append(rotated + [rotated[0]])
        }
        for gradient in [strokeGradient, edgeGradient] {
            let animation = CAKeyframeAnimation(keyPath: "colors")
            animation.values = frames
            animation.duration = 3
            animation.repeatCount = .infinity
            animation.calculationMode = .linear
            animation.isRemovedOnCompletion = false
            gradient.add(animation, forKey: "flow")
        }
    }

    private func showHint(_ text: String, emphasize: Bool) {
        hintView.isHidden = false
        hintLabel.text = text
        hintView.alpha = 1
        UIAccessibility.post(notification: .announcement, argument: text)
        if emphasize {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            if !reduceMotion {
                let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
                shake.values = [0, -10, 10, -6, 6, -2, 0]
                shake.duration = 0.4
                hintView.layer.add(shake, forKey: "shake")
            }
            resetHintTask?.cancel()
            resetHintTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled, let self, self.phase == .drawing else { return }
                self.hintLabel.text = Self.hintText
            }
        }
    }
}
