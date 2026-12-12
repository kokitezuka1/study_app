import UIKit

/// このノートの AI 問題を解く（設定アプリのような角丸のリスト）。編集画面の「⋯ › 覚える」から開く。
/// - まとめて解く: 全部・まちがえた問題だけ・まだ解いていない問題を、4択かフラッシュカードで（今のアプリの openAiStudy）。
/// - セットごと: AI が1回で作った問題のセット。記述問題のセットは AI が添削する。
/// 答えはノートの `aiQuizzes`・`aiWritten` の記録（ok・ng・lw・at）に書くので、苦手の記録にそのまま出る。
/// 問題がまだ無ければ、「AIで学ぶ」へ（苦手から問題を作る）。
@MainActor
final class AIQuizPracticeViewController: UITableViewController {
    private enum Row {
        case scope(AIQuizPractice.Scope, count: Int)
        case quizBatch(AIQuizBatch)
        case writtenBatch(AIWrittenBatch)
        case makeMore
    }

    private struct Section {
        var title: String
        var footer: String?
        var rows: [Row]
    }

    private let context: AIStudyContext
    private var sections: [Section] = []
    private var summary = AIQuizPractice.Summary()

    /// 閉じるボタン付きのナビゲーションに入れて返す（シートで出す）。
    static func make(context: AIStudyContext) -> UIViewController {
        let nav = UINavigationController(rootViewController: AIQuizPracticeViewController(context: context))
        nav.modalPresentationStyle = .formSheet
        return nav
    }

