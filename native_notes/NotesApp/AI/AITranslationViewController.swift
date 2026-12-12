import UIKit

// 翻訳の結果を出すシート（今のアプリの translation_sheet.dart）。訳す先を切り替えると訳し直す。

final class AITranslationViewController: UIViewController {
    enum Source: Sendable {
        case text(String)
        /// ページ・絵を作るもの・端末で読み取った文字。
        case page(StudyPage, AIPageImageRenderer, String)
    }

    private let source: Source
    private let client: AIClient
    private var target: String
    private var result: String?
    private var errorText: String?
    private var running: Task<Void, Never>?
    private var generation = 0

    private let targetControl = UISegmentedControl(items: ["日本語へ", "英語へ"])
    private let textView = UITextView()

    init(title: String, source: Source, initialTarget: String, client: AIClient = AIClient()) {
        self.source = source
        self.client = client
        target = AITranslationService.targets.contains(initialTarget) ? initialTarget : "日本語"
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.running?.cancel()
            self?.dismiss(animated: true)
        })
        let copy = UIBarButtonItem(image: UIImage(systemName: "doc.on.doc"), primaryAction: UIAction { [weak self] _ in self?.copyResult() })
        copy.accessibilityLabel = "訳文をコピー"
        navigationItem.rightBarButtonItem = copy

        targetControl.translatesAutoresizingMaskIntoConstraints = false
        targetControl.selectedSegmentIndex = AITranslationService.targets.firstIndex(of: target) ?? 0
        targetControl.addAction(UIAction { [weak self] _ in self?.targetChanged() }, for: .valueChanged)
        view.addSubview(targetControl)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
        textView.backgroundColor = .clear
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            targetControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            targetControl.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            targetControl.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            textView.topAnchor.constraint(equalTo: targetControl.bottomAnchor, constant: 8),
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        run()
    }

    private func targetChanged() {
        let next = AITranslationService.targets[max(0, min(targetControl.selectedSegmentIndex, AITranslationService.targets.count - 1))]
        guard next != target else { return }
        target = next
        run()
    }

    private func run() {
        running?.cancel()
        generation += 1
        let run = generation
        result = nil
        errorText = nil
        updateState()
        let service = AITranslationService(client: client)
        let source = source, to = target
        running = Task { [weak self] in
            do {
                let text: String
                switch source {
                case .text(let original):
                    text = try await service.translate(text: original, to: to)
                case .page(let page, let renderer, let ocr):
                    text = try await service.translate(page: page, renderer: renderer, ocrText: ocr, to: to)
                }
                guard let self, self.generation == run else { return }
                self.result = text
                self.updateState()
            } catch {
                guard let self, self.generation == run, !Task.isCancelled else { return }
                self.errorText = "翻訳できませんでした: \(error.localizedDescription)"
                self.updateState()
            }
        }
    }

    private func updateState() {
        navigationItem.rightBarButtonItem?.isEnabled = result != nil
        if let result {
            contentUnavailableConfiguration = nil
            textView.isHidden = false
            textView.attributedText = AIMarkdown.attributed(result)
            return
        }
        textView.isHidden = true
        if let errorText {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "exclamationmark.triangle")
            config.text = "翻訳できませんでした"
            config.secondaryText = errorText
            var button = UIButton.Configuration.borderedTinted()
            button.title = "もう一度"
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.run() }
            contentUnavailableConfiguration = config
        } else {
            var config = UIContentUnavailableConfiguration.loading()
            config.text = "Claudeが翻訳しています…"
            contentUnavailableConfiguration = config
        }
    }

    private func copyResult() {
        guard let result else { return }
        UIPasteboard.general.string = result
        let alert = UIAlertController(title: nil, message: "訳文をコピーしました", preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak alert] in
            alert?.dismiss(animated: true)
        }
    }
}
