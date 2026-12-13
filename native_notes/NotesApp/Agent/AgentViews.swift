import UIKit

// エージェントの画面の部品（吹き出し・実行した命令の行・確認の行・お知らせの行・入力欄）。

// MARK: - 吹き出し

final class AgentBubbleCell: UITableViewCell {
    static let reuseID = "agent-bubble"

    private let bubble = UIView()
    private let label = UILabel()
    private var userConstraints: [NSLayoutConstraint] = []
    private var assistantConstraints: [NSLayoutConstraint] = []

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        selectionStyle = .none

        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.layer.cornerRadius = 18
        bubble.layer.cornerCurve = .continuous
        contentView.addSubview(bubble)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        bubble.addSubview(label)

        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: margins.widthAnchor, multiplier: 0.82),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -14),
        ])
        userConstraints = [
            bubble.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: margins.leadingAnchor),
        ]
        assistantConstraints = [
            bubble.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            bubble.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, fromUser: Bool) {
        label.text = text
        NSLayoutConstraint.deactivate(userConstraints + assistantConstraints)
        NSLayoutConstraint.activate(fromUser ? userConstraints : assistantConstraints)
        if DotTheme.isOn {
            // ドット: 吹き出しはつや消しの面（自分は少し明るい面）。強調の色は使わない。
            bubble.backgroundColor = fromUser ? DotTheme.tileRaised : DotTheme.tile
            bubble.layer.borderWidth = fromUser ? 0 : 0.5
            bubble.layer.borderColor = DotTheme.hairline.cgColor
            label.textColor = DotTheme.text
        } else {
            bubble.backgroundColor = fromUser ? .tintColor : .secondarySystemBackground
            bubble.layer.borderWidth = 0
            label.textColor = fromUser ? .white : .label
        }
        accessibilityLabel = (fromUser ? "自分: " : "エージェント: ") + text
    }
}

// MARK: - 実行した命令の行

final class AgentStepCell: UITableViewCell {
    static let reuseID = "agent-step"

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ step: AgentStepInfo, undone: Bool) {
        var content = UIListContentConfiguration.subtitleCell()
        let symbol = step.ok ? AgentSymbols.symbol(for: step.name, readOnly: step.readOnly, destructive: step.destructive)
            : "exclamationmark.triangle"
        content.image = UIImage(systemName: symbol)
        let tint: UIColor
        let dot = DotTheme.isOn
        if !step.ok {
            tint = dot ? DotTheme.accent : .systemRed
        } else if step.readOnly {
            tint = dot ? DotTheme.textSecondary : .secondaryLabel
        } else if step.destructive {
            tint = dot ? DotTheme.accent : .systemOrange
        } else {
            tint = dot ? DotTheme.dotNeutral : .tintColor
        }
        content.imageProperties.tintColor = tint
        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
        content.text = step.title
        content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        var lines: [String] = []
        if !step.readOnly && !step.detail.isEmpty && step.detail != step.result { lines.append(step.detail) }
        var result = step.result
        if undone { result += "（元に戻しました）" } else if step.historyID != nil { result = "✓ " + result }
        lines.append(result)
        content.secondaryText = lines.joined(separator: "\n")
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
        content.secondaryTextProperties.color = step.ok ? .secondaryLabel : (dot ? DotTheme.accent : .systemRed)
        content.secondaryTextProperties.numberOfLines = 6
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        content.imageToTextPadding = 10
        contentConfiguration = content

        var background = UIBackgroundConfiguration.listCell()
        background.backgroundColor = dot ? DotTheme.tile : .clear
        background.backgroundInsets = NSDirectionalEdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12)
        background.strokeColor = dot ? DotTheme.hairline : .separator
        background.strokeWidth = 1 / max(UIScreen.main.scale, 1)
        background.cornerRadius = dot ? 16 : 12
        backgroundConfiguration = background
        accessibilityLabel = "\(step.title)。\(lines.joined(separator: "。"))"
    }
}

// MARK: - 確認の行（実行 / やめる）

final class AgentConfirmCell: UITableViewCell {
    static let reuseID = "agent-confirm"

    var onAnswer: (@MainActor (Bool) -> Void)?

    private let card = UIView()
    private let header = UILabel()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let stateLabel = UILabel()
    private let runButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let buttons = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        selectionStyle = .none

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        contentView.addSubview(card)

        header.font = .preferredFont(forTextStyle: .caption1)
        header.adjustsFontForContentSizeCategory = true
        header.numberOfLines = 0
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        stateLabel.font = .preferredFont(forTextStyle: .footnote)
        stateLabel.adjustsFontForContentSizeCategory = true
        stateLabel.textColor = .secondaryLabel

        var run = UIButton.Configuration.filled()
        run.title = "実行"
        run.cornerStyle = .capsule
        runButton.configuration = run
        runButton.addAction(UIAction { [weak self] _ in self?.onAnswer?(true) }, for: .touchUpInside)
        runButton.accessibilityIdentifier = "agent-confirm-run"

