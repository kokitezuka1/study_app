import UIKit

/// 関数の式からグラフを作って貼るシート（「＋ › 関数のグラフ」）。
/// 式（y = x^2 - 2x + 1 など）と x・y の範囲を入れると下に見本が出て、「貼る」で PNG を返す。
/// 打った式はこのアプリの FunctionExpression だけで読む（NSExpression などで実行しない）。
@MainActor
final class FunctionGraphViewController: UIViewController, UITextFieldDelegate {
    /// 前に貼った式と範囲（次に開いたとき最初に出す）。
    private static let lastExpressionKey = "notes.functionGraph.lastExpression.v1"
    private static let lastRangeKey = "notes.functionGraph.lastRange.v1"

    private let completion: @MainActor (Data) -> Void
    private let expressionField = UITextField()
    private let xMinField = UITextField()
    private let xMaxField = UITextField()
    private let yMinField = UITextField()
    private let yMaxField = UITextField()
    private let previewView = UIImageView()
    private let messageLabel = UILabel()
    private var insertItem: UIBarButtonItem?
    private var current: (FunctionExpression, GraphRange)?

    init(completion: @escaping @MainActor (Data) -> Void) {
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// シート（ナビゲーションつき）にして返す。completion には貼る絵（PNG）を渡す。
    static func makeSheet(completion: @escaping @MainActor (Data) -> Void) -> UINavigationController {
        let nav = UINavigationController(rootViewController: FunctionGraphViewController(completion: completion))
        nav.modalPresentationStyle = .formSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let dot = DotTheme.isOn
        title = "関数のグラフ"
        view.backgroundColor = dot ? DotTheme.background : .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let insert = UIBarButtonItem(title: "貼る", primaryAction: UIAction { [weak self] _ in self?.finish() })
        insert.style = .done
        insert.accessibilityIdentifier = "functionGraphInsert"
        navigationItem.rightBarButtonItem = insert
        insertItem = insert

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        scroll.addSubview(stack)

        let prompt = UILabel()
        prompt.text = "y ="
        prompt.font = .monospacedSystemFont(ofSize: 22, weight: .semibold)
        prompt.textColor = dot ? DotTheme.text : .label
        prompt.setContentHuggingPriority(.required, for: .horizontal)
        configure(expressionField, placeholder: "例: x^2 - 2x + 1", dot: dot)
        expressionField.font = .monospacedSystemFont(ofSize: 22, weight: .regular)
        expressionField.accessibilityIdentifier = "functionGraphExpression"
        expressionField.returnKeyType = .done
        let expressionRow = UIStackView(arrangedSubviews: [prompt, expressionField])
        expressionRow.spacing = 8
        expressionRow.alignment = .center
        stack.addArrangedSubview(expressionRow)

        let hint = UILabel()
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = dot ? DotTheme.textSecondary : .secondaryLabel
        hint.text = "使えるもの: + − × ÷ ^ ( )・x・pi・e・sin cos tan sqrt abs log（底10）ln exp。2x や (x+1)(x−1) のように × は省けます。"
        stack.addArrangedSubview(hint)

        stack.addArrangedSubview(rangeRow(label: "x", from: xMinField, to: xMaxField, dot: dot, extra: nil))
        let auto = UIButton(type: .system)
        auto.setTitle("y を合わせる", for: .normal)
        auto.addAction(UIAction { [weak self] _ in self?.fitY() }, for: .touchUpInside)
        auto.accessibilityIdentifier = "functionGraphFitY"
        stack.addArrangedSubview(rangeRow(label: "y", from: yMinField, to: yMaxField, dot: dot, extra: auto))

        messageLabel.numberOfLines = 0
        messageLabel.font = .preferredFont(forTextStyle: .footnote)
        messageLabel.textColor = .systemRed
        messageLabel.accessibilityIdentifier = "functionGraphMessage"
        stack.addArrangedSubview(messageLabel)

        previewView.contentMode = .scaleAspectFit
        previewView.backgroundColor = .white
        previewView.layer.cornerRadius = 10
        previewView.layer.cornerCurve = .continuous
        previewView.clipsToBounds = true
        previewView.isAccessibilityElement = true
        previewView.accessibilityLabel = "グラフの見本"
        previewView.accessibilityIdentifier = "functionGraphPreview"
        stack.addArrangedSubview(previewView)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            previewView.heightAnchor.constraint(equalTo: previewView.widthAnchor,
                                                multiplier: FunctionGraph.imageSize.height / FunctionGraph.imageSize.width),
        ])

