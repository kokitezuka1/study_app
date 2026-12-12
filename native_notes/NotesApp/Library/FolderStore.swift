import Foundation

/// フォルダの保存（ノートの無いフォルダ・色・お気に入り）。
///
/// 今のアプリは Hive の settings に `libraryFolders`（道筋 → 色）・`libraryFolderFavorites`・`libraryFoldersEdited` を持ち、
/// 家のサーバーの kv `library:folders` に `{folders, favorites}`（レコードの edited 付き）で送る。
/// ここでは同じ中身を `<notes>/library/folders.json` に `{folders, favorites, edited}` で持つ。
struct FolderStoreFile: Codable, Equatable, Sendable {
    var folders: [String: Int]
    var favorites: [String]
    /// 最後に変えた時刻（ミリ秒）。同期で新しいほうを取るのに使う。
    var edited: Int

    init(folders: [String: Int], favorites: [String], edited: Int) {
        self.folders = folders
        self.favorites = favorites
        self.edited = edited
    }

    private enum CodingKeys: String, CodingKey { case folders, favorites, edited }

    /// 色が数でない・道筋が空などの壊れた値は、Dart と同じく読み飛ばす（色は 0）。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([String: FlutterJSON].self, forKey: .folders)) ?? nil
        var folders: [String: Int] = [:]
        for (key, value) in raw ?? [:] where !key.isEmpty {
            if case .number(let number) = value, number.isFinite { folders[key] = Int(number) } else { folders[key] = 0 }
        }
        self.folders = folders
        let favs = (try? c.decodeIfPresent([FlutterJSON].self, forKey: .favorites)) ?? nil
        favorites = (favs ?? []).compactMap { if case .string(let text) = $0 { return text } else { return nil } }
        edited = ((try? c.decodeIfPresent(Int.self, forKey: .edited)) ?? nil) ?? 0
    }

    var tree: FolderTree { FolderTree(folders: folders, favorites: Set(favorites)) }

    /// kv `library:folders` に送る値（Dart の FolderStore._save と同じ形）。
    var kvValue: FlutterJSON {
        .object([
            "folders": .object(folders.mapValues { FlutterJSON.number(Double($0)) }),
            "favorites": .array(favorites.sorted().map { FlutterJSON.string($0) }),
        ])
    }
}

@MainActor
final class FolderStore {
    let url: URL
    private(set) var tree: FolderTree
    private(set) var edited: Int

    init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("folders.json")
        let file = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(FolderStoreFile.self, from: $0) }
        tree = file?.tree ?? FolderTree()
        edited = file?.edited ?? 0
    }

    var file: FolderStoreFile {
        FolderStoreFile(folders: tree.folders, favorites: tree.favorites.sorted(), edited: edited)
    }

    /// 入れ替えて、すぐ書く（小さいファイルなので待たずに書いてよい）。
    func update(_ newTree: FolderTree, now: Date = Date()) {
        guard newTree != tree else { return }
        tree = newTree
        edited = Int(now.timeIntervalSince1970 * 1000)
        save()
    }

    /// 他の端末から届いた kv `library:folders` を当てる。こちらのほうが新しければ当てない（Dart と同じ）。
    @discardableResult
    func applyRemote(_ value: FlutterJSON, edited remoteEdited: Int) -> Bool {
        guard remoteEdited >= edited, case .object(let object) = value, case .object(let folders)? = object["folders"] else {
            return false
        }
        var newFolders: [String: Int] = [:]
        for (key, color) in folders where !key.isEmpty {
            if case .number(let number) = color, number.isFinite { newFolders[key] = Int(number) } else { newFolders[key] = 0 }
        }
        var favorites = tree.favorites
        if case .array(let list)? = object["favorites"] {
            favorites = Set(list.compactMap { if case .string(let text) = $0 { return text } else { return nil } })
        }
        tree = FolderTree(folders: newFolders, favorites: favorites)
        edited = remoteEdited
        save()
        return true
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
