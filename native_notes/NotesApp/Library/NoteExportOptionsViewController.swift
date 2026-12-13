import UIKit

/// 書き出しの設定のシート（今のアプリの「共有・書き出し」のポップオーバーと同じ）:
/// 範囲（すべて・このページ・ページ範囲「1-3, 5」）・形式（PDF・PNG）・書き込みを含める・背景を含める、
/// 「共有」「印刷」、そして「元データ（zip）で送る」。ドットのテーマでは黒い地に番号つきの見出し。
@MainActor
final class NoteExportOptionsViewController: UIViewController, UITextFieldDelegate {
    /// 選んだこと。
    enum Choice {
        case export(NoteExportOptions, NoteExportCoordinator.Action)
        case raw
    }

    private enum Range: Equatable {
        case all
        case current
        case custom
    }

    private let noteTitle: String
    private let pageCount: Int
    private let currentPage: Int?
    private let completion: @MainActor (Choice) -> Void

    private var ranges: [Range] = []
    private var range: Range = .all
    private var options = NoteExportOptions()
    private let rangeControl = UISegmentedControl()
    private let rangeField = UITextField()
    private let rangeError = UILabel()
    private let formatControl = UISegmentedControl(items: NoteExportFormat.allCases.map(\.label))
    private let annotationsSwitch = UISwitch()
    private let backgroundSwitch = UISwitch()
    private let inkAnnotationsSwitch = UISwitch()
    private var inkAnnotationsRow: UIView?
    private let inkAnnotationsNote = UILabel()
    private var shareButton: UIButton?
    private var printButton: UIButton?

    /// 前に選んだ形式・含めるものを覚える（範囲は毎回「すべて」から）。
    private static let formatKey = "export.options.format"
    private static let annotationsKey = "export.options.annotations"
    private static let backgroundKey = "export.options.background"
    private static let inkAnnotationsKey = "export.options.inkAnnotations"

