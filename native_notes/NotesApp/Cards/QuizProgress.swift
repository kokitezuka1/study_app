import Foundation

// 暗記（付箋をめくる）の途中経過。今のアプリの quiz_progress.dart と同じ決まり・同じ形。
// - どの付箋に答えたか・×・今の位置・何周目かを、端末の中に残す（24時間だけ）。
// - 家のサーバーの kv `quiz:<キー>` と同じ形（round・answers・wrong・index・roundNo・savedAt）。
//   送る分は pendingKv()（同期の段でつなぐ）。
// - FSRS への記録は答えるたびに別に済ませている（ここは並びと位置だけ）。

struct QuizProgress: Equatable, Sendable {
    /// 保存してから、続きから始められる期間。
    static let validFor: TimeInterval = 24 * 60 * 60

    /// 周の付箋 id の並び。
    var round: [String]
    /// 答えた付箋 {id: 覚えていたか}。
    var answers: [String: Bool]
    /// ×の付箋 id。
    var wrong: [String]
    var index: Int
    /// 何周目か（0 が最初の周、「もう一度」の再挑戦で増える）。
    var roundNo: Int
    var savedAt: Date

    init(round: [String], answers: [String: Bool] = [:], wrong: [String] = [], index: Int = 0,
         roundNo: Int = 0, savedAt: Date) {
        self.round = round
        self.answers = answers
        self.wrong = wrong
        self.index = index
        self.roundNo = roundNo
        self.savedAt = savedAt
    }

    static func keyForNote(_ noteID: String, weak: Bool) -> String {
        "quizProgress:\(noteID):\(weak ? "weak" : "all")"
    }

    static func keyForToday(_ day: Date, calendar: Calendar = .current) -> String {
        "quizProgress:today:\(CardDates.dateKey(day, calendar: calendar))"
    }

    /// 端末の中のキー（quizProgress:…）を、kv のキー（quiz:…）にする。
    static func kvKey(_ key: String) -> String {
        let local = "quizProgress:"
        return key.hasPrefix(local) ? "quiz:" + String(key.dropFirst(local.count)) : "quiz:" + key
    }

    var json: JSONValue {
        .object([
            "round": .array(round.map { .string($0) }),
            "answers": .object(answers.mapValues { .bool($0) }),
            "wrong": .array(wrong.map { .string($0) }),
            "index": .number(Double(index)),
            "roundNo": .number(Double(roundNo)),
            "savedAt": .number(Double(savedAt.millis)),
        ])
    }

    /// 読む。壊れていれば nil（今のアプリの _fromMap と同じく、どれか1つでも欠けたら捨てる）。
    init?(json: JSONValue) {
        guard let o = json.objectValue,
              let round = o["round"]?.arrayValue,
              let answers = o["answers"]?.objectValue,
              let wrong = o["wrong"]?.arrayValue,
              let index = o["index"]?.intValue,
              let roundNo = o["roundNo"]?.intValue,
              let saved = o["savedAt"]?.numberValue else { return nil }
        var ids: [String] = []
        for r in round {
            guard let s = r.stringValue else { return nil }
            ids.append(s)
        }
        var a: [String: Bool] = [:]
        for (k, v) in answers {
            guard let b = v.boolValue else { return nil }
            a[k] = b
        }
        var w: [String] = []
        for x in wrong {
            guard let s = x.stringValue else { return nil }
            w.append(s)
        }
        self.round = ids
        self.answers = a
        self.wrong = w
        self.index = index
        self.roundNo = roundNo
        self.savedAt = Date(millis: Int64(saved))
    }

    /// 24時間を過ぎていないか。
    func isFresh(now: Date) -> Bool {
        now.timeIntervalSince(savedAt) <= Self.validFor
    }

    /// 2台の進み具合を1つにする。保存が新しいほうを採り、同じ周なら答えた付箋は和集合にする。
    static func merge(_ a: QuizProgress, _ b: QuizProgress) -> QuizProgress {
        let newer = b.savedAt > a.savedAt ? b : a
        let older = b.savedAt > a.savedAt ? a : b
        if newer.roundNo != older.roundNo { return newer }
        let answers = older.answers.merging(newer.answers) { _, new in new }
        let inRound = Set(newer.round)
        var wrong = newer.round.filter { answers[$0] == false }
        // 周に無い×（ほかの端末だけで答えたもの）は後ろに、id の順で（辞書の順に頼らない）。
        wrong += answers.keys.sorted().filter { answers[$0] == false && !inRound.contains($0) }
        return QuizProgress(round: newer.round, answers: answers, wrong: wrong, index: newer.index,
                            roundNo: newer.roundNo, savedAt: newer.savedAt)
    }

