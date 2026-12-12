import UIKit
import UniformTypeIdentifiers

/// ノートの一覧。1ページ目の絵を並べる（フリーボードのボード一覧・メモのギャラリー表示と同じ見せ方）。
/// 新規作成・開く・名前の変更・削除・読み込み（JSON・PDF）・PDF への書き出し・題名で探す。
@MainActor
final class NotesListViewController: UICollectionViewController, UIDocumentPickerDelegate, UISearchResultsUpdating {
    private let store: DocumentStore
    /// 単語帳（無ければ単語帳のボタンを出さない）。
    private let cards: CardLibrary?
    private var notes: [StudyDocument] = []
    private var searchText = ""
    private lazy var thumbnails: NoteThumbnailRenderer = {
        let pdfDirectory = store.pdfDirectory
        return NoteThumbnailRenderer(
            imageDirectory: store.images.directory,
            pdfURL: { DocumentStore.pdfFile(in: pdfDirectory, noteID: $0) },
            pageMapURL: { DocumentStore.pageMapFile(in: pdfDirectory, noteID: $0) }
        )
    }()
    /// 書き出しの途中（一度に1つだけ）。
    private var exportJob: NotePDFExportJob?
    private var exportAlert: UIAlertController?
    /// 書き出しの共有シートを出す場所（セル）。
    private var exportAnchor: UIView?
    #if DEBUG
    private var didRunTestImport = false
    #endif

    init(store: DocumentStore, cards: CardLibrary? = nil) {
        self.store = store
        self.cards = cards
        super.init(collectionViewLayout: Self.makeLayout())
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 幅に合わせて列の数を変える格子（1枚 180〜240 点ほど）。
    private static func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let columns = max(2, Int((width + 20) / 220))
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                heightDimension: .estimated(300)
            ))
            item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(300)),
                repeatingSubitem: item,
                count: columns
            )
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 24
            section.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 14, bottom: 32, trailing: 14)
            return section
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ノート"
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.register(NoteGridCell.self, forCellWithReuseIdentifier: NoteGridCell.reuseID)

        // 新規作成はメモと同じ記号（square.and.pencil）。読み込みはその隣（記号だけ、名前は読み上げ用）。
        let newNote = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"),
            primaryAction: UIAction(title: "新規ノート") { [weak self] _ in self?.createNote() }
        )
        newNote.accessibilityIdentifier = "newNoteButton"
        newNote.accessibilityLabel = "新規ノート"
        let importItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.down"),
            primaryAction: UIAction(title: "読み込む") { [weak self] _ in self?.presentImporter() }
        )
        importItem.accessibilityIdentifier = "importButton"
        importItem.accessibilityLabel = "読み込む"
        navigationItem.rightBarButtonItems = [newNote, importItem]
        if cards != nil {
            let decks = UIBarButtonItem(
                image: UIImage(systemName: "rectangle.on.rectangle.angled"),
                primaryAction: UIAction(title: "単語帳") { [weak self] _ in self?.openDecks() }
            )
            decks.accessibilityIdentifier = "decksButton"
            decks.accessibilityLabel = "単語帳"
            navigationItem.leftBarButtonItem = decks
        }

        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "検索"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func openDecks() {
        guard let cards else { return }
        navigationController?.pushViewController(DecksViewController(library: cards), animated: true)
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
        let all = store.listNotes()
        notes = Self.filter(all, by: searchText)
        collectionView.reloadData()
        updateEmptyState(hasAnyNote: !all.isEmpty)
    }

    /// 題名で絞る（大文字・小文字、ひらがな・カタカナの幅は区別しない）。空なら全部。
    static func filter(_ notes: [StudyDocument], by text: String) -> [StudyDocument] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return notes }
        return notes.filter {
            $0.title.range(of: query, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// ノートが無い時・探して見つからない時の表示（システムの「何もない」画面）。
    private func updateEmptyState(hasAnyNote: Bool) {
        guard notes.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        if hasAnyNote {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.search()
        } else {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "note.text")
            empty.text = "ノートがありません"
            empty.secondaryText = "右上の新規ボタンで作るか、ファイルから読み込めます。"
            contentUnavailableConfiguration = empty
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        searchText = searchController.searchBar.text ?? ""
        reload()
    }

    // MARK: 格子

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        notes.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NoteGridCell.reuseID, for: indexPath) as! NoteGridCell
        let note = notes[indexPath.item]
        cell.configure(
            title: note.title,
            date: note.updatedAt.formatted(date: .abbreviated, time: .shortened),
            pageAspect: Self.aspect(of: note)
        )
        cell.noteID = note.id
        if let image = thumbnails.cached(for: note) {
            cell.setThumbnail(image)
        } else {
            thumbnails.render(note) { [weak cell] image in
                guard let cell, cell.noteID == note.id else { return }
                cell.setThumbnail(image)
            }
        }
        return cell
    }

    /// 1ページ目の縦÷横（ページが無ければ A4）。
    private static func aspect(of note: StudyDocument) -> CGFloat {
        guard let page = note.pages.first, page.imageWidth > 0 else { return 1754.0 / 1240.0 }
        return CGFloat(page.imageHeight / page.imageWidth)
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        let id = notes[indexPath.item].id
        guard let document = try? store.load(id: id) else {
            showMessage("ノートを開けませんでした。")
            return
        }
        navigationController?.pushViewController(
            NoteEditorViewController(store: store, document: document),
            animated: true
        )
    }

    /// 長押しのメニュー。記号付きで、名前の変更・書き出し・削除（削除は赤、最後）。
    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first else { return nil }
        let note = notes[indexPath.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { _ in
                    self?.askNewTitle(for: note)
                },
                UIAction(title: "PDFで書き出す", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    guard let self, let cell = collectionView.cellForItem(at: indexPath) else { return }
                    self.exportPDF(id: note.id, anchor: cell)
                },
                UIMenu(options: .displayInline, children: [
                    UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        self?.confirmDelete(id: note.id)
                    },
                ]),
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
        layers.texts = TextNoteDrawing.layer
        var backgrounds: [NoteBackground] = []
        if let importer = try? PDFPageImporter(url: store.pdfURL(noteID: id)),
           let pageMap = Self.pageMap(at: store.pageMapURL(noteID: id)) {
            backgrounds.append(NotePDFExporter.pdfBackground(importer: importer, pageMap: pageMap))
        }
        backgrounds.append(NotePDFExporter.imageBackground(directory: store.images.directory))
        let background = NotePDFExporter.firstBackground(backgrounds)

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
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = note.title
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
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
