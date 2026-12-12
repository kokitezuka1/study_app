import UIKit

/// フォルダの AI 問題（今のアプリの本棚の「このフォルダの苦手からAI問題を作る」と、作ったセットの一覧）。
/// 本棚のフォルダの長押しメニューから開く。作ったセットは4択クイズかフラッシュカードで解き、答えはセットに書く
/// （苦手の度合いと次の問題づくりに使う）。
@MainActor
final class GroupQuizViewController: UITableViewController {
    private enum Row {
        case generate
        case batch(GroupQuizBatch)
    }

    private let group: String
    private let documents: () -> [StudyDocument]
    private let noteStore: DocumentStore
    private let store: GroupQuizStore
    private let transport: any AIStudyTransport
    private var rows: [[Row]] = []
    private var running = false
    private var observer: NSObjectProtocol?

    /// シートで出す入口。`documents` はゴミ箱を除いた今のノート（呼ぶたびに最新を返す）。
    static func make(group: String, documents: @escaping () -> [StudyDocument], noteStore: DocumentStore,
                     store: GroupQuizStore = .shared) -> UIViewController {
        let root = GroupQuizViewController(group: group, documents: documents, noteStore: noteStore, store: store)
        let nav = UINavigationController(rootViewController: root)
        nav.modalPresentationStyle = .formSheet
        return nav
    }

    init(group: String, documents: @escaping () -> [StudyDocument], noteStore: DocumentStore, store: GroupQuizStore) {
        self.group = group
        self.documents = documents
        self.noteStore = noteStore
        self.store = store
        transport = HomeServerAIStudyTransport {
            let settings = AISettingsStore.load()
            return AIStudyServerConfig(baseURL: settings.baseURL, token: settings.token)
        }
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "\(FolderTree.nameOf(group))のAI問題"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        if navigationController?.viewControllers.first === self {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        // 他の端末から届いた・ほかの画面で答えた分を出し直す。
        observer = NotificationCenter.default.addObserver(forName: GroupQuizStore.didChange, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private var notesInGroup: [StudyDocument] {
        GroupQuizGenerator.documents(in: group, from: documents())
    }

    private func reload() {
        rows = [[.generate], store.batches(group: group).map { .batch($0) }]
        tableView.reloadData()
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows[section].count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 && !rows[1].isEmpty ? "作ったセット" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        let count = notesInGroup.count
        return "このフォルダ（中のフォルダも）の\(count)冊のノートから、暗記マーカーで間違えた所と、前に間違えたAIの問題をもとに、4択問題を8問作ります。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .default
        switch rows[indexPath.section][indexPath.row] {
        case .generate:
            content.text = "苦手から4択問題を作る"
            content.image = UIImage(systemName: "sparkles")
            content.textProperties.color = running ? .secondaryLabel : .tintColor
            if running {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
                content.secondaryText = "作っています…"
                cell.selectionStyle = .none
            }
        case .batch(let batch):
            content.text = "\(batch.items.count)問のセット"
            content.secondaryText = Self.summary(batch)
            content.image = UIImage(systemName: "checklist")
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    /// 「12月12日 14:05・正答 3/8」
    private static func summary(_ batch: GroupQuizBatch) -> String {
        let ok = batch.items.reduce(0) { $0 + $1.correctCount }
        let all = batch.items.reduce(0) { $0 + $1.correctCount + $1.wrongCount }
        return [AIStudyStyle.dateText(batch.createdAt), all > 0 ? "正答 \(ok)/\(all)" : "まだ解いていない"]
            .joined(separator: "・")
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.section][indexPath.row] {
        case .generate: generate()
        case .batch(let batch): chooseMode(batch, from: tableView.cellForRow(at: indexPath))
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case .batch(let batch) = rows[indexPath.section][indexPath.row] else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, finish in
            let alert = UIAlertController(title: nil, message: "\(batch.items.count)問のセットを削除しますか？", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in finish(false) })
            alert.addAction(UIAlertAction(title: "削除", style: .destructive) { _ in
                self?.store.delete(id: batch.id)
                self?.reload()
                finish(true)
            })
            self?.present(alert, animated: true)
        }
        delete.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    // MARK: 作る

    private func generate() {
        guard !running else { return }
        guard transport.isConfigured else {
            let alert = UIAlertController(title: "AIの設定がまだです",
                                          message: "設定で、家のサーバーの URL と合言葉を入れてください。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { [weak self] _ in
                self?.present(NoteAI.makeSettings(), animated: true)
            })
            present(alert, animated: true)
            return
        }
        let docs = notesInGroup
        let noteStore = self.noteStore
        let sources = GroupQuizGenerator.sources(for: docs) { doc in
            AIStudyPageRenderer(
                imageDirectory: noteStore.images.directory,
                pdfURL: noteStore.pdfURL(noteID: doc.id),
                pageMapURL: noteStore.pageMapURL(noteID: doc.id)
            )
        }
        let history = GroupQuizGenerator.history(docs: docs, previous: store.batches(group: group))
        let group = self.group
        let transport = self.transport
        running = true
        reload()
        Task { [weak self] in
            do {
                let batch = try await GroupQuizGenerator.generate(group: group, sources: sources, history: history, transport: transport)
                guard let self else { return }
                self.running = false
                self.store.save(batch)
                self.reload()
                self.offer(batch)
            } catch {
                guard let self else { return }
                self.running = false
                self.reload()
                self.showError(error)
            }
        }
    }

    private func offer(_ batch: GroupQuizBatch) {
        guard presentedViewController == nil, navigationController?.topViewController === self else { return }
        let alert = UIAlertController(title: "AIがフォルダの類似問題を作成し、保存しました", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "あとで", style: .cancel))
        alert.addAction(UIAlertAction(title: "解く", style: .default) { [weak self] _ in self?.chooseMode(batch, from: nil) })
        alert.preferredAction = alert.actions.last
        present(alert, animated: true)
    }

    private func showError(_ error: Error) {
        guard presentedViewController == nil else { return }
        let message = (error as? AIStudyError)?.errorDescription ?? error.localizedDescription
        let title = (error as? AIStudyError) == .nothingToGenerate ? "生成できる苦手ポイントがありません" : "AI生成に失敗しました"
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: 解く

    private func chooseMode(_ batch: GroupQuizBatch, from cell: UITableViewCell?) {
        let sheet = UIAlertController(title: "学習方法を選ぶ", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "4択クイズ", style: .default) { [weak self] _ in self?.open(batch, mode: .quiz) })
        sheet.addAction(UIAlertAction(title: "フラッシュカード", style: .default) { [weak self] _ in self?.open(batch, mode: .flashcard) })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let cell {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            } else {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        present(sheet, animated: true)
    }

    private func open(_ batch: GroupQuizBatch, mode: AIQuizViewController.Mode) {
        // 最新の記録（答えた回数）が入ったセットを使う。
        let current = store.batch(id: batch.id) ?? batch
        let store = self.store
        let quiz = AIQuizViewController(items: current.items, mode: mode) { item, correct in
            _ = store.recordAnswer(batchID: current.id, itemID: item.id, correct: correct)
        }
        navigationController?.pushViewController(quiz, animated: true)
    }
}
