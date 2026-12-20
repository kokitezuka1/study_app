import UIKit

/// AI が作った4択問題を解く画面（今のアプリの AiQuizScreen と AiFlashcardScreen）。
/// - 4択クイズ: 選択肢をタップすると正解が緑、選んだ誤りが赤になり、解説が出る。
/// - フラッシュカード: カードをタップで裏返し（答えと解説）、「できた」「まちがえた」を自分で付ける。
/// 横にめくって次の問題へ。全部答えると「結果を見る」。答えの記録は onAnswer で呼ぶ側に任せる。
@MainActor
final class AIQuizViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    enum Mode {
        case quiz, flashcard

        var title: String { self == .quiz ? "4択クイズ" : "フラッシュカード" }
    }

    private let allItems: [AIQuizItem]
    private let mode: Mode
    private let onAnswer: (AIQuizItem, Bool) -> Void

    private var round: [AIQuizItem] = []
    private var answered: [String: Bool] = [:]
    private var wrong: [AIQuizItem] = []
    private var index = 0
    private var cards: [UIViewController] = []

    private let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                             options: [.interPageSpacing: 16])
    private let pageControl = UIPageControl()
    private let resultButton = LiquidGlass.button(configuration: LiquidGlass.filled())
    private var resultView: AIStudyResultView?

    init(items: [AIQuizItem], mode: Mode, onAnswer: @escaping (AIQuizItem, Bool) -> Void) {
        allItems = items
        self.mode = mode
        self.onAnswer = onAnswer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AIStudyStyle.background
        navigationItem.largeTitleDisplayMode = .never

        addChild(pager)
        pager.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.dataSource = self
        pager.delegate = self

        pageControl.translatesAutoresizingMaskIntoConstraints = false
        pageControl.currentPageIndicatorTintColor = .label
        pageControl.pageIndicatorTintColor = .tertiaryLabel
        pageControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.go(to: self.pageControl.currentPage)
        }, for: .valueChanged)
        view.addSubview(pageControl)

        var config = LiquidGlass.filled()
        config.title = "結果を見る"
        config.image = UIImage(systemName: "flag.checkered")
        config.imagePadding = 6
        config.cornerStyle = .large
        config.buttonSize = .large
        resultButton.configuration = config
        resultButton.translatesAutoresizingMaskIntoConstraints = false
        resultButton.addAction(UIAction { [weak self] _ in self?.showResult() }, for: .primaryActionTriggered)
        view.addSubview(resultButton)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            pager.view.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            pager.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pager.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageControl.topAnchor.constraint(equalTo: pager.view.bottomAnchor, constant: 8),
            pageControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            resultButton.topAnchor.constraint(equalTo: pageControl.bottomAnchor, constant: 8),
            resultButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            resultButton.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            resultButton.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 20),
            resultButton.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
        ])
        let wide = resultButton.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        wide.isActive = true

        startRound(allItems)
    }

    // MARK: ラウンド

    private func startRound(_ items: [AIQuizItem]) {
        resultView?.removeFromSuperview()
        resultView = nil
        round = items
        answered = [:]
        wrong = []
        index = 0
        cards = items.map { item -> UIViewController in
            switch mode {
            case .quiz:
                let card = AIQuizCardViewController(item: item)
                card.onAnswer = { [weak self] correct in self?.handle(item, correct: correct) }
                return card
            case .flashcard:
                let card = AIFlashcardCardViewController(item: item)
                card.onAnswer = { [weak self] correct in self?.handle(item, correct: correct) }
                return card
            }
        }
        pageControl.numberOfPages = cards.count
        pageControl.isHidden = cards.count <= 1
        if let first = cards.first {
            pager.setViewControllers([first], direction: .forward, animated: false)
        }
        updateChrome()
    }

    private func handle(_ item: AIQuizItem, correct: Bool) {
        guard answered[item.id] == nil else { return }
        answered[item.id] = correct
        if !correct { wrong.append(item) }
        onAnswer(item, correct)
        updateChrome()
    }

    private func updateChrome() {
        title = round.isEmpty || resultView != nil ? mode.title : "\(mode.title)（\(index + 1)/\(round.count)）"
        pageControl.currentPage = index
        let done = !round.isEmpty && answered.count == round.count
        resultButton.isHidden = !done
    }

    private func go(to page: Int) {
        guard page >= 0, page < cards.count, page != index else { return }
        pager.setViewControllers([cards[page]], direction: page > index ? .forward : .reverse, animated: true)
        index = page
        updateChrome()
    }

    private func showResult() {
        let result = AIStudyResultView(total: round.count, wrongLabels: wrong.map(\.shortLabel))
        result.onRetryWrong = { [weak self] in
            guard let self else { return }
            self.startRound(self.wrong)
        }
        result.onRestart = { [weak self] in
            guard let self else { return }
            self.startRound(self.allItems)
        }
        result.onFinish = { [weak self] in self?.finish() }
        result.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(result)
        NSLayoutConstraint.activate([
            result.topAnchor.constraint(equalTo: view.topAnchor),
            result.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            result.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            result.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        resultView = result
        updateChrome()
    }

    private func finish() {
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    // MARK: めくる

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let i = cards.firstIndex(where: { $0 === viewController }), i > 0 else { return nil }
        return cards[i - 1]
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let i = cards.firstIndex(where: { $0 === viewController }), i + 1 < cards.count else { return nil }
        return cards[i + 1]
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let current = pageViewController.viewControllers?.first,
              let i = cards.firstIndex(where: { $0 === current }) else { return }
        index = i
        updateChrome()
    }

    // MARK: キーボード（← → で前後）

    override var keyCommands: [UIKeyCommand]? {
        [
            // 名前を付けると、⌘ を長押しした時の一覧にも出る。
            UIKeyCommand(title: "次の問題", action: #selector(nextCard), input: UIKeyCommand.inputRightArrow),
            UIKeyCommand(title: "前の問題", action: #selector(previousCard), input: UIKeyCommand.inputLeftArrow),
        ]
    }

    @objc private func nextCard() { go(to: index + 1) }
    @objc private func previousCard() { go(to: index - 1) }
}

// MARK: - 4択の1問

@MainActor
final class AIQuizCardViewController: UIViewController {
    let item: AIQuizItem
    var onAnswer: ((Bool) -> Void)?
    private var buttons: [UIButton] = []
    private let explanation = AIStudyStyle.label("", style: .callout, color: .secondaryLabel)
    private var selected: Int?

    init(item: AIQuizItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let question = AIStudyStyle.label(item.question, style: .title3)
        let stack = UIStackView(arrangedSubviews: [question])
        stack.axis = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(20, after: question)
        for (i, choice) in item.choices.enumerated() {
            var config = LiquidGlass.gray()
            config.title = choice
            config.titleAlignment = .leading
            config.cornerStyle = .large
            config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            let button = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in self?.choose(i) })
            button.contentHorizontalAlignment = .leading
            button.titleLabel?.numberOfLines = 0
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        explanation.isHidden = true
        stack.addArrangedSubview(explanation)

        let card = AIStudyStyle.card(stack, padding: 22)
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(card)
        let frame = scroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            card.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            card.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            card.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: frame.leadingAnchor, constant: 20),
        ])
        let wide = card.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        wide.isActive = true
    }

    private func choose(_ i: Int) {
        guard selected == nil else { return }
        selected = i
        for (j, button) in buttons.enumerated() {
            var config = button.configuration ?? .gray()
            if j == item.correctIndex {
                config.baseBackgroundColor = .systemGreen
                config.baseForegroundColor = .white
                config.image = UIImage(systemName: "checkmark.circle.fill")
            } else if j == i {
                config.baseBackgroundColor = .systemRed
                config.baseForegroundColor = .white
                config.image = UIImage(systemName: "xmark.circle.fill")
            } else {
                config.baseForegroundColor = .tertiaryLabel
            }
            config.imagePlacement = .trailing
            config.imagePadding = 8
            button.configuration = config
            button.isUserInteractionEnabled = false
        }
        explanation.text = item.explanation.isEmpty ? "解説はありません" : item.explanation
        UIView.animate(withDuration: 0.25) { self.explanation.isHidden = false }
        let correct = AIQuizPractice.isCorrect(item, choice: i)
        UINotificationFeedbackGenerator().notificationOccurred(correct ? .success : .error)
        UIAccessibility.post(notification: .announcement, argument: correct ? "正解" : "不正解。正解は\(item.correctAnswer)")
        onAnswer?(correct)
    }
}