    /// 暗記の記録から、さっきまでの進み具合を組み立てる。直近6時間の記録のうち、
    /// 30分以上の切れ目より後のかたまりだけを使い、同じ付箋は最新の判定を採る。
    /// 答えた付箋が無い・全部答えていれば nil。
    static func fromReviews(_ reviews: [NoteReviewRecord], targets: [String], now: Date) -> QuizProgress? {
        let from = now.addingTimeInterval(-6 * 60 * 60)
        let recent = reviews.filter { $0.at >= from && $0.at <= now }.sorted { $0.at < $1.at }
        guard !recent.isEmpty else { return nil }
        var start = recent.count - 1
        while start > 0, recent[start].at.timeIntervalSince(recent[start - 1].at) < 30 * 60 {
            start -= 1
        }
        let ids = Set(targets)
        var answers: [String: Bool] = [:]
        var order: [String] = []
        for r in recent[start...] where ids.contains(r.stickerID) {
            if answers[r.stickerID] == nil { order.append(r.stickerID) }
            answers[r.stickerID] = r.correct
        }
        if answers.isEmpty || answers.count >= targets.count { return nil }
        let first = targets.firstIndex { answers[$0] == nil } ?? 0
        return QuizProgress(round: targets, answers: answers, wrong: order.filter { answers[$0] == false },
                            index: first, roundNo: 0, savedAt: now)
    }

    /// 復元した結果。round などは今ある付箋の id だけ。
    struct Restored: Equatable, Sendable {
        var round: [String]
        var answers: [String: Bool]
        var wrong: [String]
        var index: Int
        var roundNo: Int
        var finished: Bool

        var total: Int { round.count }
        var remaining: Int { round.count - answers.count }
    }

    /// 今ある付箋（targets）に合わせて復元する。消された付箋は除き、最初の周なら
    /// 新しく増えた付箋を周の最後に未回答として足す。復元できる付箋が無ければ nil。
    func resolve(_ targets: [String]) -> Restored? {
        let exists = Set(targets)
        var round = self.round.filter { exists.contains($0) }
        if roundNo == 0 {
            let inRound = Set(round)
            round += targets.filter { !inRound.contains($0) }
        }
        guard !round.isEmpty else { return nil }
        let ids = Set(round)
        let restoredAnswers = answers.filter { ids.contains($0.key) }
        let restoredWrong = wrong.filter { ids.contains($0) }
        let finished = restoredAnswers.count >= round.count
        var idx = 0
        if !finished {
            let start = min(max(index, 0), round.count - 1)
            for i in 0..<round.count {
                let j = (start + i) % round.count
                if restoredAnswers[round[j]] == nil {
                    idx = j
                    break
                }
            }
        }
        return Restored(round: round, answers: restoredAnswers, wrong: restoredWrong, index: idx,
                        roundNo: roundNo, finished: finished)
    }
}

/// 暗記の途中経過の置き場（端末の中は UserDefaults、kv は送る分として覚える）。
@MainActor
final class QuizProgressStore {
    private let defaults: UserDefaults
    private static let prefix = "quizProgress."
    /// 送る分（kv のキー → 値。null は「終わった」）。
    private(set) var pending: [String: JSONValue] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func storageKey(_ key: String) -> String { Self.prefix + key }

    private func readRaw(_ key: String) -> QuizProgress? {
        guard let data = defaults.data(forKey: storageKey(key)),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return QuizProgress(json: value)
    }

    /// 読む。無い・壊れている・24時間を過ぎているときは nil。
    func read(_ key: String, now: Date = Date()) -> QuizProgress? {
        guard let p = readRaw(key), p.isFresh(now: now) else { return nil }
        return p
    }

