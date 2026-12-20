import Foundation

/// 秘書との会話・声かけ・承認待ち・やったこと・報告（今のアプリの SecretaryService と同じ決まり）。
///
/// アプリが書くのは `secretary:chat:{日付}:user` と `secretary:decisions` だけ。
/// 秘書側の kv（`:secretary` の会話・声かけ・承認待ち・status・undo・報告）は読むだけで、書かない。
/// 届いた分は端末にも写しを置く（開いた時にすぐ出す・つながらない時も見られる）。
@MainActor
final class SecretaryService {
    /// 中身が変わった時（object は自分）。
    nonisolated static let didChange = Notification.Name("SecretaryServiceDidChange")

    static let prefix = "secretary:"
    /// 会話をさかのぼれる日数（今日を含む）。
    static let maxDays = 7
    /// 返事を待つ時間。過ぎたら「返事をしていません」。
    static let replyTimeout: TimeInterval = 90
    /// status がこれより古いと「止まっています」。
    static let staleAfter: TimeInterval = 10 * 60
    /// 画面を開いている間、読み直す間隔。
    static let pollInterval: TimeInterval = 10
    /// 戻す依頼を出してから結果を待つ時間。
    static let undoWait: TimeInterval = 3 * 60
    /// サーバーに無かったキーを、読み直さない時間。
    static let missingTTL: TimeInterval = 10 * 60

    /// 通り道（nil なら端末の中だけ）。
    var transport: SecretaryTransport? {
        didSet { missing.removeAll() }
    }
    var clock: () -> Date

    /// サーバーに届かなかった時のメッセージ（読めていれば nil）。
    private(set) var lastError: String?
    private(set) var refreshing = false

    private let cacheURL: URL?
    private var mem: [String: SecretaryJSON] = [:]
    /// まだサーバーに届いていない自分の kv（`secretary:` から後ろ）。
    private var pending: Set<String> = []
    private var seen: [String] = []
    private var missing: [String: Date] = [:]
    private var queued: (days: Int, full: Bool)?

    init(transport: SecretaryTransport?, cacheURL: URL? = nil, clock: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.cacheURL = cacheURL
        self.clock = clock
        loadCache()
    }

    /// 端末の中の写しの置き場所（Application Support/secretary/cache.json）。
    nonisolated static func defaultCacheURL() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        let dir = base.appendingPathComponent("secretary", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cache.json")
    }

    // MARK: 端末の写し

    private func loadCache() {
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let root = SecretaryJSON.parse(data)?.object else { return }
        mem = root["values"]?.object ?? [:]
        pending = Set((root["pending"]?.array ?? []).compactMap(\.string))
        seen = (root["seen"]?.array ?? []).compactMap(\.string)
    }

    private func saveCache() {
        guard let url = cacheURL else { return }
        let root: SecretaryJSON = [
            "values": .object(mem),
            "pending": .array(pending.sorted().map { .string($0) }),
            "seen": .array(seen.map { .string($0) }),
        ]
        try? root.canonicalData.write(to: url, options: .atomic)
    }

    func value(_ rest: String) -> SecretaryJSON? { mem[rest] }

