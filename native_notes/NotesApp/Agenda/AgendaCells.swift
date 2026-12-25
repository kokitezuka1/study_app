import UIKit

/// リマインダーの行と同じ形: 左の丸で完了、真ん中に題と説明、右に開くボタン（任意）。
/// iPhone のように幅がせまい時は、ボタンを文字の下の段に置く。
final class AgendaCheckCell: UITableViewCell {
    static let reuseID = "AgendaCheckCell"

    private let checkButton = UIButton(type: .system)
    private let listView = UIListContentView(configuration: .subtitleCell())
    private let actionButton = LiquidGlass.button(configuration: LiquidGlass.tinted())
    private var onToggle: (@MainActor () -> Void)?
    private var onAction: (@MainActor () -> Void)?
    /// 右のボタンの前に並べる、ほかの開くボタン（ノート・スタサプなど）。
    private let extraStack = UIStackView()
    /// 開くボタンの全部（extraStack と actionButton）。広い時は文字の右、せまい時は文字の下。
    private let buttonRow = UIStackView()
    /// 丸・文字・（広い時は）ボタン。
    private let mainRow = UIStackView()
    /// せまい時にボタンを置く、文字の下の段。
    private let belowRow = UIStackView()

    /// 行の幅がこれより小さければ、ボタンを文字の下に置く。
    /// ボタンは縮まないので、横に並べると文字が残りの幅（iPhone で3〜5文字分）に押し込まれる。
    static let narrowWidth: CGFloat = 480
    private(set) var showsButtonsBelow = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        extraStack.axis = .horizontal
        extraStack.spacing = 6
        extraStack.alignment = .center
        extraStack.setContentHuggingPriority(.required, for: .horizontal)
        extraStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkButton.translatesAutoresizingMaskIntoConstraints = false
        checkButton.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .primaryActionTriggered)
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.configuration?.cornerStyle = .capsule
        actionButton.configuration?.buttonSize = .small
        actionButton.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .primaryActionTriggered)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        listView.translatesAutoresizingMaskIntoConstraints = false

        for view in [extraStack, actionButton] { buttonRow.addArrangedSubview(view) }
        buttonRow.alignment = .center
        buttonRow.spacing = 4
        for view in [checkButton, listView, buttonRow] { mainRow.addArrangedSubview(view) }
        mainRow.alignment = .center
        mainRow.spacing = 4
        // 左は文字の始まりにそろえる（丸44 + 間4 + 文字の余白4）。右の空きは spacer が受け持つ。
        belowRow.isLayoutMarginsRelativeArrangement = true
        belowRow.insetsLayoutMarginsFromSafeArea = false
        belowRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: Self.textLeading, bottom: 12, trailing: 0)
        belowRow.addArrangedSubview(UIView())
        belowRow.isHidden = true

        let stack = UIStackView(arrangedSubviews: [mainRow, belowRow])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            checkButton.widthAnchor.constraint(equalToConstant: 44),
            checkButton.heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        separatorInset = UIEdgeInsets(top: 0, left: 54, bottom: 0, right: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let textLeading: CGFloat = 52

    /// 表が行の高さを決める時に、行の幅が分かる。そこでボタンの置き場所も決める（回転や画面の分割でも呼ばれる）。
    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
        verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
        if targetSize.width > 0 { placeButtons(width: targetSize.width) }
        return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontalFittingPriority,
                                             verticalFittingPriority: verticalFittingPriority)
    }

    private func placeButtons(width: CGFloat) {
        let hasButtons = !extraStack.isHidden || !actionButton.isHidden
        let below = hasButtons && width < Self.narrowWidth
        if below != showsButtonsBelow {
            showsButtonsBelow = below
            if below {
                belowRow.insertArrangedSubview(buttonRow, at: 0)
            } else {
                mainRow.addArrangedSubview(buttonRow)
            }
            belowRow.isHidden = !below
        }
        buttonRow.isHidden = !hasButtons
        setButtonAxis(.horizontal)
        // 大きな文字の設定などで横に入りきらなければ、ボタンを縦に並べる。
        if below {
            let room = width - 6 - Self.textLeading - contentView.layoutMargins.right
            if buttonRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width > room { setButtonAxis(.vertical) }
        }
    }

    private func setButtonAxis(_ axis: NSLayoutConstraint.Axis) {
        for stack in [buttonRow, extraStack] where stack.axis != axis {
            stack.axis = axis
            stack.alignment = axis == .vertical ? .leading : .center
        }
    }

    struct Model {
        var title: String
        var detail: String?
        var detailColor: UIColor = .secondaryLabel
        var checked: Bool
        /// 自分では外せない完了（スタサプで確認済みなど）。
        var locked = false
        var tint: UIColor = .tintColor
        var prominent = false
        var actionTitle: String?
        var actionSymbol: String?
        var actionTint: UIColor = .tintColor
        /// 右のボタンの前に並べる、ほかの開くボタン。
        var extras: [Extra] = []
    }

    /// ほかの開くボタン（カードのボタンと同じ見た目）。
    struct Extra {
        var title: String
        var symbol: String
        var tint: UIColor = .tintColor
        var open: @MainActor () -> Void
    }

    func configure(_ m: Model, onToggle: (@MainActor () -> Void)?, onAction: (@MainActor () -> Void)? = nil) {
        self.onToggle = onToggle
        self.onAction = onAction
        let symbol = m.checked ? "checkmark.circle.fill" : "circle"
        let size: CGFloat = m.prominent ? 28 : 22
        checkButton.setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular)),
            for: .normal
        )
        checkButton.tintColor = m.checked ? m.tint : .tertiaryLabel
        checkButton.isEnabled = !m.locked && onToggle != nil
        checkButton.accessibilityLabel = m.checked ? "完了" : "未完了"
        checkButton.accessibilityHint = m.locked ? nil : "切り替える"

        var config = UIListContentConfiguration.subtitleCell()
        let font = UIFont.preferredFont(forTextStyle: m.prominent ? .title3 : .body)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
        if m.checked && !m.locked {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.foregroundColor] = UIColor.secondaryLabel
        } else if m.locked {
            attrs[.foregroundColor] = UIColor.secondaryLabel
        }
        config.attributedText = NSAttributedString(string: m.title, attributes: attrs)
        config.secondaryText = m.detail
        config.secondaryTextProperties.color = m.detailColor
        config.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        config.textToSecondaryTextVerticalPadding = 3
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 4, bottom: 10, trailing: 4)
        listView.configuration = config

        if let title = m.actionTitle {
            actionButton.isHidden = false
            actionButton.configuration?.title = title
            actionButton.configuration?.image = m.actionSymbol.flatMap { UIImage(systemName: $0) }
            actionButton.configuration?.imagePadding = 4
            actionButton.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
            actionButton.tintColor = m.actionTint
        } else {
            actionButton.isHidden = true
        }

        for view in extraStack.arrangedSubviews { view.removeFromSuperview() }
        for extra in m.extras {
            var c = LiquidGlass.tinted()
            c.title = extra.title
            c.image = UIImage(systemName: extra.symbol)
            c.imagePadding = 4
            c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
            c.cornerStyle = .capsule
            c.buttonSize = .small
            let open = extra.open
            let button = LiquidGlass.button(configuration: c, primaryAction: UIAction { _ in open() })
            button.tintColor = extra.tint
            button.accessibilityLabel = extra.title
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            extraStack.addArrangedSubview(button)
        }
        extraStack.isHidden = m.extras.isEmpty
    }
}

