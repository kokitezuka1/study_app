import UIKit

// ホーム（最初のページ）の面を、iPadOS 26 の Liquid Glass（システムのガラスの面）にする（12/20 の頼み）。
// iPadOS 26 より前・Mac では今までの塗りの面のまま。
@MainActor
enum LiquidGlass {
    /// この端末でガラスの面を使えるか。
    static var isAvailable: Bool {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    /// ガラスの効果（iPadOS 26）。使えない端末では、今までのすりガラス（fallback）。
    static func effect(interactive: Bool = false, fallback: UIBlurEffect.Style = .systemThickMaterial) -> UIVisualEffect {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = interactive
            return effect
        }
        #endif
        return UIBlurEffect(style: fallback)
    }

    /// 今の見た目の設定（文字・絵・色・余白）を、バーのボタンと同じシステムのガラスのボタンに移す（iPadOS 26）。
    /// prominent は色の付いたガラス（元の塗りの色をガラスの色にする）。使えない端末ではそのまま返す。
    static func glassButton(_ config: UIButton.Configuration, prominent: Bool) -> UIButton.Configuration {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            var glass: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
            glass.title = config.title
            glass.subtitle = config.subtitle
            glass.image = config.image
            glass.imagePlacement = config.imagePlacement
            glass.imagePadding = config.imagePadding
            glass.preferredSymbolConfigurationForImage = config.preferredSymbolConfigurationForImage
            glass.titleTextAttributesTransformer = config.titleTextAttributesTransformer
            glass.contentInsets = config.contentInsets
            glass.baseForegroundColor = config.baseForegroundColor
            if prominent { glass.baseBackgroundColor = config.baseBackgroundColor }
            return glass
        }
        #endif
        return config
    }

    // MARK: アプリのボタンの形（12/21「アプリ内のボタンは基本的に全て liquid glass に」）
    // iPadOS 26 では、どのボタンもバーのボタンと同じシステムのガラスのボタン（.glass / .prominentGlass）にする。
    // それより前の端末では、今までの形のまま。塗りのボタン（filled・borderedProminent）は色の付いたガラスになる
    // （baseBackgroundColor がガラスの色になる）。

    static func filled() -> UIButton.Configuration { glassOr(.filled(), prominent: true) }
    static func borderedProminent() -> UIButton.Configuration { glassOr(.borderedProminent(), prominent: true) }
    static func tinted() -> UIButton.Configuration { glassOr(.tinted(), prominent: false) }
    static func gray() -> UIButton.Configuration { glassOr(.gray(), prominent: false) }
    static func bordered() -> UIButton.Configuration { glassOr(.bordered(), prominent: false) }
    static func borderedTinted() -> UIButton.Configuration { glassOr(.borderedTinted(), prominent: false) }
    static func borderless() -> UIButton.Configuration { glassOr(.borderless(), prominent: false) }
    static func plain() -> UIButton.Configuration { glassOr(.plain(), prominent: false) }

    /// ボタンを作る（UIButton(configuration:) の代わり）。Apple Pencil を近づけた時や、ポインタを載せた時に、
    /// システムのガラスのボタンと同じく、ふわっと浮く（12/21「ペンをかざしたらふわってなるやつがない」）。
    static func button(configuration: UIButton.Configuration, primaryAction: UIAction? = nil) -> UIButton {
        let button = UIButton(configuration: configuration, primaryAction: primaryAction)
        addHover(to: button, capsule: true)
        return button
    }

    /// Apple Pencil・ポインタを近づけた時に浮く動きを付ける（押せる板・タイルにも使う）。
    static func addHover(to view: UIView, capsule: Bool = false) {
        view.hoverStyle = UIHoverStyle(effect: UIHoverLiftEffect(), shape: capsule ? .capsule : nil)
    }

    /// 昔の作り方のボタン（setImage・setTitle で作った UIButton(type: .system)）を、ガラスのボタンにする。
    /// 絵と文字を移す。image を渡せばその絵にする（丸の中の矢印など、ガラスの上では丸の要らない絵）。
    static func adopt(_ button: UIButton, prominent: Bool = false, image: UIImage? = nil) {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
            config.image = image ?? button.image(for: .normal)
            config.title = button.title(for: .normal)
            config.cornerStyle = .capsule
            button.configuration = config
        }
        #endif
        addHover(to: button, capsule: true)
    }

    private static func glassOr(_ old: UIButton.Configuration, prominent: Bool) -> UIButton.Configuration {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return prominent ? .prominentGlass() : .glass() }
        #endif
        return old
    }

    /// ボタンの形（iPadOS 26 は目立つガラスのボタン、それより前は今までの塗りのボタン）。
    static func prominentButton() -> UIButton.Configuration {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return .prominentGlass() }
        #endif
        return .filled()
    }

    /// ガラスの形（角丸）。バーのボタンと同じく、システムの角の決め方（cornerConfiguration）で丸める。
    /// layer.cornerRadius と clipsToBounds で切り抜くと、ガラスの縁の光り方・透け方がバーのボタンと違って見えていた。
    static func shape(_ view: UIView, cornerRadius: CGFloat) {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            view.layer.cornerRadius = 0
            view.clipsToBounds = false
            view.cornerConfiguration = .corners(radius: .fixed(cornerRadius))
            return
        }
        #endif
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
    }

    /// 板・タイル・行のガラス（アプリの全部の画面で同じもの。12/21「統一感」）。使えない時は nil。
    /// バーのボタンと同じくらい明るく見えるよう、ダークの時だけ白を少し混ぜる（12/21「両方」）。
    static func panelEffect(interactive: Bool = false) -> UIVisualEffect? {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.tintColor = UIColor { trait in
                trait.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12) : .clear
            }
            effect.isInteractive = interactive
            return effect
        }
        #endif
        return nil
    }

    /// ガラスの面（角丸）。使えない時は nil。
    static func makeView(cornerRadius: CGFloat, interactive: Bool = false) -> UIVisualEffectView? {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.tintColor = UIColor { trait in
                trait.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12) : .clear
            }
            effect.isInteractive = interactive
            let view = UIVisualEffectView(effect: effect)
            view.isUserInteractionEnabled = false
            shape(view, cornerRadius: cornerRadius)
            return view
        }
        #endif
        return nil
    }
}

