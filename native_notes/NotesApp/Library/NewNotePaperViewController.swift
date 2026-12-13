import UIKit

/// 新しいノートの用紙を選ぶシート（今のアプリの「白紙・罫線入りページを作成」と同じ種類・紙の色・線の間隔）。
/// 「作成」で選んだ用紙を覚え（次の新規ノートもこの用紙）、completion で返す。
/// 種類は絵で並べる（押すと選ぶ。2回目の押しで、そのまま作る）。ドットのテーマでは黒いタイル。
@MainActor
final class NewNotePaperViewController: UIViewController {
    private var template: PageTemplate
    private let completion: @MainActor (PageTemplate) -> Void
    private var choices: [PaperChoiceControl] = []
    private let paperControl = UISegmentedControl(items: PagePaper.allCases.map(\.label))
    private let spacingControl = UISegmentedControl(items: PageTemplate.spacingChoices.map { "\($0.label)（\(Int($0.mm))mm）" })
    /// 線の間隔を 4〜20mm の間で細かく決める（0.5mm きざみ。今のアプリの範囲と同じ）。
    private let spacingSlider = UISlider()
    private let spacingValueLabel = UILabel()

    init(initial: PageTemplate, completion: @escaping @MainActor (PageTemplate) -> Void) {
        template = initial
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// シート（ナビゲーションつき）にして返す。
    static func makeSheet(initial: PageTemplate, completion: @escaping @MainActor (PageTemplate) -> Void) -> UINavigationController {
        let nav = UINavigationController(rootViewController: NewNotePaperViewController(initial: initial, completion: completion))
        nav.modalPresentationStyle = .formSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let dot = DotTheme.isOn
        title = "新しいノートの用紙"
        view.backgroundColor = dot ? DotTheme.background : .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let create = UIBarButtonItem(title: "作成", primaryAction: UIAction { [weak self] _ in self?.finish() })
        create.style = .done
        create.accessibilityIdentifier = "newNotePaperCreate"
        navigationItem.rightBarButtonItem = create

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        scroll.addSubview(stack)

        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.alignment = .top
        row.spacing = 10
        for style in PageTemplateStyle.allCases {
            let control = PaperChoiceControl(style: style, dot: dot)
            control.addAction(UIAction { [weak self] _ in self?.pick(style) }, for: .touchUpInside)
            choices.append(control)
            row.addArrangedSubview(control)
        }

        paperControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let index = self.paperControl.selectedSegmentIndex
            guard PagePaper.allCases.indices.contains(index) else { return }
            self.template.paper = PagePaper.allCases[index]
            self.refresh()
        }, for: .valueChanged)
        spacingControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let index = self.spacingControl.selectedSegmentIndex
            guard PageTemplate.spacingChoices.indices.contains(index) else { return }
            self.template.spacingMm = PageTemplate.spacingChoices[index].mm
            self.refresh()
        }, for: .valueChanged)
        spacingSlider.minimumValue = Float(PageTemplate.spacingRange.lowerBound)
        spacingSlider.maximumValue = Float(PageTemplate.spacingRange.upperBound)
        spacingSlider.accessibilityLabel = "線の間隔"
        spacingSlider.accessibilityIdentifier = "newNotePaperSpacing"
        spacingSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let mm = PageTemplate.normalizedSpacing(Double(self.spacingSlider.value))
            guard mm != self.template.spacingMm else {
                // 動かしている間も、つまみは 0.5mm の位置に合わせる。
                self.spacingSlider.value = Float(mm)
                return
            }
            self.template.spacingMm = mm
            self.refresh()
        }, for: .valueChanged)
        spacingValueLabel.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold
        )
        spacingValueLabel.textColor = dot ? DotTheme.text : .label
        spacingValueLabel.textAlignment = .right
        spacingValueLabel.setContentHuggingPriority(.required, for: .horizontal)
        spacingValueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        if dot {
            spacingSlider.minimumTrackTintColor = DotTheme.accent
            spacingSlider.maximumTrackTintColor = DotTheme.tileRaised
            spacingSlider.tintColor = DotTheme.textSecondary
        }
        let spacingRow = UIStackView(arrangedSubviews: [spacingSlider, spacingValueLabel])
        spacingRow.axis = .horizontal
        spacingRow.alignment = .center
        spacingRow.spacing = 12
        if dot {
            for control in [paperControl, spacingControl] {
                control.backgroundColor = DotTheme.tile
                control.selectedSegmentTintColor = DotTheme.tileRaised
                control.setTitleTextAttributes([.foregroundColor: DotTheme.textSecondary], for: .normal)
                control.setTitleTextAttributes([.foregroundColor: DotTheme.text], for: .selected)
            }
        }

        let note = UILabel()
        note.text = "選んだ用紙は、次の新規ノートでも使います。ノートの中でページを足す時の用紙は、編集画面の「ページを追加」の長押しで選べます。"
        note.font = .preferredFont(forTextStyle: .footnote)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = dot ? DotTheme.textSecondary : .secondaryLabel
        note.numberOfLines = 0

        stack.addArrangedSubview(heading(1, "種類", dot: dot))
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(24, after: row)
        stack.addArrangedSubview(heading(2, "紙の色", dot: dot))
        stack.addArrangedSubview(paperControl)
        stack.setCustomSpacing(24, after: paperControl)
        stack.addArrangedSubview(heading(3, "線の間隔", dot: dot))
        stack.addArrangedSubview(spacingControl)
        stack.setCustomSpacing(12, after: spacingControl)
        stack.addArrangedSubview(spacingRow)
        stack.setCustomSpacing(20, after: spacingRow)
        stack.addArrangedSubview(note)

        let margins = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: margins.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
        refresh()
    }

    /// 見出し（ドットでは「01 ・種類」のように番号つき）。
    private func heading(_ number: Int, _ text: String, dot: Bool) -> UILabel {
        let label = UILabel()
        if dot {
            label.attributedText = DotHeading.attributed(number: number, title: text)
        } else {
            label.text = text
            label.font = .preferredFont(forTextStyle: .headline)
            label.textColor = .label
        }
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityTraits = .header
        return label
    }

    private func pick(_ style: PageTemplateStyle) {
        if template.style == style {
            // 選んであるものをもう一度押したら、そのまま作る。
            finish()
            return
        }
        template.style = style
        refresh()
    }

    /// 印と絵を今の選び方に合わせる。
    private func refresh() {
        for control in choices {
            var shown = template
            shown.style = control.style
            control.isSelected = control.style == template.style
            control.setPreview(PageTemplateRenderer.image(shown, width: 320, height: 452))
        }
        paperControl.selectedSegmentIndex = PagePaper.allCases.firstIndex(of: template.paper) ?? 0
        spacingControl.selectedSegmentIndex = PageTemplate.spacingChoices.firstIndex { $0.mm == template.spacingMm }
            ?? UISegmentedControl.noSegment
        spacingSlider.value = Float(template.spacingMm)
        spacingValueLabel.text = PageTemplate.spacingText(template.spacingMm)
        spacingSlider.accessibilityValue = PageTemplate.spacingText(template.spacingMm)
        // 白紙には線が無いので、間隔は選べない。
        let lined = template.style != .blank
        spacingControl.isEnabled = lined
        spacingSlider.isEnabled = lined
        spacingValueLabel.alpha = lined ? 1 : 0.4
    }

    private func finish() {
        let chosen = template
        chosen.saveAsNewNote()
        let completion = completion
        dismiss(animated: true) { completion(chosen) }
    }
}

