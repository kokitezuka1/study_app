import Foundation

// ウィジェット「今日の進み具合」に渡す、今日の予定と今週の受講の数だけのまとめ。
// アプリ（StudyProgressPublisher）が App Group の場所に書き、ウィジェット（拡張機能）が読むだけ。
// 通信も合言葉も使わない。App Group が無い組み立てでは場所が開けないので何もしない。

struct SharedStudyProgress: Codable, Equatable, Sendable {
    /// 予定のまとまり（必須・やるべき・できれば、または時間帯）ごとの数。
    struct Block: Codable, Equatable, Sendable {
        var name: String
        var done: Int
        var total: Int
    }

    /// 今週の受講の、講座ごとの数。
    struct Course: Codable, Equatable, Sendable {
        var name: String
        var done: Int
        var total: Int
    }

    /// いつの予定か（YYYY-MM-DD）。日付が変わったらウィジェットは「まだ予定なし」に見せる。
    var date: String
    var done: Int
    var total: Int
    var remainingMinutes: Int
    /// 次にやること（まだの項目の先頭）。全部済めば空。
    var next: String
    var blocks: [Block]
    /// 今週の受講（「12/21の週」など。無ければ空）。
    var weekLabel: String
    var courses: [Course]
    var updatedAt: Date

    var lecturesDone: Int { courses.reduce(0) { $0 + $1.done } }
    var lecturesTotal: Int { courses.reduce(0) { $0 + $1.total } }

    static let empty = SharedStudyProgress(date: "", done: 0, total: 0, remainingMinutes: 0, next: "",
                                           blocks: [], weekLabel: "", courses: [], updatedAt: .distantPast)

    /// 見本（ウィジェットの追加画面・読み込み中）。
    static let sample = SharedStudyProgress(
        date: "", done: 8, total: 12, remainingMinutes: 45, next: "化学基礎 酸化還元の問題",
        blocks: [Block(name: "必須", done: 4, total: 4), Block(name: "やるべき", done: 3, total: 5),
                 Block(name: "できれば", done: 1, total: 3)],
        weekLabel: "今週",
        courses: [Course(name: "英語", done: 3, total: 5), Course(name: "数学", done: 2, total: 4),
                  Course(name: "古文", done: 1, total: 2)],
        updatedAt: .distantPast
    )
}

enum SharedStudyProgressFile {
    static let appGroupIdentifier = "group.com.kokitezuka.printnote"
    static let fileName = "study-progress.json"
    /// ウィジェットの種類（WidgetCenter で描き直してもらう時に使う）。
    static let widgetKind = "printnote.studyProgress"

    static func url() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent(fileName, isDirectory: false)
    }

    /// 書く。中身（updatedAt を除く）が前と同じなら書かない。書いたら true。
    @discardableResult
    static func write(_ progress: SharedStudyProgress) -> Bool {
        guard let url = url() else { return false }
        if var old = read() {
            old.updatedAt = progress.updatedAt
            if old == progress { return false }
        }
        guard let data = try? JSONEncoder().encode(progress) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    static func read() -> SharedStudyProgress? {
        guard let url = url(), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SharedStudyProgress.self, from: data)
    }
}
