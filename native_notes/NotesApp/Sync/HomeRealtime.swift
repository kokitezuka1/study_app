import Foundation

// 家のサーバー（PocketBase）の「変わったらすぐ知らせる」（realtime: GET /api/realtime の SSE）。
//
// 同期はふつうの PocketBase のコレクション（notes・pages・kv）を使っているので、PocketBase の realtime が
// そのまま使える（サーバーは変えない）。流れ:
// 1. GET /api/realtime（合言葉のヘッダー付き）で SSE をつなぐ。最初に `PB_CONNECT`（clientId）が届く。
// 2. POST /api/realtime に {clientId, subscriptions} を送り、notes・pages・kv の変更を受ける。
//    サーバーの規則が合言葉のヘッダーを見ている場合に備え、購読にも同じヘッダーを付ける
//    （PocketBase の購読の options.headers。古い版のために、付けない購読も一緒に送る）。
// 3. 変更が届いたら、同期エンジンに受信を急がせる（中身は使わない。いつもの受信が版と墓石で混ぜる）。
//
// 合言葉のヘッダーだけで realtime の規則まで通るかは、サーバーの設定しだいで確かめられないので、
// 設定の「すぐに受け取る」（最初はオフ）を入れた時だけ使う。つながらなくても、今までの見回りの受信で同期する。

/// SSE（text/event-stream）の1つの知らせ。
struct SSEEvent: Equatable, Sendable {
    var id: String?
    var event: String
    var data: String
}

/// SSE の本文を、届いた順に1バイトずつ読んで知らせに分ける（仕様の決まりのうち、使う分）。
/// - 行の終わりは \n・\r\n・\r のどれでもよい。空の行で1つの知らせが終わる。
/// - `:` で始まる行は注釈（読み飛ばす）。`名前: 値` の値の頭の空白1つは取る。
/// - data の行がいくつかあれば \n でつなぐ。data の無い知らせは出さない。event が無ければ "message"。
/// - id は次の知らせにも引き継ぐ（仕様の「最後の id」）。
struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var afterCR = false
    private var eventName = ""
    private var dataText = ""
    private var hasData = false
    private var lastID: String?
    private var atStart = true

    init() {}

    /// 1バイト読む。知らせが1つ終われば返す。
    mutating func feed(_ byte: UInt8) -> SSEEvent? {
        if afterCR {
            afterCR = false
            // \r\n の \n（行の終わりは \r で済んでいる）。
            if byte == 0x0A { return nil }
        }
        switch byte {
        case 0x0D:
            afterCR = true
            return endLine()
        case 0x0A:
            return endLine()
        default:
            line.append(byte)
            return nil
        }
    }

    /// まとめて読む。終わった知らせを順に返す。
    mutating func feed<S: Sequence>(contentsOf bytes: S) -> [SSEEvent] where S.Element == UInt8 {
        var events: [SSEEvent] = []
        for byte in bytes {
            if let event = feed(byte) { events.append(event) }
        }
        return events
    }

    private mutating func endLine() -> SSEEvent? {
        var bytes = line
        line.removeAll(keepingCapacity: true)
        // 本文の頭の BOM は捨てる。
        if atStart {
            atStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        }
        if bytes.isEmpty { return dispatch() }
        let text = String(decoding: bytes, as: UTF8.self)
        if text.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = text[...]
            value = ""
        }
        switch field {
        case "event":
            eventName = String(value)
        case "data":
            if hasData { dataText.append("\n") }
            dataText.append(contentsOf: value)
            hasData = true
        case "id":
            if !value.contains("\u{0}") { lastID = String(value) }
        default:
            break // retry など、使わない欄
        }
        return nil
    }

    private mutating func dispatch() -> SSEEvent? {
        defer {
            eventName = ""
            dataText = ""
            hasData = false
        }
        guard hasData else { return nil }
        return SSEEvent(id: lastID, event: eventName.isEmpty ? "message" : eventName, data: dataText)
    }
}

/// PocketBase の realtime から届いた知らせの意味。
enum HomeRealtimeMessage: Equatable, Sendable {
    /// つながった（この clientId で購読を送る）。
    case connected(clientID: String)
    /// 行が変わった。collection は notes・pages・kv、action は create・update・delete。
    case change(collection: String, action: String, noteID: String?, key: String?, device: String?)

    /// 購読の名前（`pages/*?options=…` など）から、コレクションの名前。
    static func collection(ofTopic topic: String) -> String {
        let withoutQuery = topic.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let name = withoutQuery.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return String(name)
    }

    /// SSE の知らせを読む。使わない知らせ・読めない知らせは nil。
    static func parse(_ event: SSEEvent) -> HomeRealtimeMessage? {
        let body = SyncJSON.decodeObject(Data(event.data.utf8))
        if event.event == "PB_CONNECT" {
            guard let id = SyncJSON.string(body?["clientId"]) ?? event.id, !id.isEmpty else { return nil }
            return .connected(clientID: id)
        }
        let name = Self.collection(ofTopic: event.event)
        guard HomeRealtimeTopics.collections.contains(name), let body else { return nil }
        let record = SyncJSON.object(body["record"])
        return .change(collection: name,
                       action: SyncJSON.string(body["action"]) ?? "",
                       noteID: SyncJSON.string(record?["note_id"]),
                       key: SyncJSON.string(record?["key"]),
                       device: SyncJSON.string(record?["device"]))
    }
}