extension PageTemplate {
    /// 線・点の間隔の範囲（mm。今のアプリと同じ 4〜20）。
    static let spacingRange: ClosedRange<Double> = 4...20

    /// 間隔を範囲に収め、0.5mm きざみに丸める（スライダーの値から）。
    static func normalizedSpacing(_ mm: Double) -> Double {
        guard mm.isFinite else { return 8 }
        let clamped = min(max(mm, spacingRange.lowerBound), spacingRange.upperBound)
        return (clamped * 2).rounded() / 2
    }

    /// 「8mm」「7.5mm」。
    static func spacingText(_ mm: Double) -> String {
        let value = normalizedSpacing(mm)
        return value == value.rounded() ? "\(Int(value))mm" : String(format: "%.1fmm", value)
    }
}

/// 用紙の種類の1つ（絵と名前）。選んだものは強調の色で縁どる。
@MainActor
final class PaperChoiceControl: UIControl {
    let style: PageTemplateStyle
    private let dot: Bool
    private let preview = UIImageView()
    private let label = UILabel()

    init(style: PageTemplateStyle, dot: Bool) {
        self.style = style
        self.dot = dot
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = style.label
        accessibilityIdentifier = "paper-\(style.rawValue)"

        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.contentMode = .scaleAspectFill
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 8
        preview.layer.cornerCurve = .continuous
        preview.isUserInteractionEnabled = false

        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = style.label
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 2
        label.isUserInteractionEnabled = false

        addSubview(preview)
        addSubview(label)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: CGFloat(StudyPage.blankHeight / StudyPage.blankWidth)),
            label.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 6),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (control: PaperChoiceControl, _: UITraitCollection) in
            control.updateLook()
        }
        updateLook()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    func setPreview(_ image: CGImage?) {
        preview.image = image.map { UIImage(cgImage: $0) }
    }

    override var isSelected: Bool {
        didSet { updateLook() }
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            }
        }
    }

    private func updateLook() {
        let selectedColor: UIColor = dot ? DotTheme.accent : .tintColor
        let border: UIColor = isSelected ? selectedColor : (dot ? DotTheme.hairline : .separator)
        preview.layer.borderWidth = isSelected ? 3 : (dot ? 1 : 0.5)
        preview.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
        label.textColor = isSelected ? selectedColor : (dot ? DotTheme.text : .label)
        label.font = isSelected
            ? UIFont.preferredFont(forTextStyle: .caption1).withWeight(.semibold)
            : UIFont.preferredFont(forTextStyle: .caption1)
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}
