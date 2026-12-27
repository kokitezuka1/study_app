import UIKit

/// カードをめくる画面。表を大きく出し、タップかスペースで答えを見て、4つの評価で次へ進む。
/// キーボード: 1〜4 で評価、スペースで答え（答えが出ていれば「正解」）、→ 正解、← もう一度、⌘Z 取り消し、esc 閉じる。
/// 選択問題は、答えを見ると正解の選択肢が緑になる。「書いて答える」をオンにすると下に書く枠が出て、
/// 答えを見たときに書いた文字を端末の中で読み、正解と合っていそうかを出す（今のアプリと同じ）。
/// 「キーボードで答える」をオンにすると入力欄が出て、return で答えを見て、打った答えと正解を照らす。
/// 1枚にかけた時間（60秒で頭打ち）を、その日・その束の「カードをやった時間」に足す（家のサーバーへ送る）。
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
    private let choicesStack = UIStackView()
    private var choiceRows: [ChoiceRowView] = []
    private let hintLabel = UILabel()
    private let answerPad = AnswerPadView()
    private var writeMode: Bool {
        get { UserDefaults.standard.bool(forKey: Self.writeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.writeKey) }
    }
    static let writeKey = "cards.write"
    private let typeStack = UIStackView()
    private let answerField = UITextField()
    private let typeResultLabel = UILabel()
    private var typeMode: Bool {
        get { UserDefaults.standard.bool(forKey: Self.typeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.typeKey) }
    }
    static let typeKey = "cards.type"
    /// 今のカードを出した時刻（カードをやった時間を測る）。
    private var cardShownAt = Date()
    /// 読み取りの途中で別のカードへ進んだら、結果を捨てるための番号。
    private var readingToken = 0
    private let divider = UIView()
    private let answerLabel = UILabel()
    private let detailLabel = UILabel()
    private let revealButton = LiquidGlass.button(configuration: LiquidGlass.borderedProminent())
    private let gradeStack = UIStackView()
    private let contentStack = UIStackView()
    private var gradeButtons: [ReviewGrade: UIButton] = [:]
    private lazy var writeItem = UIBarButtonItem(
        image: UIImage(systemName: "hand.draw"),
        primaryAction: UIAction(title: "書いて答える") { [weak self] _ in self?.toggleWrite() }
    )
    private lazy var typeItem = UIBarButtonItem(
        image: UIImage(systemName: "keyboard"),
        primaryAction: UIAction(title: "キーボードで答える") { [weak self] _ in self?.toggleType() }
    )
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
        writeItem.accessibilityIdentifier = "writeToggle"
        typeItem.accessibilityIdentifier = "typeToggle"
        navigationItem.rightBarButtonItems = [undoItem, writeItem, typeItem]
        // 書く枠と入力欄は、どちらか一方だけ。
        if writeMode && typeMode { typeMode = false }
        buildLayout()
        updateWriteItem()
        updateTypeItem()
        render(animated: false)
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        cardShownAt = Date()
        focusAnswerFieldOrSelf()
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

        choicesStack.axis = .vertical
        choicesStack.spacing = 8

        hintLabel.font = .preferredFont(forTextStyle: .footnote)
        hintLabel.textColor = .tertiaryLabel
        hintLabel.numberOfLines = 0
        hintLabel.textAlignment = .center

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
        for v in [frontLabel, choicesStack, hintLabel, divider, answerLabel, detailLabel] { cardStack.addArrangedSubview(v) }

        scrollView.alwaysBounceVertical = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(scrollView)
        scrollView.addSubview(cardStack)

        var reveal = LiquidGlass.borderedProminent()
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
            let button = LiquidGlass.button(configuration: LiquidGlass.gray())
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

        answerField.borderStyle = .roundedRect
        answerField.font = .preferredFont(forTextStyle: .title3)
        answerField.adjustsFontForContentSizeCategory = true
        answerField.placeholder = "答えを入力して return"
        answerField.autocorrectionType = .no
        answerField.autocapitalizationType = .none
        answerField.spellCheckingType = .no
        answerField.smartQuotesType = .no
        answerField.smartDashesType = .no
        answerField.returnKeyType = .done
        answerField.clearButtonMode = .whileEditing
        answerField.accessibilityIdentifier = "typedAnswer"
        answerField.addAction(UIAction { [weak self] _ in self?.typedReturn() }, for: .editingDidEndOnExit)
        typeResultLabel.font = .preferredFont(forTextStyle: .subheadline)
        typeResultLabel.adjustsFontForContentSizeCategory = true
        typeResultLabel.numberOfLines = 0
        typeResultLabel.textAlignment = .center
        typeResultLabel.isHidden = true
        typeStack.axis = .vertical
        typeStack.spacing = 8
        typeStack.addArrangedSubview(answerField)
        typeStack.addArrangedSubview(typeResultLabel)

        let content = contentStack
        for v in [top, cardView, typeStack, answerPad, bottom] { content.addArrangedSubview(v) }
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
            answerPad.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.28).withPriority(.defaultHigh),
            answerPad.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            answerPad.heightAnchor.constraint(lessThanOrEqualToConstant: 300),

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
            ? "まちがえたカード \(pos.index) / \(pos.total)"
            : (session.resumed && pos.index == 1 ? "続きから・" : "") + "\(pos.index) / \(pos.total)"
        progressView.setProgress(Float(pos.index - 1) / Float(max(pos.total, 1)), animated: animated)

        let apply = { [self] in
            frontLabel.text = card.front
            // 短い表は大きく、長い文や選択問題は読みやすい大きさで（今のアプリと同じ考え方）。
            let short = card.front.count <= 24 && card.choices.isEmpty
            frontLabel.font = short ? .systemFont(ofSize: 34, weight: .semibold) : .systemFont(ofSize: 22, weight: .medium)
            frontLabel.textAlignment = short ? .center : .natural
            let revealed = session.revealed
            updateChoices(card, revealed: revealed)
            hintLabel.isHidden = revealed
            hintLabel.text = writeMode ? "下に答えを書いてから、タップして答えを見る"
                : typeMode ? "答えを入力して return（タップでも答えを見られる）" : "思い出したら、タップして答えを見る"
            answerField.isEnabled = !revealed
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
        let preview = CardScheduling.preview(store.stateOf(item.deck, item.card.id), now: Date(),
                                             pace: store.reviewPace(item.deck, cardId: item.card.id), cardId: item.card.id)
        for (grade, button) in gradeButtons {
            var config = grade == .good ? LiquidGlass.borderedProminent() : LiquidGlass.gray()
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
        var done = LiquidGlass.borderedProminent()
        done.title = "閉じる"
        config.button = done
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.close() }
        if !session.missed.isEmpty {
            var again = LiquidGlass.plain()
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
        readHandwritingIfNeeded()
        judgeTypedAnswerIfNeeded()
    }

    private func grade(_ grade: ReviewGrade) {
        guard let item = session.current, session.revealed else { return }
        let before = store.stateOf(item.deck, item.card.id)
        store.answer(item.deck, item.card.id, grade: grade)
        session.grade(grade, before: before)
        let now = Date()
        let spent = Int((now.timeIntervalSince(cardShownAt) * 1000).rounded())
        StudyLogStore.shared.addStudyTime(deck: item.deck, millis: max(0, spent), at: now)
        ActivityLog.shared.add(ActivityEntry(start: cardShownAt, end: now, counts: grade == .again ? [.cards: 1, .missed: 1] : [.cards: 1],
                                             detail: store.decks[item.deck]?.title ?? ""))
        cardShownAt = now
        saveResume()
        UISelectionFeedbackGenerator().selectionChanged()
        resetPad()
        render(animated: true)
        focusAnswerFieldOrSelf()
    }

    private func undo() {
        guard let rating = session.undo() else { return }
        store.restore(rating.item.deck, rating.item.card.id, to: rating.before)
        saveResume()
        resetPad()
        cardShownAt = Date()
        render(animated: true)
        focusAnswerFieldOrSelf()
    }

    // MARK: 選択肢

    private func updateChoices(_ card: Flashcard, revealed: Bool) {
        choicesStack.isHidden = card.choices.isEmpty
        let correct = AnswerJudge.correctChoice(card)
        while choiceRows.count < card.choices.count {
            let row = ChoiceRowView()
            choiceRows.append(row)
            choicesStack.addArrangedSubview(row)
        }
        for (i, row) in choiceRows.enumerated() {
            guard i < card.choices.count else {
                row.isHidden = true
                continue
            }
            row.isHidden = false
            row.configure(number: i + 1, text: card.choices[i],
                          highlight: revealed && correct == i,
                          dim: revealed && correct != nil && correct != i)
        }
    }

    // MARK: 書いて答える

    private func toggleWrite() {
        writeMode.toggle()
        if writeMode && typeMode {
            typeMode = false
            updateTypeItem()
        }
        updateWriteItem()
        resetPad()
        render(animated: false)
        focusAnswerFieldOrSelf()
    }

    private func updateWriteItem() {
        let on = writeMode
        writeItem.image = UIImage(systemName: on ? "hand.draw.fill" : "hand.draw")
        writeItem.accessibilityLabel = on ? "書いて答える: オン" : "書いて答える: オフ"
        answerPad.isHidden = !on
    }

    private func resetPad() {
        readingToken += 1
        answerPad.clear()
        answerPad.showFooter(nil)
        answerField.text = nil
        typeResultLabel.text = nil
        typeResultLabel.isHidden = true
    }

    // MARK: キーボードで答える

    private func toggleType() {
        typeMode.toggle()
        if typeMode && writeMode {
            writeMode = false
            updateWriteItem()
        }
        updateTypeItem()
        resetPad()
        render(animated: false)
        focusAnswerFieldOrSelf()
    }

    private func updateTypeItem() {
        let on = typeMode
        typeItem.image = UIImage(systemName: on ? "keyboard.fill" : "keyboard")
        typeItem.accessibilityLabel = on ? "キーボードで答える: オン" : "キーボードで答える: オフ"
        typeStack.isHidden = !on
    }

    /// 入力欄が出ていてまだ答えを見ていなければ入力欄へ、そうでなければ画面自身へ（1〜4 の評価キーのため）。
    private func focusAnswerFieldOrSelf() {
        guard isViewLoaded, view.window != nil else { return }
        if typeMode, session.current != nil, !session.revealed {
            answerField.isEnabled = true
            answerField.becomeFirstResponder()
        } else {
            if answerField.isFirstResponder { answerField.resignFirstResponder() }
            becomeFirstResponder()
        }
    }

    /// 入力欄で return: 答えを見る（キーボードを閉じ、評価のキーが効くようにする）。
    private func typedReturn() {
        if session.revealed {
            becomeFirstResponder()
            return
        }
        reveal()
        becomeFirstResponder()
    }

    /// 答えを見たとき、打った答えと正解を照らす。
    private func judgeTypedAnswerIfNeeded() {
        guard typeMode, let card = session.current?.card else { return }
        let typed = (answerField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if answerField.isFirstResponder { answerField.resignFirstResponder() }
        guard !typed.isEmpty else {
            typeResultLabel.isHidden = true
            return
        }
        typeResultLabel.isHidden = false
        switch TypedAnswer.judge(typed, card: card) {
        case true?:
            typeResultLabel.text = "入力: \(typed)　合っていそう"
            typeResultLabel.textColor = .systemGreen
        case false?:
            typeResultLabel.text = "入力: \(typed)　違うかも"
            typeResultLabel.textColor = .systemOrange
        case nil:
            typeResultLabel.text = "入力: \(typed)"
            typeResultLabel.textColor = .secondaryLabel
        }
        becomeFirstResponder()
    }

    /// 答えを見たとき、書いた文字を読んで正解と照らす。
    private func readHandwritingIfNeeded() {
        guard writeMode, let card = session.current?.card, let png = answerPad.pngForReading() else { return }
        readingToken += 1
        let token = readingToken
        answerPad.showFooter("読み取り中…")
        Task { [weak self] in
            let text = await HandwritingReader.read(png: png)
            guard let self, token == self.readingToken else { return }
            guard let text else {
                self.answerPad.showFooter("読み取れませんでした")
                return
            }
            let line = text.replacingOccurrences(of: "\n", with: " ")
            switch AnswerJudge.judge(written: line, answer: card.answer) {
            case true?:
                self.answerPad.showFooter("読み取り: \(line)　合っていそう", color: .systemGreen)
            case false?:
                self.answerPad.showFooter("読み取り: \(line)　違うかも", color: .systemOrange)
            case nil:
                self.answerPad.showFooter("読み取り: \(line)")
            }
        }
    }

    // MARK: 続きから

    /// まだめくっていないカードを覚えておく（閉じても次に続きから。ほかの端末にも送る）。
    private func saveResume() {
        guard let title else { return }
        if let value = session.resumeJSON(now: Date()) {
            store.setSession(title, value)
        } else if store.session(title) != nil {
            store.setSession(title, nil)
        }
    }

    private func restartMissed() {
        let missed = session.missed
        var seen: Set<String> = []
        let items = session.history.map(\.item).filter { missed.contains($0.card.id) && seen.insert($0.card.id).inserted }
        session = StudySession(items: items)
        resetPad()
        cardShownAt = Date()
        render(animated: true)
        focusAnswerFieldOrSelf()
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
        // 入力欄に打っている間は、スペースや数字を文字として通す（閉じるだけ残す）。
        if answerField.isFirstResponder {
            let esc = UIKeyCommand(title: "閉じる", action: #selector(escapePressed), input: UIKeyCommand.inputEscape)
            return [esc]
        }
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

/// 選択肢の1行。答えを見たとき、正解は緑の枠、ほかは薄くする。
@MainActor
private final class ChoiceRowView: UIView {
    private let numberLabel = UILabel()
    private let textLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        numberLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        numberLabel.textColor = .secondaryLabel
        numberLabel.setContentHuggingPriority(.required, for: .horizontal)
        textLabel.font = .preferredFont(forTextStyle: .body)
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [numberLabel, textLabel])
        row.spacing = 10
        row.alignment = .firstBaseline
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(number: Int, text: String, highlight: Bool, dim: Bool) {
        numberLabel.text = "\(number)"
        textLabel.text = text
        backgroundColor = highlight ? UIColor.systemGreen.withAlphaComponent(0.15) : .tertiarySystemFill
        layer.borderWidth = highlight ? 1.5 : 0
        layer.borderColor = UIColor.systemGreen.cgColor
        alpha = dim ? 0.45 : 1
        accessibilityLabel = "\(number) \(text)" + (highlight ? "、正解" : "")
    }
}