    private func put(_ rest: String, _ value: SecretaryJSON?) {
        missing[rest] = nil
        mem[rest] = value
        saveCache()
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: 日付

    var today: String { SecretaryTime.jstDate(clock()) }

    func dateBack(_ days: Int) -> String {
        SecretaryTime.jstDate(clock().addingTimeInterval(-Double(days) * 86_400))
    }

    static func chatKey(_ date: String, _ side: String) -> String { "chat:\(date):\(side)" }
    static func reportKey(_ date: String) -> String { "report:\(date)" }

    /// `chat:{日付}:user` の日付の部分。
    nonisolated static func dateOf(_ rest: String) -> String {
        let parts = rest.split(separator: ":")
        return parts.count > 1 ? String(parts[1]) : ""
    }

    // MARK: 読み取り（純粋な部分）

    /// `{"messages":[...]}` でも配列そのものでも、1通ずつ取り出す。
    nonisolated static func parseMessages(_ doc: SecretaryJSON?) -> [SecretaryMessage] {
        let list = doc?["messages"] ?? doc?["items"] ?? doc
        return (list?.array ?? []).compactMap(SecretaryMessage.init(json:))
    }

    /// 時刻順に混ぜて1本に。同じ id は先に渡したほうを使う。
    nonisolated static func mergeMessages(_ lists: [[SecretaryMessage]]) -> [SecretaryMessage] {
        var byID: [String: SecretaryMessage] = [:]
        for list in lists {
            for m in list where byID[m.id] == nil { byID[m.id] = m }
        }
        return byID.values.sorted { a, b in a.at != b.at ? a.at < b.at : a.id < b.id }
    }

    nonisolated private static func items(_ doc: SecretaryJSON?, _ names: [String]) -> [SecretaryJSON] {
        if let a = doc?.array { return a }
        for n in names { if let a = doc?[n]?.array { return a } }
        return []
    }

    nonisolated static func parseNotes(_ doc: SecretaryJSON?) -> [SecretaryNote] {
        items(doc, ["items", "notes"]).compactMap(SecretaryNote.init(json:))
    }

    nonisolated static func parseApprovals(_ doc: SecretaryJSON?) -> [SecretaryApproval] {
        items(doc, ["items", "approvals"]).compactMap(SecretaryApproval.init(json:))
    }

    nonisolated static func parseDecisions(_ doc: SecretaryJSON?) -> [SecretaryDecision] {
        items(doc, ["items", "decisions"]).compactMap(SecretaryDecision.init(json:))
    }

    nonisolated static func parseUndo(_ doc: SecretaryJSON?) -> [SecretaryUndoItem] {
        items(doc, ["items"]).compactMap(SecretaryUndoItem.init(json:))
    }

    // MARK: 読み取り

    /// 秘書の報告。今日の分、無ければ昨日の分。
    func report() -> SecretaryReport? {
        for i in 0..<2 {
            let date = dateBack(i)
            if let doc = mem[Self.reportKey(date)], let r = SecretaryReport(json: doc, date: date) { return r }
        }
        return nil
    }

    /// `daysBack` 日分の会話（自分の分と秘書の分を時刻順に。すぐ答える会話の分も入れる）。
    func conversation(daysBack: Int = 1) -> [SecretaryMessage] {
        let n = min(max(daysBack, 1), Self.maxDays)
        var lists: [[SecretaryMessage]] = []
        for i in 0..<n {
            lists.append(Self.parseMessages(mem[Self.chatKey(dateBack(i), "user")]))
            lists.append(Self.parseMessages(mem[Self.chatKey(dateBack(i), "secretary")]))
            lists.append(Self.parseMessages(mem[Self.quickKey(dateBack(i), "user")]))
            lists.append(Self.parseMessages(mem[Self.quickKey(dateBack(i), "secretary")]))
        }
        return Self.mergeMessages(lists)
    }

    // MARK: すぐ答える会話（12/21〜。家の AI 中継に直接聞き、書かれていく途中から出す）

    /// すぐ答える会話の置き場所（端末の中だけ。家のサーバーの kv には書かない）。
    /// kv に書くと家の秘書（secretaryd）もあとから同じ質問に答えて、返事が2つになるため。
    static func quickKey(_ date: String, _ side: String) -> String { "chat:\(date):quick-\(side)" }

    private var quickSavedAt = Date.distantPast

    /// すぐ答える会話に1通足す（返事の書きかけも同じ id で置き換える）。
    func putQuick(_ m: SecretaryMessage, side: String, save: Bool) {
        let rest = Self.quickKey(SecretaryTime.jstDate(m.at), side)
        var list = Self.parseMessages(mem[rest]).filter { $0.id != m.id }
        list.append(m)
        list.sort { $0.at < $1.at }
        mem[rest] = ["messages": .array(list.map(Self.quickJSON))]
        if save || clock().timeIntervalSince(quickSavedAt) > 2 {
            quickSavedAt = clock()
            saveCache()
        }
        changed()
    }

    private nonisolated static func quickJSON(_ m: SecretaryMessage) -> SecretaryJSON {
        ["id": .string(m.id), "at": .string(SecretaryTime.jstISO(m.at)), "from": .string(m.from),
         "device": .string(m.device), "text": .string(m.text), "replyTo": .string(m.replyTo)]
    }

    private func userMessages(_ date: String) -> [SecretaryMessage] {
        Self.parseMessages(mem[Self.chatKey(date, "user")])
    }

    /// 今日の声かけ（新しい順）。
    func notesToday() -> [SecretaryNote] {
        var byID: [String: SecretaryNote] = [:]
        for n in Self.parseNotes(mem["notes:\(today)"]) where byID[n.id] == nil { byID[n.id] = n }
        return byID.values.sorted { $0.at > $1.at }
    }

    func decisions() -> [SecretaryDecision] {
        Self.latestDecisions(Self.parseDecisions(mem["decisions"]))
    }

    nonisolated static func latestDecisions(_ all: [SecretaryDecision]) -> [SecretaryDecision] {
        var byID: [String: SecretaryDecision] = [:]
        var order: [String] = []
        for d in all {
            if let old = byID[d.id] {
                if d.at > old.at { byID[d.id] = d }
            } else {
                byID[d.id] = d
                order.append(d.id)
            }
        }
        return order.compactMap { byID[$0] }
    }

    /// OK / やめる を付けていない承認待ち（ログインが一番上、あとは古い順）。
    func pendingApprovals() -> [SecretaryApproval] {
        let decided = Set(decisions().filter { !$0.isUndo }.map(\.id))
        let now = clock()
        var byID: [String: SecretaryApproval] = [:]
        for a in Self.parseApprovals(mem["approvals"]) {
            guard a.status == "pending", !decided.contains(a.id) else { continue }
            if a.isConnectorLogin && now.timeIntervalSince(a.at) >= SecretaryApproval.loginWindow { continue }
            if byID[a.id] == nil { byID[a.id] = a }
        }
        return byID.values.sorted { a, b in
            if a.isConnectorLogin != b.isConnectorLogin { return a.isConnectorLogin }
            return a.at < b.at
        }
    }

    /// 有効なログインの承認待ち（新しい順）。
    func pendingLogins() -> [SecretaryApproval] {
        pendingApprovals().filter(\.isConnectorLogin).sorted { $0.at > $1.at }
    }

    /// 秘書がやったこと（新しい順）。
    func undoItems() -> [SecretaryUndoItem] {
        var byID: [String: SecretaryUndoItem] = [:]
        for u in Self.parseUndo(mem["undo"]) where byID[u.id] == nil { byID[u.id] = u }
        return byID.values.sorted { $0.at > $1.at }
    }

    func undoItem(_ id: String) -> SecretaryUndoItem? { undoItems().first { $0.id == id } }

    private func undoAsked(_ id: String) -> Bool {
        let now = clock()
        return decisions().contains { $0.isUndo && $0.id == id && now.timeIntervalSince($0.at) < Self.undoWait }
    }

    /// 戻す依頼を出して、結果を待っているものがあるか。
    var undoWaiting: Bool {
        let now = clock()
        for d in decisions() where d.isUndo && now.timeIntervalSince(d.at) < Self.undoWait {
            let item = undoItem(d.id)
            if item == nil || item?.canUndo == true { return true }
        }
        return false
    }

    func undoState(_ id: String) -> SecretaryUndoState {
        guard let item = undoItem(id) else { return undoAsked(id) ? .undoing : .unknown }
        switch item.status {
        case "done": return undoAsked(id) ? .undoing : .available
        case "undone": return .undone
        case "undo_failed": return .failed
        case "reverted": return .reverted
        default: return .other
        }
    }

    func canUndo(_ id: String) -> Bool {
        let s = undoState(id)
        return s == .available || s == .unknown
    }

    var status: SecretaryStatus? { mem["status"].flatMap(SecretaryStatus.init(json:)) }

    /// 秘書が止まっているように見えるか。
    var stalled: Bool {
        guard let s = status else { return false }
        return !s.alive || clock().timeIntervalSince(s.at) >= Self.staleAfter
    }

    // MARK: 既読・印

    var unreadNotes: [SecretaryNote] {
        let set = Set(seen)
        return notesToday().filter { !set.contains($0.id) }
    }

    /// 秘書ボタンの印: 見ていない声かけ + 承認待ち。
    var badgeCount: Int { unreadNotes.count + pendingApprovals().count }

    func markNotesSeen() {
        let unread = unreadNotes
        guard !unread.isEmpty else { return }
        seen.append(contentsOf: unread.map(\.id))
        if seen.count > 300 { seen = Array(seen.suffix(300)) }
        saveCache()
        changed()
    }

    // MARK: 送った1通の状態

    func delivery(of m: SecretaryMessage, all: [SecretaryMessage]) -> SecretaryDelivery {
        let answered = all.contains { r in
            !r.isUser && (r.replyTo == m.id || (r.replyTo.isEmpty && r.from == "secretary" && r.at > m.at))
        }
        if answered { return .replied }
        let key = Self.chatKey(SecretaryTime.jstDate(m.at), "user")
        if transport == nil || pending.contains(key) { return .unsent }
        return clock().timeIntervalSince(m.at) >= Self.replyTimeout ? .noReply : .thinking
    }

    /// Claude Code とのやり取りか（頼みごと、またはその答え）。
    func viaClaudeCode(_ m: SecretaryMessage, all: [SecretaryMessage]) -> Bool {
        if m.from == "claude-code" || m.via == "claude-code" { return true }
        guard !m.replyTo.isEmpty else { return false }
        return all.first { $0.id == m.replyTo }?.from == "claude-code"
    }

    /// 最後に送った自分の発言が、返事待ちか（秘書ボタンの考え中の動き）。
    var thinking: Bool {
        let all = conversation()
        guard let last = all.last, last.isUser else { return false }
        return delivery(of: last, all: all) == .thinking
    }

    // MARK: 送る・決める

    nonisolated static func newMessageID(device: String, at date: Date) -> String {
        let ms = Int64(date.timeIntervalSince1970 * 1000)
        return "\(device)-\(String(ms, radix: 36))\(String(Int.random(in: 0..<(1 << 20)), radix: 36))"
    }

    /// 会話を送る。自分の kv（`secretary:chat:{今日}:user`）だけに書く。
    @discardableResult
    func send(_ text: String, device: String) async -> SecretaryMessage? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        let now = clock()
        let at = SecretaryTime.parseString(SecretaryTime.jstISO(now)) ?? now
        let msg = SecretaryMessage(id: Self.newMessageID(device: device, at: now), at: at, from: "user", text: body, device: device)
        let date = SecretaryTime.jstDate(now)
        let rest = Self.chatKey(date, "user")
        storeMessages(rest, Self.mergeMessages([userMessages(date), [msg]]))
        pending.insert(rest)
        saveCache()
        changed()
        await writeUserChat(date)
        return msg
    }

