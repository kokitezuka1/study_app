import Foundation
import UIKit
import WidgetKit

extension Notification.Name {
    /// 本棚の中身（ノート・フォルダ・並び順）が変わった。object は LibraryController。
    static let libraryDidChange = Notification.Name("LibraryDidChange")
    /// 一覧の画面が、ある場所（LibraryScope）を出した。サイドバーの選択を合わせるのに使う。
    static let libraryDidShowScope = Notification.Name("LibraryDidShowScope")
}

/// フォルダの名前変更・移動（開いているフォルダの画面を、新しい道筋に付け替えるために知らせる）。
struct FolderMove: Equatable, Sendable {
    var from: String
    var to: String
    var reversed: FolderMove { FolderMove(from: to, to: from) }
}

/// 本棚（サイドバーと一覧の画面）が共有する中身と操作。今のアプリの LibraryProvider + FolderStore に当たる。
/// 変えたら `libraryDidChange` を知らせる。フォルダ・移動・お気に入り・ゴミ箱は「元に戻す」（undoManager）に入る。
@MainActor
final class LibraryController {
    let store: DocumentStore
    let cards: CardLibrary?
    let folders: FolderStore
    let undoManager = UndoManager()

    /// 表紙の絵。ウインドウ（本棚）ごとに作ると、窓を増やすたびに同じ絵を描き直してメモリも増えるので、
    /// 同じ保存先なら全部のウインドウで1つを使う。
    private(set) lazy var thumbnails: NoteThumbnailRenderer = Self.sharedThumbnails(for: store)

    private static var thumbnailRenderers: [String: NoteThumbnailRenderer] = [:]

    static func sharedThumbnails(for store: DocumentStore) -> NoteThumbnailRenderer {
        let key = store.images.directory.path
        if let existing = thumbnailRenderers[key] { return existing }
        let pdfDirectory = store.pdfDirectory
        let renderer = NoteThumbnailRenderer(
            imageDirectory: store.images.directory,
            pdfURL: { DocumentStore.pdfFile(in: pdfDirectory, noteID: $0) },
            pageMapURL: { DocumentStore.pageMapFile(in: pdfDirectory, noteID: $0) }
        )
        thumbnailRenderers[key] = renderer
        return renderer
    }

    /// ゴミ箱に入っていないノート。
    private(set) var documents: [StudyDocument] = []
    /// ゴミ箱のノート（入れたのが新しい順）。
    private(set) var trash: [StudyDocument] = []
    private var byID: [String: StudyDocument] = [:]

    /// 直前の操作で動いたフォルダ（知らせを受けた画面が、開いているフォルダを付け替える）。
    private(set) var lastFolderMove: FolderMove?
    /// 今出ている場所（サイドバーの選択）。
    private(set) var shownScope: LibraryScope = .all

    private static let sortKey = "librarySort"
    private static let subjectSectionsKey = "librarySubjectSections"