    func write(_ key: String, _ progress: QuizProgress) {
        if let data = try? JSONEncoder().encode(progress.json) {
            defaults.set(data, forKey: storageKey(key))
        }
        pending[QuizProgress.kvKey(key)] = progress.json
    }

    func clear(_ key: String) {
        defaults.removeObject(forKey: storageKey(key))
        pending[QuizProgress.kvKey(key)] = .null
    }

    /// 家のサーバーの kv `quiz:<id>` を受け取る（同期の段でつなぐ）。edited は相手が書いた時刻（ミリ秒）。
    func applyKv(key: String, value: JSONValue?, edited: Int64) {
        guard key.hasPrefix("quiz:") else { return }
        let local = "quizProgress:" + String(key.dropFirst("quiz:".count))
        guard let value, value != .null else {
            // ほかの端末で終わった。こちらがそれより新しい保存でなければ消す。
            if let mine = readRaw(local), mine.savedAt.millis > edited { return }
            defaults.removeObject(forKey: storageKey(local))
            return
        }
        guard let remote = QuizProgress(json: value) else { return }
        let next = readRaw(local).map { QuizProgress.merge($0, remote) } ?? remote
        if let data = try? JSONEncoder().encode(next.json) {
            defaults.set(data, forKey: storageKey(local))
        }
    }

    func pendingKv() -> [(key: String, value: JSONValue)] {
        pending.keys.sorted().compactMap { k in pending[k].map { (k, $0) } }
    }

    func markSent() { pending.removeAll() }
}

/// 暗記の1回分の流れ（今のアプリの QuizScreen の状態と同じ決まり）。付箋は id で持つ。
/// - 答えたら「次の未回答」へ（好きな付箋から答えられるので、順送りではなく巡回して探す）。
/// - 全部答えたら終わり。×だった付箋だけでもう一周（roundNo が増える）か、最初から。
struct StickerQuizSession: Equatable, Sendable {
    private(set) var targets: [String]
    private(set) var round: [String]
    private(set) var index = 0
    var revealed = false
    private(set) var finished = false
    private(set) var answers: [String: Bool] = [:]
    private(set) var wrong: [String] = []
    private(set) var roundNo = 0

    init(targets: [String]) {
        self.targets = targets
        round = targets
        finished = targets.isEmpty
    }

    var current: String? { !finished && index < round.count ? round[index] : nil }
    var answeredCount: Int { answers.count }
    var correctCount: Int { round.count - wrong.count }

    /// 保存から続ける。
    mutating func restore(_ r: QuizProgress.Restored) {
        round = r.round
        answers = r.answers
        wrong = r.wrong
        index = r.index
        roundNo = r.roundNo
        finished = r.finished
        revealed = false
    }

    /// 答える。答えた付箋の id を返す（終わっていれば nil）。
    @discardableResult
    mutating func answer(_ grade: ReviewGrade) -> String? {
        guard let id = current else { return nil }
        answers[id] = grade.recalled
        if !grade.recalled, !wrong.contains(id) { wrong.append(id) }
        if let next = nextUnanswered(from: index + 1) {
            index = next
            revealed = false
        } else {
            finished = true
        }
        return id
    }

    /// 未回答の付箋を選んで答えを見せる（もう見せている付箋なら false）。
    mutating func select(_ id: String) -> Bool {
        guard let i = round.firstIndex(of: id), answers[id] == nil, !finished else { return false }
        index = i
        revealed = true
        return true
    }

    func nextUnanswered(from: Int) -> Int? {
        guard !round.isEmpty else { return nil }
        for i in 0..<round.count {
            let j = (from + i) % round.count
            if answers[round[j]] == nil { return j }
        }
        return nil
    }

    /// ×だった付箋だけ（retry）か、最初から全部をもう一周。
    mutating func startRound(retry: Bool) {
        let next = retry ? wrong : targets
        roundNo = retry ? roundNo + 1 : 0
        round = next
        index = 0
        revealed = false
        finished = next.isEmpty
        answers = [:]
        wrong = []
    }

    /// 保存する形。全部終わって×も無ければ nil（保存を消す）。
    func progress(now: Date) -> QuizProgress? {
        if finished, wrong.isEmpty { return nil }
        return QuizProgress(round: round, answers: answers, wrong: wrong, index: index, roundNo: roundNo, savedAt: now)
    }
}
