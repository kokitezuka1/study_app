import UIKit

/// 本棚の色の変換。
enum LibraryColors {
    /// フォルダの色（0 は色なし＝アプリの色）。
    static func folder(_ argb: Int) -> UIColor {
        guard argb != 0 else { return .tintColor }
        let c = ARGB.components(argb)
        return UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1)
    }

    static func name(_ argb: Int) -> String {
        switch argb {
        case 0xFF2F7CF6: "青"
        case 0xFF34C759: "緑"
        case 0xFFFF9500: "オレンジ"
        case 0xFFFF3B30: "赤"
        case 0xFFAF52DE: "紫"
        case 0xFFFF2D55: "ピンク"
        case 0xFF5AC8FA: "水色"
        case 0xFF8E8E93: "グレイ"
        default: "色なし"
        }
    }
}

/// 長押しのメニューと、名前の入力・移動先の選択などの確認（サイドバーと一覧の両方で使う）。
@MainActor
final class LibraryActions {
    let library: LibraryController
    private weak var presenter: UIViewController?
    /// フォルダ・場所を開く。
    var openScope: @MainActor (LibraryScope) -> Void = { _ in }
    /// ノートを開く。
    var openNote: @MainActor (String) -> Void = { _ in }
    /// PDF で書き出す（一覧の画面だけが持つ）。
    var exportPDF: (@MainActor (String, UIView?) -> Void)?
    /// 書き出しの設定（範囲・PNG・印刷・背景）を選んで書き出す（一覧の画面だけが持つ）。
    var exportWithOptions: (@MainActor (String, UIView?) -> Void)?
    /// 元データの zip で書き出す（一覧の画面だけが持つ）。
    var exportRaw: (@MainActor (String, UIView?) -> Void)?

    init(library: LibraryController, presenter: UIViewController) {
        self.library = library
        self.presenter = presenter
    }

    // MARK: メニュー

