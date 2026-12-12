import UIKit

/// 画像の切り抜き・回転の画面（今のアプリの ImageCropScreen と同じく、四隅・四辺のつまみで自由な四角）。
/// 下の「左に回す・右に回す」で90度ずつ回せる。「完了」で、元の画像での範囲（割合）と回した回数を返す。
@MainActor
final class ImageCropViewController: UIViewController {
    struct Result: Equatable, Sendable {
        /// 元の画像（回す前）での切り抜く範囲（割合）。
        var crop: CropRect
        /// 元の画像から、時計回りに何回 90度 回したか（0〜3）。
        var quarterTurns: Int
    }

    private let image: CGImage
    private let initialTurns: Int
    private var turns: Int
    /// 見えている向きでの範囲（割合）。
    private var displayedCrop: CropRect = .full
    private let completion: @MainActor (Result) -> Void

    private let imageView = UIImageView()
    private let overlay = CropOverlayView()
    private var dragHandle: CropHandle?
    private var dragStart: CropRect = .full

    /// initialTurns: 開いたときの向き（貼ってある画像の今の回転）。
    init(image: CGImage, initialTurns: Int = 0, completion: @escaping @MainActor (Result) -> Void) {
        self.image = image
        self.initialTurns = ImageCropGeometry.normalizedTurns(initialTurns)
        turns = self.initialTurns
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// シート（ナビゲーションつき）にして返す。写真を扱うので暗い見た目にする。
    static func makeSheet(image: CGImage, initialTurns: Int = 0, completion: @escaping @MainActor (Result) -> Void) -> UINavigationController {
        let nav = UINavigationController(rootViewController: ImageCropViewController(image: image, initialTurns: initialTurns, completion: completion))
        nav.modalPresentationStyle = .formSheet
        nav.overrideUserInterfaceStyle = .dark
        nav.isModalInPresentation = true
        nav.preferredContentSize = CGSize(width: 720, height: 820)
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "切り抜き・回転"
        view.backgroundColor = .black
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let done = UIBarButtonItem(title: "完了", primaryAction: UIAction { [weak self] _ in self?.finish() })
        done.style = .done
        done.accessibilityIdentifier = "cropDone"
        navigationItem.rightBarButtonItem = done

        imageView.contentMode = .scaleToFill
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "切り抜く画像"
        view.addSubview(imageView)
        overlay.isUserInteractionEnabled = false
        view.addSubview(overlay)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)

        let left = UIBarButtonItem(image: UIImage(systemName: "rotate.left"), primaryAction: UIAction(title: "左に回す") { [weak self] _ in
            self?.rotate(by: -1)
        })
        left.accessibilityLabel = "左に回す"
        let right = UIBarButtonItem(image: UIImage(systemName: "rotate.right"), primaryAction: UIAction(title: "右に回す") { [weak self] _ in
            self?.rotate(by: 1)
        })
        right.accessibilityLabel = "右に回す"
        right.accessibilityIdentifier = "cropRotateRight"
        let reset = UIBarButtonItem(title: "元に戻す", primaryAction: UIAction { [weak self] _ in self?.reset() })
        toolbarItems = [left, right, .flexibleSpace(), reset]
        navigationController?.isToolbarHidden = false
        refreshImage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutImage()
    }

