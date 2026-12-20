import UIKit

// 長い処理の知らせ（今のアプリの activity_bar.dart の ActivityCenter と同じ考え方）。
// 時間のかかる処理（ページの文字を読む・取り込むなど）を始めるときに `ActivityCenter.shared.begin` で知らせ、
// 進んだら `update`、終わったら `finish`。画面のいちばん上に、文字と細い帯（ドットのテーマでは点の列）を出す。
// 帯は触れない（下の画面の操作をじゃましない）。シートの上にも出るよう、ウインドウの上に薄い別のウインドウを重ねる。

/// 1つの長い処理の知らせ。
@MainActor
final class ActivityItem {
    /// 帯に出す文字（「ページの文字を読んでいます 3/12」など）。
    private(set) var label: String
    /// 0〜1。nil なら長さがわからない（帯が左右に流れる）。
    private(set) var progress: Double?
    private(set) var isFinished = false
    fileprivate weak var center: ActivityCenter?
    fileprivate weak var scene: UIWindowScene?

    fileprivate init(label: String, progress: Double?) {
        self.label = label
        self.progress = progress.map(ActivityCenter.clamp)
    }

    /// 文字と進み具合を変える（label が nil なら文字はそのまま）。
    func update(_ label: String? = nil, progress: Double?) {
        guard !isFinished else { return }
        if let label { self.label = label }
        self.progress = progress.map(ActivityCenter.clamp)
        center?.changed()
    }

    /// 終わった（止めた時も呼ぶ）。2度呼んでもよい。
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        center?.remove(self)
    }
}

/// 長い処理の知らせの元締め。ウインドウ（シーン）ごとに、いちばん新しい知らせを1つ出す。
@MainActor
final class ActivityCenter {
    static let shared = ActivityCenter()

    private(set) var items: [ActivityItem] = []
    private var overlays: [ObjectIdentifier: ActivityOverlayWindow] = [:]

    /// 長い処理を始める。window はその処理を始めた画面のウインドウ（nil なら前に出ているウインドウ）。
    func begin(_ label: String, progress: Double? = nil, in window: UIWindow? = nil) -> ActivityItem {
        let item = ActivityItem(label: label, progress: progress)
        item.center = self
        let base = window ?? Self.keyWindow()
        item.scene = base?.windowScene
        items.append(item)
        if let base, let scene = base.windowScene {
            let key = ObjectIdentifier(scene)
            let overlay = overlays[key] ?? ActivityOverlayWindow(scene: scene)
            overlay.baseWindow = base
            overlays[key] = overlay
        }
        changed()
        return item
    }

    /// そのシーンでいま出す知らせ（いちばん新しいもの）。
    func current(in scene: UIWindowScene?) -> ActivityItem? {
        items.last { $0.scene === scene }
    }

    fileprivate func remove(_ item: ActivityItem) {
        items.removeAll { $0 === item }
        changed()
    }

    fileprivate func changed() {
        for (key, overlay) in overlays {
            guard let scene = overlay.windowScene else {
                // 閉じたウインドウの分は捨てる。
                overlays[key] = nil
                continue
            }
            overlay.refresh(current(in: scene))
        }
    }

    nonisolated static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows).filter { !($0 is ActivityOverlayWindow) }
        return windows.first { $0.isKeyWindow } ?? windows.first
    }
}

/// 知らせだけを出す、触れない薄いウインドウ（ふつうのウインドウとシートの上、アラートの下）。
@MainActor
final class ActivityOverlayWindow: UIWindow {
    weak var baseWindow: UIWindow?
    private let strip = ActivityStripView()

    init(scene: UIWindowScene) {
        super.init(windowScene: scene)
        windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 10)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        let root = ActivityOverlayRootViewController()
        root.overlay = self
        rootViewController = root
        strip.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(strip)
        let guide = root.view.safeAreaLayoutGuide
        let width = strip.widthAnchor.constraint(equalToConstant: 420)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            strip.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            strip.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
            width,
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func refresh(_ item: ActivityItem?) {
        guard let item else {
            strip.stop()
            isHidden = true
            return
        }
        if let base = baseWindow {
            // 見た目（ダーク・強調の色）は下のウインドウにそろえる。
            overrideUserInterfaceStyle = base.overrideUserInterfaceStyle
            tintColor = base.tintColor
        }
        strip.show(label: item.label, progress: item.progress)
        isHidden = false
    }
}

