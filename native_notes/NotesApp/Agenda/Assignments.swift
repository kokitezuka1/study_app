import Foundation

/// 学習支援の問題1件（PocketBase の `assignments` の1行）。今のアプリの Assignment と同じキー。
///
/// サーバーが問題を作って `new` で置き、アプリが開いて `in_progress`、提出すると `submitted`、
/// サーバーが採点して `graded`。契約は家のサーバーの SERVER.md 3.1。
struct Assignment: Equatable, Sendable {
    var recordId = ""
    var assignmentId: String
    var kind = ""
    var subject = ""
    var title = ""
    var forDate = ""
    var due = ""
    var source: [String: JSONValue] = [:]
    var status = "new"
    var problemKey = ""
    var answerKey = ""
    var noteId = ""
    var answerKeys: [String] = []
    var submittedAt = ""
    var result: [String: JSONValue]?
    /// PDF の代わりの、文章の問題・解答。
    var content: [String: JSONValue] = [:]

    init(assignmentId: String, kind: String = "", subject: String = "", title: String = "",
         forDate: String = "", due: String = "", status: String = "new") {
        self.assignmentId = assignmentId
        self.kind = kind
        self.subject = subject
        self.title = title
        self.forDate = forDate
        self.due = due
        self.status = status
    }

    /// 消された行・assignment_id の無い行は nil。
    init?(record r: JSONValue) {
        guard let id = r["assignment_id"]?.stringValue, !id.isEmpty, r["deleted"]?.boolValue != true else { return nil }
        func s(_ k: String) -> String { r[k]?.str ?? "" }
        recordId = s("id")
        assignmentId = id
        kind = s("kind")
        subject = s("subject")
        title = s("title")
        forDate = s("for_date")
        due = s("due")
        source = r["source"]?.objectValue ?? [:]
        status = s("status").isEmpty ? "new" : s("status")
        problemKey = s("problem_key")
        answerKey = s("answer_key")
        noteId = s("note_id")
        answerKeys = (r["answer_keys"]?.arrayValue ?? []).compactMap(\.stringValue)
        submittedAt = s("submitted_at")
        if let res = r["result"]?.objectValue, !res.isEmpty { result = res }
        content = r["content"]?.objectValue ?? [:]
    }

    func toRecord() -> JSONValue {
        .object([
            "id": .string(recordId),
            "assignment_id": .string(assignmentId),
            "kind": .string(kind),
            "subject": .string(subject),
            "title": .string(title),
            "for_date": .string(forDate),
            "due": .string(due),
            "source": .object(source),
            "status": .string(status),
            "problem_key": .string(problemKey),
            "answer_key": .string(answerKey),
            "note_id": .string(noteId),
            "answer_keys": .array(answerKeys.map { .string($0) }),
            "submitted_at": .string(submittedAt),
            "result": .object(result ?? [:]),
            "content": .object(content),
        ])
    }

    var problemsText: String { content["problems_markdown"]?.stringValue ?? "" }
    var answersText: String { content["answers_markdown"]?.stringValue ?? "" }
    var hasProblems: Bool { !problemKey.isEmpty || !problemsText.isEmpty }
    var hasAnswers: Bool { !answerKey.isEmpty || !answersText.isEmpty }
    /// 自分で採点する問題（提出の代わりに、いつでも解答を見られる）。
    var selfGrade: Bool { content["self_grade"]?.boolValue == true }
    /// まだ自分がやること（未着手・取り組み中）。
    var todo: Bool { status == "new" || status == "in_progress" }

    var displayTitle: String {
        title.isEmpty ? [subject, kindLabel].filter { !$0.isEmpty }.joined(separator: " ") : title
    }

    var kindLabel: String {
        switch kind {
        case "quiz_prep": "小テスト対策"
        case "daily": "今日の問題"
        case "review": "復習"
        case "translation": "英文和訳"
        case "english": "英語の演習"
        case "diagnostic": "実力診断"
        case "goal_practice": "目標の練習"
        default: "問題"
        }
    }

    var statusLabel: String {
        switch status {
        case "new": "未着手"
        case "in_progress": "取り組み中"
        case "submitted": "採点中"
        case "graded": selfGrade ? "解答確認済み" : "採点済み"
        default: status
        }
    }

    /// 一覧で分ける教科（「英語リーディング」「GE」などは英語に、古文・漢文は国語に、のように大きくまとめる）。
    var subjectGroup: String { Self.subjectGroup(of: subject) }

