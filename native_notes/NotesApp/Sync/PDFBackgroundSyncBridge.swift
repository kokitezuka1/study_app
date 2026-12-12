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
    private var lastFailure: Date?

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
    }

    // MARK: 送る

    /// 1冊分を送る（PDF がまだサーバーに無ければ置き、対応表が変わっていれば送る）。つながらなければ false。
    /// force でなければ、送れなかった直後（1分）は大きな PDF を送り直さない（保存のたびに呼ばれるため）。
    @discardableResult
    func push(noteID: String, force: Bool = false) async -> Bool {
        guard let engine, HomeSyncFiles.isSafeBlobKey(noteID), hasPDF(noteID), isSyncedNote(noteID) else { return true }
        let key = Self.blobKey(noteID: noteID)
        if !(await engine.isBlobOnServer(key)) {
            if !force, let last = lastFailure, Date().timeIntervalSince(last) < 60 { return false }
            guard await engine.uploadBlobFile(key, from: pdfURL(noteID)) else {
                lastFailure = Date()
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

    /// PDF を持つノートを全部見て、まだ送っていない分を送る。force でなければ、失敗の直後は待つ。
    func pushAll(force: Bool = false) async {
        guard engine != nil, !pushing else { return }
        if !force, let last = lastFailure, Date().timeIntervalSince(last) < 60 { return }
        pushing = true
        defer { pushing = false }
        for noteID in noteIDsWithPDF() {
            guard await push(noteID: noteID, force: true) else {
                lastFailure = Date()
                return
            }
        }
        lastFailure = nil
    }

    /// ノートを消す前に呼ぶ（他の端末からも、サーバーからも PDF を消す）。PDF の無いノートは何もしない。
    func noteWillDelete(_ noteID: String) {
        guard let engine, HomeSyncFiles.isSafeBlobKey(noteID),
              hasPDF(noteID) || state.value("pdfSent:\(noteID)") != nil else { return }
        state.set("pdfSent:\(noteID)", nil)
        state.set("pdfWanted:\(noteID)", nil)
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
