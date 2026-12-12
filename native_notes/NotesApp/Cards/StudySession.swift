import Foundation

// 単語帳をめくる1回分の流れ（今のアプリの flashcards_screen.dart と同じ決まり）。
// - 「もう一度」のカードは進行中の回には混ぜず、全部めくり終えてからまとめてやり直す。
// - 取り消し（⌘Z）は1つずつ戻す。覚え具合の戻し方は CardStore.restore で行う。
// 画面から切り離した値なので単体テストする。

struct StudySession: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var deck: String
        var card: Flashcard
    }

    /// 1回の評価の直前の状態（取り消し用）。
    struct Rating: Equatable, Sendable {
        var item: Item
        var before: CardProgress
        fileprivate var snapshot: Snapshot
    }

    fileprivate struct Snapshot: Equatable, Sendable {
        var queue: [Item]
        var waiting: [Item]
        var index: Int
        var roundStart: Int
        var roundSize: Int
        var counts: [Int: Int]
        var missed: Set<String>
    }

    private(set) var queue: [Item]
    private(set) var waiting: [Item] = []
    private(set) var index = 0
    /// やり直しの回が始まった位置と枚数（最初の回のあいだは roundSize = 0）。
    private(set) var roundStart = 0
    private(set) var roundSize = 0
    /// 評価ごとの回数（ReviewGrade.rawValue → 回数）。
    private(set) var counts: [Int: Int] = [:]
    /// 一度でも「もう一度」を押したカード。
    private(set) var missed: Set<String> = []
    private(set) var history: [Rating] = []
    var revealed = false

    init(items: [Item]) {
        queue = items
    }

    init(deck: String, cards: [Flashcard]) {
        queue = cards.map { Item(deck: deck, card: $0) }
    }

    var current: Item? { index < queue.count ? queue[index] : nil }
    var finished: Bool { current == nil && waiting.isEmpty }
    var isRedoRound: Bool { roundSize > 0 }

    /// 今の回の中での位置（1から）と枚数。
    var position: (index: Int, total: Int) {
        if isRedoRound { return (index - roundStart + 1, roundSize) }
        return (index + 1, queue.count)
    }

    func count(_ grade: ReviewGrade) -> Int { counts[grade.rawValue] ?? 0 }

    mutating func reveal() { revealed = true }

    /// 評価を記録して次のカードへ進む。before はその評価の前の覚え具合。
    @discardableResult
    mutating func grade(_ grade: ReviewGrade, before: CardProgress) -> Item? {
        guard let item = current else { return nil }
        history.append(Rating(item: item, before: before, snapshot: snapshot))
        counts[grade.rawValue, default: 0] += 1
        if grade == .again {
            missed.insert(item.card.id)
            waiting.append(item)
        }
        index += 1
        startRedoRoundIfNeeded()
        revealed = false
        return item
    }

    /// 最後の評価を取り消す。戻した評価（覚え具合を戻すのに使う）を返す。
    mutating func undo() -> Rating? {
        guard let last = history.popLast() else { return nil }
        let s = last.snapshot
        queue = s.queue
        waiting = s.waiting
        index = s.index
        roundStart = s.roundStart
        roundSize = s.roundSize
        counts = s.counts
        missed = s.missed
        revealed = true
        return last
    }

    private var snapshot: Snapshot {
        Snapshot(queue: queue, waiting: waiting, index: index, roundStart: roundStart,
                 roundSize: roundSize, counts: counts, missed: missed)
    }

    private mutating func startRedoRoundIfNeeded() {
        guard current == nil, !waiting.isEmpty else { return }
        roundStart = queue.count
        roundSize = waiting.count
        queue += waiting
        waiting.removeAll()
    }
}
