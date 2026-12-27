import Foundation

private typealias Sup = SecretaryActionSupport

/// 同期の様子（命令 sync_now の答えのもと）。アドレス・合言葉・設定は入れない。
struct SecretarySyncState: Equatable, Sendable {
    /// 家のサーバーにまだ届いていない PDF の本。
    struct Book: Equatable, Sendable {
        var note: String
        var bytes: Int
        /// 前に送れなかった理由。
        var reason: String?
    }

    /// 同期する PDF の本の数・サーバーにある数。
    var books = 0
    var onServer = 0
    var waiting: [Book] = []
    /// いま送っている本（ノートの id）。
    var sending: String?
    /// 本がサーバーにあるかを、サーバーに聞いて確かめたか（false なら、この端末の印だけ）。
    var confirmed = false
    /// まだ送れていない変更のあるノート・うまく送れないノート・小さなデータ・まだ受け取っていないノートの数。
    var pendingNotes = 0
    var stuckNotes = 0
    var pendingSmall = 0
    var incomingNotes = 0
    var lastSyncAt: Date?
    /// 最後の送受信が、つながらないなどで終わったか。
    var failed = false
}

/// 命令 `sync_now` が使う口。頼めるのは「今すぐ送受信する」と「様子を読む」だけで、設定を読む・変える口は無い。
@MainActor
struct SecretarySyncEnvironment {
    /// 同期の設定がそろっていて、動いているか。
    var isReady: () -> Bool
    /// 今すぐ送受信する（終わるまで待つ）。渡したノートの本を先に送る。
    var sync: (String?) async -> Void
    var state: () async -> SecretarySyncState
}

/// 家のサーバーとの同期を、今すぐ始めて様子を返す。
///
/// 大きな本は送るのに何分もかかるので、終わるまでは待たない。決まった秒数だけ待って、そこまでの様子を返す
/// （送るのは裏で続く。もう一度 `start: false` で頼めば、続きの様子が分かる）。
enum SecretarySyncAction {
    static let defaultWait = 8
    static let maxWait = 20

    static let definition = SecretaryActionDefinition(
        name: "sync_now",
        description: "家のサーバーとの同期を今すぐ始め、送れた本・残っている本と理由を返す（同期の設定は変えない）。"
            + "大きな本は終わるまで待たずに返すので、続きは start を false にして確かめる",
        args: [
            "note": .string("このノートの本（PDF）を先に送る。前に断られた本も、もう一度送ってみる"),
            "start": .boolean("falseなら、同期は始めずに今の様子だけを返す（既定true）"),
            "wait": .integer("終わるのを待つ秒数の上限（既定\(defaultWait)、最大\(maxWait)）"),
        ], readOnly: true, needsDevice: true)

    /// 命令で始めた同期。続けて頼まれても、重ねて始めない。
    @MainActor private static var running: Task<Void, Never>?

    @MainActor
    static func install(into registry: inout SecretaryActionRegistry, environment: SecretarySyncEnvironment = .app) {
        registry.add([definition], ["sync_now": { c, a in try plan(c, a, environment) }])
    }

    @MainActor
    private static func plan(_ c: SecretaryActionContext, _ a: SecretaryObject, _ env: SecretarySyncEnvironment) throws -> SecretaryActionPlan {
        guard env.isReady() else { throw SecretaryActionError("この端末では、家のサーバーとの同期が動いていません") }
        let start = a.secBool("start") ?? true
        let first = Sup.trimmed(a, "note").flatMap { $0.isEmpty ? nil : $0 }
        if let first { _ = try c.doc(first) }
        let wait = min(max(a.secInt("wait") ?? defaultWait, 0), maxWait)
        return SecretaryActionPlan {
            if start, running == nil {
                running = Task {
                    await env.sync(first)
                    running = nil
                }
            }
            let end = Date().addingTimeInterval(TimeInterval(wait))
            while running != nil, Date() < end { try? await Task.sleep(nanoseconds: 200_000_000) }
            return answer(await env.state(), working: running != nil, context: c)
        }
    }

    @MainActor
    private static func answer(_ s: SecretarySyncState, working: Bool, context c: SecretaryActionContext) -> SecretaryActionOutcome {
        func title(_ id: String) -> String {
            if c.center?.isLocked(id) ?? false { return "ロックしたノート" }
            let title = c.repo.note(id: id)?.title ?? ""
            return title.isEmpty ? "無題のノート" : title
        }
        let waiting: [SecretaryJSON] = s.waiting.prefix(20).map { book in
            var row: SecretaryObject = ["note": .string(book.note), "title": .string(title(book.note)),
                                        "mb": .number((Double(book.bytes) / 104_857.6).rounded() / 10)]
            if let reason = book.reason { row["reason"] = .string(reason) }
            if book.note == s.sending { row["sending"] = true }
            return .object(row)
        }
        var data: SecretaryObject = [
            "finished": .bool(!working),
            "books": ["total": .number(Double(s.books)), "onServer": .number(Double(s.onServer)),
                      "waiting": .number(Double(s.waiting.count)), "checkedWithServer": .bool(s.confirmed)],
            "waitingBooks": .array(waiting),
            "notes": ["waiting": .number(Double(s.pendingNotes)), "stuck": .number(Double(s.stuckNotes)),
                      "incoming": .number(Double(s.incomingNotes)), "small": .number(Double(s.pendingSmall))],
        ]
        if let at = s.lastSyncAt { data["lastSyncAt"] = .string(SecretaryTime.jstISO(at)) }

        var parts: [String] = [working ? "同期を続けています" : s.failed ? "家のサーバーにつながりませんでした" : "同期が終わりました"]
        parts.append(s.books == 0 ? "PDFの本はありません" : "本は \(s.books) 冊のうち \(s.onServer) 冊がサーバーにあります")
        for book in s.waiting.prefix(3) {
            let how = book.note == s.sending ? "送っている途中" : book.reason ?? "まだ"
            parts.append("「\(title(book.note))」は\(how)")
        }
        if s.waiting.count > 3 { parts.append("ほか \(s.waiting.count - 3) 冊") }
        if s.pendingNotes + s.stuckNotes > 0 { parts.append("送り待ちのノート \(s.pendingNotes + s.stuckNotes) 冊") }
        return SecretaryActionOutcome(parts.joined(separator: "。"), data: data)
    }
}
