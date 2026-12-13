import Foundation

// 「授業でわからなかったこと」の記録（今のアプリの data/class_questions.dart）。
// 端末に置き、家のサーバーの kv `classQuestion:{id}` で全端末にそろえる（`Sync/StudyKvSyncBridges.swift` の
// ClassQuestionSyncBridge がつなぐ）。
// 家のサーバーの予定づくりが、まだ解決していないものを振り返りのタスクにする。

/// 授業でわからなかったこと1件。JSON は id・text・subject・date・note_id・page・resolved・at。
struct ClassQuestion: Equatable, Identifiable, Sendable {
    var id: String
    var text: String
    var subject = ""
    /// 記録した日（YYYY-MM-DD）。
    var date = ""
    /// 付けたノート（ノートの画面から記録したとき）。
    var noteID = ""
    /// 付けたページ（0から）。
    var page: Int?
    /// わかった（振り返り済み）。
    var resolved = false
    /// 最後に変えた時刻（ミリ秒。端末どうしで新しいほうを使う）。
    var at = 0

    init(id: String, text: String, subject: String = "", date: String = "", noteID: String = "",
         page: Int? = nil, resolved: Bool = false, at: Int = 0) {
        self.id = id
        self.text = text
        self.subject = subject
        self.date = date
        self.noteID = noteID
        self.page = page
        self.resolved = resolved
        self.at = at
    }

    init?(json: JSONValue?) {
        guard let o = json?.objectValue, let id = o["id"]?.stringValue, !id.isEmpty,
              let text = o["text"]?.stringValue else { return nil }
        self.init(
            id: id, text: text,
            subject: o["subject"]?.stringValue ?? "",
            date: o["date"]?.stringValue ?? "",
            noteID: o["note_id"]?.stringValue ?? "",
            page: o["page"]?.intValue,
            resolved: o["resolved"]?.boolValue ?? false,
            at: o["at"]?.intValue ?? 0
        )
    }

    var json: JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(id), "text": .string(text), "subject": .string(subject), "date": .string(date),
            "resolved": .bool(resolved), "at": .number(Double(at)),
        ]
        if !noteID.isEmpty { o["note_id"] = .string(noteID) }
        if let page { o["page"] = .number(Double(page)) }
        return .object(o)
    }

    /// id は「ミリ秒の36進数＋乱数の36進数」（今のアプリと同じ形）。
    static func makeID(now: Date) -> String {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        return String(ms, radix: 36) + String(Int.random(in: 0..<(1 << 20)), radix: 36)
    }
}

/// 記録の置き場（UserDefaults の `classQuestions` に {id: JSON} で持つ）。
@MainActor
final class ClassQuestionStore {
    static let defaultsKey = "classQuestions"
    /// まだ家のサーバーへ送っていない kv のキー（アプリを閉じても残す。端末ごと）。
    static let unsentKey = "classQuestionsUnsent"

    /// アプリで1つの置き場（予定の画面・ノートの AI の画面・同期で同じものを使う）。
    static let shared = ClassQuestionStore()
    /// 記録・解決・取り込みで中身が変わった（object は変わった置き場）。
    static let didChange = Notification.Name("PrintNoteClassQuestionsDidChange")

    private let defaults: UserDefaults
    private var all: [String: ClassQuestion] = [:]
    /// まだ家のサーバーへ送っていない kv（`classQuestion:{id}`）。
    private(set) var pendingKeys: Set<String> = [] {
        didSet {
            if pendingKeys.isEmpty {
                defaults.removeObject(forKey: Self.unsentKey)
            } else {
                defaults.set(pendingKeys.sorted(), forKey: Self.unsentKey)
            }
        }
    }
    var onChange: (() -> Void)?
    /// この端末で記録・解決したときに呼ぶ（同期がつなぐ。サーバーから届いた値では呼ばない）。
    var onLocalSave: (@MainActor () -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // didSet は init の中では呼ばれないので、そのまま入れる。
        pendingKeys = Set(defaults.stringArray(forKey: Self.unsentKey) ?? [])
        if let data = defaults.data(forKey: Self.defaultsKey),
           let map = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue {
            for value in map.values {
                if let q = ClassQuestion(json: value) { all[q.id] = q }
            }
        }
    }

    /// まだ解決していないもの（古い順）。
    var open: [ClassQuestion] {
        all.values.filter { !$0.resolved }.sorted { ($0.date, $0.at) < ($1.date, $1.at) }
    }

    func byID(_ id: String) -> ClassQuestion? { all[id] }

    /// 記録する。翌朝の予定づくりで振り返りのタスクになる。
    @discardableResult
    func add(_ text: String, subject: String = "", noteID: String = "", page: Int? = nil, now: Date = Date()) -> ClassQuestion {
        let q = ClassQuestion(
            id: ClassQuestion.makeID(now: now),
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
            date: AICardDeck.dateKey(now),
            noteID: noteID, page: page,
            at: Int(now.timeIntervalSince1970 * 1000)
        )
        store(q, send: true)
        return q
    }

    /// id を決めて記録する・書き直す（ノートの「あとで質問」のマーカーと同じ id にする）。
    /// もうあれば文・ページ・解決の印だけ変え、記録した日はそのまま。
    @discardableResult
    func record(id: String, text: String, subject: String = "", noteID: String = "", page: Int? = nil,
                resolved: Bool = false, now: Date = Date()) -> ClassQuestion {
        let existing = all[id]
        var q = existing ?? ClassQuestion(
            id: id, text: "",
            subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
            date: AICardDeck.dateKey(now),
            noteID: noteID, page: page
        )
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing, existing.text == trimmed, existing.resolved == resolved, existing.page == page { return existing }
        q.text = trimmed
        q.resolved = resolved
        q.page = page
        q.at = Int(now.timeIntervalSince1970 * 1000)
        store(q, send: true)
        return q
    }

    /// わかった（振り返り済み）にする・戻す。
    func setResolved(_ id: String, _ resolved: Bool, now: Date = Date()) {
        guard var q = all[id], q.resolved != resolved else { return }
        q.resolved = resolved
        q.at = Int(now.timeIntervalSince1970 * 1000)
        store(q, send: true)
    }

    /// kv `classQuestion:{id}` を取り込む（届いたほうが新しいときだけ）。知らないキーなら false。
    @discardableResult
    func applyKv(key: String, value: JSONValue?) -> Bool {
        guard key.hasPrefix("classQuestion:") else { return false }
        guard let q = ClassQuestion(json: value) else { return true }
        if let mine = all[q.id], mine.at > q.at { return true }
        store(q, send: false)
        return true
    }

    /// 送る分（kv のキーと値）。
    func pendingKv() -> [(key: String, value: JSONValue)] {
        var out: [(key: String, value: JSONValue)] = []
        for key in pendingKeys.sorted() {
            let id = String(key.dropFirst("classQuestion:".count))
            if let q = all[id] { out.append((key: key, value: q.json)) }
        }
        return out
    }

    func markSent() { pendingKeys.removeAll() }

    private func store(_ q: ClassQuestion, send: Bool) {
        all[q.id] = q
        if send { pendingKeys.insert("classQuestion:\(q.id)") }
        let map = JSONValue.object(all.mapValues(\.json))
        if let data = try? JSONEncoder().encode(map) { defaults.set(data, forKey: Self.defaultsKey) }
        onChange?()
        if send { onLocalSave?() }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
