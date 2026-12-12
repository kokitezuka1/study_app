import UIKit

/// 履歴バージョンの一覧（設定アプリのような角丸のリスト）。新しい順に、日時・種類・ページ数・1ページ目の絵。
/// タップで中身を見る画面へ。左へスワイプで削除。右上で今の状態を保存。
@MainActor
final class NoteHistoryViewController: UITableViewController {
    private static let cellID = "version"
    private static let thumbnailWidth: Double = 120

    private let history: NoteHistoryStore
    private let renderer: NoteVersionRenderer
    private let noteID: String
    private let currentDocument: @MainActor () -> StudyDocument
    private let onRestore: @MainActor (StudyDocument) -> Void
    private var versions: [NoteVersion] = []
    private var loaded = false

    init(
        history: NoteHistoryStore,
        renderer: NoteVersionRenderer,
        noteID: String,
        currentDocument: @escaping @MainActor () -> StudyDocument,
        onRestore: @escaping @MainActor (StudyDocument) -> Void
    ) {
        self.history = history
        self.renderer = renderer
        self.noteID = noteID
        self.currentDocument = currentDocument
        self.onRestore = onRestore
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// シート（ナビゲーション付き）にして返す。
    static func make(
        documentStore: DocumentStore,
        currentDocument: @escaping @MainActor () -> StudyDocument,
        onRestore: @escaping @MainActor (StudyDocument) -> Void
    ) -> UIViewController {
        let history = NoteHistory.store(for: documentStore)
        let noteID = currentDocument().id
        let renderer = NoteVersionRenderer(
            history: history,
            imageDirectory: documentStore.images.directory,
            pdfURL: documentStore.pdfURL(noteID: noteID),
            pageMapURL: documentStore.pageMapURL(noteID: noteID)
        )
        let list = NoteHistoryViewController(
            history: history,
            renderer: renderer,
            noteID: noteID,
            currentDocument: currentDocument,
            onRestore: onRestore
        )
        let navigation = UINavigationController(rootViewController: list)
        navigation.modalPresentationStyle = .formSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "履歴"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellID)
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        let save = UIBarButtonItem(
            title: "今の状態を保存",
            image: UIImage(systemName: "clock.badge.checkmark"),
            primaryAction: UIAction { [weak self] _ in self?.saveCurrent() }
        )
        save.accessibilityIdentifier = "history-save"
        navigationItem.rightBarButtonItem = save
        reload()
    }

    private func reload() {
        history.listInBackground(noteID: noteID) { [weak self] versions in
            guard let self else { return }
            self.versions = versions
            self.loaded = true
            self.tableView.reloadData()
            self.setNeedsUpdateContentUnavailableConfiguration()
        }
    }

    private func saveCurrent() {
        navigationItem.rightBarButtonItem?.isEnabled = false
        history.saveInBackground(currentDocument(), label: NoteVersionLabel.manual) { [weak self] _ in
            guard let self else { return }
            self.navigationItem.rightBarButtonItem?.isEnabled = true
            self.reload()
        }
    }

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        guard loaded, versions.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "clock.arrow.circlepath")
        config.text = "まだ保存されたバージョンはありません"
        config.secondaryText = "1日1回の自動保存と、手動で保存したものが残ります（最大\(NoteHistoryStore.maxVersions)件）。"
        var button = UIButton.Configuration.borderedProminent()
        button.title = "今の状態を保存"
        config.button = button
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.saveCurrent() }
        contentUnavailableConfiguration = config
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int {
        versions.isEmpty ? 0 : 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        versions.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "1日1回の自動保存と、手動で保存したものが残ります（最大\(NoteHistoryStore.maxVersions)件）。復元すると、今の状態は「\(NoteVersionLabel.beforeRestore)」として残ります。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath)
        let version = versions[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = NoteHistory.dateText(version.savedAt)
        content.secondaryText = "\(version.label) ・ \(version.pageCount)ページ"
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = renderer.cachedImage(for: version, pageIndex: 0, pixelWidth: Self.thumbnailWidth)
            ?? UIImage(systemName: "doc.text")
        content.imageProperties.maximumSize = CGSize(width: 40, height: 56)
        content.imageProperties.reservedLayoutSize = CGSize(width: 40, height: 56)
        content.imageProperties.cornerRadius = 3
        content.imageProperties.tintColor = .tertiaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "history-version-\(indexPath.row)"

        if renderer.cachedImage(for: version, pageIndex: 0, pixelWidth: Self.thumbnailWidth) == nil {
            let id = version.id
            renderer.render(version, pageIndex: 0, pixelWidth: Self.thumbnailWidth) { [weak self] image in
                guard let self, image != nil,
                      let row = self.versions.firstIndex(where: { $0.id == id }) else { return }
                let path = IndexPath(row: row, section: 0)
                if self.tableView.indexPathsForVisibleRows?.contains(path) == true {
                    self.tableView.reconfigureRows(at: [path])
                }
            }
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let preview = NoteVersionPreviewViewController(
            version: versions[indexPath.row],
            renderer: renderer
        ) { [weak self] version in
            self?.confirmRestore(version)
        }
        navigationController?.pushViewController(preview, animated: true)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let version = versions[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            guard let self else { done(false); return }
            self.history.deleteInBackground(version) { [weak self] in
                self?.reload()
            }
            done(true)
        }
        delete.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    // MARK: 復元

    /// 確かめてから戻す（今の状態は「復元前」として残す）。
    func confirmRestore(_ version: NoteVersion) {
        let date = NoteHistory.dateText(version.savedAt)
        let alert = UIAlertController(
            title: "このバージョンに戻しますか？",
            message: "\(date) の状態に戻します。今の状態は「\(NoteVersionLabel.beforeRestore)」として履歴に残すので、あとから戻せます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "復元", style: .default) { [weak self] _ in
            self?.restore(version)
        })
        (navigationController?.topViewController ?? self).present(alert, animated: true)
    }

    private func restore(_ version: NoteVersion) {
        let current = currentDocument()
        history.restoreInBackground(version, current: current) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let restored):
                self.onRestore(restored)
                self.navigationController?.dismiss(animated: true)
            case .failure:
                let alert = UIAlertController(title: "復元できませんでした", message: "このバージョンを読めませんでした。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                (self.navigationController?.topViewController ?? self).present(alert, animated: true)
            }
        }
    }
}