// MARK: - フラッシュカードの1枚

@MainActor
final class AIFlashcardCardViewController: UIViewController {
    let item: AIQuizItem
    var onAnswer: ((Bool) -> Void)?
    private let face = UIView()
    private let faceLabel = UILabel()
    private let hint = UILabel()
    private let detail = UILabel()
    private let buttons = UIStackView()
    private var showingBack = false
    private var answered = false

    init(item: AIQuizItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        face.backgroundColor = AIStudyStyle.cardBackground
        face.layer.cornerRadius = 20
        face.layer.cornerCurve = .continuous
        face.isAccessibilityElement = true
        face.accessibilityTraits = .button
        face.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(flip)))

        faceLabel.numberOfLines = 0
        faceLabel.textAlignment = .center
        faceLabel.adjustsFontForContentSizeCategory = true
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.textAlignment = .center
        detail.font = .preferredFont(forTextStyle: .body)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        detail.textAlignment = .center
        let inner = UIStackView(arrangedSubviews: [faceLabel, detail, hint])
        inner.axis = .vertical
        inner.spacing = 14
        inner.translatesAutoresizingMaskIntoConstraints = false
        face.addSubview(inner)

        var wrongConfig = LiquidGlass.tinted()
        wrongConfig.title = "まちがえた"
        wrongConfig.image = UIImage(systemName: "xmark")
        wrongConfig.imagePadding = 6
        wrongConfig.baseForegroundColor = .systemRed
        wrongConfig.baseBackgroundColor = .systemRed
        wrongConfig.cornerStyle = .large
        wrongConfig.buttonSize = .large
        var rightConfig = LiquidGlass.filled()
        rightConfig.title = "できた"
        rightConfig.image = UIImage(systemName: "circle")
        rightConfig.imagePadding = 6
        rightConfig.baseBackgroundColor = .systemGreen
        rightConfig.cornerStyle = .large
        rightConfig.buttonSize = .large
        buttons.addArrangedSubview(LiquidGlass.button(configuration: wrongConfig, primaryAction: UIAction { [weak self] _ in self?.report(false) }))
        buttons.addArrangedSubview(LiquidGlass.button(configuration: rightConfig, primaryAction: UIAction { [weak self] _ in self?.report(true) }))
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 12
        buttons.alpha = 0

        let column = UIStackView(arrangedSubviews: [face, buttons])
        column.axis = .vertical
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: face.leadingAnchor, constant: 24),
            inner.trailingAnchor.constraint(equalTo: face.trailingAnchor, constant: -24),
            inner.centerYAnchor.constraint(equalTo: face.centerYAnchor),
            inner.topAnchor.constraint(greaterThanOrEqualTo: face.topAnchor, constant: 24),
            face.heightAnchor.constraint(greaterThanOrEqualToConstant: 280),
            column.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            column.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -8),
            column.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 20),
        ])
        let wide = column.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        wide.isActive = true
        let tall = face.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.7)
        tall.priority = .defaultLow
        tall.isActive = true
        render()
    }

    private func render() {
        if showingBack {
            faceLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
            faceLabel.text = item.correctAnswer
            detail.text = item.explanation
            detail.isHidden = item.explanation.isEmpty
            hint.text = nil
            face.accessibilityLabel = "答え: \(item.correctAnswer)。\(item.explanation)"
        } else {
            faceLabel.font = .preferredFont(forTextStyle: .title2)
            faceLabel.text = item.question
            detail.isHidden = true
            hint.text = "タップして答えを見る"
            face.accessibilityLabel = item.question
            face.accessibilityHint = "ダブルタップで答えを見る"
        }
    }

    @objc private func flip() {
        showingBack.toggle()
        UIView.transition(with: face, duration: 0.4,
                          options: showingBack ? .transitionFlipFromRight : .transitionFlipFromLeft,
                          animations: { self.render() })
        if showingBack, !answered {
            UIView.animate(withDuration: 0.25) { self.buttons.alpha = 1 }
        }
    }

    private func report(_ correct: Bool) {
        guard !answered else { return }
        answered = true
        for case let button as UIButton in buttons.arrangedSubviews { button.isEnabled = false }
        onAnswer?(correct)
    }
}