    init(title: String, pageCount: Int, currentPage: Int?, completion: @escaping @MainActor (Choice) -> Void) {
        noteTitle = title
        self.pageCount = pageCount
        self.currentPage = currentPage
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// シート（ナビゲーションつき）にして返す。
    static func makeSheet(title: String, pageCount: Int, currentPage: Int? = nil,
                          completion: @escaping @MainActor (Choice) -> Void) -> UINavigationController {
        let nav = UINavigationController(rootViewController: NoteExportOptionsViewController(
            title: title, pageCount: pageCount, currentPage: currentPage, completion: completion
        ))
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
        title = "書き出す"
        view.backgroundColor = dot ? DotTheme.background : .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })

        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.formatKey), let format = NoteExportFormat(rawValue: raw) { options.format = format }
        if defaults.object(forKey: Self.annotationsKey) != nil { options.includeAnnotations = defaults.bool(forKey: Self.annotationsKey) }
        if defaults.object(forKey: Self.backgroundKey) != nil { options.includeBackground = defaults.bool(forKey: Self.backgroundKey) }
        options.keepsInkAsAnnotations = defaults.bool(forKey: Self.inkAnnotationsKey)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        scroll.addSubview(stack)

        // 範囲
        ranges = currentPage == nil ? [.all, .custom] : [.current, .all, .custom]
        for (index, item) in ranges.enumerated() {
            let label: String
            switch item {
            case .all: label = "すべて（\(pageCount)ページ）"
            case .current: label = "このページ"
            case .custom: label = "ページ範囲"
            }
            rangeControl.insertSegment(withTitle: label, at: index, animated: false)
        }
        range = currentPage == nil ? .all : .current
        rangeControl.selectedSegmentIndex = ranges.firstIndex(of: range) ?? 0
        rangeControl.addAction(UIAction { [weak self] _ in
            guard let self, self.ranges.indices.contains(self.rangeControl.selectedSegmentIndex) else { return }
            self.range = self.ranges[self.rangeControl.selectedSegmentIndex]
            if self.range == .custom { self.rangeField.becomeFirstResponder() } else { self.rangeField.resignFirstResponder() }
            self.refresh()
        }, for: .valueChanged)
        rangeControl.accessibilityIdentifier = "exportRange"

        rangeField.placeholder = "例: 1-3, 5（全\(pageCount)ページ）"
        rangeField.borderStyle = .roundedRect
        rangeField.keyboardType = .numbersAndPunctuation
        rangeField.returnKeyType = .done
        rangeField.clearButtonMode = .whileEditing
        rangeField.delegate = self
        rangeField.accessibilityIdentifier = "exportRangeField"
        rangeField.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .editingChanged)
        rangeError.text = "ページの番号を確かめてください"
        rangeError.font = .preferredFont(forTextStyle: .footnote)
        rangeError.adjustsFontForContentSizeCategory = true
        rangeError.textColor = dot ? DotTheme.accent : .systemRed

        // 形式
        formatControl.selectedSegmentIndex = NoteExportFormat.allCases.firstIndex(of: options.format) ?? 0
        formatControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let index = self.formatControl.selectedSegmentIndex
            guard NoteExportFormat.allCases.indices.contains(index) else { return }
            self.options.format = NoteExportFormat.allCases[index]
            self.refresh()
        }, for: .valueChanged)
        formatControl.accessibilityIdentifier = "exportFormat"

        if dot {
            for control in [rangeControl, formatControl] {
                control.backgroundColor = DotTheme.tile
                control.selectedSegmentTintColor = DotTheme.tileRaised
                control.setTitleTextAttributes([.foregroundColor: DotTheme.textSecondary], for: .normal)
                control.setTitleTextAttributes([.foregroundColor: DotTheme.text], for: .selected)
            }
            rangeField.backgroundColor = DotTheme.tile
            rangeField.textColor = DotTheme.text
        }

        // 含めるもの
        annotationsSwitch.isOn = options.includeAnnotations
        annotationsSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.options.includeAnnotations = self.annotationsSwitch.isOn
        }, for: .valueChanged)
        backgroundSwitch.isOn = options.includeBackground
        backgroundSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.options.includeBackground = self.backgroundSwitch.isOn
        }, for: .valueChanged)
        // 書き込みを PDF の注釈として残す（ほかの iPad・GoodNotes・マークアップで消せる）。PDF の時だけ。
        inkAnnotationsSwitch.isOn = options.keepsInkAsAnnotations
        inkAnnotationsSwitch.accessibilityIdentifier = "exportInkAnnotations"
        inkAnnotationsSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.options.keepsInkAsAnnotations = self.inkAnnotationsSwitch.isOn
        }, for: .valueChanged)
        if dot {
            annotationsSwitch.onTintColor = DotTheme.accent
            backgroundSwitch.onTintColor = DotTheme.accent
            inkAnnotationsSwitch.onTintColor = DotTheme.accent
        }
        let inkRow = toggleRow("書き込みを注釈として残す（ほかのアプリで消せる）", symbol: "scribble.variable",
                               toggle: inkAnnotationsSwitch, dot: dot)
        inkAnnotationsRow = inkRow
        inkAnnotationsNote.text = "PDF のページは元のまま、手書きとテキストを注釈にします。ほかの iPad のこのアプリ・GoodNotes・ファイルアプリのマークアップで消したり直したりできます（筆圧の強弱は一定の太さになります）。"
        inkAnnotationsNote.font = .preferredFont(forTextStyle: .footnote)
        inkAnnotationsNote.adjustsFontForContentSizeCategory = true
        inkAnnotationsNote.textColor = dot ? DotTheme.textSecondary : .secondaryLabel
        inkAnnotationsNote.numberOfLines = 0
        let toggles = UIStackView(arrangedSubviews: [
            toggleRow("書き込みを含める", symbol: "pencil.tip", toggle: annotationsSwitch, dot: dot),
            toggleRow("背景を含める", symbol: "photo", toggle: backgroundSwitch, dot: dot),
            inkRow,
            inkAnnotationsNote,
        ])
        toggles.axis = .vertical
        toggles.spacing = 8

        // 共有・印刷
        var shareConfig = UIButton.Configuration.filled()
        shareConfig.title = "共有"
        shareConfig.image = UIImage(systemName: "square.and.arrow.up")
        shareConfig.imagePadding = 6
        shareConfig.cornerStyle = .large
        if dot {
            shareConfig.baseBackgroundColor = DotTheme.accent
            shareConfig.baseForegroundColor = .white
        }
        let share = UIButton(configuration: shareConfig, primaryAction: UIAction { [weak self] _ in self?.finish(.share) })
        share.accessibilityIdentifier = "exportShare"
        var printConfig = UIButton.Configuration.gray()
        printConfig.title = "印刷"
        printConfig.image = UIImage(systemName: "printer")
        printConfig.imagePadding = 6
        printConfig.cornerStyle = .large
        if dot {
            printConfig.baseBackgroundColor = DotTheme.tile
            printConfig.baseForegroundColor = DotTheme.text
        }
        let printing = UIButton(configuration: printConfig, primaryAction: UIAction { [weak self] _ in self?.finish(.print) })
        printing.accessibilityIdentifier = "exportPrint"
        printing.isEnabled = UIPrintInteractionController.isPrintingAvailable
        shareButton = share
        printButton = printing
        let buttons = UIStackView(arrangedSubviews: [share, printing])
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 10

        // 元データ
        var rawConfig = UIButton.Configuration.plain()
        rawConfig.title = "元データ（zip）で送る"
        rawConfig.subtitle = "書き込みも含む形。ほかの端末・前のアプリで読み込めます"
        rawConfig.image = UIImage(systemName: "archivebox")
        rawConfig.imagePadding = 10
        rawConfig.titleAlignment = .leading
        rawConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0)
        rawConfig.baseForegroundColor = dot ? DotTheme.text : .label
        let raw = UIButton(configuration: rawConfig, primaryAction: UIAction { [weak self] _ in self?.finishRaw() })
        raw.contentHorizontalAlignment = .leading
        raw.accessibilityIdentifier = "exportRaw"

        let name = UILabel()
        name.text = noteTitle
        name.font = .preferredFont(forTextStyle: .subheadline)
        name.adjustsFontForContentSizeCategory = true
        name.textColor = dot ? DotTheme.textSecondary : .secondaryLabel
        name.numberOfLines = 2
        stack.addArrangedSubview(name)
        stack.setCustomSpacing(16, after: name)
        stack.addArrangedSubview(heading(1, "範囲", dot: dot))
        stack.addArrangedSubview(rangeControl)
        stack.addArrangedSubview(rangeField)
        stack.addArrangedSubview(rangeError)
        stack.setCustomSpacing(22, after: rangeError)
        stack.addArrangedSubview(heading(2, "形式", dot: dot))
        stack.addArrangedSubview(formatControl)
        stack.setCustomSpacing(14, after: formatControl)
        stack.addArrangedSubview(toggles)
        stack.setCustomSpacing(22, after: toggles)
        stack.addArrangedSubview(buttons)
        stack.setCustomSpacing(18, after: buttons)
        stack.addArrangedSubview(heading(3, "ほかの端末へ", dot: dot))
        stack.addArrangedSubview(raw)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            share.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        refresh()
    }

    /// 見出し（ドットでは「01 ・範囲」のように番号つき）。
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

    private func toggleRow(_ title: String, symbol: String, toggle: UISwitch, dot: Bool) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = dot ? DotTheme.textSecondary : .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = dot ? DotTheme.text : .label
        label.numberOfLines = 0
        toggle.accessibilityLabel = title
        let row = UIStackView(arrangedSubviews: [icon, label, UIView(), toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        row.backgroundColor = dot ? DotTheme.tile : .secondarySystemGroupedBackground
        row.layer.cornerRadius = dot ? 14 : 10
        row.layer.cornerCurve = .continuous
        return row
    }

    /// 選んだページ（0始まり）。読めない範囲なら nil。
    private var selectedPages: [Int]? {
        switch range {
        case .all:
            return Array(0..<pageCount)
        case .current:
            guard let currentPage, currentPage >= 0, currentPage < pageCount else { return Array(0..<pageCount) }
            return [currentPage]
        case .custom:
            return NoteExportOptions.parsePageRange(rangeField.text ?? "", pageCount: pageCount)
        }
    }

    private func refresh() {
        let custom = range == .custom
        rangeField.isHidden = !custom
        let valid = selectedPages != nil
        rangeError.isHidden = !custom || valid || (rangeField.text ?? "").isEmpty
        shareButton?.isEnabled = valid
        printButton?.isEnabled = valid && UIPrintInteractionController.isPrintingAvailable
        // 注釈として残すのは PDF の時だけ。
        let pdf = options.format == .pdf
        inkAnnotationsSwitch.isEnabled = pdf
        inkAnnotationsRow?.alpha = pdf ? 1 : 0.45
        inkAnnotationsNote.isHidden = !pdf
    }

    private func finish(_ action: NoteExportCoordinator.Action) {
        guard let pages = selectedPages else { return }
        var chosen = options
        chosen.pageIndexes = pages.count == pageCount ? nil : pages
        let defaults = UserDefaults.standard
        defaults.set(chosen.format.rawValue, forKey: Self.formatKey)
        defaults.set(chosen.includeAnnotations, forKey: Self.annotationsKey)
        defaults.set(chosen.includeBackground, forKey: Self.backgroundKey)
        defaults.set(chosen.keepsInkAsAnnotations, forKey: Self.inkAnnotationsKey)
        let completion = completion
        dismiss(animated: true) { completion(.export(chosen, action)) }
    }

    private func finishRaw() {
        let completion = completion
        dismiss(animated: true) { completion(.raw) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
