import Foundation

/// ノートの PDF の背景（`pdf/<ノートid>.pdf` と、ページの id → PDF のページ番号の `pdf/<ノートid>.pages.json`）を、
/// 家のサーバー経由で端末間にそろえる。
///
/// 今のアプリは PDF をページの画像にして読み込むので、PDF の背景はこのアプリだけのもの。
/// サーバーの道具は今までと同じもの（blobs と kv）を使い、キーだけを足す:
/// - PDF: blob `pdf/<ノートid>.pdf`（ノートを作った時から変わらないので、1回だけ置く。ファイルのまま送る）
/// - 対応表: kv `pdfPages:<ノートid>` = `{"pages": {ページid: 番号}, "pdf": "pdf/<ノートid>.pdf"}`
///   （ページを複製すると増えるので、変わるたびに送る。新しいほうが残る）
///
/// 受け取った側は対応表をすぐ書き、PDF は、ノートを開いたとき・前もって保存の条件（Wi-Fi など）を満たしたときに取る。
/// 取れたら `onPDFArrived`（開いている編集画面が背景を読み直す）。
@MainActor
final class PDFBackgroundSyncBridge {
    nonisolated static let prefix = "pdfPages:"

    nonisolated static func blobKey(noteID: String) -> String { "pdf/\(noteID).pdf" }

    /// kv に入れる値。
    nonisolated static func kvValue(noteID: String, pages: [String: Int]) -> JSONValue {
        .object([
            "pages": .object(pages.mapValues { .number(Double($0)) }),
            "pdf": .string(blobKey(noteID: noteID)),
        ])
    }

    /// kv の値から対応表を読む（形が違えば nil。番号が数でない・負の行は飛ばす）。
    nonisolated static func pages(from value: JSONValue?) -> [String: Int]? {
        guard let pages = SyncJSON.object(SyncJSON.object(value)?["pages"]) else { return nil }
        var out: [String: Int] = [:]
        for (pageID, raw) in pages where !pageID.isEmpty {
            guard let n = SyncJSON.number(raw), n.isFinite, n >= 0, n == n.rounded(), n < 1_000_000 else { continue }
            out[pageID] = Int(n)
        }
        return out
    }

    let pdfDirectory: URL
    let notesDirectory: URL
    let state: HomeSyncStateStore
    /// PDF か対応表が届いて、手元のファイルが変わった（ノートの id）。
    var onPDFArrived: ((String) -> Void)?
    private weak var engine: HomeSyncEngine?
    private var pushing = false
    private var downloading: Set<String> = []
    /// つながらずに止まった時刻（少しの間は、保存のたびに大きな PDF を送り直さない）。
    private var lastFailure: Date?
    /// 送れなかった本（ノートの id → 理由と回数）。送れたら消す。
    private(set) var failures: [String: PDFSendFailure] = [:]
    /// サーバーが受け取らなかった本を、もう一度送るまでの間。大きすぎる本などは、何度送っても同じで通信だけ使うため
    /// （12/27: 上限の60MBより大きい本を、保存のたびに最初から送っていた）。
    static let refusedWait: TimeInterval = 24 * 3600
    /// 本人が「今すぐ同期」をした時は、これだけ空いていれば送ってみる。
    static let refusedWaitWhenAsked: TimeInterval = 10 * 60
    /// いま送っている本。
    private(set) var sending: String?
    /// サーバーに本当にあるかを、つないでから1度確かめた。
    private var confirmed = false
    private var retryTask: Task<Void, Never>?
    private var retries = 0
    /// つながらずに止まった後、開き直すのを待たずに、もう一度試すまでの間。
    static let retryBackoff = SyncBackoff(base: 60, maximum: 900)
    /// 続けて自動で試す回数（電池と通信量のため。アプリを開き直す・「今すぐ同期」で数え直す）。
    static let maxRetries = 5
    /// 自動でもう一度試してよいか（Wi-Fi など）。
    var mayRetry: () -> Bool = { true }
    var now: () -> Date = Date.init

