import UIKit

/// AI が作った記述問題を1問ずつ解き、AI に添削してもらう画面（今のアプリの AiWrittenScreen）。
/// 70点以上を正解とする。採点は grade、記録は onAnswer で呼ぶ側に任せる。
@MainActor
final class AIWrittenViewController: UIViewController, UITextViewDelegate {
    typealias Grade = @MainActor (AIWrittenItem, String) async throws -> AIGradingResult

    private let allItems: [AIWrittenItem]
    private let grade: Grade
    private let onAnswer: (AIWrittenItem, String, AIGradingResult) -> Void

    private var round: [AIWrittenItem] = []
    private var graded: Set<String> = []
    private var wrong: [AIWrittenItem] = []
    private var index = 0
    private var finished = false

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let answerView = UITextView()
    private let placeholder = UILabel()
    private let errorLabel = AIStudyStyle.label("", style: .footnote, color: .systemRed)
    private let submitButton = LiquidGlass.button(configuration: LiquidGlass.filled())
    private var gradingTask: Task<Void, Never>?
    private var resultView: AIStudyResultView?

    init(items: [AIWrittenItem], grade: @escaping Grade,
         onAnswer: @escaping (AIWrittenItem, String, AIGradingResult) -> Void) {
        allItems = items
        self.grade = grade
        self.onAnswer = onAnswer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AIStudyStyle.background
        navigationItem.largeTitleDisplayMode = .never
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let frame = scroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: frame.leadingAnchor, constant: 20),
        ])
        let wide = stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        wide.isActive = true

        answerView.font = .preferredFont(forTextStyle: .body)
        answerView.adjustsFontForContentSizeCategory = true
        answerView.backgroundColor = .secondarySystemGroupedBackground
        answerView.layer.cornerRadius = 12
        answerView.layer.cornerCurve = .continuous
        answerView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        answerView.isScrollEnabled = false
        answerView.delegate = self
        answerView.accessibilityLabel = "解答"
        answerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        placeholder.text = "解答を書いてください"
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.textColor = .placeholderText
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        answerView.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.topAnchor.constraint(equalTo: answerView.topAnchor, constant: 12),
            placeholder.leadingAnchor.constraint(equalTo: answerView.leadingAnchor, constant: 15),
        ])
        submitButton.addAction(UIAction { [weak self] _ in self?.submit() }, for: .primaryActionTriggered)

        startRound(allItems)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || isBeingDismissed { gradingTask?.cancel() }
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        updateSubmit()
    }

    // MARK: ラウンド

    private func startRound(_ items: [AIWrittenItem]) {
        resultView?.removeFromSuperview()
        resultView = nil
        round = items
        graded = []
        wrong = []
        index = 0
        finished = false
        showQuestion()
    }

    private var current: AIWrittenItem? { index < round.count ? round[index] : nil }

    private func showQuestion() {
        guard let item = current else { return }
        title = "記述問題（\(index + 1)/\(round.count)）"
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.addArrangedSubview(AIStudyStyle.card(AIStudyStyle.label(item.question, style: .headline)))
        answerView.text = item.userAnswer ?? ""
        answerView.isEditable = true
        placeholder.isHidden = !answerView.text.isEmpty
        stack.addArrangedSubview(answerView)
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)
        setGrading(false)
        stack.addArrangedSubview(submitButton)
        scroll.setContentOffset(.zero, animated: false)
    }

    private func setGrading(_ grading: Bool) {
        var config = LiquidGlass.filled()
        config.title = grading ? "添削中…" : "添削してもらう"
        config.image = grading ? nil : UIImage(systemName: "pencil.and.list.clipboard")
        config.imagePadding = 6
        config.showsActivityIndicator = grading
        config.cornerStyle = .large
        config.buttonSize = .large
        submitButton.configuration = config
        answerView.isEditable = !grading
        updateSubmit(grading: grading)
    }

    private func updateSubmit(grading: Bool = false) {
        let text = answerView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        submitButton.isEnabled = !grading && !text.isEmpty
    }

    private func submit() {
        guard let item = current, gradingTask == nil else { return }
        let answer = answerView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        answerView.resignFirstResponder()
        errorLabel.isHidden = true
        setGrading(true)
        gradingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.grade(item, answer)
                guard !Task.isCancelled else { return }
                self.gradingTask = nil
                self.showGraded(item, answer: answer, result: result)
            } catch {
                guard !Task.isCancelled else { return }
                self.gradingTask = nil
                self.setGrading(false)
                self.errorLabel.text = "添削に失敗しました: \(error.localizedDescription)"
                self.errorLabel.isHidden = false
            }
        }
    }

    private func showGraded(_ item: AIWrittenItem, answer: String, result: AIGradingResult) {
        if !graded.contains(item.id) {
            graded.insert(item.id)
            if !result.isCorrect { wrong.append(item) }
            onAnswer(item, answer, result)
        }
        answerView.isEditable = false
        submitButton.removeFromSuperview()
        stack.addArrangedSubview(scoreCard(result))
        stack.addArrangedSubview(modelAnswerSection(item))

        let isLast = index + 1 >= round.count
        var next = LiquidGlass.filled()
        next.title = isLast ? "結果を見る" : "次へ"
        next.image = UIImage(systemName: isLast ? "flag.checkered" : "arrow.right")
        next.imagePlacement = isLast ? .leading : .trailing
        next.imagePadding = 6
        next.cornerStyle = .large
        next.buttonSize = .large
        stack.addArrangedSubview(LiquidGlass.button(configuration: next, primaryAction: UIAction { [weak self] _ in self?.next() }))
        UINotificationFeedbackGenerator().notificationOccurred(result.isCorrect ? .success : .warning)
        UIAccessibility.post(notification: .announcement, argument: "\(result.score)点")
    }

    private func scoreCard(_ result: AIGradingResult) -> UIView {
        let color: UIColor = result.isCorrect ? .systemGreen : .systemRed
        let icon = UIImageView(image: UIImage(systemName: result.isCorrect ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
        icon.tintColor = color
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let score = UILabel()
        score.font = .systemFont(ofSize: 28, weight: .bold)
        score.textColor = color
        score.text = "\(result.score)点"
        let row = UIStackView(arrangedSubviews: [icon, score])
        row.spacing = 8
        row.alignment = .center
        let feedback = AIStudyStyle.label(result.feedback, style: .body)
        let column = UIStackView(arrangedSubviews: [row, feedback])
        column.axis = .vertical
        column.spacing = 8
        let card = AIStudyStyle.card(column, padding: 16)
        card.backgroundColor = color.withAlphaComponent(0.1)
        card.layer.borderWidth = 1
        card.layer.borderColor = color.withAlphaComponent(0.4).cgColor
        return card
    }

    /// 「模範解答を見る」（タップで開く）。
    private func modelAnswerSection(_ item: AIWrittenItem) -> UIView {
        let body = AIStudyStyle.label(item.modelAnswer, style: .body, color: .secondaryLabel)
        body.isHidden = true
        var config = LiquidGlass.plain()
        config.title = "模範解答を見る"
        config.image = UIImage(systemName: "chevron.right")
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.contentInsets = .zero
        let toggle = LiquidGlass.button(configuration: config)
        toggle.contentHorizontalAlignment = .leading
        toggle.addAction(UIAction { [weak body, weak toggle] _ in
            guard let body, let toggle else { return }
            let open = body.isHidden
            UIView.animate(withDuration: 0.25) { body.isHidden = !open }
            var c = toggle.configuration ?? .plain()
            c.image = UIImage(systemName: open ? "chevron.down" : "chevron.right")
            toggle.configuration = c
        }, for: .primaryActionTriggered)
        let column = UIStackView(arrangedSubviews: [toggle, body])
        column.axis = .vertical
        column.alignment = .leading
        column.spacing = 8
        return column
    }

    private func next() {
        if index + 1 >= round.count {
            showResult()
        } else {
            index += 1
            showQuestion()
        }
    }

    private func showResult() {
        finished = true
        title = "記述問題"
        let result = AIStudyResultView(total: round.count, wrongLabels: wrong.map(\.shortLabel))
        result.onRetryWrong = { [weak self] in
            guard let self else { return }
            self.startRound(self.wrong)
        }
        result.onRestart = { [weak self] in
            guard let self else { return }
            self.startRound(self.allItems)
        }
        result.onFinish = { [weak self] in
            guard let self else { return }
            if let nav = self.navigationController, nav.viewControllers.first !== self {
                nav.popViewController(animated: true)
            } else {
                self.dismiss(animated: true)
            }
        }
        result.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(result)
        NSLayoutConstraint.activate([
            result.topAnchor.constraint(equalTo: view.topAnchor),
            result.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            result.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            result.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        resultView = result
    }
}