/// アプリの画面に、ホームと同じ背景とガラスの行を付ける共通の部品（12/21「デザインには統一感を」）。
/// 左の欄から開く画面（今日の予定・秘書・問題・問題の箱・カード・受講予定表・今朝の音声）とホームが同じ書き方を使う。
/// 背景 = LiquidBackdropView（色のにじみ）、板・行 = LiquidGlass.panelEffect / makeView。
@MainActor
enum GlassScreen {
    /// 一覧（表・コレクション）の後ろに、ホームと同じ背景を敷く。
    static func applyBackground(_ scrollView: UIScrollView) {
        guard LiquidGlass.isAvailable else { return }
        scrollView.backgroundColor = .clear
        if let table = scrollView as? UITableView {
            table.backgroundView = LiquidBackdropView(dark: true)
        } else if let collection = scrollView as? UICollectionView {
            collection.backgroundView = LiquidBackdropView(dark: true)
        }
        softenEdges(scrollView)
    }

    /// 上と下の端を、ぼかして消えていく端（soft）にする。iPad では下の端が「固い」端になり、
    /// 一覧が下で真っすぐ切れて暗い帯が出ていた（12/22「上と下に細い切れた線」）。
    static func softenEdges(_ scrollView: UIScrollView) {
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.style = .soft
            scrollView.bottomEdgeEffect.style = .soft
        }
        #endif
    }

    /// ふつうの画面の後ろに、ホームと同じ背景を敷く（いちばん後ろに置く）。
    static func applyBackground(_ view: UIView) {
        guard LiquidGlass.isAvailable else { return }
        view.backgroundColor = .clear
        let backdrop = LiquidBackdropView(dark: true)
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(backdrop, at: 0)
    }

    /// 表の行を、ホームの板と同じガラスにする（まとまりの角の丸めはシステムのまま）。willDisplay から呼ぶ。
    static func styleCell(_ cell: UITableViewCell) {
        guard let effect = LiquidGlass.panelEffect() else { return }
        var background = UIBackgroundConfiguration.listGroupedCell()
        background.backgroundColor = .clear
        background.visualEffect = effect
        cell.backgroundConfiguration = background
    }
}