    static func subjectGroup(of raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "教科なし" }
        let table: [(String, [String])] = [
            ("英語", ["英", "GE", "English"]),
            ("数学", ["数"]),
            ("国語", ["国語", "古文", "漢文", "現代文", "古典", "論国", "言語文化"]),
            ("化学", ["化学"]),
            ("物理", ["物理"]),
            ("生物", ["生物"]),
            ("世界史", ["世界史"]),
            ("日本史", ["日本史"]),
            ("地理", ["地理"]),
            ("政治・経済", ["政治", "経済", "公共"]),
            ("情報", ["情報"]),
        ]
        for (group, keys) in table where keys.contains(where: { s.localizedCaseInsensitiveContains($0) }) {
            return group
        }
        return s
    }

    var score: Int? { result?["score"]?.int }
    var total: Int? { result?["total"]?.int }
    var weakTags: [String] { (result?["weak_tags"]?.arrayValue ?? []).compactMap(\.stringValue) }

    /// 問題ごとの採点（no・tag・correct・comment）。
    var resultItems: [[String: JSONValue]] { (result?["items"]?.arrayValue ?? []).compactMap(\.objectValue) }

    /// 出題範囲の短い説明（source.ranges と books）。
    var rangeText: String {
        ["ranges", "books"].flatMap { (source[$0]?.arrayValue ?? []).compactMap(\.stringValue) }.joined(separator: "、")
    }

    /// 目標の練習・実力診断のとき、その目標の id。
    var goalId: String { content["goal_id"]?.stringValue ?? "" }

    /// 一覧の2行目（「今日の問題 ・ 数学 ・ 12/3に取り組む ・ 本番 12/5」）。
    var detailLine: String {
        var parts = [kindLabel]
        if !subject.isEmpty { parts.append(subject) }
        if !forDate.isEmpty { parts.append("\(AgendaTime.monthDay(forDate))に取り組む") }
        if !due.isEmpty { parts.append("本番 \(AgendaTime.monthDay(due))") }
        return parts.joined(separator: " ・ ")
    }
}

/// 一覧の分け方（やること・採点待ち・採点済み）。
struct AssignmentSections: Equatable {
    var todo: [Assignment]
    var waiting: [Assignment]
    var graded: [Assignment]

    init(_ items: [Assignment]) {
        // やることは取り組む日の早い順（同じ日は元の順）。
        todo = items.enumerated().filter { $0.element.todo }
            .sorted { $0.element.forDate != $1.element.forDate ? $0.element.forDate < $1.element.forDate : $0.offset < $1.offset }
            .map(\.element)
        waiting = items.filter { $0.status == "submitted" }
        graded = items.filter { $0.status == "graded" }
    }
}

/// 学習支援の問題の一覧（前回取った一覧を `assignmentsCache` に持つ）。
@MainActor
final class AssignmentService {
    static let cacheKey = "assignmentsCache"

    let store: AgendaKVStore
    var remote: AgendaRemote
    var now: () -> Date
    var calendar: Calendar

    private(set) var items: [Assignment] = []
    private(set) var loading = false
    private(set) var lastError: String?

    init(store: AgendaKVStore, remote: AgendaRemote = OfflineAgendaRemote(),
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.remote = remote
        self.now = now
        self.calendar = calendar
        loadCache()
    }

    private func changed() { NotificationCenter.default.post(name: .agendaDataChanged, object: nil) }

    func loadCache() {
        guard let raw = store.value(Self.cacheKey)?.arrayValue else { return }
        items = raw.compactMap { Assignment(record: $0) }
    }

    /// 取り組む日が今日までで、まだやっていない問題の数（ボタンのバッジ）。
    var todoCount: Int {
        let today = AgendaTime.dateKey(now(), calendar: calendar)
        return items.filter { $0.todo && ($0.forDate.isEmpty || $0.forDate <= today) }.count
    }

    func assignment(id: String) -> Assignment? { items.first { $0.assignmentId == id } }
    func forNote(_ noteId: String) -> Assignment? { items.first { $0.noteId == noteId } }
    var sections: AssignmentSections { AssignmentSections(items) }

    /// 1件を新しい内容に入れ替える（開いた・提出したとき。一覧に無ければ先頭に足す）。
    func apply(_ updated: Assignment) {
        if let index = items.firstIndex(where: { $0.assignmentId == updated.assignmentId }) {
            items[index] = updated
        } else {
            items.insert(updated, at: 0)
        }
        store.set(.array(items.map { $0.toRecord() }), for: Self.cacheKey)
        changed()
    }

    /// 一覧から外す（サーバーで消した問題）。
    func removeLocally(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.assignmentId) }
        store.set(.array(items.map { $0.toRecord() }), for: Self.cacheKey)
        changed()
    }

    /// サーバーの行を入れる（同期の段・テスト用）。
    func replaceAll(records: [JSONValue]) {
        items = records.compactMap { Assignment(record: $0) }
        store.set(.array(items.map { $0.toRecord() }), for: Self.cacheKey)
        changed()
    }

    func refresh() async {
        if loading { return }
        loading = true
        changed()
        defer {
            loading = false
            changed()
        }
        do {
            guard remote.isConnected else { throw AgendaServerError.notConnected }
            let records = try await remote.listAssignments()
            replaceAll(records: records)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}
