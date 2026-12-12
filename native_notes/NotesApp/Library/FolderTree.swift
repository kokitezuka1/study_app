import Foundation

// 今のアプリ（study_app/lib/data/folder_store.dart・state/library_provider.dart）の
// フォルダと本棚の決まりを、そのまま Swift に移したもの（画面から切り離した、純粋な計算だけ）。
//
// - ノートのフォルダは、ノートの `group` に「英語/単語」のような道筋で持つ。
// - ノートの無いフォルダや色・お気に入りは、別に保存する（`FolderTree`。kv `library:folders` と同じ形）。

/// 保存してあるフォルダ（道筋 → 色。0 は色なし）と、お気に入りのフォルダ。
struct FolderTree: Equatable, Sendable {
    static let separator = "/"

    /// フォルダの色の候補（0 なら色なし）。Dart の FolderStore.colors と同じ順・同じ値。
    static let colors: [Int] = [
        0,
        0xFF2F7CF6,
        0xFF34C759,
        0xFFFF9500,
        0xFFFF3B30,
        0xFFAF52DE,
        0xFFFF2D55,
        0xFF5AC8FA,
        0xFF8E8E93,
    ]

    /// 道筋 → 色（0 は色なし）。
    var folders: [String: Int] = [:]
    /// お気に入りのフォルダの道筋。
    var favorites: Set<String> = []

    init(folders: [String: Int] = [:], favorites: Set<String> = []) {
        self.folders = folders.filter { !$0.key.isEmpty }
        self.favorites = favorites
    }

    // MARK: 道筋の扱い

    static func parentOf(_ path: String) -> String {
        guard let range = path.range(of: separator, options: .backwards) else { return "" }
        return String(path[..<range.lowerBound])
    }

    static func nameOf(_ path: String) -> String {
        guard let range = path.range(of: separator, options: .backwards) else { return path }
        return String(path[range.upperBound...])
    }

    static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + separator + name
    }

    /// path が folder の中（folder そのもの、またはその下）にあるか。folder が空なら、いつも中。
    static func isWithin(_ path: String, _ folder: String) -> Bool {
        folder.isEmpty || path == folder || path.hasPrefix(folder + separator)
    }

    /// フォルダ名に使えない文字を除く（「/」は「・」に）。
    static func cleanName(_ name: String) -> String {
        name.replacingOccurrences(of: separator, with: "・").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// from を to に名前変更・移動したときの、path の新しい道筋（path は from の中にあること）。
    static func moved(_ path: String, from: String, to: String) -> String {
        path == from ? to : to + path.dropFirst(from.count)
    }

    /// 深さ（いちばん上が 0）。
    static func depth(_ path: String) -> Int {
        path.isEmpty ? 0 : path.components(separatedBy: separator).count - 1
    }

    /// いちばん上から path までの道筋（"英語/単語" → ["英語", "英語/単語"]）。
    static func ancestorsAndSelf(_ path: String) -> [String] {
        var result: [String] = []
        var current = path
        while !current.isEmpty {
            result.insert(current, at: 0)
            current = parentOf(current)
        }
        return result
    }

    /// folders に無い名前を返す。wanted が空いていればそれ、埋まっていれば「名前 2」「名前 3」…（Files と同じ）。
    static func uniquePath(_ wanted: String, in folders: Set<String>) -> String {
        guard folders.contains(wanted) else { return wanted }
        var n = 2
        while folders.contains("\(wanted) \(n)") { n += 1 }
        return "\(wanted) \(n)"
    }

    /// フォルダ from を target の中へ移せるか（自分の中・今の親へは移さない）。
    static func canMove(_ from: String, into target: String) -> Bool {
        from != target && !isWithin(target, from) && parentOf(from) != target
    }

    /// 名前の比べ方（ファイルアプリと同じ: 数字は数として、大文字小文字は区別しない）。
    static func nameOrder(_ a: String, _ b: String) -> Bool {
        let result = a.localizedStandardCompare(b)
        return result == .orderedSame ? a < b : result == .orderedAscending
    }

    // MARK: 読む

    /// 保存したフォルダと、ノートが入っているフォルダ（とその親）のすべて。
    func allFolders<S: Sequence>(groups: S) -> Set<String> where S.Element == String {
        var out = Set<String>()
        func addWithParents(_ path: String) {
            var current = path
            while !current.isEmpty, out.insert(current).inserted {
                current = Self.parentOf(current)
            }
        }
        folders.keys.forEach(addWithParents)
        groups.forEach(addWithParents)
        return out
    }

    /// parent の直下のフォルダ（名前順）。
    func childrenOf<S: Sequence>(_ parent: String, groups: S) -> [String] where S.Element == String {
        allFolders(groups: groups)
            .filter { Self.parentOf($0) == parent }
            .sorted { Self.nameOrder(Self.nameOf($0), Self.nameOf($1)) }
    }

    func colorOf(_ path: String) -> Int { folders[path] ?? 0 }

    func isFavorite(_ path: String) -> Bool { favorites.contains(path) }

    /// お気に入りのフォルダ（道筋の順）。
    var favoritePaths: [String] { favorites.sorted() }

    // MARK: 変える

    /// フォルダを作る。作った道筋を返す（同じ名前があればそれ）。名前が空なら nil。
    @discardableResult
    mutating func create(parent: String, name: String) -> String? {
        let clean = Self.cleanName(name)
        guard !clean.isEmpty else { return nil }
        let path = Self.join(parent, clean)
        if folders[path] == nil { folders[path] = 0 }
        return path
    }

    mutating func setColor(_ path: String, _ color: Int) {
        guard !path.isEmpty else { return }
        folders[path] = color
    }

    mutating func setFavorite(_ path: String, _ favorite: Bool) {
        guard !path.isEmpty else { return }
        if favorite { favorites.insert(path) } else { favorites.remove(path) }
    }

    /// フォルダの名前を変える（下のフォルダ・色・お気に入りも一緒に）。ノートの移動は呼び出し側が行う。
    mutating func rename(from: String, to: String) {
        guard !from.isEmpty, !to.isEmpty else { return }
        var renamed: [String: Int] = [:]
        for (key, color) in folders {
            renamed[Self.isWithin(key, from) ? Self.moved(key, from: from, to: to) : key] = color
        }
        if renamed[to] == nil { renamed[to] = 0 }
        folders = renamed
        favorites = Set(favorites.map { Self.isWithin($0, from) ? Self.moved($0, from: from, to: to) : $0 })
    }

    /// フォルダを消す（下のフォルダも）。中のノートは呼び出し側が親へ移す。
    mutating func remove(_ path: String) {
        guard !path.isEmpty else { return }
        folders = folders.filter { !Self.isWithin($0.key, path) }
        favorites = favorites.filter { !Self.isWithin($0, path) }
    }
}