    /// フォルダの長押しメニュー（開く・お気に入り・新しいフォルダ・名前・色・移動・削除）。
    func folderMenu(_ path: String) -> UIMenu {
        let tree = library.tree
        let favorite = tree.isFavorite(path)
        let current = tree.colorOf(path)
        let colors = FolderTree.colors.map { color in
            UIAction(
                title: LibraryColors.name(color),
                image: UIImage(systemName: color == 0 ? "circle.slash" : "circle.fill")?
                    .withTintColor(color == 0 ? .secondaryLabel : LibraryColors.folder(color), renderingMode: .alwaysOriginal),
                state: color == current ? .on : .off
            ) { [weak self] _ in self?.library.setFolderColor(path, color) }
        }
        return UIMenu(title: FolderTree.nameOf(path), children: [
            UIMenu(options: .displayInline, children: [
                UIAction(title: "開く", image: UIImage(systemName: "folder")) { [weak self] _ in
                    self?.openScope(.folder(path))
                },
                UIAction(
                    title: favorite ? "お気に入りから外す" : "お気に入りに追加",
                    image: UIImage(systemName: favorite ? "star.slash" : "star")
                ) { [weak self] _ in self?.library.setFolderFavorite(path, !favorite) },
                // フォルダの苦手から AI 問題を作る・解く（AIStudy/GroupQuizViewController.swift）。
                UIAction(title: "このフォルダのAI問題", image: UIImage(systemName: "sparkles")) { [weak self] _ in
                    self?.showGroupQuiz(path)
                },
            ]),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "この中に新しいフォルダ", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                    self?.askNewFolder(parent: path)
                },
                UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.askRenameFolder(path)
                },
                UIMenu(title: "色", image: UIImage(systemName: "paintpalette"), options: .displayAsPalette, children: colors),
                UIAction(title: "移動…", image: UIImage(systemName: "folder.badge.gearshape")) { [weak self] _ in
                    self?.pickFolderDestination(for: path)
                },
            ]),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "フォルダを削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDeleteFolder(path)
                },
            ]),
        ])
    }

    /// フォルダの AI 問題（今のアプリの「このフォルダの苦手からAI問題を作る」）。
    func showGroupQuiz(_ path: String) {
        let library = self.library
        presenter?.present(GroupQuizViewController.make(
            group: path, documents: { [weak library] in library?.documents ?? [] }, noteStore: library.store
        ), animated: true)
    }

    /// ノートの長押しメニュー（情報・お気に入り・複製・移動・書き出し・ゴミ箱）。
    func noteMenu(_ note: StudyDocument, sourceView: UIView?) -> UIMenu {
        let id = note.id
        var share: [UIMenuElement] = []
        var exports: [UIMenuElement] = []
        if exportPDF != nil, !note.pages.isEmpty {
            exports.append(UIAction(title: "PDFで書き出す", image: UIImage(systemName: "doc.richtext")) { [weak self, weak sourceView] _ in
                self?.exportPDF?(id, sourceView)
            })
        }
        if exportWithOptions != nil, !note.pages.isEmpty {
            exports.append(UIAction(title: "書き出しの設定…", subtitle: "ページ範囲・PNG・印刷・背景",
                                    image: UIImage(systemName: "slider.horizontal.3")) { [weak self, weak sourceView] _ in
                self?.exportWithOptions?(id, sourceView)
            })
        }
        if exportRaw != nil {
            exports.append(UIAction(title: "元データ（zip）で書き出す", subtitle: "ほかの端末・前のアプリで読み込める",
                                    image: UIImage(systemName: "archivebox")) { [weak self, weak sourceView] _ in
                self?.exportRaw?(id, sourceView)
            })
        }
        if !exports.isEmpty {
            share.append(UIMenu(title: "書き出す", image: UIImage(systemName: "square.and.arrow.up"), children: exports))
        }
        // 今のアプリと同じ「この端末だけに保存」（sync）の切り替え。
        let localOnly = note.isLocalOnly
        let syncToggle = UIAction(
            title: localOnly ? "ほかの端末とも同期する" : "この端末だけに保存",
            subtitle: localOnly ? "いまはこの端末だけにあります" : nil,
            image: UIImage(systemName: localOnly ? "icloud" : "icloud.slash")
        ) { [weak self] _ in self?.setLocalOnly(id, !localOnly) }
        var openGroup: [UIMenuElement] = [
            UIAction(title: "開く", image: UIImage(systemName: "doc.text")) { [weak self] _ in self?.openNote(id) },
        ]
        // iPad の複数ウインドウ: 新しいウインドウで開く（同じノートを2つのウインドウで開いても、変更は1つにまとまる）。
        if NotesWindowRouter.shared.canOpenNewWindows {
            openGroup.append(UIAction(title: "新しいウインドウで開く", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                NotesWindowRouter.shared.openInNewWindow(noteID: id)
            })
        }
        openGroup.append(UIAction(title: "名前と教科を変更", image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.editInfo(id)
        })
        openGroup.append(UIAction(
            title: note.isFavorite ? "お気に入りから外す" : "お気に入りに追加",
            image: UIImage(systemName: note.isFavorite ? "star.slash" : "star")
        ) { [weak self] _ in self?.library.setFavorite(noteIDs: [id], !note.isFavorite) })
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: openGroup),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "複製", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                    self?.library.duplicate(id: id)
                },
                UIAction(title: "フォルダに移動…", image: UIImage(systemName: "folder")) { [weak self] _ in
                    self?.pickFolderForNotes([id])
                },
            ] + share + [syncToggle]),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "ゴミ箱に入れる", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.library.moveToTrash(noteIDs: [id])
                },
            ]),
        ])
    }

    /// ゴミ箱のノートのメニュー（元に戻す・完全に削除）。
    func trashMenu(_ note: StudyDocument) -> UIMenu {
        let id = note.id
        return UIMenu(title: "あと\(LibraryOperations.trashDaysLeft(note))日で完全に削除されます", children: [
            UIAction(title: "元に戻す", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                self?.library.restore(noteIDs: [id])
            },
            UIMenu(options: .displayInline, children: [
                UIAction(title: "完全に削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDeletePermanently([id])
                },
            ]),
        ])
    }

    // MARK: 入力と確認

    /// 名前を1つ聞く（OK で completion。空なら呼ばない）。
    func askName(title: String, message: String? = nil, initial: String = "", confirm: String, completion: @escaping @MainActor (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.placeholder = "名前"
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        let ok = UIAlertAction(title: confirm, style: .default) { [weak alert] _ in
            let name = FolderTree.cleanName(alert?.textFields?.first?.text ?? "")
            guard !name.isEmpty else { return }
            completion(name)
        }
        alert.addAction(ok)
        alert.preferredAction = ok
        presenter?.present(alert, animated: true)
    }

    /// 新しいフォルダを作る。作ったら openAfter のとき開く。
    func askNewFolder(parent: String, openAfter: Bool = false, completion: (@MainActor (String) -> Void)? = nil) {
        let title = parent.isEmpty ? "新しいフォルダ" : "「\(FolderTree.nameOf(parent))」の中に新しいフォルダ"
        askName(title: title, confirm: "作成") { [weak self] name in
            guard let self, let path = self.library.createFolder(parent: parent, name: name) else { return }
            completion?(path)
            if openAfter { self.openScope(.folder(path)) }
        }
    }

    func askRenameFolder(_ path: String) {
        askName(title: "フォルダの名前を変更", initial: FolderTree.nameOf(path), confirm: "変更") { [weak self] name in
            self?.library.renameFolder(path, to: name)
        }
    }

    /// フォルダを消す。中にノートかフォルダがあるときだけ確かめる（中身は一つ上へ出す）。
    func confirmDeleteFolder(_ path: String) {
        let count = library.count(for: .folder(path))
        let hasChildren = !library.childFolders(of: path).isEmpty
        guard count > 0 || hasChildren else {
            library.deleteFolder(path)
            return
        }
        let parent = FolderTree.parentOf(path)
        let destination = parent.isEmpty ? "いちばん上" : "「\(FolderTree.nameOf(parent))」"
        let alert = UIAlertController(
            title: "「\(FolderTree.nameOf(path))」を削除しますか？",
            message: "中のノート\(count)冊とフォルダは\(destination)に移ります。ノートは消えません。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            self?.library.deleteFolder(path)
        })
        presenter?.present(alert, animated: true)
    }

    /// ノートの題名と教科を変える。
    func editInfo(_ id: String) {
        guard let note = library.document(id: id) else { return }
        let alert = UIAlertController(title: "名前と教科を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = note.title
            field.placeholder = "題名"
            field.clearButtonMode = .whileEditing
        }
        alert.addTextField { field in
            field.text = note.subject
            field.placeholder = "教科（任意。数学、英語 など）"
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        let save = UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            let title = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let subject = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self?.library.updateInfo(id: id, title: title.isEmpty ? "ノート" : title, subject: subject)
        }
        alert.addAction(save)
        alert.preferredAction = save
        presenter?.present(alert, animated: true)
    }

    /// 「この端末だけに保存」にする・同期に戻す。この端末だけにする時は、ほかの端末から消えるので確かめる。
    func setLocalOnly(_ id: String, _ localOnly: Bool) {
        guard localOnly else {
            library.setSyncEnabled(noteIDs: [id], true)
            return
        }
        let name = library.document(id: id)?.title ?? "ノート"
        let alert = UIAlertController(
            title: "「\(name)」をこの端末だけに保存しますか？",
            message: "家のサーバーとほかの端末からは、このノートが消えます。この端末のノートはそのまま残ります。あとで「ほかの端末とも同期する」で戻せます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        let ok = UIAlertAction(title: "この端末だけに保存", style: .default) { [weak self] _ in
            self?.library.setSyncEnabled(noteIDs: [id], false)
        }
        alert.addAction(ok)
        alert.preferredAction = ok
        presenter?.present(alert, animated: true)
    }

    /// 選んだものを消す。ノートはゴミ箱へ、フォルダは削除（中身は一つ上へ）。フォルダがあるときだけ確かめる。
    /// 元に戻すは1回で両方戻る（同じ操作の中で書くので、本棚の UndoManager が1つにまとめる）。
    func deleteSelection(_ selection: LibrarySelection, completion: (@MainActor () -> Void)? = nil) {
        guard !selection.isEmpty else { return }
        let run: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if !selection.folders.isEmpty { self.library.deleteFolders(selection.folders) }
            if !selection.notes.isEmpty { self.library.moveToTrash(noteIDs: selection.notes) }
            completion?()
        }
        guard !selection.folders.isEmpty else {
            run()
            return
        }
        var parts: [String] = []
        if selection.folders.count == 1 {
            parts.append("「\(FolderTree.nameOf(selection.folders[0]))」")
        } else {
            parts.append("\(selection.folders.count)個のフォルダ")
        }
        if !selection.notes.isEmpty { parts.append("ノート\(selection.notes.count)冊") }
        let inside = selection.folders.reduce(0) { $0 + library.count(for: .folder($1)) }
        var message = "フォルダの中のノート\(inside)冊とフォルダは、一つ上に移ります（ノートは消えません）。"
        if !selection.notes.isEmpty { message += "選んだノートはゴミ箱に入ります。" }
        let alert = UIAlertController(title: parts.joined(separator: "と") + "を削除しますか？", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { _ in run() })
        presenter?.present(alert, animated: true)
    }

    func confirmDeletePermanently(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let title: String
        if ids.count == 1, let note = library.document(id: ids[0]) {
            title = "「\(note.title)」を完全に削除しますか？"
        } else {
            title = "\(ids.count)冊を完全に削除しますか？"
        }
        let alert = UIAlertController(title: title, message: "この操作は元に戻せません。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            self?.library.deletePermanently(noteIDs: ids)
        })
        presenter?.present(alert, animated: true)
    }

    func confirmEmptyTrash() {
        let count = library.trash.count
        guard count > 0 else { return }
        let alert = UIAlertController(
            title: "ゴミ箱を空にしますか？",
            message: "ゴミ箱の\(count)冊を完全に削除します。この操作は元に戻せません。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "空にする", style: .destructive) { [weak self] _ in
            self?.library.emptyTrash()
        })
        presenter?.present(alert, animated: true)
    }

    // MARK: 移動先を選ぶ

    func pickFolderForNotes(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let current = ids.count == 1 ? library.document(id: ids[0])?.group : nil
        let title = ids.count == 1 ? "「\(library.document(id: ids[0])?.title ?? "")」の移動先" : "\(ids.count)冊の移動先"
        presentPicker(title: title, current: current, excludes: []) { [weak self] target in
            self?.library.move(noteIDs: ids, to: target)
        }
    }

    func pickFolderDestination(for path: String) {
        presentPicker(title: "「\(FolderTree.nameOf(path))」の移動先", current: FolderTree.parentOf(path), excludes: [path]) { [weak self] target in
            self?.library.moveFolder(path, into: target)
        }
    }

    /// 選んだフォルダとノートの移動先（選んだフォルダとその中へは移せない）。
    func pickDestination(for selection: LibrarySelection) {
        guard !selection.isEmpty else { return }
        if selection.folders.isEmpty {
            pickFolderForNotes(selection.notes)
            return
        }
        if selection.notes.isEmpty, selection.folders.count == 1 {
            pickFolderDestination(for: selection.folders[0])
            return
        }
        presentPicker(title: "\(selection.count)項目の移動先", current: nil, excludes: selection.folders) { [weak self] target in
            self?.library.move(selection, to: target)
        }
    }

    private func presentPicker(title: String, current: String?, excludes: [String], completion: @escaping @MainActor (String) -> Void) {
        let picker = LibraryFolderPickerViewController(library: library, current: current, excludes: excludes, completion: completion)
        picker.title = title
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .formSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        presenter?.present(nav, animated: true)
    }
}

