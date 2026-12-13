import PencilKit
import UIKit

/// ペン1本の設定の画面（今のアプリの pen_slot_panel と同じ並び。見た目は設定アプリの角丸のリスト）。
/// 上から、書き味の見本・種類・色（パレット・自分の色・色を作る）・よく使う色と太さ・太さ・濃さ・図形・複製と削除。
@MainActor
final class PenSettingsViewController: UITableViewController {
    private enum Section {
        case preview, type, color, presets, size, opacity, pattern, shape, actions
    }

    private let toolbox: PenToolbox
    private let penID: String
    private var sections: [Section] = []
    /// スライダーを動かしている間は、表を作り直さない（つまみが離れてしまうため）。
    private var suppressReload = false
    private weak var sizeLabel: UILabel?
    private weak var opacityLabel: UILabel?
    private weak var previewView: UIImageView?

    init(toolbox: PenToolbox, penID: String) {
        self.toolbox = toolbox
        self.penID = penID
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    private var pen: PenSettings? {
        toolbox.index(ofPen: penID).map { toolbox.pens[$0] }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.keyboardDismissMode = .onDrag
        reload()
    }

    /// 設定が変わった時（この画面から・メニューから）に読み直す。
    func reload() {
        guard !suppressReload else {
            refreshPreview()
            return
        }
        guard let pen else {
            dismiss(animated: true)
            return
        }
        title = pen.type.label
        sections = [.preview, .type, .color, .presets, .size]
        if pen.type.hasOpacity { sections.append(.opacity) }
        sections += [.pattern, .shape, .actions]
        tableView.reloadData()
    }

    private func change(_ change: (inout PenSettings) -> Void) {
        toolbox.change(pen: penID, change)
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .preview: nil
        case .type: "種類"
        case .color: "色"
        case .presets: "よく使う色と太さ"
        case .size: "太さ"
        case .opacity: "濃さ"
        case .pattern: "線の種類"
        case .shape: "補正"
        case .actions: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .presets: "押すとその色・太さになります。長押しで、今の色・太さに入れ替えます。"
        case .pattern: "破線・点線は、描き終えた線を短い線に分けて置きます（この端末のこのペンだけ）。"
        case .shape: "線を描き終えたところでペン先を少し止めると、直線・円・楕円・四角・三角・矢印などに直します。"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let pen else { return 0 }
        switch sections[section] {
        case .type: return PenType.allCases.count
        case .color: return 2
        case .shape: return pen.type == .highlighter ? 2 : 1
        case .actions: return toolbox.pens.count > 1 ? 3 : 2
        default: return 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let pen else { return UITableViewCell() }
        switch sections[indexPath.section] {
        case .preview:
            return previewCell(pen)
        case .type:
            let type = PenType.allCases[indexPath.row]
            let cell = UITableViewCell()
            var content = cell.defaultContentConfiguration()
            content.text = type.label
            content.image = UIImage(systemName: type.symbolName)
            cell.contentConfiguration = content
            cell.accessoryType = pen.type == type ? .checkmark : .none
            return cell
        case .color:
            if indexPath.row == 0 { return swatchCell(pen) }
            let cell = UITableViewCell()
            var content = cell.defaultContentConfiguration()
            content.text = "色を作る…"
            content.image = UIImage(systemName: "eyedropper")
            content.textProperties.color = .tintColor
            cell.contentConfiguration = content
            return cell
        case .presets:
            return presetCell(pen)
        case .size:
            return sliderCell(
                value: Float(Self.sliderValue(forSize: pen.size)), range: Self.sliderRange,
                text: PenToolbox.format(pen.size), label: { [weak self] label in self?.sizeLabel = label },
                action: #selector(sizeChanged(_:)), identifier: "penSize"
            )
        case .opacity:
            return sliderCell(
                value: Float(pen.opacity), range: Float(PenSettings.minOpacity)...1,
                text: "\(Int((pen.opacity * 100).rounded()))%", label: { [weak self] label in self?.opacityLabel = label },
                action: #selector(opacityChanged(_:)), identifier: "penOpacity"
            )
        case .pattern:
            return patternCell()
        case .shape:
            if indexPath.row == 0 {
                return switchCell(title: "描いて止めると図形に直す", isOn: pen.holdToShape, action: #selector(holdToShapeChanged(_:)))
            }
            return switchCell(title: "直線で引く", isOn: pen.straightLine, action: #selector(straightLineChanged(_:)))
        case .actions:
            let cell = UITableViewCell()
            var content = cell.defaultContentConfiguration()
            switch indexPath.row {
            case 0:
                content.text = "ペンを複製"
                content.image = UIImage(systemName: "plus.square.on.square")
                content.textProperties.color = toolbox.pens.count < PenStore.maxPens ? .tintColor : .secondaryLabel
            case 1:
                content.text = "標準に戻す"
                content.image = UIImage(systemName: "arrow.counterclockwise")
                content.textProperties.color = .tintColor
            default:
                content.text = "このペンを削除"
                content.image = UIImage(systemName: "trash")
                content.imageProperties.tintColor = .systemRed
                content.textProperties.color = .systemRed
            }
            cell.contentConfiguration = content
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        switch sections[indexPath.section] {
        case .type, .actions: true
        case .color: indexPath.row == 1
        default: false
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let index = toolbox.index(ofPen: penID) else { return }
        switch sections[indexPath.section] {
        case .type:
            toolbox.setType(PenType.allCases[indexPath.row], at: index)
        case .color where indexPath.row == 1:
            toolbox.presentColorPicker(forPen: penID, from: self)
        case .actions:
            switch indexPath.row {
            case 0:
                toolbox.duplicatePen(at: index)
            case 1:
                toolbox.resetPen(at: index)
            default:
                confirmDelete(at: indexPath)
            }
        default:
            break
        }
    }

    private func confirmDelete(at indexPath: IndexPath) {
        let alert = UIAlertController(title: "このペンを削除しますか？", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self, let index = self.toolbox.index(ofPen: self.penID) else { return }
            self.toolbox.removePen(at: index)
            self.dismiss(animated: true)
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView
            popover.sourceRect = tableView.rectForRow(at: indexPath)
        }
        present(alert, animated: true)
    }

    // MARK: 見本

    private func previewCell(_ pen: PenSettings) -> UITableViewCell {
        let cell = UITableViewCell()
        let image = UIImageView()
        image.contentMode = .scaleAspectFit
        image.backgroundColor = .white
        image.layer.cornerRadius = 10
        image.layer.cornerCurve = .continuous
        image.clipsToBounds = true
        image.isAccessibilityElement = true
        image.accessibilityLabel = "書き味の見本"
        image.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(image)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            image.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            image.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor),
            image.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor),
            image.heightAnchor.constraint(equalToConstant: 84),
        ])
        previewView = image
        image.image = Self.previewImage(pen)
        return cell
    }

    private func refreshPreview() {
        guard let pen else { return }
        previewView?.image = Self.previewImage(pen)
    }

    /// 筆圧を変えながら描いたS字（今のアプリの _PenPreview と同じ考え）。白紙の A4 ページの太さで描く。
    static func previewImage(_ pen: PenSettings) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 84)
        let width = CGFloat(pen.width(onPageWidth: StudyPage.blankWidth))
        let steps = 60
        let controlPoints = (0...steps).map { i -> PKStrokePoint in
            let t = CGFloat(i) / CGFloat(steps)
            let x = 24 + t * (rect.width - 48)
            let y = rect.midY - sin(t * .pi * 2) * 22
            let force = 0.3 + 0.7 * sin(t * .pi)
            return PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: TimeInterval(i) * 0.01,
                                 size: CGSize(width: width, height: width), opacity: 1, force: force,
                                 azimuth: .pi / 4, altitude: .pi / 3)
        }
        let ink = PKInk(pen.type.inkType, color: InkBridge.uiColor(pen.inkColor))
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: controlPoints, creationDate: Date()),
                              transform: .identity, mask: nil)
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = PKDrawing(strokes: [stroke]).image(from: rect, scale: 2)
        }
        return image
    }

    // MARK: 色

    private func swatchCell(_ pen: PenSettings) -> UITableViewCell {
        let cell = UITableViewCell()
        let colors = PenPalette.colors + toolbox.customColors.filter { !PenPalette.colors.contains($0) }
        let buttons = colors.map { argb -> UIButton in
            let custom = !PenPalette.colors.contains(argb)
            let button = Self.swatchButton(argb, selected: pen.color == argb, action: UIAction { [weak self] _ in
                self?.change { $0.color = argb }
            })
            if custom {
                // 自分で作った色は、長押しで削除できる。
                button.menu = UIMenu(children: [
                    UIAction(title: "この色を削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.toolbox.removeCustomColor(argb)
                    },
                ])
            }
            return button
        }
        Self.layout(buttons, perRow: 6, in: cell)
        return cell
    }

    private func presetCell(_ pen: PenSettings) -> UITableViewCell {
        let cell = UITableViewCell()
        let type = pen.type
        var buttons: [UIButton] = toolbox.presets.colors(for: type).enumerated().map { slot, argb in
            let button = Self.swatchButton(argb, selected: pen.color == argb, action: UIAction { [weak self] _ in
                self?.change { $0.color = argb }
            })
            button.menu = UIMenu(children: [
                UIAction(title: "今の色にする", image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
                    guard let self, let current = self.pen else { return }
                    self.toolbox.setPresetColor(at: slot, to: current.color, for: type)
                },
            ])
            return button
        }
        buttons += toolbox.presets.sizes(for: type).enumerated().map { slot, size in
            var config = UIButton.Configuration.gray()
            config.image = PenToolbox.widthSymbol(size: size)
            config.title = PenToolbox.format(size)
            config.imagePadding = 2
            config.cornerStyle = .capsule
            config.buttonSize = .mini
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.change { $0.size = size }
            })
            button.isSelected = abs(pen.size - size) < 0.001
            button.configurationUpdateHandler = { button in
                var updated = button.configuration
                updated?.baseBackgroundColor = button.isSelected ? .tintColor : nil
                updated?.baseForegroundColor = button.isSelected ? .white : nil
                button.configuration = updated
            }
            button.accessibilityLabel = "太さ \(PenToolbox.format(size))"
            button.menu = UIMenu(children: [
                UIAction(title: "今の太さにする", image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
                    guard let self, let current = self.pen else { return }
                    self.toolbox.setPresetSize(at: slot, to: current.size, for: type)
                },
            ])
            return button
        }
        Self.layout(buttons, perRow: 7, in: cell)
        return cell
    }

    private static func swatchButton(_ argb: Int, selected: Bool, action: UIAction) -> UIButton {
        let button = UIButton(type: .custom, primaryAction: action)
        let color = InkBridge.uiColor(argb).withAlphaComponent(1)
        button.backgroundColor = color
        button.layer.cornerRadius = 15
        button.layer.borderWidth = selected ? 3 : 1
        button.layer.borderColor = selected ? UIColor.tintColor.cgColor : UIColor.separator.cgColor
        button.isSelected = selected
        button.accessibilityLabel = PenPalette.name(of: argb)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 30),
        ])
        return button
    }

    /// ボタンを perRow 個ずつの行に並べる（左寄せ）。
    private static func layout(_ buttons: [UIButton], perRow: Int, in cell: UITableViewCell) {
        let rows = UIStackView()
        rows.axis = .vertical
        rows.alignment = .leading
        rows.spacing = 10
        rows.translatesAutoresizingMaskIntoConstraints = false
        var index = 0
        while index < buttons.count {
            let row = UIStackView(arrangedSubviews: Array(buttons[index..<min(index + perRow, buttons.count)]))
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 12
            rows.addArrangedSubview(row)
            index += perRow
        }
        cell.contentView.addSubview(rows)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            rows.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
            rows.topAnchor.constraint(equalTo: margins.topAnchor, constant: 4),
            rows.bottomAnchor.constraint(equalTo: margins.bottomAnchor, constant: -4),
        ])
    }

    // MARK: スライダー・スイッチ

    /// 太さのスライダーは平方根の目盛り（細いところを細かく選べる）。
    static let sliderRange: ClosedRange<Float> = Float(PenSettings.minSize.squareRoot())...Float(PenSettings.maxSize.squareRoot())

    static func sliderValue(forSize size: Double) -> Double { size.squareRoot() }

    static func size(forSliderValue value: Double) -> Double {
        let size = value * value
        // 1未満は0.1刻み、それ以上は0.2刻みに丸める。
        let step = size < 1 ? 0.1 : 0.2
        return min(max((size / step).rounded() * step, PenSettings.minSize), PenSettings.maxSize)
    }

    private func sliderCell(value: Float, range: ClosedRange<Float>, text: String, label: (UILabel) -> Void,
                            action: Selector, identifier: String) -> UITableViewCell {
        let cell = UITableViewCell()
        let slider = UISlider()
        slider.minimumValue = range.lowerBound
        slider.maximumValue = range.upperBound
        slider.value = value
        slider.accessibilityIdentifier = identifier
        slider.addTarget(self, action: action, for: .valueChanged)
        let valueLabel = UILabel()
        valueLabel.text = text
        valueLabel.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        label(valueLabel)
        let row = UIStackView(arrangedSubviews: [slider, valueLabel])
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            row.topAnchor.constraint(equalTo: margins.topAnchor),
            row.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
        ])
        return cell
    }

    /// 線の種類（実線・破線・点線。EditorTools/InkPatterns.swift）。
    private func patternCell() -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        let control = UISegmentedControl(items: InkPattern.allCases.map(\.label))
        control.selectedSegmentIndex = InkPattern.allCases.firstIndex(of: InkPatternStore.pattern(forPen: penID)) ?? 0
        control.addTarget(self, action: #selector(patternChanged(_:)), for: .valueChanged)
        control.accessibilityIdentifier = "penPattern"
        control.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(control)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            control.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            control.topAnchor.constraint(equalTo: margins.topAnchor),
            control.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
        ])
        return cell
    }

    @objc private func patternChanged(_ control: UISegmentedControl) {
        let patterns = InkPattern.allCases
        guard patterns.indices.contains(control.selectedSegmentIndex) else { return }
        InkPatternStore.set(patterns[control.selectedSegmentIndex], forPen: penID)
    }

    private func switchCell(title: String, isOn: Bool, action: Selector) -> UITableViewCell {
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = title
        cell.contentConfiguration = content
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.addTarget(self, action: action, for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }

    @objc private func sizeChanged(_ slider: UISlider) {
        let size = Self.size(forSliderValue: Double(slider.value))
        sizeLabel?.text = PenToolbox.format(size)
        suppressReload = true
        change { $0.size = size }
        suppressReload = false
    }

    @objc private func opacityChanged(_ slider: UISlider) {
        let opacity = (Double(slider.value) * 100).rounded() / 100
        opacityLabel?.text = "\(Int((opacity * 100).rounded()))%"
        suppressReload = true
        change { $0.opacity = opacity }
        suppressReload = false
    }

    @objc private func holdToShapeChanged(_ toggle: UISwitch) {
        change { $0.holdToShape = toggle.isOn }
    }

    @objc private func straightLineChanged(_ toggle: UISwitch) {
        change { $0.straightLine = toggle.isOn }
    }
}
