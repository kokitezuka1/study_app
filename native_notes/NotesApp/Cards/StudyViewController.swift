import UIKit

/// カードをめくる画面。表を大きく出し、タップかスペースで答えを見て、4つの評価で次へ進む。
/// キーボード: 1〜4 で評価、スペースで答え（答えが出ていれば「正解」）、→ 正解、← もう一度、⌘Z 取り消し、esc 閉じる。
@MainActor
final class StudyViewController: UIViewController {
    private let library: CardLibrary
    private var session: StudySession

    private let progressView = UIProgressView(progressViewStyle: .default)
    private let positionLabel = UILabel()
    private let cardView = UIView()
    private let scrollView = UIScrollView()
    private let cardStack = UIStackView()
    private let frontLabel = UILabel()
    private let choicesLabel = UILabel()
    private let divider = UIView()
    private let answerLabel = UILabel()
    private let detailLabel = UILabel()
    private let revealButton = UIButton(configuration: .borderedProminent())
    private let gradeStack = UIStackView()
    private let contentStack = UIStackView()
    private var gradeButtons: [ReviewGrade: UIButton] = [:]
    private lazy var undoItem = UIBarButtonItem(
        image: UIImage(systemName: "arrow.uturn.backward"),
        primaryAction: UIAction(title: "取り消す") { [weak self] _ in self?.undo() }
    )

    init(library: CardLibrary, title: String, session: StudySession) {
        self.library = library
        self.session = session
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var store: CardStore { library.store }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        undoItem.accessibilityLabel = "取り消す"
        navigationItem.rightBarButtonItem = undoItem
        buildLayout()
        render(animated: false)
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    // MARK: 組み立て

    private func buildLayout() {
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        positionLabel.textColor = .secondaryLabel
        positionLabel.textAlignment = .center
        progressView.trackTintColor = .tertiarySystemFill

        cardView.backgroundColor = .secondarySystemGroupedBackground
        cardView.layer.cornerRadius = 20
        cardView.layer.cornerCurve = .continuous
        cardView.accessibilityIdentifier = "studyCard"
        cardView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(cardTapped)))

        frontLabel.font = .systemFont(ofSize: 34, weight: .semibold)
        frontLabel.adjustsFontForContentSizeCategory = true
        frontLabel.numberOfLines = 0
        frontLabel.textAlignment = .center
        frontLabel.accessibilityIdentifier = "cardFront"

        choicesLabel.font = .preferredFont(forTextStyle: .title3)
        choicesLabel.textColor = .secondaryLabel
        choicesLabel.numberOfLines = 0
        choicesLabel.textAlignment = .center