    /// 見えている向きの画像を、余白を残して画面の中に縦横比を保って置く。
    private func layoutImage() {
        let area = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 28, dy: 28)
        guard area.width > 0, area.height > 0 else { return }
        let size = ImageCropGeometry.rotatedSize(CGSize(width: image.width, height: image.height), quarterTurns: turns)
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(area.width / size.width, area.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        let frame = CGRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2,
                           width: fitted.width, height: fitted.height).integral
        imageView.frame = frame
        overlay.frame = frame.insetBy(dx: -CropOverlayView.handleOutset, dy: -CropOverlayView.handleOutset)
        overlay.crop = displayedCrop
    }

    private func refreshImage() {
        let orientations: [UIImage.Orientation] = [.up, .right, .down, .left]
        imageView.image = UIImage(cgImage: image, scale: 1, orientation: orientations[ImageCropGeometry.normalizedTurns(turns)])
        view.setNeedsLayout()
    }

    // MARK: 操作

    /// 90度回す（delta は時計回りを正とした回数）。切り抜く範囲は、同じ所を囲んだまま回す。
    private func rotate(by delta: Int) {
        let source = ImageCropGeometry.sourceRect(fromDisplayed: displayedCrop, quarterTurns: turns)
        turns = ImageCropGeometry.normalizedTurns(turns + delta)
        displayedCrop = ImageCropGeometry.displayedRect(fromSource: source, quarterTurns: turns)
        refreshImage()
    }

    private func reset() {
        turns = initialTurns
        displayedCrop = .full
        refreshImage()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let frame = imageView.frame
        guard frame.width > 0, frame.height > 0 else { return }
        switch gesture.state {
        case .began:
            let point = gesture.location(in: view)
            let p = CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
            let tolerance = CGSize(width: 30 / frame.width, height: 30 / frame.height)
            dragHandle = displayedCrop.handle(at: p, tolerance: tolerance)
            dragStart = displayedCrop
        case .changed:
            guard let handle = dragHandle else { return }
            let t = gesture.translation(in: view)
            displayedCrop = dragStart.dragged(handle, dx: Double(t.x / frame.width), dy: Double(t.y / frame.height))
            overlay.crop = displayedCrop
        default:
            dragHandle = nil
        }
    }

    private func finish() {
        let result = Result(
            crop: ImageCropGeometry.sourceRect(fromDisplayed: displayedCrop, quarterTurns: turns),
            quarterTurns: turns
        )
        dismiss(animated: true) { [completion] in
            completion(result)
        }
    }
}

/// 切り抜く範囲の見た目（外を暗く・白い枠・三分割の線・四隅のつまみ）。触れない。
@MainActor
final class CropOverlayView: UIView {
    /// つまみが画像の外にはみ出せる幅（この枠は画像よりこれだけ大きい）。
    static let handleOutset: CGFloat = 12

    var crop: CropRect = .full {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let o = Self.handleOutset
        let image = bounds.insetBy(dx: o, dy: o)
        let r = CGRect(x: image.minX + CGFloat(crop.left) * image.width,
                       y: image.minY + CGFloat(crop.top) * image.height,
                       width: CGFloat(crop.width) * image.width,
                       height: CGFloat(crop.height) * image.height)
        // 外を暗く。
        context.setFillColor(UIColor.black.withAlphaComponent(0.55).cgColor)
        let outside = UIBezierPath(rect: image)
        outside.append(UIBezierPath(rect: r))
        outside.usesEvenOddFillRule = true
        outside.fill()
        // 三分割の線。
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.45).cgColor)
        context.setLineWidth(1)
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3
            let y = r.minY + r.height * CGFloat(i) / 3
            context.move(to: CGPoint(x: x, y: r.minY))
            context.addLine(to: CGPoint(x: x, y: r.maxY))
            context.move(to: CGPoint(x: r.minX, y: y))
            context.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        context.strokePath()
        // 枠。
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(1.5)
        context.stroke(r)
        // 四隅の L 字のつまみ。
        let arm = min(24, r.width / 3, r.height / 3)
        context.setLineWidth(4)
        context.setLineCap(.square)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: r.minX, y: r.minY), 1, 1), (CGPoint(x: r.maxX, y: r.minY), -1, 1),
            (CGPoint(x: r.minX, y: r.maxY), 1, -1), (CGPoint(x: r.maxX, y: r.maxY), -1, -1),
        ]
        for (p, sx, sy) in corners {
            context.move(to: CGPoint(x: p.x + arm * sx, y: p.y))
            context.addLine(to: p)
            context.addLine(to: CGPoint(x: p.x, y: p.y + arm * sy))
        }
        context.strokePath()
    }
}