    private func storeMessages(_ rest: String, _ list: [SecretaryMessage]) {
        put(rest, ["messages": .array(list.map(\.json))])
    }

    /// ほかの端末が先に書いたものと混ぜてから、自分の kv に書く。
    private func writeUserChat(_ date: String) async {
        let rest = Self.chatKey(date, "user")
        if let transport {
            if let remote = try? await transport.readKv(Self.prefix + rest) {
                storeMessages(rest, Self.mergeMessages([userMessages(date), Self.parseMessages(remote)]))
            }
        }
        await write(rest)
        changed()
    }

    /// 自分の kv を書く（秘書側の kv は書かない）。届かなければ、後でもう一度送る。
    private func write(_ rest: String) async {
        guard rest.hasSuffix(":user") || rest == "decisions" else { return }
        guard let transport, let value = mem[rest] else {
            pending.insert(rest)
            saveCache()
            return
        }
        do {
            try await transport.writeKv(Self.prefix + rest, value)
            pending.remove(rest)
            lastError = nil
        } catch {
            pending.insert(rest)
            lastError = error.localizedDescription
        }
        saveCache()
    }

    /// まだ届いていない自分の kv を送り直す。
    func flushPending() async {
        for rest in pending.sorted() {
            if rest.hasPrefix("chat:") {
                await writeUserChat(Self.dateOf(rest))
            } else {
                await write(rest)
            }
        }
    }

