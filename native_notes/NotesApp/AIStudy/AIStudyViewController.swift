import UIKit

/// AI の学習の画面がノートと単語帳に触るための口。コーディネーターが編集画面から作って渡す。
@MainActor
struct AIStudyContext {
    let service: AIStudyService
    /// 今のノート（呼ぶたびに最新を返す）。
    var document: () -> StudyDocument
    /// ノートを書き換えて保存する（AI の問題セットの追加・削除・答えの記録）。
    var updateDocument: (_ change: (inout StudyDocument) -> Void) -> Void
    /// 今見ているページの番号（0から）。
    var currentPageIndex: () -> Int
    /// 単語帳（カードを入れるところ）。nil ならカードの項目を出さない。
    var cardStore: CardStore?
    /// 授業でわからなかったことの記録。nil なら出さない。
    var classQuestions: ClassQuestionStore?
    /// AI の設定（サーバーの URL と合言葉）の画面を開く。nil なら案内だけ。
    var openSettings: (() -> Void)?

    init(service: AIStudyService, document: @escaping () -> StudyDocument,
         updateDocument: @escaping (_ change: (inout StudyDocument) -> Void) -> Void,
         currentPageIndex: @escaping () -> Int, cardStore: CardStore? = nil,
         classQuestions: ClassQuestionStore? = nil, openSettings: (() -> Void)? = nil) {
        self.service = service
        self.document = document
        self.updateDocument = updateDocument
        self.currentPageIndex = currentPageIndex
        self.cardStore = cardStore
        self.classQuestions = classQuestions
        self.openSettings = openSettings
    }
}

/// ノートの「AIで学ぶ」（設定アプリのような角丸のリスト）。
/// 4択クイズ（苦手から作る・作ったセットを4択かフラッシュカードで解く）、記述問題（作る・添削）、
/// 単語帳のカード（ページから作って「(ノート名)のカード」に入れる）、授業でわからなかったこと。
@MainActor
final class AIStudyViewController: UITableViewController {
    private enum Row {
        case generateQuiz
        case quizBatch(AIQuizBatch)
        case generateWritten
        case writtenBatch(AIWrittenBatch)
        case generateCards
        case generateGuide
        case guide(StudyGuide)
        case recordQuestion
        case question(ClassQuestion)
    }

    private enum Job: Hashable { case quiz, written, cards, guide }

    private struct Section {
        var title: String?
        var footer: String?
        var rows: [Row]
    }

    private let context: AIStudyContext
    private var sections: [Section] = []
    private var running: Set<Job> = []

