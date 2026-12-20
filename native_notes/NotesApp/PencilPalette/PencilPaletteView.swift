import UIKit

/// Apple Pencil を握ったときに、ペン先の近くに出る道具のパレット（メモ・フリーボードのツールパレットに寄せた見た目）。
/// すりガラスの角丸（1列なら両端が丸いカプセル）に、44pt の押せる所を並べる。今の道具は色付きの丸で示す。
@MainActor
final class PencilPaletteView: UIView {
    /// パレットの項目。
    enum Item: Equatable {
        case undo, redo
        case pen(String)
        case eraser, lasso, marker, text
        case circleAsk
    }

    /// 出す中身（エディタの今の状態から作る）。
    struct Content: Equatable {
        var mode: PencilPaletteMode
        var pens: [PencilPenItem]
        var currentTool: PencilToolID
        var markerColor: Int
        var canUndo: Bool
        var canRedo: Bool
        var canCircleAsk: Bool
        var inkAttributes: PencilInkAttributes?
    }

    static let buttonSide: CGFloat = 44
    static let padding: CGFloat = 6
    static let spacing: CGFloat = 2

    /// 項目を選んだ時（パレットを閉じるのは controller）。
    var onSelect: ((Item) -> Void)?
    /// 太さ・濃さを変えた時（動かしている間ずっと。パレットは閉じない）。
    var onSizeChange: ((Double) -> Void)?
    var onOpacityChange: ((Double) -> Void)?
    /// VoiceOver の「戻る」（2本指の Z）。
    var onEscape: (() -> Void)?

    private(set) var content: Content
    private let effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let rows = UIStackView()
    private var buttons: [(item: Item, button: UIButton)] = []
    private var sizeSlider: UISlider?
    private var opacitySlider: UISlider?
    private var sizeLabel: UILabel?
    private var opacityLabel: UILabel?

