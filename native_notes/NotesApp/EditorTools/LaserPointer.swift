import UIKit

// レーザーペン（今のアプリの EditorTool.laser と _LaserPainter）。
// 描いた跡は保存せず、ペン先を離してから少し（0.6秒）残り、0.5秒で消える。
// 外側の光・色の芯・白い中心の3層で光って見せる。発表や、ページを指し示しながら説明するときに使う。

/// レーザーの跡の消え方（時間だけで決まる。テストで確かめる）。
enum LaserFade {
    /// 離してから、消え始めるまで。
    static let hold: TimeInterval = 0.6
    /// 消えるのにかかる時間。
    static let fade: TimeInterval = 0.5
    /// 既定の色（今のアプリのレーザーの既定と同じ赤）。
    static let defaultColor = 0xFFFF_3B30

    /// 離してから `elapsed` 秒たった跡の濃さ（1 → 0）。
    static func opacity(elapsed: TimeInterval) -> Double {
        guard elapsed > hold else { return 1 }
        return min(max(1 - (elapsed - hold) / fade, 0), 1)
    }

    /// もう消えたか。
    static func isGone(elapsed: TimeInterval) -> Bool {
        elapsed >= hold + fade
    }

    /// 線の太さ（画面の pt）。ページの幅の 0.6%（今のアプリの laserWidth の既定）。細すぎないよう 3pt 以上。
    static func width(pageWidthInPoints: CGFloat) -> CGFloat {
        max(3, pageWidthInPoints * 0.006)
    }
}

/// レーザーペンの色と太さ（この端末に覚える。前のアプリのレーザーの設定と同じく、色と太さを選べる）。
enum LaserSettings {
    private static let colorKey = "notes.laser.color"
    private static let widthKey = "notes.laser.widthScale"

    /// 選べる色（赤・オレンジ・緑・青・紫・白）。
    static let colors: [(name: String, argb: Int)] = [
        ("赤", 0xFFFF_3B30), ("オレンジ", 0xFFFF_9500), ("緑", 0xFF34_C759),
        ("青", 0xFF00_7AFF), ("紫", 0xFFAF_52DE), ("白", 0xFFFF_FFFF),
    ]
    /// 選べる太さ（既定の太さに掛ける倍率）。
    static let widths: [(name: String, scale: Double)] = [("細", 0.6), ("中", 1), ("太", 1.8)]

    static func color(_ defaults: UserDefaults = .standard) -> Int {
        (defaults.object(forKey: colorKey) as? Int) ?? LaserFade.defaultColor
    }

    static func setColor(_ argb: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(argb, forKey: colorKey)
    }

    static func widthScale(_ defaults: UserDefaults = .standard) -> Double {
        let value = defaults.double(forKey: widthKey)
        return value > 0 ? value : 1
    }

    static func setWidthScale(_ scale: Double, _ defaults: UserDefaults = .standard) {
        defaults.set(scale, forKey: widthKey)
    }
}

/// レーザーの跡を描く面（ページの入れ物の上に重ねる。触れない）。
@MainActor
final class LaserOverlayView: UIView {
    private struct Trail {
        var points: [CGPoint]
        var width: CGFloat
        /// 離した時刻（描いている間は nil）。
        var endedAt: CFTimeInterval?
    }

    private var trails: [Trail] = []
    private var timer: Timer?
    var color: UIColor = InkBridge.uiColor(LaserFade.defaultColor)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        accessibilityIdentifier = "laserOverlay"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 描き始め（点はこの面の座標）。
    func begin(at point: CGPoint, width: CGFloat) {
        trails.append(Trail(points: [point], width: width, endedAt: nil))
        setNeedsDisplay()
    }

    func move(to point: CGPoint) {
        guard let last = trails.indices.last, trails[last].endedAt == nil else { return }
        trails[last].points.append(point)
        setNeedsDisplay()
    }

    /// 離した。少し残してから消す。
    func end() {
        guard let last = trails.indices.last, trails[last].endedAt == nil else { return }
        trails[last].endedAt = CACurrentMediaTime()
        startTimer()
    }

    /// 全部すぐ消す（道具を変えた時）。
    func clear() {
        trails = []
        timer?.invalidate()
        timer = nil
        setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clear() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            // 面が無くなっていたら止める（Timer は表のスレッドで呼ばれる）。
            let alive = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                self.tick()
                return true
            }
            if !alive { timer.invalidate() }
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        trails.removeAll { trail in
            guard let endedAt = trail.endedAt else { return false }
            return LaserFade.isGone(elapsed: now - endedAt)
        }
        if !trails.contains(where: { $0.endedAt != nil }) {
            timer?.invalidate()
            timer = nil
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let now = CACurrentMediaTime()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for trail in trails {
            guard let first = trail.points.first else { continue }
            let opacity = CGFloat(trail.endedAt.map { LaserFade.opacity(elapsed: now - $0) } ?? 1)
            guard opacity > 0 else { continue }
            let path = UIBezierPath()
            path.move(to: first)
            if trail.points.count == 1 {
                path.addLine(to: first)
            } else {
                for p in trail.points.dropFirst() { path.addLine(to: p) }
            }
            let w = trail.width
            // 外側の光。
            context.saveGState()
            context.setShadow(offset: .zero, blur: w * 2, color: color.withAlphaComponent(0.6 * opacity).cgColor)
            context.setStrokeColor(color.withAlphaComponent(0.35 * opacity).cgColor)
            context.setLineWidth(w * 3)
            context.addPath(path.cgPath)
            context.strokePath()
            context.restoreGState()
            // 色の芯。
            context.setStrokeColor(color.withAlphaComponent(opacity).cgColor)
            context.setLineWidth(w)
            context.addPath(path.cgPath)
            context.strokePath()
            // 白い中心。
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.85 * opacity).cgColor)
            context.setLineWidth(w * 0.35)
            context.addPath(path.cgPath)
            context.strokePath()
        }
    }
}