    /// 承認待ちに OK / やめる を返す。
    func decide(_ approvalID: String, ok: Bool) async {
        await addDecision(SecretaryDecision(id: approvalID, at: clock(), ok: ok))
    }

    /// 「秘書がやったこと」を元に戻す依頼を出す（結果は undo の status と声かけで返る）。
    func undo(_ undoID: String) async {
        guard canUndo(undoID) else { return }
        await addDecision(.undo(id: undoID, at: clock()))
        await refresh(full: false)
    }

    private func addDecision(_ d: SecretaryDecision) async {
        storeDecisions(decisions() + [d])
        changed()
        if let transport, let remote = try? await transport.readKv(Self.prefix + "decisions") {
            storeDecisions(Self.parseDecisions(remote) + decisions())
        }
        await write("decisions")
        changed()
    }

    private func storeDecisions(_ all: [SecretaryDecision]) {
        put("decisions", ["items": .array(Self.latestDecisions(all).map(\.json))])
    }

    // MARK: 受け取る

    /// 届いた kv（`rest` は `secretary:` より後ろ）。
    func receive(_ rest: String, _ value: SecretaryJSON?) {
        missing[rest] = nil
        if rest.hasPrefix("chat:") && rest.hasSuffix(":user") {
            guard let value else { return }
            let date = Self.dateOf(rest)
            let theirs = Self.parseMessages(value)
            let merged = Self.mergeMessages([userMessages(date), theirs])
            storeMessages(rest, merged)
            let theirIDs = Set(theirs.map(\.id))
            if merged.contains(where: { !theirIDs.contains($0.id) }) {
                // 受け取ったほうに足りない自分の分があれば、混ぜたものを書き直す。
                pending.insert(rest)
                saveCache()
                Task { await self.write(rest) }
            }
        } else if rest == "decisions" {
            storeDecisions(decisions() + Self.parseDecisions(value))
        } else if rest.hasPrefix("chat:") || rest.hasPrefix("notes:") || rest.hasPrefix("report:")
                    || rest == "approvals" || rest == "undo" || rest == "status" {
            put(rest, value)
            prune()
        } else {
            return
        }
        changed()
    }