/// 移動先のフォルダを選ぶシート（ファイルアプリの「移動」と同じ見せ方）。
@MainActor
final class LibraryFolderPickerViewController: UITableViewController {
    private let library: LibraryController
    private let current: String?
    /// 移すフォルダ（自分とその中へは移せないので、選べなくする）。
    private let excludes: [String]
    private let completion: @MainActor (String) -> Void
    /// 「フォルダなし」を先頭に、木の順（親の下に子）で並べたフォルダ。
    private var rows: [String] = []

    init(library: LibraryController, current: String?, excludes: [String], completion: @escaping @MainActor (String) -> Void) {
        self.library = library
        self.current = current
        self.excludes = excludes.filter { !$0.isEmpty }
        self.completion = completion
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "folder.badge.plus"),
            primaryAction: UIAction(title: "新しいフォルダ") { [weak self] _ in self?.createAndMove() }
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "folder")
        reloadRows()
    }

    private func reloadRows() {
        var result = [""]
        func add(_ parent: String) {
            for child in library.childFolders(of: parent) {
                result.append(child)
                add(child)
            }
        }
        add("")
        rows = result
        tableView.reloadData()
    }

    private func isExcluded(_ path: String) -> Bool {
        !path.isEmpty && excludes.contains { FolderTree.isWithin(path, $0) }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "folder", for: indexPath)
        let path = rows[indexPath.row]
        var content = cell.defaultContentConfiguration()
        if path.isEmpty {
            content.text = "フォルダなし（いちばん上）"
            content.image = UIImage(systemName: "tray")
        } else {
            content.text = FolderTree.nameOf(path)
            content.image = UIImage(systemName: "folder.fill")
            content.imageProperties.tintColor = LibraryColors.folder(library.tree.colorOf(path))
        }
        let disabled = isExcluded(path)
        content.textProperties.color = disabled ? .tertiaryLabel : .label
        cell.contentConfiguration = content
        cell.indentationLevel = path.isEmpty ? 0 : FolderTree.depth(path) + 1
        cell.indentationWidth = 18
        cell.accessoryType = path == current ? .checkmark : .none
        cell.selectionStyle = disabled ? .none : .default
        return cell
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        isExcluded(rows[indexPath.row]) ? nil : indexPath
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let path = rows[indexPath.row]
        let completion = completion
        dismiss(animated: true) { completion(path) }
    }

    /// 新しいフォルダを（移すものと同じ場所に）作って、そこへ移す。
    private func createAndMove() {
        let parent: String
        if let first = excludes.first { parent = FolderTree.parentOf(first) } else { parent = library.shownScope.folderForNewNotes }
        let alert = UIAlertController(title: "新しいフォルダ", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "名前" }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "作成して移動", style: .default) { [weak self, weak alert] _ in
            guard let self, let path = self.library.createFolder(parent: parent, name: alert?.textFields?.first?.text ?? "") else { return }
            let completion = self.completion
            self.dismiss(animated: true) { completion(path) }
        })
        present(alert, animated: true)
    }
}
