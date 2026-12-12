import Foundation

/// 学習マネージャーの予定の1項目（何を何分やるか）。今のアプリの AgendaItem と同じキー。
struct AgendaItem: Equatable, Sendable {
    var id: String
    var subject = ""
    var task = ""
    var minutes = 0
    var reason = ""
    var due = ""
    var noteId = ""
    var assignmentId = ""
    /// 問題ノートを作った教材と範囲（`problems.material` / `problems.range`）。
    var material = ""
    var range = ""
    var problemError = ""
    /// カードで覚える項目のとき、どの束のどこを出すか。
    var cards: CardRange?
    /// 向いている時間（「すき間時間」「内職」「帰宅後」など）。
    var when = ""
    /// 授業でわからなかったこと（kv classQuestion:{id}）を振り返る項目のとき、その id。
    var classQuestion = ""

    init(id: String, subject: String = "", task: String = "", minutes: Int = 0, reason: String = "",
         due: String = "", noteId: String = "", assignmentId: String = "", cards: CardRange? = nil, when: String = "") {
        self.id = id
        self.subject = subject
        self.task = task
        self.minutes = minutes
        self.reason = reason
        self.due = due
        self.noteId = noteId
        self.assignmentId = assignmentId
        self.cards = cards
        self.when = when
    }

    init(json j: JSONValue, fallbackId: String) {
        let id = j["id"]?.str ?? ""
        self.id = id.isEmpty ? fallbackId : id
        subject = j["subject"]?.str ?? ""
        task = j["task"]?.str ?? ""
        minutes = j["minutes"]?.int ?? 0
        reason = j["reason"]?.str ?? ""
        due = j["due"]?.str ?? ""
        noteId = j["note_id"]?.str ?? ""
        assignmentId = j["assignment_id"]?.str ?? ""
        if let p = j["problems"], p.objectValue != nil {
            material = p["material"].map { $0 == .null ? "" : $0.plainText } ?? ""
            range = p["range"].map { $0 == .null ? "" : $0.plainText } ?? ""
        }
        problemError = j["problemError"]?.str ?? ""
        cards = j["cards"].flatMap { CardRange(json: $0) }
        when = j["when"]?.str ?? ""
        classQuestion = j["class_question"]?.str ?? ""
    }
}

/// 予定のまとまり。今日のタスクの方式では優先度（must / should / extra）、以前の予定では時間帯。
struct AgendaBlock: Equatable, Sendable {
    var id: String
    var slot: String
    var start = ""
    var end = ""
    var kind = ""
    var items: [AgendaItem] = []

    var timeText: String { [start, end].filter { !$0.isEmpty }.joined(separator: "〜") }
    var minutes: Int { items.reduce(0) { $0 + $1.minutes } }
    /// 今日のタスクの優先度のまとまりか（2026-10-28 までの予定は時間帯で false）。
    var isPriority: Bool { kind == "must" || kind == "should" || kind == "extra" }

    /// 優先度の順位（並べ替え用）。
    var priorityRank: Int {
        switch kind {
        case "must": 0
        case "should": 1
        case "extra": 2
        default: 3
        }
    }
}

/// 予定を作るときに日記から読み取ったこと。
struct AgendaDiary: Equatable, Sendable {
    var mood = ""
    var health = ""
    var wishes: [String] = []
    var events: [String] = []
    var adjust = ""
    /// 読んだ日記の日付。
    var read: [String] = []
    /// 読んだ Study Record の日付。
    var studyRecords: [String] = []

    init() {}

    init(json: JSONValue?) {
        guard let json, json.objectValue != nil else { return }
        func s(_ k: String) -> String { json[k]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        mood = s("mood")
        health = s("health")
        wishes = json["wishes"]?.trimmedStrings ?? []
        events = json["events"]?.trimmedStrings ?? []
        adjust = s("adjust")
        read = json["read"]?.trimmedStrings ?? []
        studyRecords = json["studyRecords"]?.trimmedStrings ?? []
    }

    var isEmpty: Bool { mood.isEmpty && health.isEmpty && wishes.isEmpty && events.isEmpty && adjust.isEmpty }
}

/// 近い提出物・小テスト・考査。
struct AgendaDeadline: Equatable, Sendable {
    var date: String
    var title: String
    var subject: String
}

/// 次の大きなテストまでの日割りの1日。
struct AgendaUntilDay: Equatable, Sendable {
    var date: String
    var focus: String
}

/// 1日の予定（kv `agenda:{日付}`。家のサーバーが書く。契約は SERVER.md 3.2）。
struct Agenda: Equatable, Sendable {
    var date: String
    var summary = ""
    var blocks: [AgendaBlock] = []
    var deadlines: [AgendaDeadline] = []
    var untilTitle = ""
    var untilDate = ""
    var untilDays: [AgendaUntilDay] = []
    var notes = ""
    var generatedAt: Date?
    var source = ""
    var request = ""
    var diary = AgendaDiary()
    /// 予定を作ったときに読んだ日記の更新時刻（ミリ秒）。
    var diaryUpdatedAt = 0

    init(date: String, blocks: [AgendaBlock] = []) {
        self.date = date
        self.blocks = blocks
    }