    /// 8日より古い会話・声かけ・報告を端末から消す。
    func prune() {
        let limit = dateBack(Self.maxDays)
        var removed = false
        for rest in Array(mem.keys) {
            let parts = rest.split(separator: ":").map(String.init)
            if let head = parts.first, ["chat", "notes", "report"].contains(head), parts.count > 1, parts[1] < limit {
                mem[rest] = nil
                pending.remove(rest)
                removed = true
            }
        }
        if removed { saveCache() }
    }

    /// キーがあるか（テスト用）。
    func hasValue(_ rest: String) -> Bool { mem[rest] != nil }

    // MARK: サーバーから読み直す

    private func read(_ rest: String) async throws -> SecretaryJSON? {
        guard let transport else { return nil }
        if let at = missing[rest], clock().timeIntervalSince(at) < Self.missingTTL { return nil }
        let data = try await transport.readKv(Self.prefix + rest)
        if data == nil { missing[rest] = clock() } else { missing[rest] = nil }
        return data
    }

    /// 通知の受け取り先（kv `secretary:ntfy`）。
    func loadNtfy() async -> SecretaryNtfy? {
        guard let data = try? await read("ntfy") else { return nil }
        return SecretaryNtfy(json: data)
    }

    /// サーバーから読み直す。`full` が false なら、今日の秘書の会話と status（と待っている undo）だけ。
    func refresh(daysBack: Int = 1, full: Bool = true) async {
        guard transport != nil else { return }
        if refreshing {
            queued = (daysBack, full || (queued?.full ?? false))
            return
        }
        refreshing = true
        let n = min(max(daysBack, 1), Self.maxDays)
        var keys: [String] = []
        for i in 0..<(full ? n : 1) { keys.append(Self.chatKey(dateBack(i), "secretary")) }
        keys.append("status")
        if !full && undoWaiting { keys.append("undo") }
        if full {
            for i in 0..<n { keys.append(Self.chatKey(dateBack(i), "user")) }
            keys += ["notes:\(today)", Self.reportKey(today), Self.reportKey(dateBack(1)), "approvals", "decisions", "undo"]
        }
        var failure: Error?
        for rest in keys {
            do {
                guard let data = try await read(rest) else { continue }
                receive(rest, data.object != nil ? data : ["items": data])
            } catch {
                failure = error
            }
        }
        lastError = failure?.localizedDescription
        refreshing = false
        if failure == nil, !pending.isEmpty { await flushPending() }
        changed()
        if let q = queued {
            queued = nil
            await refresh(daysBack: q.days, full: q.full)
        }
    }