        let defaults = UserDefaults.standard
        expressionField.text = defaults.string(forKey: Self.lastExpressionKey) ?? "x^2 - 2x + 1"
        let range = Self.savedRange(defaults) ?? .standard
        xMinField.text = FunctionGraph.plain(range.xMin)
        xMaxField.text = FunctionGraph.plain(range.xMax)
        yMinField.text = FunctionGraph.plain(range.yMin)
        yMaxField.text = FunctionGraph.plain(range.yMax)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        expressionField.becomeFirstResponder()
    }

    private func configure(_ field: UITextField, placeholder: String, dot: Bool) {
        field.placeholder = placeholder
        field.borderStyle = .roundedRect
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.clearButtonMode = .whileEditing
        field.delegate = self
        if dot {
            field.backgroundColor = DotTheme.tile
            field.textColor = DotTheme.text
        }
        field.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .editingChanged)
    }

    private func rangeRow(label: String, from: UITextField, to: UITextField, dot: Bool, extra: UIView?) -> UIView {
        let name = UILabel()
        name.text = label + ":"
        name.font = .monospacedSystemFont(ofSize: 17, weight: .semibold)
        name.textColor = dot ? DotTheme.text : .label
        name.widthAnchor.constraint(equalToConstant: 28).isActive = true
        let wave = UILabel()
        wave.text = "〜"
        wave.textColor = dot ? DotTheme.textSecondary : .secondaryLabel
        for field in [from, to] {
            configure(field, placeholder: "", dot: dot)
            field.clearButtonMode = .never
            field.keyboardType = .numbersAndPunctuation
            field.textAlignment = .center
            field.widthAnchor.constraint(equalToConstant: 96).isActive = true
        }
        from.accessibilityLabel = label == "x" ? "x の小さい方" : "y の小さい方"
        to.accessibilityLabel = label == "x" ? "x の大きい方" : "y の大きい方"
        var views: [UIView] = [name, from, wave, to]
        if let extra { views.append(extra) }
        views.append(UIView())
        let row = UIStackView(arrangedSubviews: views)
        row.spacing = 8
        row.alignment = .center
        return row
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    // MARK: 読む・見本

    private static func number(_ field: UITextField) -> Double? {
        guard let text = field.text else { return nil }
        let normalized = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "−", with: "-")
            .trimmingCharacters(in: .whitespaces)
        // 範囲にも pi などを書けるように、同じ読み方で読む（x を含むものは読まない）。
        guard let expression = try? FunctionExpression(parsing: normalized), !expression.usesX else { return nil }
        let value = expression.evaluate(0)
        return value.isFinite ? value : nil
    }

    private func readRange() -> GraphRange? {
        guard let xMin = Self.number(xMinField), let xMax = Self.number(xMaxField),
              let yMin = Self.number(yMinField), let yMax = Self.number(yMaxField) else { return nil }
        let range = GraphRange(xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax)
        return range.isValid ? range : nil
    }

    private func refresh() {
        current = nil
        let expression: FunctionExpression
        do {
            expression = try FunctionExpression(parsing: expressionField.text ?? "")
        } catch let error as FunctionExpression.ParseError {
            show(message: error.message)
            return
        } catch {
            show(message: "式を読めません")
            return
        }
        guard let range = readRange() else {
            show(message: "範囲は「小さい方 〜 大きい方」の数で入れてください")
            return
        }
        current = (expression, range)
        let anyVisible = !FunctionGraph.segments(expression.evaluate, range: range, samples: 200).isEmpty
        messageLabel.text = anyVisible ? nil : "この範囲では線が見えません（範囲を変えるか「y を合わせる」）"
        messageLabel.textColor = .secondaryLabel
        insertItem?.isEnabled = true
        previewView.image = FunctionGraph.render(expression, range: range, scale: 1)
    }

    private func show(message: String) {
        messageLabel.text = message
        messageLabel.textColor = .systemRed
        insertItem?.isEnabled = false
    }

    /// 今の x の範囲で、線が見えるように y の範囲を合わせる。
    private func fitY() {
        guard let expression = try? FunctionExpression(parsing: expressionField.text ?? ""),
              let xMin = Self.number(xMinField), let xMax = Self.number(xMaxField),
              let fitted = FunctionGraph.autoYRange(expression.evaluate, xMin: xMin, xMax: xMax) else {
            refresh()
            return
        }
        let low = fitted.0, high = fitted.1
        let step = FunctionGraph.niceStep(span: high - low, target: 8)
        yMinField.text = FunctionGraph.plain((low / step).rounded(.down) * step)
        yMaxField.text = FunctionGraph.plain((high / step).rounded(.up) * step)
        refresh()
    }

    // MARK: 貼る

    private func finish() {
        guard let chosen = current else { return }
        let expression = chosen.0, range = chosen.1
        guard let data = FunctionGraph.render(expression, range: range).pngData() else { return }
        let defaults = UserDefaults.standard
        defaults.set(expressionField.text, forKey: Self.lastExpressionKey)
        defaults.set([range.xMin, range.xMax, range.yMin, range.yMax], forKey: Self.lastRangeKey)
        dismiss(animated: true) { [completion] in
            completion(data)
        }
    }

    private static func savedRange(_ defaults: UserDefaults) -> GraphRange? {
        guard let values = defaults.array(forKey: lastRangeKey) as? [Double], values.count == 4 else { return nil }
        let range = GraphRange(xMin: values[0], xMax: values[1], yMin: values[2], yMax: values[3])
        return range.isValid ? range : nil
    }
}
