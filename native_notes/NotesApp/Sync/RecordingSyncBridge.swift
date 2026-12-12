import Foundation

/// 録音（音声・情報）と、その文字起こし・要約を、家のサーバー経由で端末間にそろえる
/// （今のアプリの recording_sync.dart と同じキー・同じ形）。
///
/// - 録音の情報: kv `recording:{id}`（NoteRecording の Map）
/// - 文字起こし・要約: kv `recordingInsight:{id}`
/// - 音声ファイル: blob `recordings/{ファイル名}`。他の端末では、再生・文字起こしのときに取りに行く
///   （全部を先に取らない。今のアプリと同じ）。送るのも取るのもファイルのまま（メモリに全部は載せない）。
///
/// 送れなかったものは覚えておき（`rec:pending:{id}`）、つながったときに送り直す。
/// 音声を置いてから情報を書く（受け取った側が、まだ無い音声を取りに行かないように）。
@MainActor
final class RecordingSyncBridge {
    nonisolated static let recordingPrefix = "recording:"
    nonisolated static let insightPrefix = "recordingInsight:"
    /// 送れなかったときに、次に試すまでの間。
    nonisolated static let retryInterval: TimeInterval = 60

    nonisolated static func blobKey(_ recording: NoteRecording) -> String { "recordings/\(recording.fileName)" }

    let store: RecordingStore
    let state: HomeSyncStateStore
    private weak var engine: HomeSyncEngine?
    private var uploading = false
    private var lastFailure: Date?

    init(store: RecordingStore, state: HomeSyncStateStore) {
        self.store = store
        self.state = state
    }

    /// 送り待ちの録音があるか。
    var hasPending: Bool { !state.keys(withPrefix: "rec:pending:").isEmpty }

    // MARK: つなぐ・外す

    /// 録音の保存先の口と、同期エンジンの受け口をつなぐ。前からあった録音を送るのは `backfill()`（同期を始めた後に呼ぶ）。
    func attach(to engine: HomeSyncEngine) async {
        self.engine = engine
        store.onSaved = { [weak self] recording in self?.queue(recording) }
        store.onUpdated = { [weak self] recording in self?.updated(recording) }
        store.onDeleted = { [weak self] recording in self?.deleted(recording) }
        store.fetchRemoteFile = { recording, destination in
            // ほかのフォルダを指す名前は取らない。
            guard HomeSyncFiles.isSafeBlobKey(recording.fileName) else { return false }
            return await engine.downloadBlobFile(RecordingSyncBridge.blobKey(recording), to: destination)
        }
        store.onInsightStored = { id, insight in
            guard let value = SyncCodable.json(insight) else { return }
            let key = RecordingSyncBridge.insightPrefix + id
            Task { await engine.putKv(key, value) }
        }
        store.onInsightDeleted = { id in
            let key = RecordingSyncBridge.insightPrefix + id
            Task { await engine.putKv(key, nil) }
        }
        await engine.onKv(prefix: Self.recordingPrefix) { [weak self] id, value, _ in
            guard let bridge = self else { return }
            await bridge.receiveRecording(id: id, value: value)
        }
        await engine.onKv(prefix: Self.insightPrefix) { [weak self] id, value, record in
            guard let bridge = self else { return }
            let edited = Int(SyncJSON.int64(record["edited"]) ?? 0)
            await bridge.receiveInsight(id: id, value: value, edited: edited)
        }
    }

    /// 同期を止めたとき、口を外す。
    func detach() {
        engine = nil
        store.onSaved = nil
        store.onUpdated = nil
        store.onDeleted = nil
        store.fetchRemoteFile = nil
        store.onInsightStored = nil
        store.onInsightDeleted = nil
    }