    init(pdfDirectory: URL, notesDirectory: URL, state: HomeSyncStateStore) {
        self.pdfDirectory = pdfDirectory
        self.notesDirectory = notesDirectory
        self.state = state
    }

    // MARK: 手元のファイル

    func pdfURL(_ noteID: String) -> URL { DocumentStore.pdfFile(in: pdfDirectory, noteID: noteID) }
    func pageMapURL(_ noteID: String) -> URL { DocumentStore.pageMapFile(in: pdfDirectory, noteID: noteID) }

    func hasPDF(_ noteID: String) -> Bool {
        FileManager.default.fileExists(atPath: pdfURL(noteID).path)
    }

    /// PDF を持つノートの id（名前の順）。
    func noteIDsWithPDF() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pdfDirectory.path)) ?? []
        return names.filter { $0.hasSuffix(".pdf") }
            .map { String($0.dropLast(4)) }
            .filter { HomeSyncFiles.isSafeBlobKey($0) }
            .sorted()
    }

    private func noteJSON(_ noteID: String) -> JSONObject? {
        let url = notesDirectory.appendingPathComponent("\(noteID).json")
        return (try? Data(contentsOf: url)).flatMap(SyncJSON.decodeObject)
    }

    /// 同期するノートか（ノートがあり、「この端末だけ」でない）。
    private func isSyncedNote(_ noteID: String) -> Bool {
        guard let json = noteJSON(noteID) else { return false }
        return json["sync"] != .bool(false)
    }

    // MARK: つなぐ

    func attach(to engine: HomeSyncEngine) async {
        self.engine = engine
        await engine.onKv(prefix: Self.prefix) { [weak self] noteID, value, _ in
            guard let bridge = self else { return }
            await bridge.receive(noteID: noteID, value: value)
        }
    }

    func detach() {
        engine = nil
        retryTask?.cancel()
        retryTask = nil
    }

    // MARK: 送る

    /// 1冊分を送る（PDF がまだサーバーに無ければ置き、対応表が変わっていれば送る）。つながらなければ false。
    /// force でなければ、送れなかった直後（1分）は大きな PDF を送り直さない（保存のたびに呼ばれるため）。
    @discardableResult
    func push(noteID: String, force: Bool = false) async -> Bool {
        guard let engine, HomeSyncFiles.isSafeBlobKey(noteID), hasPDF(noteID), isSyncedNote(noteID) else { return true }
        let key = Self.blobKey(noteID: noteID)
        if !(await engine.isBlobOnServer(key)) {
            if !force {
                if let last = lastFailure, Date().timeIntervalSince(last) < 60 { return false }
                if failures[noteID]?.stopsAll == false || refusal(noteID) != nil { return false }
            }
            // 同じ本を二重に送らない（保存のたびに呼ばれるので、前の送信がまだ終わっていないことがある）。
            guard sending != noteID else { return false }
            let before = sending
            sending = noteID
            defer { sending = before }
            do {
                try await engine.putBlobFile(key, from: pdfURL(noteID))
                failures[noteID] = nil
                state.set(Self.refusedPrefix + noteID, nil)
            } catch {
                let failure = PDFSendFailure(error, times: (failures[noteID]?.times ?? 0) + 1)
                failures[noteID] = failure
                if failure.refused { remember(failure, noteID) }
                if failure.stopsAll { lastFailure = Date() }
                return false
            }
        }
        let pages = PDFPageMapFile.read(pageMapURL(noteID))
        guard !pages.isEmpty else { return true }
        let value = Self.kvValue(noteID: noteID, pages: pages)
        let fingerprint = jsonFingerprint(value)
        if state.string("pdfSent:\(noteID)") == fingerprint { return true }
        state.set("pdfSent:\(noteID)", .string(fingerprint))
        await engine.putKv(Self.prefix + noteID, value)
        return true
    }

    // MARK: 受け取らなかった本を覚えておく（アプリを開き直しても、同じ本をまた送らない）

    private static let refusedPrefix = "pdfRefused:"

    private func remember(_ failure: PDFSendFailure, _ noteID: String) {
        state.set(Self.refusedPrefix + noteID, .object([
            "bytes": .number(Double(fileSize(noteID))), "at": .number(now().timeIntervalSince1970), "reason": .string(failure.reason),
        ]))
    }

    /// 前に受け取ってもらえなかった理由と時刻（ファイルの大きさが変わっていたら、別のものなので nil）。
    private func refusal(_ noteID: String) -> (reason: String, at: Date)? {
        guard let row = SyncJSON.object(state.value(Self.refusedPrefix + noteID)),
              let bytes = SyncJSON.number(row["bytes"]), Int(bytes) == fileSize(noteID),
              let at = SyncJSON.number(row["at"]), let reason = SyncJSON.string(row["reason"]) else { return nil }
        return (reason, Date(timeIntervalSince1970: at))
    }

    /// 送る順: 前に失敗していない本から。同じなら小さい本から（送れない1冊・大きい1冊に、ほかの本をいつまでも待たせない）。
    nonisolated static func sendOrder(_ ids: [String], failures: [String: Int], size: (String) -> Int) -> [String] {
        ids.map { (id: $0, times: failures[$0] ?? 0, size: size($0)) }
            .sorted { ($0.times, $0.size, $0.id) < ($1.times, $1.size, $1.id) }
            .map(\.id)
    }

    private func fileSize(_ noteID: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: pdfURL(noteID).path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// PDF を持つノートを全部見て、まだ送っていない分を送る。force でなければ、つながらなかった直後は待つ。
    ///
    /// 1冊が断られても（大きすぎるなど）、ほかの本は送る。サーバーにつながらない時だけ、そこで止めて、
    /// 少し待ってからもう一度試す（前は、id の順でいつも同じ本から始め、1冊でも失敗すると残りを全部あきらめていた。
    /// もう一度試すのも、アプリを開き直した時だけだった）。
    /// - first: 先に送る本（「この本を送って」と頼まれた時。前に断られていても、もう一度送る）。
    /// - asked: 本人が「今すぐ同期」をした（前に断られた本も、少し間が空いていれば送ってみる）。
    func pushAll(force: Bool = false, first: String? = nil, asked: Bool = false) async {
        guard let engine, !pushing else { return }
        if !force, let last = lastFailure, Date().timeIntervalSince(last) < 60 { return }
        if force { retries = 0 }
        retryTask?.cancel()
        retryTask = nil
        pushing = true
        defer { pushing = false }
        let ids = noteIDsWithPDF()
        if force || !confirmed {
            // 「置いた」の印だけが残っていて、サーバーに無い本を見つける。
            confirmed = (try? await engine.confirmBlobsOnServer(ids.map { Self.blobKey(noteID: $0) })) != nil || confirmed
        }
        failures = failures.filter { ids.contains($0.key) }
        var order = Self.sendOrder(ids, failures: failures.mapValues(\.times), size: fileSize)
        if let first, let i = order.firstIndex(of: first) { order.insert(order.remove(at: i), at: 0) }
        for noteID in order {
            // 断られた本は、自動では何度も送らない。
            if noteID != first {
                if !force, failures[noteID]?.stopsAll == false { continue }
                if let refused = refusal(noteID),
                   now().timeIntervalSince(refused.at) < (asked ? Self.refusedWaitWhenAsked : Self.refusedWait),
                   !(await engine.isBlobOnServer(Self.blobKey(noteID: noteID))) { continue }
            }
            guard !(await push(noteID: noteID, force: true)), failures[noteID]?.stopsAll ?? true else { continue }
            lastFailure = Date()
            scheduleRetry()
            return
        }
        lastFailure = nil
        retries = 0
    }

    private func scheduleRetry() {
        guard retries < Self.maxRetries else { return }
        retries += 1
        let delay = Self.retryBackoff.delay(attempt: retries) + 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.mayRetry() else { return }
            self.retryTask = nil
            await self.pushAll()
        }
    }

    /// 送っている1冊が終わるまで待つ（アプリが裏へ回る時。待てる長さは iOS しだいなので、長くは待たない）。
    func waitForCurrentSend(seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while pushing, Date() < end { try? await Task.sleep(nanoseconds: 250_000_000) }
    }

    /// 本がどこまで送れているか。
    struct Progress: Equatable, Sendable {
        struct Book: Equatable, Sendable {
            var note: String
            var bytes: Int
            /// 前に送れなかった理由。
            var reason: String?
        }
        /// 同期する、PDF の本の数。
        var total = 0
        var onServer = 0
        var waiting: [Book] = []
        /// いま送っている本（ノートの id）。
        var sending: String?
        /// サーバーに聞いて確かめたか（false なら、この端末の印だけ）。
        var confirmed = false
    }

    func progress() async -> Progress {
        guard let engine else { return Progress() }
        let ids = noteIDsWithPDF().filter { isSyncedNote($0) }
        let keys = ids.map { Self.blobKey(noteID: $0) }
        var out = Progress(total: ids.count, sending: sending)
        var there: Set<String> = []
        if let found = try? await engine.confirmBlobsOnServer(keys) {
            there = found
            out.confirmed = true
        } else {
            for key in keys where await engine.isBlobOnServer(key) { there.insert(key) }
        }
        out.onServer = there.count
        out.waiting = ids.filter { !there.contains(Self.blobKey(noteID: $0)) }.map {
            Progress.Book(note: $0, bytes: fileSize($0), reason: failures[$0]?.reason ?? refusal($0)?.reason)
        }
        return out
    }

    /// ノートを消す前に呼ぶ（他の端末からも、サーバーからも PDF を消す）。PDF の無いノートは何もしない。
    func noteWillDelete(_ noteID: String) {
        guard let engine, HomeSyncFiles.isSafeBlobKey(noteID),
              hasPDF(noteID) || state.value("pdfSent:\(noteID)") != nil else { return }
        state.set("pdfSent:\(noteID)", nil)
        state.set("pdfWanted:\(noteID)", nil)
        state.set(Self.refusedPrefix + noteID, nil)
        let key = Self.prefix + noteID
        let blob = Self.blobKey(noteID: noteID)
        Task {
            await engine.putKv(key, nil)
            await engine.removeBlob(blob)
        }
    }

    // MARK: 受け取る

    /// 他の端末から届いた対応表（nil は「消された」）。
    func receive(noteID: String, value: JSONValue?) {
        guard HomeSyncFiles.isSafeBlobKey(noteID) else { return }
        guard let pages = Self.pages(from: value) else {
            // 消された。ノートももう無ければ、手元の PDF も片付ける（ノートがあるなら、ノートの削除が片付ける）。
            if value == nil && noteJSON(noteID) == nil {
                try? FileManager.default.removeItem(at: pdfURL(noteID))
                try? FileManager.default.removeItem(at: pageMapURL(noteID))
                state.set("pdfSent:\(noteID)", nil)
                state.set("pdfWanted:\(noteID)", nil)
            }
            return
        }
        // 同じものを送り返さないよう、届いた内容を「送り済み」にする。
        state.set("pdfSent:\(noteID)", .string(jsonFingerprint(Self.kvValue(noteID: noteID, pages: pages))))
        var changed = false
        if PDFPageMapFile.read(pageMapURL(noteID)) != pages, let data = try? JSONEncoder().encode(pages) {
            try? FileManager.default.createDirectory(at: pdfDirectory, withIntermediateDirectories: true)
            try? data.write(to: pageMapURL(noteID), options: .atomic)
            changed = true
        }
        if hasPDF(noteID) {
            if changed { onPDFArrived?(noteID) }
        } else {
            // PDF は後で取る（開いたとき・前もって保存のとき）。
            state.set("pdfWanted:\(noteID)", .bool(true))
        }
    }

    /// まだ取っていない PDF のノート。
    var wantedNoteIDs: [String] {
        state.keys(withPrefix: "pdfWanted:").map { String($0.dropFirst("pdfWanted:".count)) }
    }

    /// 手元に無ければ PDF を取る（対応表があるのに PDF が無いノートだけ）。取れたら true。
    @discardableResult
    func ensurePDF(noteID: String) async -> Bool {
        guard let engine, HomeSyncFiles.isSafeBlobKey(noteID) else { return false }
        if hasPDF(noteID) {
            state.set("pdfWanted:\(noteID)", nil)
            return true
        }
        guard state.bool("pdfWanted:\(noteID)") || !PDFPageMapFile.read(pageMapURL(noteID)).isEmpty,
              !downloading.contains(noteID) else { return false }
        downloading.insert(noteID)
        defer { downloading.remove(noteID) }
        try? FileManager.default.createDirectory(at: pdfDirectory, withIntermediateDirectories: true)
        guard await engine.downloadBlobFile(Self.blobKey(noteID: noteID), to: pdfURL(noteID)) else { return false }
        state.set("pdfWanted:\(noteID)", nil)
        onPDFArrived?(noteID)
        return true
    }

    /// まだ取っていない PDF を取る（1冊ごとに allowed を確かめる）。取れた数。
    @discardableResult
    func fetchWanted(allowed: () async -> Bool) async -> Int {
        var fetched = 0
        for noteID in wantedNoteIDs {
            guard await allowed() else { break }
            if await ensurePDF(noteID: noteID) { fetched += 1 }
        }
        return fetched
    }
}