/// ホームの後ろに敷く、ゆっくり動く色のにじみ（ガラスの面が「透けて曲がる」のが見えるように）。
/// 真っ黒・真っ白の上ではガラスの面がほとんど見えないため（12/20「最初のページを liquid に」）。
/// 色はアプリの落ち着いた色（セージ・スレート・琥珀）を薄く。動きは「視差効果を減らす」設定では止める。
@MainActor
final class LiquidBackdropView: UIView {
    private let base = UIView()
    private var blobs: [CAGradientLayer] = []
    private let colors: [UIColor] = [
        UIColor(red: 0.55, green: 0.70, blue: 0.60, alpha: 1),   // セージ
        UIColor(red: 0.45, green: 0.55, blue: 0.75, alpha: 1),   // スレート
        UIColor(red: 0.90, green: 0.68, blue: 0.40, alpha: 1),   // 琥珀
    ]

    /// dark は昔の呼び方の名残で、使わない（今は画面のライト・ダークに自分で合わせる。12/21「統一感」）。
    init(dark: Bool = true) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        // ダークの地は、真っ黒より少し明るく（ガラスが暗い板に見えないように）。
        base.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1) : .systemBackground
        }
        addSubview(base)
        for _ in colors {
            let blob = CAGradientLayer()
            blob.type = .radial
            blob.startPoint = CGPoint(x: 0.5, y: 0.5)
            blob.endPoint = CGPoint(x: 1, y: 1)
            layer.addSublayer(blob)
            blobs.append(blob)
        }
        applyColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LiquidBackdropView, _: UITraitCollection) in
            view.applyColors()
        }
    }

    /// にじみの濃さ（ダーク 0.62・ライト 0.45。12/21 に強めた）。
    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (blob, color) in zip(blobs, colors) {
            blob.colors = [color.withAlphaComponent(dark ? 0.62 : 0.45).cgColor, color.withAlphaComponent(0).cgColor]
        }
        CATransaction.commit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func layoutSubviews() {
        super.layoutSubviews()
        base.frame = bounds
        let size = max(bounds.width, bounds.height) * 0.95
        let spots = [CGPoint(x: 0.15, y: 0.10), CGPoint(x: 0.85, y: 0.35), CGPoint(x: 0.35, y: 0.80)]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (blob, spot) in zip(blobs, spots) {
            blob.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            blob.position = CGPoint(x: bounds.width * spot.x, y: bounds.height * spot.y)
        }
        CATransaction.commit()
        startDrifting()
    }

    private var drifting = false

    /// ゆっくり漂わせる（20〜30秒で行って戻る）。
    private func startDrifting() {
        guard !drifting, bounds.width > 0, !UIAccessibility.isReduceMotionEnabled else { return }
        drifting = true
        for (index, blob) in blobs.enumerated() {
            let move = CABasicAnimation(keyPath: "position")
            let dx = bounds.width * (index.isMultiple(of: 2) ? 0.12 : -0.10)
            let dy = bounds.height * (index == 1 ? 0.10 : -0.08)
            move.toValue = NSValue(cgPoint: CGPoint(x: blob.position.x + dx, y: blob.position.y + dy))
            move.duration = 22 + Double(index) * 4
            move.autoreverses = true
            move.repeatCount = .infinity
            move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blob.add(move, forKey: "drift")
        }
    }
}