    // MARK: 画面を開いている間の見張り

    private var watchers = 0
    private var watchTask: Task<Void, Never>?
    private var watchDays = 1
    private var ticks = 0

    var watching: Bool { watchTask != nil }

    /// 画面を開いた時。最初に1回読み、あとは10秒ごとに読み直す（3回に1回は全部）。
    func startWatching(daysBack: Int = 1) {
        watchDays = daysBack
        watchers += 1
        guard watchTask == nil else { return }
        Task { await self.refresh(daysBack: self.watchDays) }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(SecretaryService.pollInterval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    private func tick() async {
        ticks += 1
        // 90秒の判定を進めるため、画面も描き直す。
        changed()
        await refresh(daysBack: watchDays, full: ticks % 3 == 0)
    }

    func stopWatching() {
        if watchers > 0 { watchers -= 1 }
        if watchers == 0 {
            watchTask?.cancel()
            watchTask = nil
            ticks = 0
        }
    }

    func setWatchDays(_ days: Int) {
        watchDays = days
        Task { await self.refresh(daysBack: days) }
    }
}

/// 通知の受け取り先（kv `secretary:ntfy`。サーバーの秘書が書く）。
struct SecretaryNtfy: Equatable, Sendable {
    var topic: String
    var server: URL

    init?(json: SecretaryJSON) {
        guard let topic = json["topic"]?.string, !topic.isEmpty, topic.count <= 64,
              topic.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        let s = json["server"]?.trimmedString ?? ""
        guard let server = URL(string: s.isEmpty ? "https://ntfy.sh" : s),
              let scheme = server.scheme, scheme == "https" || scheme == "http",
              let host = server.host, !host.isEmpty else { return nil }
        self.topic = topic
        self.server = server
    }

    /// ntfy アプリで購読するリンク（`ntfy://host/topic`）。
    var appURL: URL? {
        var c = URLComponents()
        c.scheme = "ntfy"
        c.host = server.host
        c.port = server.port
        c.path = "/\(topic)"
        return c.url
    }

    /// 購読先の URL（コピー用）。
    var subscribeURL: String {
        var c = URLComponents(url: server, resolvingAgainstBaseURL: false)
        c?.path = "/\(topic)"
        return c?.url?.absoluteString ?? ""
    }

    static let appStoreURL = URL(string: "https://apps.apple.com/app/ntfy/id1625396347")!
}