/// PDF を1冊送れなかった理由。
struct PDFSendFailure: Equatable, Sendable {
    /// 日本語の短い理由（アドレス・合言葉は入れない）。
    var reason: String
    /// ほかの本も今は送れない（つながらない・合言葉が違うなど）。false なら、その本だけの問題。
    var stopsAll: Bool
    /// サーバーが、この本を受け取らないと答えた（同じものを送っても、また断られる）。
    var refused = false
    var times: Int

    init(reason: String, stopsAll: Bool, refused: Bool = false, times: Int = 1) {
        self.reason = reason
        self.stopsAll = stopsAll
        self.refused = refused
        self.times = times
    }

    /// 「… the maximum allowed file size is 62914560 bytes.」の上限（サーバーの決まった文）。
    static func limitBytes(in message: String) -> Int? {
        guard let range = message.range(of: "maximum allowed file size is ") else { return nil }
        return Int(message[range.upperBound...].prefix { $0.isASCII && $0.isNumber })
    }

    static func megabytes(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb < 10 ? String(format: "%.1fMB", mb) : "\(Int(mb.rounded(.up)))MB"
    }

    init(_ error: Error, times: Int = 1) {
        switch error as? HomeSyncError {
        case .server(_, let message)? where Self.limitBytes(in: message) != nil:
            self.init(reason: "サーバーの上限（\(Self.megabytes(Self.limitBytes(in: message)!))）より大きい", stopsAll: false, refused: true, times: times)
        case .server(let status, _)?:
            switch status {
            case 401, 403: self.init(reason: "合言葉が合わず、断られた（\(status)）", stopsAll: true, times: times)
            case 413: self.init(reason: "大きすぎて、サーバーに断られた（413）", stopsAll: false, refused: true, times: times)
            case 500...: self.init(reason: "サーバーの中でエラー（\(status)）", stopsAll: false, times: times)
            case 408, 429: self.init(reason: "サーバーが混んでいる（\(status)）", stopsAll: true, times: times)
            default: self.init(reason: "サーバーに断られた（\(status)）", stopsAll: false, refused: true, times: times)
            }
        case .timeout?: self.init(reason: "時間切れ", stopsAll: true, times: times)
        case .certificate?: self.init(reason: "サーバーの証明書を確かめられない", stopsAll: true, times: times)
        case .notConfigured?: self.init(reason: "同期の設定がまだ", stopsAll: true, times: times)
        case .unreachable?: self.init(reason: "サーバーにつながらない・途中で切れた", stopsAll: true, times: times)
        case nil:
            // 送る形のファイルを作れない（空きが足りないなど）。
            self.init(reason: error is CancellationError ? "途中で止まった" : "この端末で送る用意ができなかった",
                      stopsAll: error is CancellationError, times: times)
        }
    }
}