    /// 閉じるボタン付きのナビゲーションに入れて返す（シートで出す）。
    static func make(context: AIStudyContext) -> UIViewController {
        let root = AIStudyViewController(context: context)
        let nav = UINavigationController(rootViewController: root)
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
        title = "AIで学ぶ"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        if navigationController?.viewControllers.first === self {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        let doc = context.document()
        var list: [Section] = []
        list.append(Section(
            title: "4択クイズ",
            footer: "暗記マーカーで間違えた所と、前に間違えたAIの問題をもとに、似た問題を作ります。",
            rows: [.generateQuiz] + AIStudyRecords.quizBatches(doc).map { .quizBatch($0) }
        ))
        list.append(Section(
            title: "記述問題",
            footer: "AIが添削し、\(aiWrittenCorrectThreshold)点以上を正解にします。",
            rows: [.generateWritten] + AIStudyRecords.writtenBatches(doc).map { .writtenBatch($0) }
        ))
        if context.cardStore != nil {
            list.append(Section(
                title: "単語帳のカード",
                footer: "作ったカードは「\(AICardDeck.deckTitle(noteTitle: doc.title))」に入り、単語帳と学びのたねでめくれます。",
                rows: [.generateCards]
            ))
        }
        list.append(Section(
            title: "学習ガイド",
            footer: "ページの写真と書き込みから、要点・用語・想定問答を Markdown でまとめます。",
            rows: [.generateGuide] + StudyGuide.list(in: doc).sorted { $0.createdAt > $1.createdAt }.map { .guide($0) }
        ))
        if let questions = context.classQuestions {
            let mine = questions.open.filter { $0.noteID == doc.id }
            list.append(Section(title: "授業でわからなかったこと",
                                footer: "記録すると、明日の予定で振り返りのタスクになります。",
                                rows: [.recordQuestion] + mine.map { .question($0) }))
        }
        sections = list
        tableView.reloadData()
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .default
        func action(_ title: String, symbol: String, job: Job) {
            content.text = title
            content.image = UIImage(systemName: symbol)
            content.textProperties.color = running.contains(job) ? .secondaryLabel : .tintColor
            if running.contains(job) {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
                content.secondaryText = "作っています…"
                cell.selectionStyle = .none
            }
        }
        switch sections[indexPath.section].rows[indexPath.row] {
        case .generateQuiz:
            action("苦手から4択問題を作る", symbol: "sparkles", job: .quiz)
        case .quizBatch(let batch):
            content.text = "\(batch.items.count)問のセット"
            content.secondaryText = Self.summary(batch.items.map { (ok: $0.correctCount, ng: $0.wrongCount) }, date: batch.createdAt)
            content.image = UIImage(systemName: "checklist")
            cell.accessoryType = .disclosureIndicator
        case .generateWritten:
            action("記述問題を作る", symbol: "sparkles", job: .written)
        case .writtenBatch(let batch):
            content.text = "\(batch.items.count)問の記述問題"
            content.secondaryText = Self.summary(batch.items.map { (ok: $0.correctCount, ng: $0.wrongCount) }, date: batch.createdAt)
            content.image = UIImage(systemName: "pencil.and.list.clipboard")
            cell.accessoryType = .disclosureIndicator
        case .generateCards:
            action("ページからカードを作る", symbol: "rectangle.on.rectangle.angled", job: .cards)
        case .generateGuide:
            action("学習ガイドを作る", symbol: "sparkles", job: .guide)
        case .guide(let guide):
            content.text = guide.headline
            content.secondaryText = "\(guide.scopeLabel)・\(AIStudyStyle.dateText(guide.createdAt))"
            content.image = UIImage(systemName: guide.scope == .document ? "doc.text" : "doc.plaintext")
            cell.accessoryType = .disclosureIndicator
        case .recordQuestion:
            content.text = "わからなかったことを記録"
            content.image = UIImage(systemName: "questionmark.circle")
            content.textProperties.color = .tintColor
        case .question(let q):
            content.text = q.text
            content.secondaryText = [q.subject, q.date, q.page.map { "\($0 + 1)ページ目" } ?? ""]
                .filter { !$0.isEmpty }.joined(separator: "・")
            content.image = UIImage(systemName: "circle")
            content.imageProperties.tintColor = .secondaryLabel
            cell.selectionStyle = .none
        }
        cell.contentConfiguration = content
        return cell
    }

    /// 「12月12日 14:05・正答 3/5」
    private static func summary(_ counts: [(ok: Int, ng: Int)], date: Date) -> String {
        let answered = counts.filter { $0.ok + $0.ng > 0 }
        var parts = [AIStudyStyle.dateText(date)]
        if !answered.isEmpty {
            let ok = counts.reduce(0) { $0 + $1.ok }
            let all = counts.reduce(0) { $0 + $1.ok + $1.ng }
            parts.append("正答 \(ok)/\(all)")
        } else {
            parts.append("まだ解いていない")
        }
        return parts.joined(separator: "・")
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let cell = tableView.cellForRow(at: indexPath)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .generateQuiz: generateQuiz()
        case .quizBatch(let batch): chooseQuizMode(batch, from: cell)
        case .generateWritten: pickScope(title: "記述問題を作る", from: cell) { [weak self] pages, _ in self?.generateWritten(pages) }
        case .writtenBatch(let batch): openWritten(batch)
        case .generateCards: pickScope(title: "カードを作る", from: cell) { [weak self] pages, target in self?.generateCards(pages, target: target) }
        case .generateGuide: pickGuideScope(from: cell)
        case .guide(let guide): openGuide(guide)
        case .recordQuestion: recordQuestion()
        case .question: break
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        switch sections[indexPath.section].rows[indexPath.row] {
        case .quizBatch(let batch):
            return UISwipeActionsConfiguration(actions: [deleteAction("\(batch.items.count)問のセットを削除しますか？") { [weak self] in
                self?.context.updateDocument { AIStudyRecords.deleteQuizBatch(id: batch.id, from: &$0) }
                self?.reload()
            }])
        case .writtenBatch(let batch):
            return UISwipeActionsConfiguration(actions: [deleteAction("\(batch.items.count)問の記述問題セットを削除しますか？") { [weak self] in
                self?.context.updateDocument { AIStudyRecords.deleteWrittenBatch(id: batch.id, from: &$0) }
                self?.reload()
            }])
        case .guide(let guide):
            return UISwipeActionsConfiguration(actions: [deleteAction("この学習ガイドを削除しますか？") { [weak self] in
                self?.context.updateDocument { $0 = StudyGuide.removing(guide.id, from: $0) }
                self?.reload()
            }])
        case .question(let q):
            let done = UIContextualAction(style: .normal, title: "わかった") { [weak self] _, _, finish in
                self?.context.classQuestions?.setResolved(q.id, true)
                self?.reload()
                finish(true)
            }
            done.backgroundColor = .systemGreen
            done.image = UIImage(systemName: "checkmark")
            return UISwipeActionsConfiguration(actions: [done])
        default:
            return nil
        }
    }

    private func deleteAction(_ message: String, perform: @escaping () -> Void) -> UIContextualAction {
        UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, finish in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in finish(false) })
            alert.addAction(UIAlertAction(title: "削除", style: .destructive) { _ in
                perform()
                finish(true)
            })
            self?.present(alert, animated: true)
        }
    }

    // MARK: 4択クイズ

    private func generateQuiz() {
        guard !running.contains(.quiz), ensureConfigured() else { return }
        let doc = context.document()
        let service = context.service
        setRunning(.quiz, true)
        Task { [weak self] in
            do {
                let batch = try await service.generateQuiz(for: doc)
                guard let self else { return }
                self.setRunning(.quiz, false)
                self.context.updateDocument { AIStudyRecords.addQuizBatch(batch, to: &$0) }
                self.reload()
                self.offer("AIが類似問題を作成し、保存しました", open: "解く") { [weak self] in
                    self?.chooseQuizMode(batch, from: nil)
                }
            } catch {
                self?.setRunning(.quiz, false)
                self?.showError("AI生成に失敗しました", error)
            }
        }
    }

    private func chooseQuizMode(_ batch: AIQuizBatch, from cell: UITableViewCell?) {
        let sheet = UIAlertController(title: "学習方法を選ぶ", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "4択クイズ", style: .default) { [weak self] _ in self?.openQuiz(batch, mode: .quiz) })
        sheet.addAction(UIAlertAction(title: "フラッシュカード", style: .default) { [weak self] _ in self?.openQuiz(batch, mode: .flashcard) })
        if context.cardStore != nil {
            sheet.addAction(UIAlertAction(title: "単語帳に入れる", style: .default) { [weak self] _ in
                self?.openDrafts(batch.items.map(AICardDeck.draft(from:)))
            })
        }
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        anchor(sheet, to: cell)
        present(sheet, animated: true)
    }

    private func openQuiz(_ batch: AIQuizBatch, mode: AIQuizViewController.Mode) {
        // 最新の記録（答えた回数）が入ったセットを使う。
        let current = AIStudyRecords.quizBatches(context.document()).first { $0.id == batch.id } ?? batch
        let quiz = AIQuizViewController(items: current.items, mode: mode) { [weak self] item, correct in
            self?.context.updateDocument { doc in
                _ = AIStudyRecords.recordQuizAnswer(itemID: item.id, correct: correct, in: &doc)
            }
        }
        navigationController?.pushViewController(quiz, animated: true)
    }

    // MARK: 記述問題

    private func generateWritten(_ pages: [StudyPage]) {
        guard !running.contains(.written), ensureConfigured() else { return }
        let doc = context.document()
        let service = context.service
        setRunning(.written, true)
        Task { [weak self] in
            do {
                let batch = try await service.generateWritten(for: doc, pages: pages)
                guard let self else { return }
                self.setRunning(.written, false)
                self.context.updateDocument { AIStudyRecords.addWrittenBatch(batch, to: &$0) }
                self.reload()
                self.offer("AIが記述問題を作成し、保存しました", open: "解く") { [weak self] in self?.openWritten(batch) }
            } catch {
                self?.setRunning(.written, false)
                self?.showError("AI生成に失敗しました", error)
            }
        }
    }

    private func openWritten(_ batch: AIWrittenBatch) {
        let current = AIStudyRecords.writtenBatches(context.document()).first { $0.id == batch.id } ?? batch
        let service = context.service
        let written = AIWrittenViewController(
            items: current.items,
            grade: { item, answer in try await service.grade(item, answer: answer) },
            onAnswer: { [weak self] item, answer, result in
                self?.context.updateDocument { doc in
                    _ = AIStudyRecords.recordWrittenAnswer(itemID: item.id, answer: answer, score: result.score,
                                                           feedback: result.feedback, in: &doc)
                }
            }
        )
        navigationController?.pushViewController(written, animated: true)
    }

    // MARK: カード

    private func generateCards(_ pages: [StudyPage], target: String) {
        guard !running.contains(.cards), ensureConfigured() else { return }
        let doc = context.document()
        let service = context.service
        setRunning(.cards, true)
        Task { [weak self] in
            do {
                let drafts = try await service.generateCards(for: doc, pages: pages, target: target)
                guard let self else { return }
                self.setRunning(.cards, false)
                self.openDrafts(drafts)
            } catch {
                self?.setRunning(.cards, false)
                self?.showError("カードを作れませんでした", error)
            }
        }
    }

    private func openDrafts(_ drafts: [AICardDraft]) {
        guard let store = context.cardStore else { return }
        let doc = context.document()
        let list = AICardDraftsViewController(
            drafts: drafts,
            deckTitle: AICardDeck.deckTitle(noteTitle: doc.title),
            onAdd: { chosen in
                AICardDeck.add(chosen, noteID: doc.id, noteTitle: doc.title, subject: doc.subject, to: store)
            },
            onUndo: { result in AICardDeck.remove(result, from: store) }
        )
        navigationController?.pushViewController(list, animated: true)
    }

    // MARK: 学習ガイド

    /// 「このページだけ」か「ノート全体」か（今のアプリの学習ガイドの範囲の選び方）。
    private func pickGuideScope(from cell: UITableViewCell?) {
        let doc = context.document()
        guard !doc.pages.isEmpty, !running.contains(.guide) else { return }
        let index = StudyGuidePrompts.clampedIndex(context.currentPageIndex(), count: doc.pages.count)
        let sheet = UIAlertController(title: "学習ガイドを作る", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "このページだけ（\(index + 1)ページ目）", style: .default) { [weak self] _ in
            self?.generateGuide(scope: .page, pageIndex: index)
        })
        let count = min(doc.pages.count, AIStudyRequest.maxImages)
        sheet.addAction(UIAlertAction(title: "ノート全体（全\(count)ページ）", style: .default) { [weak self] _ in
            self?.generateGuide(scope: .document, pageIndex: index)
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        anchor(sheet, to: cell)
        present(sheet, animated: true)
    }

    private func generateGuide(scope: StudyGuide.Scope, pageIndex: Int) {
        guard !running.contains(.guide), ensureConfigured() else { return }
        let doc = context.document()
        let service = context.service
        setRunning(.guide, true)
        Task { [weak self] in
            do {
                let guide = try await service.generateStudyGuide(for: doc, scope: scope, pageIndex: pageIndex)
                guard let self else { return }
                self.setRunning(.guide, false)
                self.context.updateDocument { $0 = StudyGuide.adding(guide, to: $0) }
                self.reload()
                self.offer("AIが\(guide.scopeLabel)の学習ガイドを作成し、保存しました", open: "読む") { [weak self] in
                    self?.openGuide(guide)
                }
            } catch {
                self?.setRunning(.guide, false)
                self?.showError("学習ガイドを生成できませんでした", error)
            }
        }
    }

    private func openGuide(_ guide: StudyGuide) {
        navigationController?.pushViewController(StudyGuideViewController(guide: guide), animated: true)
    }

    // MARK: 授業でわからなかったこと

    private func recordQuestion() {
        guard let store = context.classQuestions else { return }
        let doc = context.document()
        let sheet = ClassQuestionSheetViewController.make(
            store: store, subject: doc.subject, noteID: doc.id, page: context.currentPageIndex(), noteTitle: doc.title
        ) { [weak self] _ in self?.reload() }
        present(sheet, animated: true)
    }

    // MARK: 共通

    /// 「このページだけ」か「ノート全体」かを選ぶ（今のアプリの _pickWrittenScope）。
    private func pickScope(title: String, from cell: UITableViewCell?, _ done: @escaping ([StudyPage], String) -> Void) {
        let doc = context.document()
        guard !doc.pages.isEmpty else { return }
        let index = min(max(context.currentPageIndex(), 0), doc.pages.count - 1)
        let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        let pageTarget = "\(index + 1)ページ目"
        sheet.addAction(UIAlertAction(title: "このページだけ（\(pageTarget)）", style: .default) { _ in
            done([doc.pages[index]], pageTarget)
        })
        let all = Array(doc.pages.prefix(AIStudyRequest.maxImages))
        sheet.addAction(UIAlertAction(title: "ノート全体（全\(doc.pages.count)ページ）", style: .default) { _ in
            done(all, "全\(all.count)ページ")
        })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        anchor(sheet, to: cell)
        present(sheet, animated: true)
    }

    private func anchor(_ sheet: UIAlertController, to cell: UITableViewCell?) {
        guard let popover = sheet.popoverPresentationController else { return }
        if let cell {
            popover.sourceView = cell
            popover.sourceRect = cell.bounds
        } else {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
    }

    private func setRunning(_ job: Job, _ on: Bool) {
        if on { running.insert(job) } else { running.remove(job) }
        reload()
    }

    /// AI の設定が無ければ案内して false。
    private func ensureConfigured() -> Bool {
        guard !context.service.transport.isConfigured else { return true }
        let alert = UIAlertController(
            title: "AIの設定がまだです",
            message: "設定で、家のサーバーの URL と合言葉を入れてください。",
            preferredStyle: .alert
        )
        if let open = context.openSettings {
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { _ in open() })
        } else {
            alert.addAction(UIAlertAction(title: "OK", style: .default))
        }
        present(alert, animated: true)
        return false
    }

    private func offer(_ message: String, open title: String, action: @escaping () -> Void) {
        guard presentedViewController == nil, navigationController?.topViewController === self else { return }
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "あとで", style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: .default) { _ in action() })
        alert.preferredAction = alert.actions.last
        present(alert, animated: true)
    }

    private func showError(_ title: String, _ error: Error) {
        let message: String
        if let study = error as? AIStudyError {
            message = study.errorDescription ?? ""
        } else {
            message = error.localizedDescription
        }
        if presentedViewController != nil { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