    /// maxWidth: 1列で入らなければ2列にする幅（出す範囲の幅）。
    init(content: Content, maxWidth: CGFloat) {
        self.content = content
        super.init(frame: .zero)
        configureChrome()
        build(maxWidth: maxWidth)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    // MARK: 見た目

    private func configureChrome() {
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)

        effectView.translatesAutoresizingMaskIntoConstraints = false
        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        effectView.layer.borderWidth = 0.5
        effectView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        addSubview(effectView)

        rows.axis = .vertical
        rows.alignment = .center
        rows.spacing = 4
        rows.translatesAutoresizingMaskIntoConstraints = false
        effectView.contentView.addSubview(rows)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor, constant: Self.padding + 4),
            rows.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor, constant: -(Self.padding + 4)),
            rows.topAnchor.constraint(equalTo: effectView.contentView.topAnchor, constant: Self.padding),
            rows.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor, constant: -Self.padding),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PencilPaletteView, _: UITraitCollection) in
            view.effectView.layer.borderColor = UIColor.separator.resolvedColor(with: view.traitCollection).cgColor
            view.refreshPenImages()
        }

        isAccessibilityElement = false
        accessibilityViewIsModal = true
        accessibilityLabel = "道具のパレット"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 1列ならカプセル、2列以上なら角丸の四角。
        let radius = min(bounds.height / 2, Self.buttonSide / 2 + Self.padding)
        effectView.layer.cornerRadius = radius
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }

    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }

    /// 中身に合う大きさ。
    func fittingSize() -> CGSize {
        systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }

    // MARK: 組み立て

    private func build(maxWidth: CGFloat) {
        let penViews: [UIView] = content.pens.map { penButton($0) }
        switch content.mode {
        case .full:
            let undoViews: [UIView] = [toolButton(.undo), toolButton(.redo)]
            var toolViews: [UIView] = [toolButton(.eraser), toolButton(.lasso), toolButton(.marker), toolButton(.text)]
            if content.canCircleAsk { toolViews.append(separator()); toolViews.append(toolButton(.circleAsk)) }
            var single: [UIView] = undoViews + [separator()]
            if !penViews.isEmpty { single += penViews + [separator()] }
            single += toolViews
            let singleRow = row(single)
            let width = singleRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + (Self.padding + 4) * 2
            if PencilPalettePlacement.needsTwoRows(singleRowWidth: width, bounds: CGRect(x: 0, y: 0, width: maxWidth, height: 1)) {
                // 1列に入らない（狭い画面・Split View）: 上に道具、下にペン。
                for view in single { view.removeFromSuperview() }
                rows.addArrangedSubview(row(undoViews + [separator()] + toolViews))
                if !penViews.isEmpty { rows.addArrangedSubview(row(penViews)) }
            } else {
                rows.addArrangedSubview(singleRow)
            }
        case .colors:
            rows.addArrangedSubview(row(penViews.isEmpty ? [toolButton(.eraser) as UIView] : penViews))
        case .inkAttributes:
            if !penViews.isEmpty { rows.addArrangedSubview(row(penViews)) }
            if let attributes = content.inkAttributes {
                rows.addArrangedSubview(sizeRow(attributes))
                if attributes.hasOpacity { rows.addArrangedSubview(opacityRow(attributes)) }
            }
        }
        refreshSelection()
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Self.spacing
        return stack
    }

    private func separator() -> UIView {
        let line = UIView()
        line.backgroundColor = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: 1),
            line.heightAnchor.constraint(equalToConstant: 24),
        ])
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 9),
            holder.heightAnchor.constraint(equalToConstant: Self.buttonSide),
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        holder.isAccessibilityElement = false
        return holder
    }

    private func baseButton(_ item: Item) -> UIButton {
        var config = UIButton.Configuration.plain()  // パレットの中の道具（ガラスの板の上の印）はガラスにしない
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        config.baseForegroundColor = .label
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        let button = LiquidGlass.button(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonSide),
            button.heightAnchor.constraint(equalToConstant: Self.buttonSide),
        ])
        button.isPointerInteractionEnabled = true
        button.addAction(UIAction { [weak self] _ in self?.onSelect?(item) }, for: .primaryActionTriggered)
        buttons.append((item, button))
        return button
    }

    private func toolButton(_ item: Item) -> UIButton {
        let button = baseButton(item)
        let (symbol, label) = Self.symbolAndLabel(item)
        button.configuration?.image = Self.image(symbol)
        button.accessibilityLabel = label
        switch item {
        case .undo:
            button.isEnabled = content.canUndo
        case .redo:
            button.isEnabled = content.canRedo
        case .marker:
            button.configuration?.baseForegroundColor = Self.tint(forInk: content.markerColor)
        default:
            break
        }
        return button
    }

    private func penButton(_ pen: PencilPenItem) -> UIButton {
        let button = baseButton(.pen(pen.id))
        button.configuration?.image = Self.penImage(pen, traits: traitCollection)
        button.accessibilityLabel = pen.name
        button.accessibilityValue = Self.colorDescription(pen.color)
        return button
    }

    // MARK: 太さ・濃さ

    private func sizeRow(_ attributes: PencilInkAttributes) -> UIView {
        let slider = UISlider()
        slider.minimumValue = PenSettingsViewController.sliderRange.lowerBound
        slider.maximumValue = PenSettingsViewController.sliderRange.upperBound
        slider.value = Float(PenSettingsViewController.sliderValue(forSize: attributes.size))
        slider.minimumValueImage = UIImage(systemName: "line.diagonal",
                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .ultraLight))
        slider.maximumValueImage = UIImage(systemName: "line.diagonal",
                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .black))
        slider.minimumTrackTintColor = Self.tint(forInk: attributes.color)
        slider.accessibilityLabel = "太さ"
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        slider.addAction(UIAction { [weak self, weak slider] _ in
            guard let self, let slider else { return }
            let size = PenSettingsViewController.size(forSliderValue: Double(slider.value))
            self.sizeLabel?.text = PenToolbox.format(size)
            self.onSizeChange?(size)
        }, for: .valueChanged)
        sizeSlider = slider

        let label = valueLabel(PenToolbox.format(attributes.size))
        sizeLabel = label

        var views: [UIView] = [slider, label]
        if !attributes.presetSizes.isEmpty {
            views.append(separator())
            for size in attributes.presetSizes.prefix(3) {
                views.append(presetSizeButton(size, color: attributes.color))
            }
        }
        return row(views)
    }

    private func opacityRow(_ attributes: PencilInkAttributes) -> UIView {
        let slider = UISlider()
        slider.minimumValue = Float(PenSettings.minOpacity)
        slider.maximumValue = 1
        slider.value = Float(attributes.opacity)
        slider.minimumValueImage = UIImage(systemName: "circle.dotted")
        slider.maximumValueImage = UIImage(systemName: "circle.fill")
        slider.minimumTrackTintColor = Self.tint(forInk: attributes.color)
        slider.accessibilityLabel = "濃さ"
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        slider.addAction(UIAction { [weak self, weak slider] _ in
            guard let self, let slider else { return }
            let opacity = (Double(slider.value) * 20).rounded() / 20
            self.opacityLabel?.text = Self.percent(opacity)
            self.onOpacityChange?(opacity)
        }, for: .valueChanged)
        opacitySlider = slider

        let label = valueLabel(Self.percent(attributes.opacity))
        opacityLabel = label
        return row([slider, label])
    }

    private func valueLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        label.textAlignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 40).isActive = true
        label.isAccessibilityElement = false
        return label
    }

    /// よく使う太さのボタン（太さに合わせた丸）。押すとその太さにして、スライダーも動かす。パレットは閉じない。
    private func presetSizeButton(_ size: Double, color: Int) -> UIButton {
        var config = UIButton.Configuration.plain()  // パレットの中の太さの丸はガラスにしない
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        let diameter = CGFloat(min(max(size.squareRoot() * 4, 4), 22))
        config.image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in
            Self.solid(color).setFill()
            UIBezierPath(ovalIn: CGRect(x: 12 - diameter / 2, y: 12 - diameter / 2, width: diameter, height: diameter)).fill()
        }.withRenderingMode(.alwaysOriginal)
        let button = LiquidGlass.button(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonSide),
            button.heightAnchor.constraint(equalToConstant: Self.buttonSide),
        ])
        button.accessibilityLabel = "太さ \(PenToolbox.format(size))"
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.sizeSlider?.setValue(Float(PenSettingsViewController.sliderValue(forSize: size)), animated: true)
            self.sizeLabel?.text = PenToolbox.format(size)
            self.onSizeChange?(size)
        }, for: .primaryActionTriggered)
        return button
    }

    // MARK: 選んでいる道具

    private func refreshSelection() {
        for (item, button) in buttons {
            let selected = Self.isSelected(item, current: content.currentTool)
            button.configuration?.background.backgroundColor = selected ? UIColor.tintColor.withAlphaComponent(0.18) : .clear
            // 記号の道具は、選んでいる時にアクセントの色。ペンの丸と暗記マーカーは自分の色のまま。
            switch item {
            case .eraser, .lasso, .text:
                button.configuration?.baseForegroundColor = selected ? .tintColor : .label
            default:
                break
            }
            if selected {
                button.accessibilityTraits.insert(.selected)
            } else {
                button.accessibilityTraits.remove(.selected)
            }
        }
    }

    private func refreshPenImages() {
        for (item, button) in buttons {
            guard case .pen(let id) = item, let pen = content.pens.first(where: { $0.id == id }) else { continue }
            button.configuration?.image = Self.penImage(pen, traits: traitCollection)
        }
    }

    /// 項目のボタン（テスト・controller が場所を知るため）。
    func button(for item: Item) -> UIButton? {
        buttons.first { $0.item == item }?.button
    }

    nonisolated static func isSelected(_ item: Item, current: PencilToolID) -> Bool {
        switch item {
        case .pen(let id): current == .pen(id)
        case .eraser: current == .eraser
        case .lasso: current == .lasso
        case .marker: current == .marker
        case .text: current == .text
        case .undo, .redo, .circleAsk: false
        }
    }

    // MARK: 記号・色

    nonisolated static func symbolAndLabel(_ item: Item) -> (String, String) {
        switch item {
        case .undo: ("arrow.uturn.backward", "元に戻す")
        case .redo: ("arrow.uturn.forward", "やり直す")
        case .pen: ("pencil.tip", "ペン")
        case .eraser: ("eraser", "消しゴム")
        case .lasso: ("lasso", "投げ縄")
        case .marker: ("rectangle.fill", "暗記マーカー")
        case .text: ("textformat", "テキスト")
        case .circleAsk: ("lasso.badge.sparkles", "囲んで質問")
        }
    }

    private static func image(_ symbol: String) -> UIImage? {
        UIImage(systemName: symbol) ?? UIImage(systemName: "sparkles")
    }

    /// インクの色（透明度なし）。
    private static func solid(_ argb: Int) -> UIColor {
        InkBridge.uiColor(argb).withAlphaComponent(1)
    }

    /// 記号の色。黒・濃い灰色はダークモードで見えなくなるので文字の色にする（ツールバーと同じ考え）。
    static func tint(forInk argb: Int) -> UIColor {
        let c = ARGB.components(argb)
        let luminance = 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue
        return luminance < 0.25 ? .label : solid(argb)
    }

    /// ペンのボタンの絵: インクの色の丸に、右下へペンの種類の小さな記号。
    static func penImage(_ pen: PencilPenItem, traits: UITraitCollection) -> UIImage {
        let side: CGFloat = 32
        let ring = UIColor.separator.resolvedColor(with: traits)
        let badgeFill = UIColor.systemBackground.resolvedColor(with: traits)
        let badgeInk = UIColor.label.resolvedColor(with: traits)
        let symbol = UIImage(systemName: pen.symbolName,
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))?
            .withTintColor(badgeInk, renderingMode: .alwaysOriginal)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let dot = CGRect(x: 3, y: 3, width: 24, height: 24)
            solid(pen.color).setFill()
            UIBezierPath(ovalIn: dot).fill()
            ring.setStroke()
            let outline = UIBezierPath(ovalIn: dot.insetBy(dx: 0.25, dy: 0.25))
            outline.lineWidth = 0.5
            outline.stroke()
            let badge = CGRect(x: side - 16, y: side - 16, width: 15, height: 15)
            badgeFill.setFill()
            UIBezierPath(ovalIn: badge).fill()
            if let symbol {
                let s = symbol.size
                let scale = min(9 / max(s.width, 1), 9 / max(s.height, 1), 1)
                let w = s.width * scale
                let h = s.height * scale
                symbol.draw(in: CGRect(x: badge.midX - w / 2, y: badge.midY - h / 2, width: w, height: h))
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// 読み上げ用のおおまかな色の名前。
    nonisolated static func colorDescription(_ argb: Int) -> String {
        let c = ARGB.components(argb)
        let r = Double(c.red), g = Double(c.green), b = Double(c.blue)
        let maxV = max(r, g, b), minV = min(r, g, b)
        if maxV < 0.2 { return "黒" }
        if maxV - minV < 0.12 { return maxV > 0.85 ? "白" : "灰色" }
        var hue: Double
        let d = maxV - minV
        if maxV == r {
            hue = ((g - b) / d).truncatingRemainder(dividingBy: 6)
        } else if maxV == g {
            hue = (b - r) / d + 2
        } else {
            hue = (r - g) / d + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        switch hue {
        case ..<15, 345...: return "赤"
        case ..<45: return "オレンジ"
        case ..<70: return "黄色"
        case ..<170: return "緑"
        case ..<200: return "水色"
        case ..<260: return "青"
        case ..<300: return "紫"
        default: return "ピンク"
        }
    }

    nonisolated static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}
