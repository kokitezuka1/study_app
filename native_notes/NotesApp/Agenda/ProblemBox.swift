import Foundation

// 問題の箱（家のサーバーの `problem_box`）。ノートとは別の置き場で、AI が毎日問題を入れ、
// アプリで解いて出すと、サーバーが採点して結果を書く。ノートは作らない（ノートの同期のじゃまをしない）。
//
// 行の項目: box_id・subject・title・for_date・problems_md・answers_md・answer_text・answer_image（blobs のキー）・
// status（new / submitted / grading / graded）・result（JSON）・source・device・edited・deleted。

extension Notification.Name {
    /// 問題の箱の一覧が変わった。
    static let problemBoxChanged = Notification.Name("problemBoxChanged")
}

/// 問題の箱の1問（1行）。
struct ProblemBoxItem: Equatable, Sendable {
    enum Status: String, Sendable {
        case new, submitted, grading, graded

        /// 一覧のまとまり（やること / 採点中 / 採点済み）。
        var group: String {
            switch self {
            case .new: "やること"
            case .submitted, .grading: "採点中"
            case .graded: "採点済み"
            }
        }

        var order: Int {
            switch self {
            case .new: 0
            case .submitted, .grading: 1
            case .graded: 2
            }
        }
    }

    var recordId: String
    var boxId = ""
    var subject = ""
    var title = ""
    var forDate = ""
    var problemsMd = ""
    var answersMd = ""
    var answerText = ""
    var answerImage = ""
    var status = Status.new
    var result: [String: JSONValue] = [:]
    var edited: Double = 0

    init(recordId: String) { self.recordId = recordId }

    init?(record: JSONObject) {
        guard let id = SyncJSON.string(record["id"]), !id.isEmpty, record["deleted"] != .bool(true) else { return nil }
        recordId = id
        boxId = SyncJSON.string(record["box_id"]) ?? ""
        subject = SyncJSON.string(record["subject"]) ?? ""
        title = SyncJSON.string(record["title"]) ?? ""
        forDate = String((SyncJSON.string(record["for_date"]) ?? "").prefix(10))
        problemsMd = SyncJSON.string(record["problems_md"]) ?? ""
        answersMd = SyncJSON.string(record["answers_md"]) ?? ""
        answerText = SyncJSON.string(record["answer_text"]) ?? ""
        answerImage = SyncJSON.string(record["answer_image"]) ?? ""
        status = Status(rawValue: SyncJSON.string(record["status"]) ?? "") ?? .new
        result = record["result"]?.objectValue ?? [:]
        edited = record["edited"]?.numberValue ?? 0
    }

    /// 教科のまとまり（問題の画面と同じ分け方）。
    var subjectGroup: String { Assignment.subjectGroup(of: subject) }

    var displayTitle: String { title.isEmpty ? "問題" : title }

    var score: Int? { result["score"]?.int }
    var total: Int? { result["total"]?.int }

    /// 問題ごとの採点（no・correct・comment）。
    var resultItems: [[String: JSONValue]] { (result["items"]?.arrayValue ?? []).compactMap(\.objectValue) }

    /// 全体へのひとこと（どの名前で書かれていても拾う）。
    var resultComment: String {
        for key in ["comment", "summary", "feedback", "advice"] {
            if let s = result[key]?.stringValue, !s.isEmpty { return s }
        }
        return ""
    }

    /// 一覧の2行目。
    var detailLine: String {
        var parts: [String] = []
        if !subject.isEmpty { parts.append(subject) }
        if !forDate.isEmpty { parts.append(AgendaTime.monthDay(forDate)) }
        if status == .graded, let score, let total { parts.append("\(score)/\(total)") }
        return parts.joined(separator: " ・ ")
    }
}

/// 問題の箱のサーバーの口（テストでは差し替える）。
protocol ProblemBoxServer: Sendable {
    var device: String { get }
    func list() async throws -> [JSONObject]
    func get(_ recordID: String) async throws -> JSONObject?
    /// 行を書き換えて、新しい行を返す（無い行は作らない）。
    func patch(_ recordID: String, _ data: JSONObject) async throws -> JSONObject
    func uploadBlob(_ key: String, _ data: Data) async throws
    func downloadBlob(_ key: String) async throws -> Data?
    /// 採点を始めてもらう（AI 中継の /ai/grade。問題の画面と同じ入口）。
    func requestGrading() async
}

extension AgendaRemote {
    /// 既定（端末の中だけ・テストの偽物）: 問題の箱は使えない。
    var problemBoxServer: (any ProblemBoxServer)? { nil }
}

extension HomeSyncAgendaRemote {
    var problemBoxServer: (any ProblemBoxServer)? {
        HomeSyncProblemBoxServer(api: api, device: engine.device,
                                 grading: HomeSyncAssignmentServer(api: api, device: engine.device,
                                                                   aiSettings: aiSettings, makeAITransport: makeAITransport))
    }
}