    /// 同期を始める前からこの端末にあった録音・文字起こしも送る（今のアプリの _backfill）。
    func backfill() async {
        for recording in store.allRecordings() {
            if state.bool("rec:up:\(recording.id)") { continue }
            if store.hasFile(recording), let value = SyncCodable.json(recording) {
                state.set("rec:pending:\(recording.id)", value)
            }
        }
        if !state.bool("rec:insightsBackfilled"), let engine {
            for recording in store.allRecordings() {
                let insight = store.insight(id: recording.id)
                guard insight.hasTranscript, let value = SyncCodable.json(insight) else { continue }
                await engine.putKv(Self.insightPrefix + recording.id, value)
            }
            state.set("rec:insightsBackfilled", .bool(true))
        }
        await uploadPending(force: true)
    }

    // MARK: 送る

    private func queue(_ recording: NoteRecording) {
        guard let value = SyncCodable.json(recording) else { return }
        state.set("rec:pending:\(recording.id)", value)
        Task { await self.uploadPending(force: true) }
    }

    /// 名前を変えた（このアプリだけの操作）。送り済みなら情報だけを送り直す。まだなら送り待ちの中身を替える。
    private func updated(_ recording: NoteRecording) {
        guard let value = SyncCodable.json(recording) else { return }
        if state.value("rec:pending:\(recording.id)") != nil {
            state.set("rec:pending:\(recording.id)", value)
            return
        }
        guard let engine, state.bool("rec:up:\(recording.id)") else { return }
        let key = Self.recordingPrefix + recording.id
        Task { await engine.putKv(key, value) }
    }

    private func deleted(_ recording: NoteRecording) {
        state.set("rec:pending:\(recording.id)", nil)
        guard let engine else { return }
        let blob = Self.blobKey(recording)
        let key = Self.recordingPrefix + recording.id
        Task {
            await engine.putKv(key, nil)
            await engine.removeBlob(blob)
        }
    }

    /// まだ送れていない録音を送る（音声を置いてから情報を書く）。force でなければ、失敗の直後は待つ。
    func uploadPending(force: Bool = false) async {
        guard let engine, !uploading else { return }
        if !force, let last = lastFailure, Date().timeIntervalSince(last) < Self.retryInterval { return }
        uploading = true
        defer { uploading = false }
        for stateKey in state.keys(withPrefix: "rec:pending:") {
            guard let value = state.value(stateKey),
                  let recording = SyncCodable.decode(NoteRecording.self, from: value),
                  HomeSyncFiles.isSafeBlobKey(recording.fileName) else {
                state.set(stateKey, nil)
                continue
            }
            let url = store.fileURL(for: recording)
            guard FileManager.default.fileExists(atPath: url.path) else {
                // 消された・他の端末から来た録音は送らない。
                state.set(stateKey, nil)
                continue
            }
            guard await engine.uploadBlobFile(Self.blobKey(recording), from: url) else {
                // つながらない。少し後でまた試す。
                lastFailure = Date()
                return
            }
            // 送っている間に名前が変わっていれば、新しい中身を送る。
            let latest = state.value(stateKey) ?? value
            await engine.putKv(Self.recordingPrefix + recording.id, latest)
            state.set("rec:up:\(recording.id)", .bool(true))
            if state.value(stateKey) == latest { state.set(stateKey, nil) }
        }
        lastFailure = nil
    }

    // MARK: 受け取る

    /// 他の端末の録音（nil は「消された」）。音声は再生するときに取る。
    func receiveRecording(id: String, value: JSONValue?) {
        state.set("rec:up:\(id)", .bool(true))
        guard let value else {
            state.set("rec:pending:\(id)", nil)
            store.removeRemote(id: id)
            store.putRemoteInsight(id: id, nil)
            return
        }
        guard let recording = SyncCodable.decode(NoteRecording.self, from: value),
              HomeSyncFiles.isSafeBlobKey(recording.fileName) else { return }
        store.putRemote(recording)
    }

    /// 他の端末の文字起こし・要約（nil は削除）。手元の方が新しければ残す。
    func receiveInsight(id: String, value: JSONValue?, edited: Int) {
        let insight = value.flatMap { SyncCodable.decode(RecordingInsight.self, from: $0) }
        if value != nil && insight == nil { return }
        store.putRemoteInsight(id: id, insight, editedMilliseconds: edited)
    }
}