        var cancel = UIButton.Configuration.gray()
        cancel.title = "やめる"
        cancel.cornerStyle = .capsule
        cancelButton.configuration = cancel
        cancelButton.addAction(UIAction { [weak self] _ in self?.onAnswer?(false) }, for: .touchUpInside)
        cancelButton.accessibilityIdentifier = "agent-confirm-cancel"

        buttons.axis = .horizontal
        buttons.spacing = 10
        buttons.distribution = .fillEqually
        buttons.addArrangedSubview(cancelButton)
        buttons.addArrangedSubview(runButton)

        let stack = UIStackView(arrangedSubviews: [header, titleLabel, detailLabel, buttons, stateLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 6
        stack.setCustomSpacing(12, after: detailLabel)
        card.addSubview(stack)

        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            card.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ info: AgentConfirmInfo) {
        let dot = DotTheme.isOn
        card.backgroundColor = dot ? DotTheme.tile : .secondarySystemBackground
        card.layer.cornerRadius = dot ? DotTheme.tileCornerRadius : 14
        card.layer.borderWidth = dot ? 0.5 : 0
        card.layer.borderColor = DotTheme.hairline.cgColor
        if info.isWarning {
            header.text = "⚠︎ 全部任せる: この依頼では、このあとの消す操作・戻せない操作も確認せずに進めます"
            header.textColor = dot ? DotTheme.accent : .systemOrange
        } else if info.destructive {
            header.text = "消す操作です（履歴から元に戻せます）"
            header.textColor = dot ? DotTheme.accent : .systemOrange
        } else if !info.undoable {
            header.text = "この操作は履歴から元に戻せません"
            header.textColor = dot ? DotTheme.accent : .systemOrange
        } else {
            header.text = "実行してよいですか？（あとで元に戻せます）"
            header.textColor = .secondaryLabel
        }
        titleLabel.text = info.title
        detailLabel.text = info.detail
        detailLabel.isHidden = info.detail.isEmpty

        var run = runButton.configuration ?? .filled()
        run.title = info.isWarning ? "続ける" : "実行"
        run.baseBackgroundColor = (info.destructive || info.isWarning) ? (dot ? DotTheme.accent : UIColor.systemRed) : nil
        runButton.configuration = run

        switch info.state {
        case .waiting:
            buttons.isHidden = false
            stateLabel.isHidden = true
        case .approved:
            buttons.isHidden = true
            stateLabel.isHidden = false
            stateLabel.text = info.isWarning ? "続けました" : "実行しました"
        case .declined:
            buttons.isHidden = true
            stateLabel.isHidden = false
            stateLabel.text = "やめました"
        }
        accessibilityLabel = [header.text, info.title, info.detail].compactMap { $0 }.joined(separator: "。")
    }
}

// MARK: - お知らせ・動いている途中の行

final class AgentNoticeCell: UITableViewCell {
    static let reuseID = "agent-notice"

    private let spinner = UIActivityIndicatorView(style: .medium)
    /// ドットのテーマの時は、くるくるの代わりに回る点の輪。
    private let dotRing = DotRingView()
    private let label = UILabel()
    /// お知らせの下のボタン（家のサーバーにつながらないとき「つなぐ先を開く」）。
    private let actionButton = UIButton(type: .system)
    var onAction: (@MainActor () -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        selectionStyle = .none
        var buttonConfiguration = UIButton.Configuration.plain()
        buttonConfiguration.buttonSize = .small
        actionButton.configuration = buttonConfiguration
        actionButton.isHidden = true
        actionButton.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .primaryActionTriggered)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        dotRing.translatesAutoresizingMaskIntoConstraints = false
        dotRing.dotCount = 12
        dotRing.dotDiameter = 2.4
        dotRing.isHidden = true
        NSLayoutConstraint.activate([
            dotRing.widthAnchor.constraint(equalToConstant: 18),
            dotRing.heightAnchor.constraint(equalToConstant: 18),
        ])
        let texts = UIStackView(arrangedSubviews: [label, actionButton])
        texts.axis = .vertical
        texts.alignment = .center
        texts.spacing = 2
        let stack = UIStackView(arrangedSubviews: [spinner, dotRing, texts])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .center
        contentView.addSubview(stack)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        onAction = nil
    }

    /// actionTitle があれば、お知らせの下にボタンを出す（押すと onAction）。
    func configure(text: String, isError: Bool, busy: Bool, actionTitle: String? = nil) {
        actionButton.configuration?.title = actionTitle
        actionButton.isHidden = actionTitle == nil
        label.text = text
        let dot = DotTheme.isOn
        label.textColor = isError ? (dot ? DotTheme.accent : .systemRed) : .secondaryLabel
        actionButton.tintColor = dot ? DotTheme.accent : nil
        spinner.isHidden = !busy || dot
        if busy && !dot { spinner.startAnimating() } else { spinner.stopAnimating() }
        dotRing.isHidden = !busy || !dot
        dotRing.isThinking = busy && dot
    }
}

