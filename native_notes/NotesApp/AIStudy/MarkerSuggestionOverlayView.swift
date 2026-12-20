import UIKit

/// AI の暗記マーカーの候補を、ページの上に点線の枠で出す層（今のアプリのページ上の候補表示）。
/// 枠ごとに ✓（採用）と ✕（不採用）。ページの枠（PageCanvasView）と同じ大きさで重ねる。
/// 座標はページの画像座標で持ち、表示のときにこの層の幅 ÷ 画像の幅で拡大縮小する。
@MainActor
final class MarkerSuggestionOverlayView: UIView {
    var onAccept: ((MarkerSuggestion) -> Void)?
    var onReject: ((MarkerSuggestion) -> Void)?

    /// ページの画像の大きさ（StudyPage の imageWidth・imageHeight）。
    var imageSize: CGSize = CGSize(width: 1, height: 1) { didSet { setNeedsLayout() } }
    var suggestions: [MarkerSuggestion] = [] { didSet { rebuild() } }

    private var boxes: [String: SuggestionBox] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 枠の外のタッチは下のページへ通す。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    private func rebuild() {
        let ids = Set(suggestions.map(\.id))
        for (id, box) in boxes where !ids.contains(id) {
            box.removeFromSuperview()
            boxes[id] = nil
        }
        for s in suggestions where boxes[s.id] == nil {
            let box = SuggestionBox(suggestion: s)
            box.onAccept = { [weak self] in self?.onAccept?(s) }
            box.onReject = { [weak self] in self?.onReject?(s) }
            addSubview(box)
            boxes[s.id] = box
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard imageSize.width > 0 else { return }
        let scale = bounds.width / imageSize.width
        for s in suggestions {
            boxes[s.id]?.frame = CGRect(x: s.rect.minX * scale, y: s.rect.minY * scale,
                                        width: s.rect.width * scale, height: s.rect.height * scale)
        }
    }
}

/// 候補1つの枠（点線）と、上に出す ✓ ✕ のボタン。
@MainActor
private final class SuggestionBox: UIView {
    var onAccept: (() -> Void)?
    var onReject: (() -> Void)?
    private let border = CAShapeLayer()
    private let buttons = UIStackView()

    init(suggestion: MarkerSuggestion) {
        super.init(frame: .zero)
        let tint: UIColor = suggestion.priority == 1 ? .systemOrange : .systemBlue
        border.fillColor = tint.withAlphaComponent(0.12).cgColor
        border.strokeColor = tint.cgColor
        border.lineWidth = 1.5
        border.lineDashPattern = [5, 3]
        layer.addSublayer(border)

        for (symbol, color, label, accept) in [("checkmark.circle.fill", UIColor.systemGreen, "採用", true),
                                               ("xmark.circle.fill", UIColor.systemGray, "不採用", false)] {
            var config = LiquidGlass.plain()
            config.image = UIImage(systemName: symbol)
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20)
            config.baseForegroundColor = color
            config.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
            let button = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in
                if accept { self?.onAccept?() } else { self?.onReject?() }
            })
            button.backgroundColor = .systemBackground
            button.layer.cornerRadius = 13
            button.accessibilityLabel = suggestion.text.isEmpty ? label : "「\(suggestion.text)」を\(label)"
            buttons.addArrangedSubview(button)
        }
        buttons.spacing = 4
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        NSLayoutConstraint.activate([
            buttons.bottomAnchor.constraint(equalTo: topAnchor, constant: -2),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        if !suggestion.reason.isEmpty {
            // ポインタを合わせると、AI が選んだ理由が出る。
            addInteraction(UIToolTipInteraction(defaultToolTip: suggestion.reason))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        border.frame = bounds
        border.path = UIBezierPath(roundedRect: bounds, cornerRadius: 4).cgPath
    }

    /// ボタンは枠の外（上）にあるので、そこへのタッチも受ける。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return buttons.frame.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for button in buttons.arrangedSubviews {
            let p = button.convert(point, from: self)
            if button.point(inside: p, with: event) { return button.hitTest(p, with: event) ?? button }
        }
        // 枠そのものはページの操作を邪魔しない。
        return nil
    }
}

/// 候補があるときに、ページの上の方に出す帯（「候補 N件・✓で採用 ✕で不採用」「すべて採用」「やめる」）。
/// 調べている間は「Claudeが暗記する箇所を選んでいます…」。
@MainActor
final class MarkerSuggestionBar: UIView {
    var onAcceptAll: (() -> Void)?
    var onCancel: (() -> Void)?

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
    private let acceptAll = LiquidGlass.button(configuration: LiquidGlass.borderedProminent())
    private let cancel = LiquidGlass.button(configuration: LiquidGlass.plain())

    override init(frame: CGRect) {
        super.init(frame: frame)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blur.layer.cornerRadius = 14
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)

        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        var all = LiquidGlass.borderedProminent()
        all.title = "すべて採用"
        all.buttonSize = .small
        all.cornerStyle = .capsule
        acceptAll.configuration = all
        acceptAll.addAction(UIAction { [weak self] _ in self?.onAcceptAll?() }, for: .primaryActionTriggered)
        var stop = LiquidGlass.plain()
        stop.image = UIImage(systemName: "xmark")
        stop.buttonSize = .small
        cancel.configuration = stop
        cancel.accessibilityLabel = "候補を閉じる"
        cancel.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .primaryActionTriggered)

        let icon = UIImageView(image: UIImage(systemName: "highlighter"))
        icon.tintColor = .secondaryLabel
        let row = UIStackView(arrangedSubviews: [spinner, icon, label, acceptAll, cancel])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -8),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
        showLoading()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showLoading() {
        spinner.startAnimating()
        spinner.isHidden = false
        label.text = "Claudeが暗記する箇所を選んでいます…"
        acceptAll.isHidden = true
    }

    func show(count: Int) {
        spinner.stopAnimating()
        spinner.isHidden = true
        label.text = "候補 \(count)件・✓で採用 ✕で不採用"
        acceptAll.isHidden = count == 0
    }
}
