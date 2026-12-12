import UIKit
import UniformTypeIdentifiers

/// ノートの一覧。新規作成・開く・名前の変更・削除・読み込み（JSON・PDF）・PDF への書き出し。
@MainActor
final class NotesListViewController: UITableViewController, UIDocumentPickerDelegate {
    private let store: DocumentStore
    private var notes: [StudyDocument] = []
    private static let cellID = "noteCell"
    /// 書き出しの途中（一度に1つだけ）。
    private var exportJob: NotePDFExportJob?
    private var exportAlert: UIAlertController?
    /// 書き出しの共有シートを出す場所（セル）。
    private var exportAnchor: UIView?
    #if DEBUG
    private var didRunTestImport = false
    #endif

    init(store: DocumentStore) {
        self.store = store
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ノート試作"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .add,
            primaryAction: UIAction { [weak self] _ in self?.createNote() }
        )
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "newNoteButton"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "読み込む",
            primaryAction: UIAction { [weak self] _ in self?.presentImporter() }
        )
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "importButton"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellID)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if DEBUG
        // UI テスト用: -UITestImportPaths <パス,パス> があれば、ファイル選択を飛ばして読み込む。
        let arguments = ProcessInfo.processInfo.arguments
        if !didRunTestImport, let index = arguments.firstIndex(of: "-UITestImportPaths"), index + 1 < arguments.count {
            didRunTestImport = true
            let urls = arguments[index + 1].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            importFiles(urls)
        }
        #endif
    }

    private func reload() {
        notes = store.listNotes()
        tableView.reloadData()
    }

    // MARK: 行

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        notes.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath)
        let note = notes[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = note.title
        content.secondaryText = note.updatedAt.formatted(date: .abbreviated, time: .shortened)
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "noteRow"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let id = notes[indexPath.row].id
        guard let document = try? store.load(id: id) else {
            showMessage("ノートを開けませんでした。")
            return
        }
        navigationController?.pushViewController(
            NoteEditorViewController(store: store, document: document),
            animated: true
        )
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let id = notes[indexPath.row].id
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.confirmDelete(id: id)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let note = notes[indexPath.row]
        let rename = UIContextualAction(style: .normal, title: "名前を変える") { [weak self] _, _, done in
            self?.askNewTitle(for: note)
            done(true)
        }
        rename.backgroundColor = .systemBlue
        return UISwipeActionsConfiguration(actions: [rename])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let id = notes[indexPath.row].id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "PDFで書き出す", image: UIImage(systemName: "doc.richtext")) { _ in
                    guard let self, let cell = tableView.cellForRow(at: indexPath) else { return }
                    self.exportPDF(id: id, anchor: cell)
                },
            ])
        }
    }

    // MARK: 操作

    /// ファイルアプリから JSON（今のアプリのノート）・PDF・画像を選ぶ。
    private func presentImporter() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .pdf, .image])
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        importFiles(urls)
    }

    private func importFiles(_ urls: [URL]) {
        Task { @MainActor in
            do {
                _ = try await NoteFileImporter.importFiles(urls, into: store)
                reload()
            } catch NoteFileImporter.ImportError.noNoteFile {
                showMessage("読み込めるのは、今のアプリのノート（JSON）か PDF です。")
            } catch NoteFileImporter.ImportError.multipleNoteFiles {
                showMessage("ノートの JSON や PDF は、一度に1つだけ選んでください。")
            } catch {
                showMessage("読み込めませんでした: \(error.localizedDescription)")
            }
        }
    }

    /// ノートを PDF に書き出す。進み具合を出し、キャンセルできる。終わったら共有シート。
    private func exportPDF(id: String, anchor: UIView) {
        guard exportJob == nil else { return }
        let document: StudyDocument
        do {
            document = try store.load(id: id)
        } catch {
            showMessage("ノートを開けませんでした。")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.safeFileName(document.title) + ".pdf")
        try? FileManager.default.removeItem(at: url)

        var layers = NotePDFLayers()
        layers.images = NotePDFExporter.imageLayer(directory: store.images.directory)
        var background: NoteBackground?
        if let importer = try? PDFPageImporter(url: store.pdfURL(noteID: id)),
           let pageMap = Self.pageMap(at: store.pageMapURL(noteID: id)) {
            background = NotePDFExporter.pdfBackground(importer: importer, pageMap: pageMap)
        }

        let alert = UIAlertController(title: "PDFを書き出しています", message: "0%", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { [weak self] _ in
            self?.exportJob?.cancel()
        })
        present(alert, animated: true)
        exportAlert = alert
        exportAnchor = anchor

        let job = NotePDFExporter.start(
            document: document,
            to: url,
            layers: layers,
            background: background
        ) { [weak self] result in
            Task { @MainActor in self?.finishExport(result) }
        }
        exportJob = job

        // 進み具合の表示（0.2秒ごと）。書き出しが終われば止まる。
        Task { @MainActor [weak self] in
            while let self, self.exportJob === job {
                self.exportAlert?.message = "\(Int(job.progress.fractionCompleted * 100))%"
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func finishExport(_ result: Result<URL, Error>) {
        let alert = exportAlert
        exportAlert = nil
        exportJob = nil
        let handle = { [weak self] in
            guard let self else { return }
            switch result {
            case .success(let url):
                let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                if let anchor = self.exportAnchor {
                    activity.popoverPresentationController?.sourceView = anchor
                    activity.popoverPresentationController?.sourceRect = anchor.bounds
                }
                self.present(activity, animated: true)
            case .failure(let error):
                if (error as? NotePDFExporter.ExportError) == .cancelled { return }
                self.showMessage("PDFを書き出せませんでした: \(error.localizedDescription)")
            }
        }
        if let alert, alert.presentingViewController != nil {
            alert.dismiss(animated: true, completion: handle)
        } else {
            handle()
        }
    }

    private static func pageMap(at url: URL) -> [String: Int]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: Int].self, from: data)
    }

    /// ファイル名に使えない文字を置き換える。
    private static func safeFileName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "ノート" : trimmed
    }

    private func createNote() {
        do {
            let document = try store.create(title: "無題のノート")
            navigationController?.pushViewController(
                NoteEditorViewController(store: store, document: document),
                animated: true
            )
        } catch {
            showMessage("ノートを作れませんでした: \(error.localizedDescription)")
        }
    }

    private func confirmDelete(id: String) {
        let alert = UIAlertController(
            title: "このノートを削除しますか？",
            message: "削除すると元に戻せません。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try self.store.delete(id: id)
            } catch {
                self.showMessage("削除できませんでした: \(error.localizedDescription)")
            }
            self.reload()
        })
        present(alert, animated: true)
    }

    private func askNewTitle(for note: StudyDocument) {
        let alert = UIAlertController(title: "名前を変える", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = note.title
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変える", style: .default) { [weak self, weak alert] _ in
            let title = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let self, !title.isEmpty else { return }
            do {
                try self.store.rename(id: note.id, to: title)
            } catch {
                self.showMessage("名前を変えられませんでした: \(error.localizedDescription)")
            }
            self.reload()
        })
        present(alert, animated: true)
    }

    private func showMessage(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