/// 購読するもの。
enum HomeRealtimeTopics {
    static let collections = ["notes", "pages", "kv"]
    /// PocketBase の規則でのヘッダーの名前（小文字・- は _）。
    static let ruleHeaderName = "x_printnote_key"

    /// 購読の名前の一覧。新しい版（`notes/*`）と古い版（`notes`）、合言葉のヘッダー付きと無しを全部入れる
    /// （どれか合うものが届く。同じ変更が何度か届いても、受信は1回にまとめる）。
    static func topics(syncKey: String) -> [String] {
        let options: JSONObject = ["headers": .object([
            HomeSyncClient.keyHeader: .string(syncKey),
            ruleHeaderName: .string(syncKey),
        ])]
        let encoded = HomeSyncClient.encodeQuery(String(decoding: SyncJSON.encode(options), as: UTF8.self))
        var list: [String] = []
        for name in collections {
            list.append("\(name)/*?options=\(encoded)")
            list.append("\(name)?options=\(encoded)")
            list.append("\(name)/*")
            list.append(name)
        }
        return list
    }

    /// POST /api/realtime の本文。
    static func subscribeBody(clientID: String, syncKey: String) -> JSONObject {
        ["clientId": .string(clientID), "subscriptions": .array(topics(syncKey: syncKey).map { .string($0) })]
    }
}

/// SSE をつなぐ口（URLSessionHomeTransport。テストでは偽物）。
protocol HomeEventStreamTransport: Sendable {
    /// GET の応答を SSE として読み、知らせを順に流す。つながらない・切れた時はエラーで終わる。
    func eventStream(_ request: HomeHTTPRequest) -> AsyncThrowingStream<SSEEvent, Error>
}

/// realtime をつなぎ続け、変更が届いたら知らせる。切れたら少し待ってつなぎ直す。
actor HomeRealtimeClient {
    /// 何も届かないまま待つ長さ。PocketBase は5分ほど黙ったつなぎを切るので、それより少し長く。
    static let idleTimeout: TimeInterval = 330
    static let reconnectBackoff = SyncBackoff(base: 3, maximum: 120)

    typealias SendRequest = @Sendable (HomeHTTPRequest) async throws -> HomeHTTPResponse

    private let stream: HomeEventStreamTransport
    private let send: SendRequest
    private let syncKey: String
    private let onChange: @Sendable (HomeRealtimeMessage) async -> Void
    private let onConnected: @Sendable (Bool) async -> Void
    private var task: Task<Void, Never>?

    init(stream: HomeEventStreamTransport, send: @escaping SendRequest, syncKey: String,
         onChange: @escaping @Sendable (HomeRealtimeMessage) async -> Void,
         onConnected: @escaping @Sendable (Bool) async -> Void) {
        self.stream = stream
        self.send = send
        self.syncKey = syncKey
        self.onChange = onChange
        self.onConnected = onConnected
    }

    /// つなぎ始める（もう始めていれば何もしない）。
    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.run()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            let subscribed = await connectOnce()
            await onConnected(false)
            if Task.isCancelled { return }
            // 購読まで済んでいた（ふつうに切れた）なら、すぐにつなぎ直す。だめなら少しずつ長く待つ。
            failures = subscribed ? 1 : failures + 1
            let delay = Self.reconnectBackoff.delay(attempt: failures)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    /// 1回つなぐ。購読まで済んだら true（その後に切れても true）。
    private func connectOnce() async -> Bool {
        let request = HomeHTTPRequest(method: "GET", path: "/api/realtime",
                                      headers: [HomeSyncClient.keyHeader: syncKey,
                                                "Accept": "text/event-stream",
                                                "Cache-Control": "no-cache"],
                                      timeout: Self.idleTimeout)
        var subscribed = false
        do {
            for try await event in stream.eventStream(request) {
                if Task.isCancelled { break }
                guard let message = HomeRealtimeMessage.parse(event) else { continue }
                switch message {
                case .connected(let clientID):
                    try await subscribe(clientID)
                    subscribed = true
                    await onConnected(true)
                case .change:
                    if subscribed { await onChange(message) }
                }
            }
        } catch {
            // 切れた・つながらない: 呼んだ側が待ってつなぎ直す。
        }
        return subscribed
    }

    private func subscribe(_ clientID: String) async throws {
        var request = HomeHTTPRequest(method: "POST", path: "/api/realtime",
                                      headers: [HomeSyncClient.keyHeader: syncKey], timeout: 30)
        request.body = SyncJSON.encode(HomeRealtimeTopics.subscribeBody(clientID: clientID, syncKey: syncKey))
        request.contentType = "application/json"
        let response = try await send(request)
        guard response.ok else {
            throw HomeSyncError.server(status: response.status, message: "realtime の購読に失敗しました(\(response.status))")
        }
    }
}