/// 朝のまとめの1枚（今日の一言と、記号つきの短い行）。
final class MorningSummaryCell: UITableViewCell {
    static let reuseID = "MorningSummaryCell"
    private let stack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let m = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: m.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: m.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func color(_ tone: MorningSummary.Tone) -> UIColor {
        switch tone {
        case .normal: .secondaryLabel
        case .good: .systemOrange
        case .warning: .systemOrange
        case .alert: .systemRed
        }
    }

    func configure(_ summary: MorningSummary) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !summary.headline.isEmpty {
            let label = UILabel()
            label.text = summary.headline
            label.numberOfLines = 0
            label.font = UIFontMetrics(forTextStyle: .title3)
                .scaledFont(for: .systemFont(ofSize: 20, weight: .bold))
            label.adjustsFontForContentSizeCategory = true
            stack.addArrangedSubview(label)
        }
        for line in summary.lines {
            let image = UIImageView(image: UIImage(systemName: line.symbol))
            image.tintColor = Self.color(line.tone)
            image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
            image.setContentHuggingPriority(.required, for: .horizontal)
            image.widthAnchor.constraint(equalToConstant: 22).isActive = true
            image.contentMode = .center
            let label = UILabel()
            label.text = line.text
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.adjustsFontForContentSizeCategory = true
            let row = UIStackView(arrangedSubviews: [image, label])
            row.spacing = 8
            row.alignment = .firstBaseline
            stack.addArrangedSubview(row)
        }
    }
}