// MARK: - ノートとフォルダをまとめて動かす計算（LibraryProvider の moveFolder / deleteFolder と同じ）

/// フォルダの名前変更・移動・削除の結果。ノートの新しい所属（id → 道筋）と、新しいフォルダの保存。
struct FolderChange: Equatable, Sendable {
    var tree: FolderTree
    /// 所属が変わるノート（id → 新しい group）。
    var groups: [String: String]
    /// 実際の行き先（移動・名前変更）か、中身を出した先の親（削除）。
    var path: String
}

enum LibraryOperations {
    /// フォルダ from を to（新しい道筋）へ名前変更・移動する。行き先に同じ名前があれば「名前 2」。
    /// 動かせない（同じ・自分の中）なら nil。
    static func moveFolder(_ from: String, to: String, tree: FolderTree, documents: [StudyDocument]) -> FolderChange? {
        guard !from.isEmpty, !to.isEmpty, from != to, !FolderTree.isWithin(to, from) else { return nil }
        let actual = FolderTree.uniquePath(to, in: tree.allFolders(groups: documents.map(\.group)))
        var newTree = tree
        newTree.rename(from: from, to: actual)
        var groups: [String: String] = [:]
        for doc in documents where !doc.group.isEmpty && FolderTree.isWithin(doc.group, from) {
            groups[doc.id] = FolderTree.moved(doc.group, from: from, to: actual)
        }
        return FolderChange(tree: newTree, groups: groups, path: actual)
    }

    /// フォルダの名前だけを変える（同じ親のまま）。
    static func renameFolder(_ path: String, to name: String, tree: FolderTree, documents: [StudyDocument]) -> FolderChange? {
        let clean = FolderTree.cleanName(name)
        guard !clean.isEmpty else { return nil }
        return moveFolder(path, to: FolderTree.join(FolderTree.parentOf(path), clean), tree: tree, documents: documents)
    }

    /// フォルダ from を target の中へ移す（target が空ならいちばん上へ）。
    static func moveFolder(_ from: String, into target: String, tree: FolderTree, documents: [StudyDocument]) -> FolderChange? {
        guard FolderTree.canMove(from, into: target) else { return nil }
        return moveFolder(from, to: FolderTree.join(target, FolderTree.nameOf(from)), tree: tree, documents: documents)
    }

