import Foundation

/// いま変えているのは誰か（同じ画面の変更でも、解説の書き込みとアプリのAIは本人と分けて残す）。
@MainActor
enum ActivityScope {
    private(set) static var author = ActivityAuthor.me

    static func by<T>(_ who: ActivityAuthor, _ body: () throws -> T) rethrows -> T {
        let before = author
        author = who
        defer { author = before }
        return try body()
    }
}

/// ノートの編集画面1つぶんの記録係。編集画面は、起きたことを知らせるだけ。
@MainActor
final class EditorActivity {
    /// これより短く通り過ぎたページは、見たことにしない（秒）。
    static let minimumView: TimeInterval = 5
    /// 何もしないまま開いていた時間は、ここまでしか「見た」に数えない（秒）。
    static let idleLimit: TimeInterval = 10 * 60

    private let log: ActivityLog
    private let clock: () -> Date
    private var showing: (page: String, entry: ActivityEntry, since: Date)?
    /// 最後に手を動かした時刻。
    private var touched = Date.distantPast
    /// アプリが裏にいる間、数えるのを止めているページ。
    private var paused: ActivityEntry?
    /// 出ている編集画面（裏へ回る時に、まとめて止める）。
    private static var live: [Weak] = []
    private struct Weak { weak var one: EditorActivity? }

    init(log: ActivityLog = .shared, clock: @escaping () -> Date = Date.init) {
        self.log = log
        self.clock = clock
        Self.live.removeAll { $0.one == nil }
        Self.live.append(Weak(one: self))
    }

    /// アプリが裏へ回った（見ていた時間を、ここまでで記録する）。
    static func pauseAll() { for each in live { each.one?.pause() } }
    /// アプリが前に戻った（続きを数え直す。開いた回数には数えない）。
    static func resumeAll() { for each in live { each.one?.resume() } }

    func pause() {
        guard let showing else { return }
        finishView()
        paused = showing.entry
        self.showing = nil
    }

    func resume() {
        guard var entry = paused else { return }
        paused = nil
        guard showing == nil else { return }
        entry.start = clock()
        entry.end = entry.start
        showing = (entry.page, entry, entry.start)
        touched = entry.start
    }

    private func entry(_ document: StudyDocument, _ index: Int?, author: ActivityAuthor = ActivityScope.author) -> ActivityEntry {
        var out = ActivityEntry(start: clock(), author: author, note: document.id, title: document.title)
        if let index, document.pages.indices.contains(index) {
            out.page = document.pages[index].id
            out.number = index + 1
        }
        return out
    }

    /// 画面が出た（ノートを開いた・ほかの画面から戻った）。
    func opened(_ document: StudyDocument, at index: Int) {
        if showing == nil {
            var opened = entry(document, index, author: .me)
            opened.counts[.open] = 1
            log.add(opened)
        }
        shown(document, at: index)
    }

    /// このページを見ている（スクロールの間、何度呼んでもよい。同じページなら時刻を覚えるだけ）。
    func shown(_ document: StudyDocument, at index: Int) {
        guard document.pages.indices.contains(index) else { return }
        paused = nil
        let page = document.pages[index].id
        guard showing?.page != page else {
            touched = clock()
            return
        }
        finishView()
        let now = clock()
        showing = (page, entry(document, index, author: .me), now)
        touched = now
    }

    /// 画面を閉じた・アプリが裏へ回った。
    func closed() {
        finishView()
        showing = nil
        paused = nil
    }

    private func finishView() {
        guard let showing else { return }
        let end = min(clock(), touched.addingTimeInterval(Self.idleLimit))
        let seconds = end.timeIntervalSince(showing.since)
        guard seconds >= Self.minimumView else { return }
        var viewed = showing.entry
        viewed.start = showing.since
        viewed.end = end
        viewed.counts[.view] = Int(seconds.rounded())
        log.add(viewed)
    }

    /// ページの線が変わった。
    func ink(_ document: StudyDocument, at index: Int, from before: [Stroke], to after: [Stroke]) {
        touched = clock()
        log.addInk(entry(document, index), from: before, to: after)
    }

    /// 線のほかのことを1回した。
    func did(_ kind: ActivityKind, _ document: StudyDocument, at index: Int?) {
        touched = clock()
        var done = entry(document, index)
        done.counts[kind] = 1
        log.add(done)
    }
}