/// 進み具合の輪（割合と、真ん中の文字）。
final class ProgressRingView: UIView {
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let label = UILabel()

    var progress: Double = 0 { didSet { setNeedsLayout() } }
    var text: String? {
        get { label.text }
        set { label.text = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.fillColor = UIColor.clear.cgColor
        ring.fillColor = UIColor.clear.cgColor
        ring.lineCap = .round
        layer.addSublayer(track)
        layer.addSublayer(ring)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let line: CGFloat = max(3, bounds.width * 0.1)
        let rect = bounds.insetBy(dx: line / 2, dy: line / 2)
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY), radius: rect.width / 2,
                                startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true)
        track.path = path.cgPath
        ring.path = path.cgPath
        track.lineWidth = line
        ring.lineWidth = line
        track.strokeColor = UIColor.tertiarySystemFill.cgColor
        ring.strokeColor = tintColor.cgColor
        ring.strokeEnd = CGFloat(min(max(progress, 0), 1))
        label.frame = bounds.insetBy(dx: line + 2, dy: line + 2)
        accessibilityValue = "\(Int((progress * 100).rounded()))%"
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }
}

/// 下に少し出る「元に戻す」（Flutter の SnackBar の代わり）。⌘Z・シェイクでも戻せるよう undoManager にも積む。
@MainActor
enum UndoToast {
    static func show(in host: UIViewController, message: String, undo: @escaping @MainActor @Sendable () -> Void) {
        host.undoManager?.registerUndo(withTarget: host) { _ in MainActor.assumeIsolated { undo() } }
        host.undoManager?.setActionName(message)

        let root: UIView = host.navigationController?.view ?? host.view
        root.viewWithTag(Self.tag)?.removeFromSuperview()

        var config = LiquidGlass.filled()
        config.baseBackgroundColor = .secondarySystemBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.title = message
        config.subtitle = nil
        config.image = UIImage(systemName: "arrow.uturn.backward")
        config.imagePlacement = .trailing
        config.imagePadding = 8
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        config.titleLineBreakMode = .byTruncatingMiddle
        let button = LiquidGlass.button(configuration: config)
        button.tag = Self.tag
        button.accessibilityLabel = "\(message)。元に戻す"
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.15
        button.layer.shadowRadius = 12
        button.layer.shadowOffset = CGSize(width: 0, height: 4)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addAction(UIAction { [weak button] _ in
            undo()
            button?.removeFromSuperview()
        }, for: .primaryActionTriggered)
        root.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            button.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            button.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        button.alpha = 0
        UIView.animate(withDuration: 0.25) { button.alpha = 1 }
        Task { @MainActor [weak button] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let button else { return }
            UIView.animate(withDuration: 0.25, animations: { button.alpha = 0 }) { _ in button.removeFromSuperview() }
        }
    }

    private static let tag = 0x5A5A
}

/// 予定のまとまりの記号と色（今のアプリと同じ割り当て）。
enum AgendaStyle {
    static func blockSymbol(_ kind: String) -> String {
        switch kind {
        case "morning": "sunrise.fill"
        case "commute": "tram.fill"
        case "class": "book.fill"
        case "break": "cart.fill"
        case "after_school": "music.note"
        case "home": "house.fill"
        case "night": "moon.fill"
        case "must": "exclamationmark.circle.fill"
        case "should": "circle.hexagongrid.fill"
        case "extra": "sparkles"
        default: "clock.fill"
        }
    }

    /// 最優先は赤、できれば今日は青、余裕があれば緑。
    static func blockColor(_ kind: String) -> UIColor {
        switch kind {
        case "must": .systemRed
        case "should": .systemBlue
        case "extra": .systemGreen
        default: .tintColor
        }
    }

    /// 色だけに頼らない配色（完了=青 / 途中=黄 / 未=赤紫 / 不明=灰。Okabe-Ito をもとに）。
    static func sapuriColor(_ s: SapuriStatus) -> UIColor {
        func dyn(_ light: UInt32, _ dark: UInt32) -> UIColor {
            UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
        }
        switch s {
        case .done: return dyn(0x0072B2, 0x63B3F0)
        case .part: return dyn(0xB98300, 0xF0C050)
        case .todo: return dyn(0xB04A82, 0xE59AC4)
        case .unknown: return dyn(0x6B7B82, 0x98A6AB)
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
