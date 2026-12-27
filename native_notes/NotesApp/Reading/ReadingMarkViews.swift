import UIKit

/// 印の理由を書く小さな窓。選択肢は1つだけ選べる（もう一度押すと外れる）。書いた分はその場で残る。
@MainActor
final class ReadingMarkEditor: UIViewController, UITextViewDelegate {
    var onChange: ((String, String) -> Void)?
    var onRemove: (() -> Void)?

    private let mark: ReadingMark
    private var kind: String
    private var kindButtons: [(kind: String, button: UIButton)] = []
    private let comment = UITextView()
    private let placeholder = ReadingPracticeViewController.label("わからなかった理由（書かなくてもOK）", .body, color: .placeholderText)

    init(mark: ReadingMark) {
        self.mark = mark
        kind = mark.kind
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let word = ReadingPracticeViewController.label(mark.text, .headline)
        word.accessibilityIdentifier = "readingMarkWord"

        for kind in ReadingMark.kinds {
            let button = LiquidGlass.button(configuration: LiquidGlass.gray(), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.kind = self.kind == kind ? "" : kind
                self.showKind()
                self.changed()
            })
            button.accessibilityIdentifier = "readingMarkKind-\(kind)"
            kindButtons.append((kind: kind, button: button))
        }
        let rows = stride(from: 0, to: kindButtons.count, by: 2).map { i in
            let row = UIStackView(arrangedSubviews: kindButtons[i..<min(i + 2, kindButtons.count)].map(\.button))
            row.spacing = 8
            row.distribution = .fillEqually
            return row
        }
        showKind()

        comment.text = mark.comment
        comment.font = .preferredFont(forTextStyle: .body)
        comment.adjustsFontForContentSizeCategory = true
        comment.backgroundColor = .secondarySystemBackground
        comment.layer.cornerRadius = 10
        comment.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        comment.textContainer.lineFragmentPadding = 0
        comment.delegate = self
        comment.accessibilityLabel = "わからなかった理由"
        comment.accessibilityIdentifier = "readingMarkComment"
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.isHidden = !mark.comment.isEmpty
        comment.addSubview(placeholder)

        var config = LiquidGlass.plain()
        config.title = "印を消す"
        config.image = UIImage(systemName: "trash")
        config.imagePadding = 6
        config.baseForegroundColor = .systemRed
        let remove = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in self?.onRemove?() })
        remove.accessibilityIdentifier = "readingMarkRemove"

        let stack = UIStackView(arrangedSubviews: [word] + rows + [comment, remove])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            comment.heightAnchor.constraint(equalToConstant: 110),
            placeholder.topAnchor.constraint(equalTo: comment.topAnchor, constant: 10),
            placeholder.leadingAnchor.constraint(equalTo: comment.leadingAnchor, constant: 8),
            placeholder.widthAnchor.constraint(equalTo: comment.widthAnchor, constant: -16),
        ])
        let size = stack.systemLayoutSizeFitting(CGSize(width: 328, height: 0), withHorizontalFittingPriority: .required,
                                                 verticalFittingPriority: .fittingSizeLevel)
        preferredContentSize = CGSize(width: 360, height: size.height + 28)
    }

    private func showKind() {
        for item in kindButtons {
            let on = item.kind == kind
            var config = on ? LiquidGlass.borderedProminent() : LiquidGlass.gray()
            config.title = item.kind
            config.titleLineBreakMode = .byWordWrapping
            item.button.configuration = config
            item.button.accessibilityTraits = on ? [.button, .selected] : .button
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        changed()
    }

    private func changed() { onChange?(kind, comment.text) }
}

/// 本文の下の「わからなかった所」。印が無い時は出さない。押すと、その場所と理由の窓を開く。
@MainActor
final class ReadingMarkListView: UIView {
    var onOpen: ((ReadingMark) -> Void)?
    private let stack = UIStackView()
    private var shown: (marks: [ReadingMark], pending: Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        accessibilityIdentifier = "readingMarkList"
        isHidden = true
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16), stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func show(_ marks: [ReadingMark], pending: Bool) {
        if let shown, shown.marks == marks, shown.pending == pending { return }
        shown = (marks: marks, pending: pending)
        isHidden = marks.isEmpty
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.addArrangedSubview(ReadingPracticeViewController.label("わからなかった所 \(marks.count)", .headline))
        for mark in marks {
            var config = UIButton.Configuration.plain()
            config.title = mark.text
            config.subtitle = mark.hasReason ? mark.reasonLine : "理由はまだ書いていません"
            config.titleAlignment = .leading
            config.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
            let row = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.onOpen?(mark) })
            row.contentHorizontalAlignment = .leading
            row.accessibilityIdentifier = "readingMarkRow"
            stack.addArrangedSubview(row)
        }
        stack.addArrangedSubview(ReadingPracticeViewController.label(
            pending ? "まだ家のサーバーに送っていません。つながると自動で送ります。" : "家のサーバーに送りました。Claudeが読めます。",
            .footnote, color: .secondaryLabel))
    }
}