    var items: [AgendaItem] { blocks.flatMap(\.items) }

    /// blocks が配列でなければ nil（今のアプリと同じ）。
    init?(json j: JSONValue?) {
        guard let j, let rawBlocks = j["blocks"]?.arrayValue else { return nil }
        var blocks: [AgendaBlock] = []
        var bi = 0
        for raw in rawBlocks {
            guard raw.objectValue != nil else { continue }
            bi += 1
            let given = raw["id"]?.str ?? ""
            let bid = given.isEmpty ? "b\(bi)" : given
            var ii = 0
            var items: [AgendaItem] = []
            for item in raw["items"]?.arrayValue ?? [] where item.objectValue != nil {
                ii += 1
                items.append(AgendaItem(json: item, fallbackId: "\(bid)-\(ii)"))
            }
            blocks.append(AgendaBlock(
                id: bid, slot: raw["slot"]?.str ?? "", start: raw["start"]?.str ?? "",
                end: raw["end"]?.str ?? "", kind: raw["kind"]?.str ?? "", items: items
            ))
        }
        date = j["date"]?.str ?? ""
        summary = j["summary"]?.str ?? ""
        self.blocks = blocks
        deadlines = (j["deadlines"]?.arrayValue ?? []).compactMap { d in
            guard d.objectValue != nil else { return nil }
            return AgendaDeadline(date: d["date"]?.str ?? "", title: d["title"]?.str ?? "", subject: d["subject"]?.str ?? "")
        }
        let until = j["untilTest"]
        untilTitle = until?["title"]?.str ?? ""
        untilDate = until?["date"]?.str ?? ""
        untilDays = (until?["days"]?.arrayValue ?? []).compactMap { d in
            guard d.objectValue != nil else { return nil }
            return AgendaUntilDay(date: d["date"]?.str ?? "", focus: d["focus"]?.str ?? "")
        }
        notes = j["notes"]?.str ?? ""
        generatedAt = AgendaTime.parse(j["generatedAt"]?.str ?? "")
        source = j["source"]?.str ?? ""
        request = j["request"]?.str ?? ""
        diary = AgendaDiary(json: j["diary"])
        diaryUpdatedAt = j["diaryUpdatedAt"]?.int ?? 0
    }

    /// ids の項目を除いた予定（アプリで「削除」した項目を隠す）。空になったまとまりは出さない。
    func withoutItems(_ ids: Set<String>) -> Agenda {
        if ids.isEmpty { return self }
        var copy = self
        copy.blocks = blocks.compactMap { b in
            let kept = b.items.filter { !ids.contains($0.id) }
            if kept.isEmpty { return nil }
            var nb = b
            nb.items = kept
            return nb
        }
        return copy
    }

    /// 優先度順（最優先 → できれば今日 → 余裕があれば）。時間帯の古い予定はそのままの順。同じ順位は元の順。
    var orderedBlocks: [AgendaBlock] {
        guard blocks.contains(where: \.isPriority) else { return blocks }
        return blocks.enumerated()
            .sorted { a, b in
                a.element.priorityRank != b.element.priorityRank
                    ? a.element.priorityRank < b.element.priorityRank
                    : a.offset < b.offset
            }
            .map(\.element)
    }

    /// 「いまやること」: 優先度の順で最初のまだ終わっていない項目。
    func nextItem(isChecked: (String) -> Bool) -> (item: AgendaItem, block: AgendaBlock)? {
        for b in orderedBlocks {
            if let i = b.items.first(where: { !isChecked($0.id) }) { return (i, b) }
        }
        return nil
    }

    /// 最優先がすべて済んで、次の優先度に進んだか。
    func movedOnFromMust(next block: AgendaBlock, isChecked: (String) -> Bool) -> Bool {
        let must = blocks.filter { $0.kind == "must" }
        return block.kind != "must" && !must.isEmpty && must.allSatisfy { $0.items.allSatisfy { isChecked($0.id) } }
    }

    /// いま・次にやる時間帯: 済んでいない項目がある時間帯のうち、終わりが過ぎていない最初のもの。
    func focusBlockID(nowMinutes: Int, isChecked: (String) -> Bool) -> String? {
        let open = blocks.filter { $0.items.contains { !isChecked($0.id) } }
        let block = open.first { (AgendaTime.minutes($0.end) ?? 24 * 60) > nowMinutes } ?? open.first ?? blocks.first
        return block?.id
    }

    /// 完了の数・分。
    struct Progress: Equatable {
        var done: Int
        var total: Int
        var doneMinutes: Int
        var totalMinutes: Int
        var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
        var percent: Int { total == 0 ? 0 : Int((Double(done) * 100 / Double(total)).rounded()) }
        var allDone: Bool { total > 0 && done == total }
    }

    func progress(isChecked: (String) -> Bool) -> Progress {
        let all = items
        let doneItems = all.filter { isChecked($0.id) }
        return Progress(
            done: doneItems.count, total: all.count,
            doneMinutes: doneItems.reduce(0) { $0 + $1.minutes },
            totalMinutes: all.reduce(0) { $0 + $1.minutes }
        )
    }
}
