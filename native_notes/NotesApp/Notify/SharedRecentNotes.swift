import Foundation

// 共有シートの「ノートに送る」で、送り先に今あるノートを選べるようにする（前のアプリと同じ）。
// アプリが最近のノートの id と題名を App Group の場所に書き、共有シート（拡張機能）がそれを読んで選ばせる。
// App Group（Apple ID の署名）が無い普段の組み立てでは、場所が開けないので何もしない。

struct SharedRecentNote: Codable, Equatable, Sendable {
    var id: String
    var title: String
}

enum SharedRecentNotes {
    static let appGroupIdentifier = "group.com.kokitezuka.printnote"
    static let fileName = "recent-notes.json"
    static let limit = 30

    static func url() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent(fileName, isDirectory: false)
    }

    /// 最近のノート（新しい順に limit 冊まで）を書く。前と同じなら書かない。書いたら true。
    @discardableResult
    static func write(_ notes: [SharedRecentNote]) -> Bool {
        guard let url = url() else { return false }
        let list = Array(notes.prefix(limit))
        guard let data = try? JSONEncoder().encode(list) else { return false }
        if let old = try? Data(contentsOf: url), old == data { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    static func read() -> [SharedRecentNote] {
        guard let url = url(), let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([SharedRecentNote].self, from: data) else { return [] }
        return list
    }
}
