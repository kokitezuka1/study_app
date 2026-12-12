import UIKit

/// 文字を 5×7 の点で描くラベル（LED の表示のような数字・英字）。
/// 表に無い文字（日本語など）はシステムの等幅の文字で描く。読み上げは text（または spokenText）。
final class DotMatrixLabel: UIView {
    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
            updateAccessibility()
        }
    }

    /// 光っている点の色。
    var dotColor: UIColor {
        didSet { setNeedsDisplay() }
    }

    /// 消えている点の色（nil なら描かない）。
    var unlitColor: UIColor? {
        didSet { setNeedsDisplay() }
    }

    /// 点の間隔（文字の大きさの設定で少し大きくなる）。
    var basePitch: CGFloat {
        didSet {
            guard basePitch != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
        }
    }

    var textAlignment: NSTextAlignment = .natural {
        didSet { setNeedsDisplay() }
    }

    /// 読み上げの文（nil なら text）。例: "12" に「12ページ」。
    var spokenText: String? {
        didSet { updateAccessibility() }
    }

    init(pitch: CGFloat = 2, color: UIColor = DotTheme.dotNeutral) {
        basePitch = pitch
        dotColor = color
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (label: DotMatrixLabel, _: UITraitCollection) in
            label.invalidateIntrinsicContentSize()
            label.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 実際の点の間隔（文字を大きくする設定に少しだけ合わせる。最大 1.5 倍）。
    var pitch: CGFloat {
        let scale = UIFontMetrics.default.scaledValue(for: 1, compatibleWith: traitCollection)
        return basePitch * min(max(scale, 1), 1.5)
    }

    /// 表に無い文字を描く文字（点の高さに合う大きさの等幅）。
    private var fallbackFont: UIFont {
        UIFont.monospacedSystemFont(ofSize: max(8, pitch * 7.4), weight: .medium)
    }

    private static func fallbackWidth(_ string: String, font: UIFont) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }

    private func contentWidth() -> CGFloat {
        let font = fallbackFont
        return DotTextLayout.width(of: text, pitch: pitch) { Self.fallbackWidth($0, font: font) }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: ceil(contentWidth()), height: ceil(CGFloat(DotFont.rows) * pitch))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        intrinsicContentSize
    }

    private func updateAccessibility() {
        accessibilityLabel = spokenText ?? text
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), !text.isEmpty else { return }
        let pitch = pitch
        let font = fallbackFont
        let total = contentWidth()
        var x: CGFloat
        switch textAlignment {
        case .center: x = (bounds.width - total) / 2
        case .right: x = bounds.width - total
        default: x = 0
        }
        let height = CGFloat(DotFont.rows) * pitch
        let originY = (bounds.height - height) / 2
        let diameter = pitch * DotTheme.dotRatio
        let inset = (pitch - diameter) / 2
        let lit = CGMutablePath()
        let unlit = CGMutablePath()
        var fallbacks: [(String, CGPoint)] = []

        for (index, piece) in DotTextLayout.pieces(of: text).enumerated() {
            if index > 0 { x += CGFloat(DotTextLayout.gapColumns) * pitch }
            switch piece {
            case .glyph(let character, let first, let columns):
                if let bits = DotFont.bits(for: character) {
                    for row in 0..<DotFont.rows {
                        for column in first..<min(first + columns, DotFont.columns) {
                            let dot = CGRect(
                                x: x + CGFloat(column - first) * pitch + inset,
                                y: originY + CGFloat(row) * pitch + inset,
                                width: diameter, height: diameter
                            )
                            if bits[row][column] {
                                lit.addEllipse(in: dot)
                            } else {
                                unlit.addEllipse(in: dot)
                            }
                        }
                    }
                }
                x += CGFloat(columns) * pitch
            case .fallback(let string):
                let size = (string as NSString).size(withAttributes: [.font: font])
                fallbacks.append((string, CGPoint(x: x, y: originY + (height - size.height) / 2)))
                x += Self.fallbackWidth(string, font: font)
            }
        }

        if let unlitColor {
            context.setFillColor(unlitColor.cgColor)
            context.addPath(unlit)
            context.fillPath()
        }
        context.setFillColor(dotColor.cgColor)
        context.addPath(lit)
        context.fillPath()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: dotColor]
        for (string, point) in fallbacks {
            (string as NSString).draw(at: point, withAttributes: attributes)
        }
    }
}

/// 番号つきの小さな見出し（点の番号 + 名前）。例: 「01 ・ノート」。
final class DotHeadingView: UIView {
    private let numberLabel = DotMatrixLabel(pitch: 1.5, color: DotTheme.textSecondary)
    private let titleLabel = UILabel()

    var number: Int = 1 {
        didSet { numberLabel.text = DotHeading.number(number) }
    }

    var title: String = "" {
        didSet {
            titleLabel.text = title.uppercased()
            accessibilityLabel = title
        }
    }

    init(number: Int = 1, title: String = "") {
        super.init(frame: .zero)
        numberLabel.accessibilityElementsHidden = true
        numberLabel.isAccessibilityElement = false
        titleLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = DotTheme.textSecondary
        titleLabel.isAccessibilityElement = false
        let dot = UILabel()
        dot.text = "・"
        dot.font = titleLabel.font
        dot.textColor = DotTheme.textSecondary
        dot.isAccessibilityElement = false
        let stack = UIStackView(arrangedSubviews: [numberLabel, dot, titleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .header
        // init の中では didSet が呼ばれないので、ここで直接入れる。
        self.number = number
        self.title = title
        numberLabel.text = DotHeading.number(number)
        titleLabel.text = title.uppercased()
        accessibilityLabel = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}