// MARK: - 入力欄

/// 依頼を書く欄（送る / 止めるボタンつき）と、その上の頼み方の候補。
final class AgentInputBar: UIView, UITextViewDelegate {
    var onSend: (@MainActor () -> Void)?
    var onStop: (@MainActor () -> Void)?
    var onSuggestion: (@MainActor (String) -> Void)?

    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private let chipsScroll = UIScrollView()
    private let chips = UIStackView()
    private let field = UIView()
    private var heightConstraint: NSLayoutConstraint!
    private static let maxHeight: CGFloat = 120

    var text: String {
        get { textView.text }
        set {
            textView.text = newValue
            textChanged()
        }
    }

    var placeholder: String {
        get { placeholderLabel.text ?? "" }
        set { placeholderLabel.text = newValue }
    }

    var isRunning = false {
        didSet { updateButton() }
    }

    /// 頼み方の候補（空なら隠す）。
    var suggestions: [String] = [] {
        didSet { rebuildChips() }
    }

    var showsSuggestions = true {
        didSet { chipsScroll.isHidden = !showsSuggestions || suggestions.isEmpty }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground

        let hairline = UIView()
        hairline.translatesAutoresizingMaskIntoConstraints = false
        hairline.backgroundColor = .separator
        addSubview(hairline)

        chipsScroll.translatesAutoresizingMaskIntoConstraints = false
        chipsScroll.showsHorizontalScrollIndicator = false
        chips.translatesAutoresizingMaskIntoConstraints = false
        chips.axis = .horizontal
        chips.spacing = 8
        chipsScroll.addSubview(chips)

        field.translatesAutoresizingMaskIntoConstraints = false
        field.layer.cornerRadius = 18
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.separator.cgColor

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.delegate = self
        textView.accessibilityIdentifier = "agent-input"
        field.addSubview(textView)

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.isUserInteractionEnabled = false
        field.addSubview(placeholderLabel)

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.isRunning { self.onStop?() } else { self.onSend?() }
        }, for: .touchUpInside)
        field.addSubview(actionButton)

        let stack = UIStackView(arrangedSubviews: [chipsScroll, field])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 8
        addSubview(stack)

        heightConstraint = textView.heightAnchor.constraint(equalToConstant: 36)
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1 / max(UIScreen.main.scale, 1)),

            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),

            chipsScroll.heightAnchor.constraint(equalToConstant: 34),
            chips.topAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.topAnchor),
            chips.bottomAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.bottomAnchor),
            chips.leadingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.leadingAnchor),
            chips.trailingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.trailingAnchor),
            chips.heightAnchor.constraint(equalTo: chipsScroll.frameLayoutGuide.heightAnchor),

            textView.topAnchor.constraint(equalTo: field.topAnchor),
            textView.bottomAnchor.constraint(equalTo: field.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 4),
            textView.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor),
            heightConstraint,
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 11),
            placeholderLabel.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor),
            actionButton.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -4),
            actionButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -3),
            actionButton.widthAnchor.constraint(equalToConstant: 32),
            actionButton.heightAnchor.constraint(equalToConstant: 32),
        ])
        updateButton()
        rebuildChips()
        // 枠線の色（ダークモードで変わる）。
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (bar: AgentInputBar, _: UITraitCollection) in
            bar.field.layer.borderColor = UIColor.separator.resolvedColor(with: bar.traitCollection).cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focus() {
        textView.becomeFirstResponder()
    }

    func textViewDidChange(_ textView: UITextView) {
        textChanged()
    }

    private func textChanged() {
        placeholderLabel.isHidden = !textView.text.isEmpty
        let width = max(textView.bounds.width, 100)
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        heightConstraint.constant = min(max(36, fitting), Self.maxHeight)
        textView.isScrollEnabled = fitting > Self.maxHeight
        updateButton()
    }

    private func updateButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 28)
        if isRunning {
            actionButton.setImage(UIImage(systemName: "stop.circle.fill", withConfiguration: config), for: .normal)
            actionButton.accessibilityLabel = "止める"
            actionButton.accessibilityIdentifier = "agent-stop"
            actionButton.isEnabled = true
        } else {
            actionButton.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: config), for: .normal)
            actionButton.accessibilityLabel = "送信"
            actionButton.accessibilityIdentifier = "agent-send"
            actionButton.isEnabled = !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func rebuildChips() {
        for view in chips.arrangedSubviews {
            chips.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for suggestion in suggestions {
            var config = UIButton.Configuration.gray()
            config.title = suggestion
            config.cornerStyle = .capsule
            config.buttonSize = .small
            config.titleLineBreakMode = .byTruncatingTail
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.onSuggestion?(suggestion)
            })
            chips.addArrangedSubview(button)
        }
        chipsScroll.isHidden = !showsSuggestions || suggestions.isEmpty
    }
}