    /// フォルダを消す。中のノートとフォルダは、消したフォルダの親へ出す（親に同じ名前があれば「名前 2」）。
    static func deleteFolder(_ path: String, tree: FolderTree, documents: [StudyDocument]) -> FolderChange {
        let parent = FolderTree.parentOf(path)
        let groups = documents.map(\.group)
        let children = tree.childrenOf(path, groups: groups)
        var used = tree.allFolders(groups: groups).filter { !FolderTree.isWithin($0, path) }
        var newTree = tree
        var newPaths: [(from: String, to: String)] = []
        for child in children {
            let target = FolderTree.uniquePath(FolderTree.join(parent, FolderTree.nameOf(child)), in: used)
            used.insert(target)
            newPaths.append((child, target))
            newTree.rename(from: child, to: target)
        }
        newTree.remove(path)
        var changes: [String: String] = [:]
        for doc in documents where !doc.group.isEmpty && FolderTree.isWithin(doc.group, path) {
            var target = parent
            for entry in newPaths where FolderTree.isWithin(doc.group, entry.from) {
                target = FolderTree.moved(doc.group, from: entry.from, to: entry.to)
                break
            }
            changes[doc.id] = target
        }
        return FolderChange(tree: newTree, groups: changes, path: parent)
    }

    /// 同じ題名のノートが無い名前にする（「ノート 11/17」「ノート 11/17 (2)」…）。ゴミ箱の中も数える。
    static func uniqueTitle(_ base: String, existing: [String]) -> String {
        let used = Set(existing)
        guard used.contains(base) else { return base }
        var n = 2
        while used.contains("\(base) (\(n))") { n += 1 }
        return "\(base) (\(n))"
    }

    /// 新しいノートの題名の元（Dart と同じ「ノート 月/日」）。
    static func newNoteTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day], from: now)
        return "ノート \(parts.month ?? 1)/\(parts.day ?? 1)"
    }

    /// ゴミ箱に入れてから、完全に消すまでの日数。
    static let trashDays = 30

    /// ゴミ箱に入れてから trashDays 日を過ぎたノート（完全に消すもの）。
    static func expiredTrash(_ documents: [StudyDocument], now: Date = Date()) -> [StudyDocument] {
        let limit = now.addingTimeInterval(-Double(trashDays) * 86_400)
        return documents.filter { doc in
            guard let at = doc.trashedAt else { return false }
            return at < limit
        }
    }

    /// 完全に消えるまでの残りの日数（0〜trashDays）。
    static func trashDaysLeft(_ document: StudyDocument, now: Date = Date()) -> Int {
        guard let at = document.trashedAt else { return trashDays }
        let days = Int(now.timeIntervalSince(at) / 86_400)
        return min(max(trashDays - days, 0), trashDays)
    }
}

// MARK: - 並び順（Dart の _LibrarySort と同じ名前で保存する）

enum LibrarySort: String, CaseIterable, Sendable {
    case updatedDesc, updatedAsc, createdDesc, createdAsc, nameAsc, nameDesc

    var label: String {
        switch self {
        case .updatedDesc: "更新日（新しい順）"
        case .updatedAsc: "更新日（古い順）"
        case .createdDesc: "作成日（新しい順）"
        case .createdAsc: "作成日（古い順）"
        case .nameAsc: "名前順"
        case .nameDesc: "名前順（逆）"
        }
    }

    func apply(_ documents: [StudyDocument]) -> [StudyDocument] {
        func byName(_ a: StudyDocument, _ b: StudyDocument) -> Bool? {
            let result = a.title.localizedStandardCompare(b.title)
            return result == .orderedSame ? nil : result == .orderedAscending
        }
        return documents.sorted { a, b in
            let decided: Bool?
            switch self {
            case .updatedDesc: decided = a.updatedAt == b.updatedAt ? nil : a.updatedAt > b.updatedAt
            case .updatedAsc: decided = a.updatedAt == b.updatedAt ? nil : a.updatedAt < b.updatedAt
            case .createdDesc: decided = a.createdAt == b.createdAt ? nil : a.createdAt > b.createdAt
            case .createdAsc: decided = a.createdAt == b.createdAt ? nil : a.createdAt < b.createdAt
            case .nameAsc: decided = byName(a, b)
            case .nameDesc: decided = byName(b, a)
            }
            if let decided { return decided }
            // 同じ値どうしは、新しく更新された順・id の順（毎回同じ並びにする）。
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.id < b.id
        }
    }
}