/// 同期と同じサーバー・同じ合言葉で `problem_box` を読み書きする。
struct HomeSyncProblemBoxServer: ProblemBoxServer {
    static let collection = "problem_box"
    let api: HomeSyncAPI
    let device: String
    let grading: HomeSyncAssignmentServer

    func list() async throws -> [JSONObject] {
        try await api.list(Self.collection, filter: "deleted != true", sort: "-for_date,-created", limit: 300)
    }

    func get(_ recordID: String) async throws -> JSONObject? {
        try await api.get(Self.collection, recordID)
    }

    func patch(_ recordID: String, _ data: JSONObject) async throws -> JSONObject {
        // 消された行を作り直さない（upsert は無い行を作るため、先に確かめる）。
        guard try await api.get(Self.collection, recordID) != nil else {
            throw AgendaServerError("問題がサーバーに見つかりませんでした")
        }
        try await api.upsert(Self.collection, recordID, data)
        guard let record = try await api.get(Self.collection, recordID) else {
            throw AgendaServerError("問題がサーバーに見つかりませんでした")
        }
        return record
    }

    func uploadBlob(_ key: String, _ data: Data) async throws { try await api.uploadBlob(key, data) }

    func downloadBlob(_ key: String) async throws -> Data? { try await api.downloadBlob(key) }

    func requestGrading() async { await grading.requestGrading() }
}

/// 問題の箱の一覧を持つ係。
@MainActor
final class ProblemBoxService {
    private unowned let hub: AgendaHub
    private(set) var items: [ProblemBoxItem] = []
    private(set) var loading = false
    private(set) var lastError: String?
    private(set) var loadedOnce = false

    init(hub: AgendaHub) { self.hub = hub }

    var server: (any ProblemBoxServer)? { hub.remote.problemBoxServer }
    var canUse: Bool { server != nil }

    var todoCount: Int { items.filter { $0.status == .new }.count }

    /// サーバーから読み直す。
    func reload() async {
        guard let server else {
            lastError = "家のサーバーにつながっていません"
            NotificationCenter.default.post(name: .problemBoxChanged, object: nil)
            return
        }
        guard !loading else { return }
        loading = true
        defer {
            loading = false
            loadedOnce = true
            NotificationCenter.default.post(name: .problemBoxChanged, object: nil)
        }
        do {
            items = try await server.list().compactMap(ProblemBoxItem.init(record:))
            lastError = nil
        } catch {
            lastError = "読めませんでした: \(error.localizedDescription)"
        }
    }

    func item(_ recordId: String) -> ProblemBoxItem? { items.first { $0.recordId == recordId } }

    private func apply(_ item: ProblemBoxItem) {
        if let i = items.firstIndex(where: { $0.recordId == item.recordId }) {
            items[i] = item
        } else {
            items.insert(item, at: 0)
        }
        NotificationCenter.default.post(name: .problemBoxChanged, object: nil)
    }

    /// 1問だけ読み直す（採点の様子を見る）。
    @discardableResult
    func refresh(_ recordId: String) async -> ProblemBoxItem? {
        guard let server, let record = try? await server.get(recordId) else { return item(recordId) }
        guard let item = ProblemBoxItem(record: record) else {
            items.removeAll { $0.recordId == recordId }
            NotificationCenter.default.post(name: .problemBoxChanged, object: nil)
            return nil
        }
        apply(item)
        return item
    }

    /// 答えを出す（文字と、手書きの画像。どちらか片方でもよい）。出したら採点を頼む。
    func submit(_ item: ProblemBoxItem, text: String, imagePNG: Data?) async throws -> ProblemBoxItem {
        guard let server else { throw AgendaServerError.notConnected }
        var body: JSONObject = [
            "answer_text": .string(text),
            "status": .string(ProblemBoxItem.Status.submitted.rawValue),
            "device": .string(server.device),
            "edited": .number(Double(Date().millis)),
        ]
        if let imagePNG {
            let stamp = Int64(Date().timeIntervalSince1970 * 1000)
            let name = item.boxId.isEmpty ? item.recordId : item.boxId
            let key = "problemBox/\(name)/answer-\(stamp).png"
            try await server.uploadBlob(key, imagePNG)
            body["answer_image"] = .string(key)
        } else {
            body["answer_image"] = .string("")
        }
        let record = try await server.patch(item.recordId, body)
        let updated = ProblemBoxItem(record: record) ?? item
        apply(updated)
        await server.requestGrading()
        return updated
    }

    /// まだ手を付けていない問題を消す（deleted を付けるだけ。サーバーで戻せる）。
    func remove(_ item: ProblemBoxItem) async throws {
        guard let server else { throw AgendaServerError.notConnected }
        guard item.status == .new else { throw AgendaServerError("出した問題は消せません") }
        _ = try await server.patch(item.recordId, [
            "deleted": .bool(true),
            "device": .string(server.device),
            "edited": .number(Double(Date().millis)),
        ])
        items.removeAll { $0.recordId == item.recordId }
        NotificationCenter.default.post(name: .problemBoxChanged, object: nil)
    }
}
