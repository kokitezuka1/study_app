import Foundation

// 本棚の「選択」（フォルダとノートをまとめて選ぶ）と、新しいノートの用紙・この端末だけに保存の、画面に依らない計算。

/// 一覧で選んだもの（フォルダの道筋とノートの id）。
struct LibrarySelection: Equatable, Sendable {
    var folders: [String] = []
    var notes: [String] = []

    var isEmpty: Bool { folders.isEmpty && notes.isEmpty }
    var count: Int { folders.count + notes.count }

    /// 上の題名（ファイルアプリと同じく、選んだ数を出す）。
    var title: String {
        switch (folders.count, notes.count) {
        case (0, 0): "選択"
        case (0, let n): "\(n)冊を選択"
        case (let f, 0): "\(f)個のフォルダを選択"
        case (let f, let n): "\(f + n)項目を選択"
        }
    }

    /// まとめて動かす時に、重ねて動かさないよう整える。
    /// 選んだフォルダの中にある、ほかに選んだフォルダ・ノートは外す（親と一緒に動くので）。順番はそのまま。
    func normalized(groupOf: (String) -> String?) -> LibrarySelection {
        let folderSet = Set(folders)
        let tops = folders.enumerated().filter { index, path in
            guard !path.isEmpty else { return false }
            // 同じ道筋が2回あれば、最初のだけ残す。
            if folders.firstIndex(of: path) != index { return false }
            return !folderSet.contains { other in other != path && !other.isEmpty && FolderTree.isWithin(path, other) }
        }.map(\.element)
        var seen = Set<String>()
        let looseNotes = notes.filter { id in
            guard seen.insert(id).inserted else { return false }
            guard let group = groupOf(id), !group.isEmpty else { return true }
            return !tops.contains { FolderTree.isWithin(group, $0) }
        }
        return LibrarySelection(folders: tops, notes: looseNotes)
    }
}

extension LibraryOperations {
    /// 選んだフォルダとノートを、まとめて target の中へ移す（"" ならいちばん上へ）。
    /// フォルダは1つずつ移し（行き先に同じ名前があれば「名前 2」）、ノートは target に入れる。
    /// 動かせないもの（自分の中・もうそこにある）は飛ばす。何も動かなければ nil。
    static func moveItems(_ selection: LibrarySelection, into target: String,
                          tree: FolderTree, documents: [StudyDocument]) -> FolderChange? {
        let groupByID = Dictionary(documents.map { ($0.id, $0.group) }, uniquingKeysWith: { first, _ in first })
        let picked = selection.normalized { groupByID[$0] }
        var newTree = tree
        var docs = documents
        var groups: [String: String] = [:]
        var moved = false
        for folder in picked.folders {
            guard let change = moveFolder(folder, into: target, tree: newTree, documents: docs) else { continue }
            newTree = change.tree
            for (id, group) in change.groups { groups[id] = group }
            docs = docs.map { doc in
                guard let group = change.groups[doc.id] else { return doc }
                var copy = doc
                copy.group = group
                return copy
            }
            moved = true
        }
        let currentGroup = Dictionary(docs.map { ($0.id, $0.group) }, uniquingKeysWith: { first, _ in first })
        for id in picked.notes {
            guard let group = currentGroup[id], group != target else { continue }
            groups[id] = target
            moved = true
        }
        guard moved else { return nil }
        return FolderChange(tree: newTree, groups: groups, path: target)
    }

    /// 選んだフォルダをまとめて消す。深いものから順に消すので、選んだフォルダの中身はどれも
    /// 選ばなかったいちばん近い親へ出る（1つ消す時と同じく、ノートは消えない）。
    static func deleteFolders(_ paths: [String], tree: FolderTree, documents: [StudyDocument]) -> FolderChange {
        var unique: [String] = []
        for path in paths where !path.isEmpty && !unique.contains(path) { unique.append(path) }
        // 深いものから（同じ深さなら名前の逆順で、決まった順に）。
        let ordered = unique.sorted { a, b in
            let da = FolderTree.depth(a), db = FolderTree.depth(b)
            return da != db ? da > db : a > b
        }
        var newTree = tree
        var docs = documents
        var groups: [String: String] = [:]
        var lastParent = ordered.last.map(FolderTree.parentOf) ?? ""
        for path in ordered {
            let change = deleteFolder(path, tree: newTree, documents: docs)
            newTree = change.tree
            for (id, group) in change.groups { groups[id] = group }
            docs = docs.map { doc in
                guard let group = change.groups[doc.id] else { return doc }
                var copy = doc
                copy.group = group
                return copy
            }
            lastParent = change.path
        }
        // 元の所属と同じになったノートは書かない。
        let original = Dictionary(documents.map { ($0.id, $0.group) }, uniquingKeysWith: { first, _ in first })
        groups = groups.filter { original[$0.key] != $0.value }
        return FolderChange(tree: newTree, groups: groups, path: lastParent)
    }

    /// 新しいノート（1ページ目は用紙のテンプレート）。imageKey はテンプレートの画像のキー（白い白紙なら nil）。
    static func newNote(title: String, folder: String, template: PageTemplate?, imageKey: String?,
                        now: Date = Date()) -> StudyDocument {
        var document = StudyDocument.blank(title: title, now: now)
        document.group = folder
        if let template, let imageKey, !imageKey.isEmpty, !document.pages.isEmpty {
            document.pages[0].applyTemplate(template, imageKey: imageKey)
        }
        return document
    }
}

extension PageTemplate {
    /// 新しいノートの用紙（「ページを追加」の用紙とは別に覚える）。
    static let newNoteDefaultsKey = "notes.newNotePaper.v1"

    /// 新しいノートの用紙を読む（まだ選んでいなければ白い白紙）。
    static func loadNewNote(_ defaults: UserDefaults = .standard) -> PageTemplate {
        load(defaults, key: newNoteDefaultsKey)
    }

    func saveAsNewNote(_ defaults: UserDefaults = .standard) {
        save(defaults, key: Self.newNoteDefaultsKey)
    }

    /// メニューに出す短い説明（「方眼・黄・8mm」。白紙は間隔を出さない）。
    var summary: String {
        var parts = [style.label, paper.label]
        if style != .blank { parts.append("\(Self.formatMm(spacingMm))mm") }
        return parts.joined(separator: "・")
    }

    private static func formatMm(_ mm: Double) -> String {
        mm == mm.rounded() ? String(Int(mm)) : String(format: "%.1f", mm)
    }
}

extension StudyDocument {
    /// 「この端末だけに保存」（今のアプリの `sync: false`）。家のサーバーには送らず、受け取りもしない。
    var isLocalOnly: Bool { !syncEnabled }
}
