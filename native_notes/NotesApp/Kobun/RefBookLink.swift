import Foundation

// 古典文法・漢文の句形の項目と、文法書（参考書）のページの結びつき。
// 項目の画面から文法書のページを貼ると、その本とページを覚え、次はそのページから開く。
// 参考書の登録（kv `refBooks`）の形は変えず、端末の中の別のキー（UserDefaults `kobunRefBookLinks`）に置く。

/// 1つの項目が結びついている文法書のページ。
struct RefBookLink: Codable, Equatable, Sendable {
    /// 参考書の id（RefBook.id）。
    var bookID: String
    /// 本のページ番号（印刷された番号）。
    var page: Int

    init(bookID: String, page: Int) {
        self.bookID = bookID
        self.page = page
    }

    private enum CodingKeys: String, CodingKey {
        case bookID = "book"
        case page
    }

    /// 項目の画面に出す一文。例:「文法書 p.42（古文文法書）」。本の登録が消えていればそう書く。
    func label(bookName: String?) -> String {
        let name = bookName.map { $0.isEmpty ? "名前のない本" : $0 } ?? "登録が消えた本"
        return "文法書 p.\(page)（\(name)）"
    }
}

/// 項目 → 文法書のページ。値は小さな JSON（{"kobun|む(ん)": {"book": "…", "page": 42}}）。
@MainActor
final class RefBookLinkStore {
    static let shared = RefBookLinkStore()
    static let key = "kobunRefBookLinks"
    static let didChange = Notification.Name("RefBookLinkStoreDidChange")

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 項目のキー: 辞典の種類と見出し（例:「kobun|む(ん)」）。
    nonisolated static func entryKey(kind: KobunDictionaryKind, title: String) -> String {
        "\(kind.rawValue)|\(title)"
    }

    /// すべての結びつき（読めなければ空）。
    var all: [String: RefBookLink] {
        guard let data = defaults.data(forKey: Self.key),
              let map = try? JSONDecoder().decode([String: RefBookLink].self, from: data) else { return [:] }
        return map
    }

    func link(kind: KobunDictionaryKind, title: String) -> RefBookLink? {
        all[Self.entryKey(kind: kind, title: title)]
    }

    /// 結びつきを覚える（nil なら外す）。ページは1以上だけ。
    func setLink(_ link: RefBookLink?, kind: KobunDictionaryKind, title: String) {
        var map = all
        let key = Self.entryKey(kind: kind, title: title)
        if let link, link.page >= 1, !link.bookID.isEmpty {
            map[key] = link
        } else {
            map[key] = nil
        }
        if map.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.key)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