    var sort: LibrarySort {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey)
            notify()
        }
    }

    /// 教科ごとに分けて並べるか。
    var groupsBySubject: Bool {
        didSet {
            UserDefaults.standard.set(groupsBySubject, forKey: Self.subjectSectionsKey)
            notify()
        }
    }

    init(store: DocumentStore, cards: CardLibrary? = nil) {
        self.store = store
        self.cards = cards
        // フォルダの保存は、同じ保存先のウインドウ同士で1つを使う（別のウインドウの変更を古い中身で上書きしないため）。
        folders = Self.sharedFolderStore(for: store)
        sort = LibrarySort(rawValue: UserDefaults.standard.string(forKey: Self.sortKey) ?? "") ?? .updatedDesc
        groupsBySubject = UserDefaults.standard.bool(forKey: Self.subjectSectionsKey)
        if store.isListWarm {
            loadDocuments()
            LaunchAnimationView.markReady()
        } else {
            // 起動の直後: ノートは裏で読み、読み終えたら本棚を描き直す（それまでは起動のアニメーションが隠している）。
            store.warmList { [weak self] in
                self?.reload()
                LaunchAnimationView.markReady()
            }
        }
        // 秘書・エージェント・ショートカットがフォルダを変えるときは、この本棚の保存を使ってもらい、変わったら画面を描き直す。
        let folderStore = folders
        SecretaryResources.folderStoreProvider = { folderStore }
        folderObserver = NotificationCenter.default.addObserver(forName: .secretaryDidEditFolders, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.notify() }
        }
        // iPad の別のウインドウの本棚が変えたら、こちらも読み直す（読み直した知らせは、ほかの本棚へは回さない）。
        libraryObserver = NotificationCenter.default.addObserver(forName: .libraryDidChange, object: nil, queue: .main) { [weak self] note in
            let sender = note.object as? LibraryController
            let relayed = (note.userInfo?[LibraryController.relayedKey] as? Bool) ?? false
            MainActor.assumeIsolated { self?.otherLibraryDidChange(sender, relayed: relayed) }
        }
    }

    private var folderObserver: NSObjectProtocol?
    private var libraryObserver: NSObjectProtocol?
    nonisolated private static let relayedKey = "relayed"

    /// 保存先ごとに1つのフォルダの保存（ウインドウごとの本棚が同じものを使う）。
    private static var folderStores: [URL: FolderStore] = [:]

    private static func sharedFolderStore(for store: DocumentStore) -> FolderStore {
        let directory = store.directory.appendingPathComponent("library", isDirectory: true)
        if let existing = folderStores[directory] { return existing }
        let made = FolderStore(directory: directory)
        folderStores[directory] = made
        return made
    }

    /// 別のウインドウの本棚が変わった。
    private func otherLibraryDidChange(_ sender: LibraryController?, relayed: Bool) {
        guard let sender, sender !== self, !relayed, sender.store === store else { return }
        loadDocuments()
        NotificationCenter.default.post(name: .libraryDidChange, object: self, userInfo: [Self.relayedKey: true])
    }

    /// ファイルを書き換えたノートを、ほかのウインドウで開いている編集画面に知らせる（古い版で上書きしないよう読み直す）。
    private func announceEdited(_ ids: [String]) {
        let open = OpenNoteRegistry.shared.openNoteIDs
        for id in ids where open.contains(id) {
            NotificationCenter.default.post(name: .noteFileDidChangeOutsideEditor, object: self, userInfo: ["noteID": id])
        }
    }

    var tree: FolderTree { folders.tree }

    func document(id: String) -> StudyDocument? { byID[id] }

    func fileURL(id: String) -> URL {
        store.directory.appendingPathComponent("\(id).json")
    }

    // MARK: 読む

    /// ディスクから読み直して知らせる。30日を過ぎたゴミ箱のノートはここで消す。
    func reload() {
        loadDocuments()
        let expired = LibraryOperations.expiredTrash(trash)
        if !expired.isEmpty {
            for doc in expired {
                AppServices.shared?.noteWillDelete(doc.id)
                try? store.delete(id: doc.id)
            }
            loadDocuments()
        }
        notify()
    }

    /// 最後に読み直した時に中身が変わった（新しく来た）ノートの id。一覧はこれだけ描き直す（nil なら全部）。
    private(set) var lastChangedIDs: Set<String>?

    private func loadDocuments() {
        // 編集画面から戻った直後の、まだ書いていない保存を先に書く（一覧に古い中身を出さないため）。
        store.flushAndWait()
        let all = store.listNotes()
        let previous = byID
        if previous.isEmpty {
            lastChangedIDs = nil
        } else {
            // 変わらなかったノートは同じ中身を使い回しているので、比べるのは速い。
            lastChangedIDs = Set(all.filter { previous[$0.id] != $0 }.map(\.id))
        }
        documents = all.filter { !$0.isTrashed }
        trash = all.filter(\.isTrashed).sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func notify() {
        NotificationCenter.default.post(name: .libraryDidChange, object: self)
        // 共有シートの送り先に出す、最近のノート（App Group が使える時だけ書く。Notify/SharedRecentNotes.swift）。
        let recent = documents.sorted { $0.updatedAt > $1.updatedAt }.prefix(SharedRecentNotes.limit)
            .map { SharedRecentNote(id: $0.id, title: $0.title.isEmpty ? "無題のノート" : $0.title) }
        if SharedRecentNotes.write(Array(recent)) {
            // ウィジェット（署名して入れた時だけある）を描き直す。
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func didShow(_ scope: LibraryScope) {
        shownScope = scope
        NotificationCenter.default.post(name: .libraryDidShowScope, object: self)
    }

    /// scope に出すノート（並べ替え済み）。
    func notes(in scope: LibraryScope) -> [StudyDocument] {
        let list = LibraryQuery.notes(in: scope, documents: documents, trash: trash)
        return scope == .trash ? list : sort.apply(list)
    }

    func folders(in scope: LibraryScope) -> [String] {
        LibraryQuery.folders(in: scope, tree: tree, documents: documents)
    }

    func allFolderPaths() -> Set<String> {
        tree.allFolders(groups: documents.map(\.group))
    }

    func childFolders(of parent: String) -> [String] {
        tree.childrenOf(parent, groups: documents.map(\.group))
    }

    func folderExists(_ path: String) -> Bool { allFolderPaths().contains(path) }

    /// サイドバーの数。
    func count(for scope: LibraryScope) -> Int {
        switch scope {
        case .all: return documents.count
        case .favorites: return documents.filter(\.isFavorite).count + folders(in: .favorites).count
        case .unfiled: return documents.filter { $0.group.isEmpty }.count
        case .trash: return trash.count
        case .folder(let path): return LibraryQuery.count(in: path, documents: documents)
        }
    }

    // MARK: ノート

    /// 新しいノートを folder に作る（題名は「ノート 月/日」。同じ名前があれば「(2)」）。
    /// template と imageKey があれば、1ページ目をその用紙にする（画像は先に作っておく）。
    func createNote(in folder: String, template: PageTemplate? = nil, imageKey: String? = nil) throws -> StudyDocument {
        let base = LibraryOperations.newNoteTitle()
        let document = LibraryOperations.newNote(
            title: LibraryOperations.uniqueTitle(base, existing: (documents + trash).map(\.title)),
            folder: folder,
            template: template,
            imageKey: imageKey
        )
        try store.saveImported(document, rawJSON: nil)
        loadDocuments()
        notify()
        return document
    }

    /// フリーボードのノートを作る（白紙1枚・無限に広がる。今のアプリの _createFreeboard と同じ。Model/PageBoard.swift）。
    func createFreeboardNote(in folder: String) throws -> StudyDocument {
        let base = StudyDocument.freeboardTitle()
        let document = StudyDocument.freeboard(
            title: LibraryOperations.uniqueTitle(base, existing: (documents + trash).map(\.title)),
            folder: folder
        )
        try store.saveImported(document, rawJSON: nil)
        loadDocuments()
        notify()
        return document
    }

    /// 読み込んだノートを、今のフォルダに入れる（元に戻すには入れない）。
    func placeImported(id: String, in folder: String) {
        guard !folder.isEmpty else { return }
        try? LibraryFileEditor.setGroup(folder, at: fileURL(id: id))
        reload()
    }

    /// ノートをフォルダへ移す（"" ならどのフォルダにも入れない）。
    func move(noteIDs: [String], to folder: String) {
        var groups: [String: String] = [:]
        for id in noteIDs where byID[id] != nil && byID[id]?.group != folder { groups[id] = folder }
        guard !groups.isEmpty else { return }
        apply(tree: nil, groups: groups, folderMove: nil, actionName: "フォルダへの移動")
    }

    func setFavorite(noteIDs: [String], _ favorite: Bool) {
        var states: [String: Bool] = [:]
        for id in noteIDs where byID[id] != nil { states[id] = favorite }
        applyFavorites(states, actionName: favorite ? "お気に入りに追加" : "お気に入りから外す")
    }

    func moveToTrash(noteIDs: [String]) {
        var states: [String: Date?] = [:]
        let now = Date()
        for id in noteIDs where byID[id] != nil { states.updateValue(now, forKey: id) }
        applyTrash(states, actionName: "ゴミ箱に入れる")
    }

    func restore(noteIDs: [String]) {
        var states: [String: Date?] = [:]
        for id in noteIDs where byID[id] != nil { states.updateValue(nil, forKey: id) }
        applyTrash(states, actionName: "ゴミ箱から戻す")
    }

    /// 「この端末だけに保存」を切り替える（今のアプリの setSyncEnabled）。元に戻すには入れない（家のサーバーにも及ぶため）。
    /// オフにすると家のサーバーとほかの端末から消し（この端末には残す）、オンにすると全部を送り直す。
    func setSyncEnabled(noteIDs: [String], _ enabled: Bool) {
        store.flushAndWait()
        let now = Date()
        var changed: [String] = []
        for id in noteIDs {
            guard let doc = byID[id], doc.syncEnabled != enabled else { continue }
            do {
                try LibraryFileEditor.setSync(enabled, now: now, at: fileURL(id: id))
                changed.append(id)
            } catch {
                continue
            }
        }
        guard !changed.isEmpty else { return }
        announceEdited(changed)
        if let sync = AppServices.shared?.sync {
            for id in changed {
                if enabled { sync.noteSaved(id) } else { sync.noteSyncTurnedOff(id) }
            }
        }
        reload()
    }

    /// 完全に消す（元に戻せない）。
    func deletePermanently(noteIDs: [String]) {
        for id in noteIDs {
            AppServices.shared?.noteWillDelete(id)
            try? store.delete(id: id)
        }
        // 消したノートを指す「元に戻す」は使えないので、捨てる。
        undoManager.removeAllActions()
        reload()
    }

    func emptyTrash() {
        deletePermanently(noteIDs: trash.map(\.id))
    }

    /// 複製する（「◯◯のコピー」、同じフォルダ）。作ったノートを返す。
    @discardableResult
    func duplicate(id: String) -> StudyDocument? {
        store.flushAndWait()
        let newID = NoteID.make()
        do {
            _ = try LibraryFileEditor.duplicate(
                noteURL: fileURL(id: id),
                newID: newID,
                now: Date(),
                notesDirectory: store.directory,
                imageDirectory: store.images.directory,
                pdfDirectory: store.pdfDirectory
            )
        } catch {
            return nil
        }
        reload()
        return byID[newID]
    }

    /// 題名と教科を変える（更新日時は動かさない）。
    func updateInfo(id: String, title: String, subject: String) {
        store.flushAndWait()
        try? LibraryFileEditor.setInfo(title: title, subject: subject, at: fileURL(id: id))
        announceEdited([id])
        reload()
    }

    /// 使われている教科（よく使う順）。情報の編集で候補に出す。
    var subjects: [String] {
        var counts: [String: Int] = [:]
        for doc in documents where !doc.subject.isEmpty { counts[doc.subject, default: 0] += 1 }
        return counts.keys.sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
    }

    // MARK: フォルダ

    /// フォルダを作る。作った道筋を返す（名前が空なら nil。同じ名前があれば「名前 2」）。
    @discardableResult
    func createFolder(parent: String, name: String) -> String? {
        let clean = FolderTree.cleanName(name)
        guard !clean.isEmpty else { return nil }
        let path = FolderTree.uniquePath(FolderTree.join(parent, clean), in: allFolderPaths())
        var newTree = tree
        newTree.folders[path] = 0
        apply(tree: newTree, groups: [:], folderMove: nil, actionName: "新しいフォルダ")
        return path
    }

    /// 名前を変える。新しい道筋を返す（変わらなければ nil）。
    @discardableResult
    func renameFolder(_ path: String, to name: String) -> String? {
        guard let change = LibraryOperations.renameFolder(path, to: name, tree: tree, documents: documents) else { return nil }
        apply(tree: change.tree, groups: change.groups, folderMove: FolderMove(from: path, to: change.path), actionName: "フォルダの名前の変更")
        return change.path
    }

    /// 別のフォルダの中へ移す（"" ならいちばん上へ）。新しい道筋を返す（動かせなければ nil）。
    @discardableResult
    func moveFolder(_ path: String, into target: String) -> String? {
        guard let change = LibraryOperations.moveFolder(path, into: target, tree: tree, documents: documents) else { return nil }
        apply(tree: change.tree, groups: change.groups, folderMove: FolderMove(from: path, to: change.path), actionName: "フォルダの移動")
        return change.path
    }

    /// 消す。中のノートとフォルダは一つ上へ出す（元に戻すで、そっくり戻る）。親の道筋を返す。
    @discardableResult
    func deleteFolder(_ path: String) -> String {
        let change = LibraryOperations.deleteFolder(path, tree: tree, documents: documents)
        apply(tree: change.tree, groups: change.groups, folderMove: nil, actionName: "フォルダの削除")
        return change.path
    }

    func setFolderColor(_ path: String, _ color: Int) {
        var newTree = tree
        newTree.setColor(path, color)
        apply(tree: newTree, groups: [:], folderMove: nil, actionName: "フォルダの色")
    }

    func setFolderFavorite(_ path: String, _ favorite: Bool) {
        var newTree = tree
        newTree.setFavorite(path, favorite)
        apply(tree: newTree, groups: [:], folderMove: nil, actionName: favorite ? "お気に入りに追加" : "お気に入りから外す")
    }

    // MARK: 選んだものをまとめて（一覧の「選択」）

    /// 選んだフォルダとノートを、まとめて target へ移す（元に戻すは1回で戻る）。
    func move(_ selection: LibrarySelection, to target: String) {
        guard let change = LibraryOperations.moveItems(selection, into: target, tree: tree, documents: documents) else { return }
        let treeChanged = change.tree != tree
        apply(tree: treeChanged ? change.tree : nil, groups: change.groups, folderMove: nil, actionName: "移動")
    }

    /// 選んだフォルダをまとめて消す（中身は一つ上へ。元に戻すは1回で戻る）。
    func deleteFolders(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let change = LibraryOperations.deleteFolders(paths, tree: tree, documents: documents)
        apply(tree: change.tree, groups: change.groups, folderMove: nil, actionName: "フォルダの削除")
    }

    /// 選んだフォルダをまとめてお気に入りにする・外す。
    func setFoldersFavorite(_ paths: [String], _ favorite: Bool) {
        guard !paths.isEmpty else { return }
        var newTree = tree
        for path in paths { newTree.setFavorite(path, favorite) }
        guard newTree != tree else { return }
        apply(tree: newTree, groups: [:], folderMove: nil, actionName: favorite ? "お気に入りに追加" : "お気に入りから外す")
    }

    // MARK: 書いて、元に戻すに入れる

    /// フォルダの保存とノートの所属をまとめて変える。前の状態を「元に戻す」に入れる。
    private func apply(tree newTree: FolderTree?, groups: [String: String], folderMove: FolderMove?, actionName: String) {
        store.flushAndWait()
        let beforeTree = tree
        var beforeGroups: [String: String] = [:]
        for id in groups.keys {
            if let doc = byID[id] { beforeGroups[id] = doc.group }
        }
        if let newTree { folders.update(newTree) }
        for (id, group) in groups {
            try? LibraryFileEditor.setGroup(group, at: fileURL(id: id))
        }
        announceEdited(Array(groups.keys))
        let undoTree: FolderTree? = newTree == nil ? nil : beforeTree
        let undoMove = folderMove?.reversed
        undoManager.registerUndo(withTarget: self) { target in
            target.apply(tree: undoTree, groups: beforeGroups, folderMove: undoMove, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        lastFolderMove = folderMove
        reload()
        lastFolderMove = nil
    }

    private func applyTrash(_ states: [String: Date?], actionName: String) {
        guard !states.isEmpty else { return }
        store.flushAndWait()
        var before: [String: Date?] = [:]
        for id in states.keys { before.updateValue(byID[id]?.trashedAt, forKey: id) }
        for (id, date) in states {
            try? LibraryFileEditor.setTrashed(date, at: fileURL(id: id))
        }
        announceEdited(Array(states.keys))
        undoManager.registerUndo(withTarget: self) { target in
            target.applyTrash(before, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        reload()
    }

    private func applyFavorites(_ states: [String: Bool], actionName: String) {
        guard !states.isEmpty else { return }
        store.flushAndWait()
        var before: [String: Bool] = [:]
        for id in states.keys { before[id] = byID[id]?.isFavorite ?? false }
        for (id, favorite) in states {
            try? LibraryFileEditor.setFavorite(favorite, at: fileURL(id: id))
        }
        announceEdited(Array(states.keys))
        undoManager.registerUndo(withTarget: self) { target in
            target.applyFavorites(before, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        reload()
    }
}