        divider.backgroundColor = .separator
        divider.heightAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)).isActive = true

        answerLabel.font = .systemFont(ofSize: 28, weight: .medium)
        answerLabel.adjustsFontForContentSizeCategory = true
        answerLabel.textColor = .tintColor
        answerLabel.numberOfLines = 0
        answerLabel.textAlignment = .center
        answerLabel.accessibilityIdentifier = "cardAnswer"

        detailLabel.numberOfLines = 0
        detailLabel.textAlignment = .natural

        cardStack.axis = .vertical
        cardStack.spacing = 20
        cardStack.alignment = .fill
        for v in [frontLabel, choicesLabel, divider, answerLabel, detailLabel] { cardStack.addArrangedSubview(v) }

        scrollView.alwaysBounceVertical = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(scrollView)
        scrollView.addSubview(cardStack)

        var reveal = UIButton.Configuration.borderedProminent()
        reveal.title = "答えを見る"
        reveal.buttonSize = .large
        reveal.cornerStyle = .large
        revealButton.configuration = reveal
        revealButton.accessibilityIdentifier = "revealButton"
        revealButton.addAction(UIAction { [weak self] _ in self?.reveal() }, for: .primaryActionTriggered)

        gradeStack.axis = .horizontal
        gradeStack.distribution = .fillEqually
        gradeStack.spacing = 10
        for grade in [ReviewGrade.again, .hard, .good, .easy] {
            let button = UIButton(configuration: .gray())
            button.accessibilityIdentifier = "grade\(grade.rawValue)"
            button.addAction(UIAction { [weak self] _ in self?.grade(grade) }, for: .primaryActionTriggered)
            gradeButtons[grade] = button
            gradeStack.addArrangedSubview(button)
        }

        let bottom = UIView()
        [revealButton, gradeStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            bottom.addSubview($0)
            NSLayoutConstraint.activate([
                $0.leadingAnchor.constraint(equalTo: bottom.leadingAnchor),
                $0.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
                $0.topAnchor.constraint(equalTo: bottom.topAnchor),
                $0.bottomAnchor.constraint(equalTo: bottom.bottomAnchor),
            ])
        }

        let top = UIStackView(arrangedSubviews: [positionLabel, progressView])
        top.axis = .vertical
        top.spacing = 8

        let content = contentStack
        for v in [top, cardView, bottom] { content.addArrangedSubview(v) }
        content.axis = .vertical
        content.spacing = 20
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)

        let guide = view.readableContentGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -20),
            bottom.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),

            scrollView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: cardView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),

            cardStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 28),
            cardStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -28),
            cardStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 32),
            cardStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            cardStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -56),
            // 中身が少ないときは真ん中に寄せる。
            cardStack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor, constant: -64)
                .withPriority(.defaultHigh),
        ])
    }

    // MARK: 表示

    private func render(animated: Bool) {
        undoItem.isEnabled = !session.history.isEmpty
        guard let item = session.current else {
            showSummary()
            return
        }
        contentUnavailableConfiguration = nil
        contentStack.isHidden = false
        let card = item.card
        let pos = session.position
        positionLabel.text = session.isRedoRound
            ? "やり直し \(pos.index) / \(pos.total)"
            : "\(pos.index) / \(pos.total)"
        progressView.setProgress(Float(pos.index - 1) / Float(max(pos.total, 1)), animated: animated)

        let apply = { [self] in
            frontLabel.text = card.front
            choicesLabel.text = card.choices.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            choicesLabel.isHidden = card.choices.isEmpty
            let revealed = session.revealed
            divider.isHidden = !revealed
            answerLabel.isHidden = !revealed
            answerLabel.text = card.answer
            let details = Self.details(of: card)
            detailLabel.attributedText = details
            detailLabel.isHidden = !revealed || details.length == 0
            revealButton.isHidden = revealed
            gradeStack.isHidden = !revealed
            if revealed { updateGradeButtons(item) }
            scrollView.setContentOffset(.zero, animated: false)
        }
        if animated {
            UIView.transition(with: cardView, duration: 0.18, options: .transitionCrossDissolve, animations: apply)
        } else {
            apply()
        }
        cardView.accessibilityLabel = card.front
    }

    private func updateGradeButtons(_ item: StudySession.Item) {
        let preview = CardScheduling.preview(store.stateOf(item.deck, item.card.id), now: Date())
        for (grade, button) in gradeButtons {
            var config = grade == .good ? UIButton.Configuration.borderedProminent() : UIButton.Configuration.gray()
            config.title = grade.label
            config.subtitle = preview[grade].map(formatReviewInterval)
            config.titleAlignment = .center
            config.buttonSize = .large
            config.cornerStyle = .large
            if grade == .again { config.baseForegroundColor = .systemRed }
            button.configuration = config
            button.accessibilityHint = config.subtitle.map { "次は\($0)" }
        }
    }

    /// 答えの下の説明（ポイント・訳・語源）。
    static func details(of card: Flashcard) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = UIFont.preferredFont(forTextStyle: .body)
        let caption = UIFont.preferredFont(forTextStyle: .subheadline)
        func add(_ heading: String, _ text: String) {
            guard !text.isEmpty else { return }
            if out.length > 0 { out.append(NSAttributedString(string: "\n\n")) }
            out.append(NSAttributedString(string: heading + "\n", attributes: [
                .font: caption, .foregroundColor: UIColor.secondaryLabel,
            ]))
            out.append(NSAttributedString(string: text, attributes: [
                .font: body, .foregroundColor: UIColor.label,
            ]))
        }
        add("ポイント", card.point)
        add("訳", card.ja)
        if let etym = card.etym {
            var lines: [String] = []
            if !etym.parts.isEmpty { lines.append(etym.parts) }
            if !etym.note.isEmpty { lines.append(etym.note) }
            if !etym.related.isEmpty { lines.append("仲間: " + etym.related.map { "\($0.word) \($0.ja)" }.joined(separator: "、")) }
            add("語源", lines.joined(separator: "\n"))
        }
        return out
    }

    private func showSummary() {
        contentStack.isHidden = true
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "checkmark.circle")
        config.text = "おつかれさまでした"
        let total = session.history.count
        let parts = [ReviewGrade.again, .hard, .good, .easy]
            .map { "\($0.label) \(session.count($0))" }
            .joined(separator: "・")
        config.secondaryText = "\(total)回めくりました。\n\(parts)"
        var done = UIButton.Configuration.borderedProminent()
        done.title = "閉じる"
        config.button = done
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.close() }
        if !session.missed.isEmpty {
            var again = UIButton.Configuration.plain()
            again.title = "まちがえた\(session.missed.count)枚をもう一度"
            config.secondaryButton = again
            config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in self?.restartMissed() }
        }
        contentUnavailableConfiguration = config
    }

    // MARK: 操作

    @objc private func cardTapped() {
        if !session.revealed { reveal() }
    }

    private func reveal() {
        guard session.current != nil, !session.revealed else { return }
        session.reveal()
        render(animated: true)
    }

    private func grade(_ grade: ReviewGrade) {
        guard let item = session.current, session.revealed else { return }
        let before = store.stateOf(item.deck, item.card.id)
        store.answer(item.deck, item.card.id, grade: grade)
        session.grade(grade, before: before)
        UISelectionFeedbackGenerator().selectionChanged()
        render(animated: true)
    }

    private func undo() {
        guard let rating = session.undo() else { return }
        store.restore(rating.item.deck, rating.item.card.id, to: rating.before)
        render(animated: true)
    }

    private func restartMissed() {
        let missed = session.missed
        var seen: Set<String> = []
        let items = session.history.map(\.item).filter { missed.contains($0.card.id) && seen.insert($0.card.id).inserted }
        session = StudySession(items: items)
        render(animated: true)
    }

    private func close() {
        library.saveNow()
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    // MARK: キーボード

    override var keyCommands: [UIKeyCommand]? {
        var list: [UIKeyCommand] = [
            UIKeyCommand(title: "答えを見る・正解", action: #selector(spacePressed), input: " "),
            UIKeyCommand(title: "取り消す", action: #selector(undoPressed), input: "z", modifierFlags: .command),
            UIKeyCommand(title: "正解", action: #selector(rightPressed), input: UIKeyCommand.inputRightArrow),
            UIKeyCommand(title: "もう一度", action: #selector(leftPressed), input: UIKeyCommand.inputLeftArrow),
            UIKeyCommand(title: "閉じる", action: #selector(escapePressed), input: UIKeyCommand.inputEscape),
        ]
        for grade in [ReviewGrade.again, .hard, .good, .easy] {
            list.append(UIKeyCommand(title: grade.label, action: #selector(numberPressed(_:)), input: "\(grade.rawValue)"))
        }
        list.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return list
    }

    @objc private func spacePressed() {
        if session.revealed { grade(.good) } else { reveal() }
    }

    @objc private func rightPressed() {
        if session.revealed { grade(.good) } else { reveal() }
    }

    @objc private func leftPressed() {
        if session.revealed { grade(.again) } else { reveal() }
    }

    @objc private func undoPressed() { undo() }

    @objc private func escapePressed() { close() }

    @objc private func numberPressed(_ command: UIKeyCommand) {
        guard let input = command.input, let raw = Int(input), let g = ReviewGrade(rawValue: raw) else { return }
        if session.revealed { grade(g) } else { reveal() }
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
