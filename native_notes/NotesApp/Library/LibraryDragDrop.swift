import UIKit

/// ドラッグしているもの（UIDragItem.localObject に入れる）。この app の中だけで使う。
enum LibraryDragItem: Hashable, Sendable {
    case note(String)
    case folder(String)

    /// ドラッグの部品を作る（ほかの app へは題名・フォルダ名の文字として渡る）。
    @MainActor
    func dragItem(title: String) -> UIDragItem {
        let provider = NSItemProvider(object: title as NSString)
        // ノートを画面の端へ運ぶと、そのノートを開いた新しいウインドウになる（iPad の複数ウインドウ）。
        if case .note(let id) = self, UIApplication.shared.supportsMultipleScenes {
            provider.registerObject(NoteWindowScene.activity(noteID: id, title: title), visibility: .all)
        }
        let item = UIDragItem(itemProvider: provider)
        item.localObject = self
        return item
    }

    @MainActor
    static func items(in session: UIDropSession) -> [LibraryDragItem] {
        guard session.localDragSession != nil else { return [] }
        return session.items.compactMap { $0.localObject as? LibraryDragItem }
    }
}

/// 落とす先。
enum LibraryDropTarget: Equatable, Sendable {
    /// フォルダの中（"" はいちばん上。ノートは「フォルダなし」になる）。
    case folder(String)
    /// いちばん上（フォルダだけを受ける。サイドバーの「すべて」）。
    case top
    case unfiled
    case trash
    case favorites

    init?(scope: LibraryScope) {
        switch scope {
        case .all: self = .top
        case .favorites: self = .favorites
        case .unfiled: self = .unfiled
        case .trash: self = .trash
        case .folder(let path): self = .folder(path)
        }
    }
}

/// ドラッグ＆ドロップの決まり（今のアプリのサイドバー・フォルダの DragTarget と同じ）。
enum LibraryDrop {
    /// 落とせるか（落としても何も変わらないなら false）。
    static func canDrop(_ items: [LibraryDragItem], on target: LibraryDropTarget, groupOf: (String) -> String?, isFavorite: (String) -> Bool) -> Bool {
        items.contains { item in
            switch (item, target) {
            case (.note(let id), .folder(let path)): return groupOf(id).map { $0 != path } ?? false
            case (.note(let id), .unfiled): return groupOf(id).map { !$0.isEmpty } ?? false
            case (.note, .trash): return true
            case (.note(let id), .favorites): return !isFavorite(id)
            case (.note, .top): return false
            case (.folder(let path), .folder(let target)): return FolderTree.canMove(path, into: target)
            case (.folder(let path), .top), (.folder(let path), .unfiled): return FolderTree.canMove(path, into: "")
            case (.folder, .favorites): return true
            case (.folder, .trash): return false
            }
        }
    }

    /// 落とす。
    @MainActor
    static func perform(_ items: [LibraryDragItem], on target: LibraryDropTarget, library: LibraryController) {
        let notes = items.compactMap { if case .note(let id) = $0 { return id } else { return nil } }
        let folders = items.compactMap { if case .folder(let path) = $0 { return path } else { return nil } }
        switch target {
        case .folder(let path):
            library.move(noteIDs: notes, to: path)
            for folder in folders where FolderTree.canMove(folder, into: path) { library.moveFolder(folder, into: path) }
        case .unfiled:
            library.move(noteIDs: notes, to: "")
            for folder in folders where FolderTree.canMove(folder, into: "") { library.moveFolder(folder, into: "") }
        case .top:
            for folder in folders where FolderTree.canMove(folder, into: "") { library.moveFolder(folder, into: "") }
        case .trash:
            library.moveToTrash(noteIDs: notes)
        case .favorites:
            library.setFavorite(noteIDs: notes, true)
            for folder in folders { library.setFolderFavorite(folder, true) }
        }
    }
}