/// 薄いウインドウの土台。ステータスバーの見た目は下のウインドウの画面に任せる。
@MainActor
final class ActivityOverlayRootViewController: UIViewController {
    weak var overlay: ActivityOverlayWindow?

    override func loadView() {
        let v = UIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        view = v
    }

    private var baseController: UIViewController? {
        var vc = overlay?.baseWindow?.rootViewController
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { baseController?.preferredStatusBarStyle ?? .default }
    override var prefersStatusBarHidden: Bool { baseController?.prefersStatusBarHidden ?? false }
}

/// 画面の上の知らせ（文字と細い帯）。標準のテーマでは薄いすりガラス、ドットのテーマでは黒いタイルに点の列。
@MainActor
final class ActivityStripView: UIView {
    private let blur = UIVisualEffectView(effect: LiquidGlass.effect(fallback: .systemThinMaterial))
    private let label = UILabel()
    private let bar = ActivityBarView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [label, bar])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            bar.heightAnchor.constraint(equalToConstant: 4),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func show(label text: String, progress: Double?) {
        let dot = DotTheme.isOn
        blur.isHidden = dot
        backgroundColor = dot ? DotTheme.tile : .clear
        layer.borderWidth = dot ? 1 : 0
        layer.borderColor = DotTheme.hairline.cgColor
        label.textColor = dot ? DotTheme.text : .label
        label.text = text
        bar.dotStyle = dot
        bar.progress = progress
        accessibilityLabel = text
        accessibilityValue = progress.map { "\(Int(($0 * 100).rounded()))パーセント" }
    }

    func stop() {
        bar.progress = 0
    }
}

/// 細い帯。progress が nil の間は、短い光が左右に流れる。
@MainActor
final class ActivityBarView: UIView {
    var dotStyle = false {
        didSet { setNeedsDisplay() }
    }

    var progress: Double? = 0 {
        didSet {
            setNeedsDisplay()
            updateAnimation()
        }
    }

    /// 流れる光の位置（0〜1）。
    private var phase: Double = 0
    private var animation: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    private func updateAnimation() {
        let wants = progress == nil && window != nil
        if wants, animation == nil {
            animation = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    guard let self else { return }
                    self.phase = (self.phase + 0.025).truncatingRemainder(dividingBy: 1)
                    self.setNeedsDisplay()
                }
            }
        } else if !wants, let running = animation {
            running.cancel()
            animation = nil
        }
    }

    /// 光らせる範囲（0〜1 の始めと終わり）。
    private var litRange: (start: Double, end: Double) {
        if let progress { return (0, progress) }
        let width = 0.28
        let start = phase * (1 + width) - width
        return (max(start, 0), min(start + width, 1))
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let lit = litRange
        if dotStyle {
            let diameter: CGFloat = 3
            let pitch: CGFloat = 5
            let count = max(1, Int((bounds.width + pitch - diameter) / pitch))
            let y = bounds.midY - diameter / 2
            for index in 0..<count {
                let at = (Double(index) + 0.5) / Double(count)
                let on = at >= lit.start && at <= lit.end && lit.end > lit.start
                context.setFillColor((on ? DotTheme.accent : DotTheme.dotDim).cgColor)
                context.fillEllipse(in: CGRect(x: CGFloat(index) * pitch, y: y, width: diameter, height: diameter))
            }
            return
        }
        let height = min(bounds.height, 4)
        let track = CGRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height)
        UIColor.tertiarySystemFill.setFill()
        UIBezierPath(roundedRect: track, cornerRadius: height / 2).fill()
        guard lit.end > lit.start else { return }
        let fill = CGRect(x: track.minX + track.width * lit.start, y: track.minY,
                          width: track.width * (lit.end - lit.start), height: height)
        tintColor.setFill()
        UIBezierPath(roundedRect: fill, cornerRadius: height / 2).fill()
    }
}