    init(context: AIStudyContext) {
        self.context = context
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI問題を解く"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.accessibilityIdentifier = "aiQuizPractice"
        if navigationController?.viewControllers.first === self {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange), name: ThemeService.didChange, object: nil)
        applyThemeBackground()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 解いて戻ったら、答えた数を新しくする。
        reload()
    }

    @objc private func themeDidChange() {
        applyThemeBackground()
        reload()
    }

    private func applyThemeBackground() {
        tableView.backgroundColor = DotTheme.isOn ? DotTheme.background : .systemGroupedBackground
    }

    // MARK: 中身

    private func reload() {
        let doc = context.document()
        let batches = AIStudyRecords.quizBatches(doc)
        let written = AIStudyRecords.writtenBatches(doc)
        let all = AIQuizPractice.allItems(batches)
        summary = AIQuizPractice.summary(all)
        var list: [Section] = []
        if !all.isEmpty {
            let rows: [Row] = AIQuizPractice.Scope.allCases.compactMap { (scope) -> Row? in
                let n = AIQuizPractice.items(batches, scope: scope).count
                // 「全部」はいつも出す。ほかは0問なら出さない。
                return n > 0 || scope == .all ? Row.scope(scope, count: n) : nil
            }
            list.append(Section(title: "まとめて解く", footer: AIQuizPractice.detail(summary), rows: rows))
            list.append(Section(title: "4択のセット", footer: "セットを選ぶと、4択クイズかフラッシュカードで解けます。",
                                rows: batches.map { Row.quizBatch($0) }))
        }
        if !written.isEmpty {
            list.append(Section(title: "記述問題", footer: "AIが添削し、\(aiWrittenCorrectThreshold)点以上を正解にします。",
                                rows: written.map { Row.writtenBatch($0) }))
        }
        if !list.isEmpty {
            list.append(Section(title: "問題を増やす", footer: nil, rows: [.makeMore]))
        }
        sections = list
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard sections.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "checklist")
        config.text = "AI問題はまだありません"
        config.secondaryText = "暗記マーカーで間違えた所をもとに、AIが似た問題を作ります。作った問題はこのノートに残り、ここで何度でも解けます。"
        var button = UIButton.Configuration.borderedProminent()
        button.title = "AIで問題を作る"
        button.image = UIImage(systemName: "sparkles")
        button.imagePadding = 6
        config.button = button
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.openAIStudy() }
        if DotTheme.isOn {
            config.textProperties.color = DotTheme.text
            config.secondaryTextProperties.color = DotTheme.textSecondary
            config.imageProperties.tintColor = DotTheme.textSecondary
        }
        contentUnavailableConfiguration = config
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let title = sections[section].title
        // ドット: 「01 ・まとめて解く」。
        return DotTheme.isOn ? "\(DotHeading.number(section + 1)) ・\(title)" : title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let dot = DotTheme.isOn
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = dot ? DotTheme.textSecondary : .secondaryLabel
        if dot { content.textProperties.color = DotTheme.text }
        cell.accessoryView = nil
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default
        switch sections[indexPath.section].rows[indexPath.row] {
        case .scope(let scope, let count):
            content.text = scope.title
            content.image = UIImage(systemName: scope.symbol)
            content.imageProperties.tintColor = scope == .weak ? (dot ? DotTheme.accent : .systemRed) : (dot ? DotTheme.textSecondary : .tintColor)
            cell.accessoryView = Self.countView(count, highlighted: scope == .weak)
            cell.accessoryType = .none
            cell.accessibilityIdentifier = "aiQuizScope-\(scope)"
            cell.accessibilityLabel = "\(scope.title)、\(count)問"
        case .quizBatch(let batch):
            content.text = "\(batch.items.count)問のセット"
            content.secondaryText = AIStudyStyle.dateText(batch.createdAt) + "・"
                + AIQuizPractice.detail(AIQuizPractice.summary(batch.items))
            content.image = UIImage(systemName: "checklist")
            content.imageProperties.tintColor = dot ? DotTheme.textSecondary : .systemPurple
        case .writtenBatch(let batch):
            content.text = "\(batch.items.count)問の記述問題"
            let answered = batch.items.filter { $0.correctCount + $0.wrongCount > 0 }
            let ok = batch.items.reduce(0) { $0 + $1.correctCount }
            let all = batch.items.reduce(0) { $0 + $1.correctCount + $1.wrongCount }
            content.secondaryText = AIStudyStyle.dateText(batch.createdAt) + "・"
                + (answered.isEmpty ? "まだ解いていない" : "正答 \(ok)/\(all)")
            content.image = UIImage(systemName: "pencil.and.list.clipboard")
            content.imageProperties.tintColor = dot ? DotTheme.textSecondary : .systemPurple
        case .makeMore:
            content.text = "AIで学ぶ…"
            content.secondaryText = "苦手から4択問題・記述問題を作る"
            content.image = UIImage(systemName: "sparkles")
            content.textProperties.color = dot ? DotTheme.accent : .tintColor
            content.imageProperties.tintColor = dot ? DotTheme.accent : .tintColor
            cell.accessoryType = .none
        }
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.listGroupedCell()
        if dot { background.backgroundColor = DotTheme.tile }
        cell.backgroundConfiguration = background
        return cell
    }

    /// 問題の数（ドットなら点の数字）。
    private static func countView(_ n: Int, highlighted: Bool) -> UIView {
        if DotTheme.isOn {
            let dots = DotMatrixLabel(pitch: 2, color: highlighted && n > 0 ? DotTheme.accent : DotTheme.dotNeutral)
            dots.text = "\(n)"
            dots.spokenText = "\(n)問"
            dots.frame = CGRect(origin: .zero, size: dots.intrinsicContentSize)
            return dots
        }
        let label = UILabel()
        label.text = "\(n)問"
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        label.textColor = highlighted && n > 0 ? .systemRed : .secondaryLabel
        label.sizeToFit()
        return label
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let cell = tableView.cellForRow(at: indexPath)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .scope(let scope, _):
            let items = AIQuizPractice.items(AIStudyRecords.quizBatches(context.document()), scope: scope)
            chooseMode(items, title: scope.title, from: cell)
        case .quizBatch(let batch):
            // 最新の記録（答えた回数）が入ったセットを使う。
            let current = AIStudyRecords.quizBatches(context.document()).first { $0.id == batch.id } ?? batch
            chooseMode(current.items, title: "\(current.items.count)問のセット", from: cell)
        case .writtenBatch(let batch):
            openWritten(batch)
        case .makeMore:
            openAIStudy()
        }
    }

    // MARK: 解く

    /// 4択クイズかフラッシュカードかを選んでから解く（今のアプリの openAiStudy）。
    private func chooseMode(_ items: [AIQuizItem], title: String, from cell: UITableViewCell?) {
        guard !items.isEmpty else { return }
        let sheet = UIAlertController(title: "学習方法を選ぶ", message: "\(title)・\(items.count)問", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "4択クイズ", style: .default) { [weak self] _ in self?.solve(items, mode: .quiz) })
        sheet.addAction(UIAlertAction(title: "フラッシュカード", style: .default) { [weak self] _ in self?.solve(items, mode: .flashcard) })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let cell {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            } else {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
        }
        present(sheet, animated: true)
    }

    private func solve(_ items: [AIQuizItem], mode: AIQuizViewController.Mode) {
        let study = context
        let quiz = AIQuizViewController(items: items, mode: mode) { item, correct in
            study.updateDocument { doc in
                _ = AIQuizPractice.record(itemID: item.id, correct: correct, in: &doc)
            }
        }
        navigationController?.pushViewController(quiz, animated: true)
    }

    private func openWritten(_ batch: AIWrittenBatch) {
        guard context.service.transport.isConfigured else {
            let alert = UIAlertController(title: "AIの設定がまだです",
                                          message: "記述問題の添削には、AIの接続先の設定が必要です。",
                                          preferredStyle: .alert)
            if let open = context.openSettings {
                alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { _ in open() })
            }
            alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
            present(alert, animated: true)
            return
        }
        let current = AIStudyRecords.writtenBatches(context.document()).first { $0.id == batch.id } ?? batch
        let study = context
        let service = context.service
        let written = AIWrittenViewController(
            items: current.items,
            grade: { item, answer in try await service.grade(item, answer: answer) },
            onAnswer: { item, answer, result in
                study.updateDocument { doc in
                    _ = AIStudyRecords.recordWrittenAnswer(itemID: item.id, answer: answer, score: result.score,
                                                           feedback: result.feedback, in: &doc)
                }
            }
        )
        navigationController?.pushViewController(written, animated: true)
    }

    /// 「AIで学ぶ」（問題を作る）を同じシートの中に積む。戻るとこの一覧を読み直す。
    private func openAIStudy() {
        navigationController?.pushViewController(AIStudyViewController(context: context), animated: true)
    }
}