// MARK: - 本棚の場所（サイドバーの行・一覧の中身）

enum LibraryScope: Hashable, Sendable {
    /// すべてのノート（フォルダの中も）。いちばん上のフォルダも出す。
    case all
    case favorites
    /// どのフォルダにも入っていないノート。
    case unfiled
    case trash
    case folder(String)

    var title: String {
        switch self {
        case .all: "ノート"
        case .favorites: "お気に入り"
        case .unfiled: "未分類"
        case .trash: "ゴミ箱"
        case .folder(let path): FolderTree.nameOf(path)
        }
    }

    var folderPath: String? {
        if case .folder(let path) = self { return path }
        return nil
    }

    /// 新しいノート・読み込んだノートを入れるフォルダ。
    var folderForNewNotes: String { folderPath ?? "" }
}

// MARK: - ノートの印（Dart の toJson の `favorite`・`trashed`。Swift のモデルでは extra に入っている）

extension StudyDocument {
    static let favoriteKey = "favorite"
    static let trashedKey = "trashed"

    var isFavorite: Bool { extra[Self.favoriteKey] == .bool(true) }

    /// ゴミ箱に入れた時刻（入っていなければ nil）。読めない値は Dart と同じく「入っていない」。
    var trashedAt: Date? {
        guard case .string(let text)? = extra[Self.trashedKey] else { return nil }
        return NoteJSON.parseDate(text)
    }

    var isTrashed: Bool { trashedAt != nil }
}

/// 本棚の中身の計算（画面から切り離して試せるように）。
enum LibraryQuery {
    /// scope に出すノート（並べ替える前）。
    static func notes(in scope: LibraryScope, documents: [StudyDocument], trash: [StudyDocument]) -> [StudyDocument] {
        switch scope {
        case .all: documents
        case .favorites: documents.filter(\.isFavorite)
        case .unfiled: documents.filter { $0.group.isEmpty }
        case .trash: trash
        case .folder(let path): documents.filter { $0.group == path }
        }
    }

    /// 探すとき: scope の中（フォルダなら下のフォルダも）のノート。
    static func searchableNotes(in scope: LibraryScope, documents: [StudyDocument], trash: [StudyDocument]) -> [StudyDocument] {
        switch scope {
        case .folder(let path): documents.filter { FolderTree.isWithin($0.group, path) && !$0.group.isEmpty }
        default: notes(in: scope, documents: documents, trash: trash)
        }
    }

    /// scope に出すフォルダ。
    static func folders(in scope: LibraryScope, tree: FolderTree, documents: [StudyDocument]) -> [String] {
        let groups = documents.map(\.group)
        switch scope {
        case .all: return tree.childrenOf("", groups: groups)
        case .folder(let path): return tree.childrenOf(path, groups: groups)
        case .favorites:
            let all = tree.allFolders(groups: groups)
            return tree.favoritePaths.filter { all.contains($0) }
        case .unfiled, .trash: return []
        }
    }

    /// 探すとき: scope の下にあって、名前が合うフォルダ。
    static func searchFolders(_ query: String, in scope: LibraryScope, tree: FolderTree, documents: [StudyDocument]) -> [String] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return folders(in: scope, tree: tree, documents: documents) }
        let base: String
        switch scope {
        case .all: base = ""
        case .folder(let path): base = path
        default: return []
        }
        return tree.allFolders(groups: documents.map(\.group))
            .filter { $0 != base && FolderTree.isWithin($0, base) }
            .filter { FolderTree.nameOf($0).range(of: text, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) != nil }
            .sorted { FolderTree.nameOrder($0, $1) }
    }

    /// フォルダの中（下のフォルダも）のノートの数。
    static func count(in folder: String, documents: [StudyDocument]) -> Int {
        documents.reduce(0) { $0 + (!$1.group.isEmpty && FolderTree.isWithin($1.group, folder) ? 1 : 0) }
    }

    /// 教科ごとに分ける（教科の名前順、教科なしは最後）。
    static func groupedBySubject(_ documents: [StudyDocument]) -> [(subject: String, notes: [StudyDocument])] {
        var order: [String] = []
        var buckets: [String: [StudyDocument]] = [:]
        for doc in documents {
            let subject = doc.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            if buckets[subject] == nil { order.append(subject) }
            buckets[subject, default: []].append(doc)
        }
        let sorted = order.sorted { a, b in
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            return FolderTree.nameOrder(a, b)
        }
        return sorted.map { ($0, buckets[$0] ?? []) }
    }
}
