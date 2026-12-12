import Foundation

/// 録音の一覧と音声ファイル、文字起こし・要約の保存先。
///
/// - 音声: `Documents/recordings/<ファイル名>`（今のアプリと同じ場所・同じ名前）。
/// - 一覧: `Documents/recordings/note_recordings.json`（Hive の箱 `note_recordings` と同じ形:
///   `{ ノートの id: [録音の Map, …] }`）。
/// - 文字起こし・要約: `Documents/recordings/recording_insights.json`（箱 `recording_insights` と同じ形:
///   `{ 録音の id: RecordingInsight の Map }`）。
///
/// 家のサーバーとの同期は `Sync/RecordingSyncBridge.swift` が下の口（onSaved など）につなぐ。
@MainActor
final class RecordingStore {
    /// 一覧・文字起こしが変わった（録音・削除・名前の変更・他の端末から届いた）。
    static let didChange = Notification.Name("RecordingStoreDidChange")

    let directory: URL
    private let indexURL: URL
    private let insightsURL: URL
    private let writeQueue = DispatchQueue(label: "notes.recordings.write", qos: .utility)
    private var index: [String: [NoteRecording]] = [:]
    private var insights: [String: RecordingInsight] = [:]

    // MARK: 同期の段がつなぐ口（今のアプリの NoteRecorder.onSaved などと同じ）

    /// 録音を保存した（音声と情報を送る）。
    var onSaved: ((NoteRecording) -> Void)?
    /// 名前を変えた（情報だけを送り直す。音声は変わらない）。
    var onUpdated: ((NoteRecording) -> Void)?
    /// 録音を消した。
    var onDeleted: ((NoteRecording) -> Void)?
    /// 手元に音声が無いとき、家のサーバーから取ってくる。
    var fetchRemote: (@MainActor (NoteRecording) async throws -> Data?)?
    /// 手元に音声が無いとき、家のサーバーから取って destination に直接書く（大きな音声をメモリに載せない）。
    /// 取れたら true。fetchRemote より先に使う。
    var fetchRemoteFile: (@MainActor (NoteRecording, URL) async -> Bool)?
    /// 文字起こし・要約を保存・削除した。
    var onInsightStored: ((String, RecordingInsight) -> Void)?
    var onInsightDeleted: ((String) -> Void)?

    // MARK: 作る

    private static var sharedStore: RecordingStore?

    /// アプリ全体で1つの保存先（Documents/recordings）。
    static var shared: RecordingStore {
        if let store = sharedStore { return store }
        let base = (try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let store = RecordingStore(directory: base.appendingPathComponent("recordings", isDirectory: true))
        sharedStore = store
        return store
    }

    init(directory: URL) {
        self.directory = directory
        indexURL = directory.appendingPathComponent("note_recordings.json")
        insightsURL = directory.appendingPathComponent("recording_insights.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        index = Self.readIndex(indexURL)
        insights = Self.readInsights(insightsURL)
    }

    // MARK: 読む

    /// そのノートの録音（新しい順）。
    func recordings(docID: String) -> [NoteRecording] {
        (index[docID] ?? []).sorted { $0.startedAt > $1.startedAt }
    }

    /// この端末にあるすべての録音。
    func allRecordings() -> [NoteRecording] {
        index.keys.sorted().flatMap { recordings(docID: $0) }
    }

    func recording(id: String) -> NoteRecording? {
        for list in index.values {
            if let found = list.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    func fileURL(for recording: NoteRecording) -> URL {
        fileURL(fileName: recording.fileName)
    }

    func fileURL(fileName: String) -> URL {
        directory.appendingPathComponent(fileName)
    }

    func hasFile(_ recording: NoteRecording) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: recording).path)
    }

    /// 再生・文字起こしのための音声の場所。手元に無ければ家のサーバーから取る（同期がつないでいれば）。
    func ensureLocalFile(_ recording: NoteRecording) async throws -> URL {
        let url = fileURL(for: recording)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if let fetchFile = fetchRemoteFile, await fetchFile(recording, url),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        guard let fetch = fetchRemote, let data = try await fetch(recording), !data.isEmpty else {
            throw RecordingStoreError.fileMissing
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: 書く

    /// 録り終えた録音を一覧の先頭に加える。
    func add(_ recording: NoteRecording) {
        var list = index[recording.docID] ?? []
        list.removeAll { $0.id == recording.id }
        list.insert(recording, at: 0)
        index[recording.docID] = list
        saveIndex()
        onSaved?(recording)
    }

    /// 外で作った音声（読み込んだファイルなど）を、このノートの録音に加える。
    @discardableResult
    func addExternal(
        docID: String,
        data: Data,
        fileExtension: String,
        title: String,
        duration: TimeInterval,
        pageIndex: Int = 0,
        now: Date = Date()
    ) throws -> NoteRecording {
        let fileName = NoteRecording.makeFileName(docID: docID, startedAt: now, fileExtension: fileExtension)
        try data.write(to: fileURL(fileName: fileName), options: .atomic)
        let saved = NoteRecording(
            id: NoteRecording.makeID(startedAt: now),
            docID: docID,
            fileName: fileName,
            startedAt: now,
            durationMilliseconds: Int((duration * 1000).rounded()),
            pageIndex: pageIndex,
            title: title
        )
        add(saved)
        return saved
    }

    /// 名前を変える。空なら名前を外す（日付で表す）。
    @discardableResult
    func rename(id: String, to title: String?) -> NoteRecording? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle = (trimmed?.isEmpty ?? true) ? nil : trimmed
        for (docID, list) in index {
            guard let i = list.firstIndex(where: { $0.id == id }) else { continue }
            var updated = list
            guard updated[i].title != newTitle else { return updated[i] }
            updated[i].title = newTitle
            index[docID] = updated
            saveIndex()
            onUpdated?(updated[i])
            return updated[i]
        }
        return nil
    }

    /// 録音を消す（音声ファイル・文字起こしも）。
    func delete(_ recording: NoteRecording) {
        try? FileManager.default.removeItem(at: fileURL(for: recording))
        var list = index[recording.docID] ?? []
        list.removeAll { $0.id == recording.id }
        index[recording.docID] = list.isEmpty ? nil : list
        saveIndex()
        onDeleted?(recording)
        deleteInsight(id: recording.id)
    }

    /// ノートを消したとき、そのノートの録音をすべて消す。
    func deleteAll(docID: String) {
        for recording in recordings(docID: docID) {
            delete(recording)
        }
    }

    /// 他の端末の録音を一覧に入れる（同じ id なら置き換える）。音声は再生するときに取る。
    func putRemote(_ recording: NoteRecording) {
        var list = index[recording.docID] ?? []
        list.removeAll { $0.id == recording.id }
        list.append(recording)
        list.sort { $0.startedAt > $1.startedAt }
        index[recording.docID] = list
        saveIndex()
    }

    /// 他の端末で消された録音を、この端末からも消す。
    func removeRemote(id: String) {
        var changed = false
        for (docID, list) in index {
            guard let target = list.first(where: { $0.id == id }) else { continue }
            try? FileManager.default.removeItem(at: fileURL(for: target))
            let rest = list.filter { $0.id != id }
            index[docID] = rest.isEmpty ? nil : rest
            changed = true
        }
        if changed { saveIndex() }
    }

    // MARK: 文字起こし・要約

    func insight(id: String) -> RecordingInsight {
        insights[id] ?? RecordingInsight()
    }

    func storeInsight(id: String, _ insight: RecordingInsight) {
        insights[id] = insight
        saveInsights()
        onInsightStored?(id, insight)
    }

    func deleteInsight(id: String) {
        guard insights.removeValue(forKey: id) != nil else { return }
        saveInsights()
        onInsightDeleted?(id)
    }

    /// 他の端末の文字起こし・要約を取り込む（nil は削除）。手元の方が新しければ残す。
    func putRemoteInsight(id: String, _ insight: RecordingInsight?, editedMilliseconds: Int = 0) {
        guard let insight else {
            if insights.removeValue(forKey: id) != nil { saveInsights() }
            return
        }
        guard RecordingInsight.shouldAcceptRemote(local: self.insight(id: id), remoteEditedMilliseconds: editedMilliseconds) else { return }
        insights[id] = insight
        saveInsights()
    }

    // MARK: ファイル

    /// 書きかけの保存を書き終えるまで待つ（テストと、裏へ回る前）。
    func flush() {
        writeQueue.sync {}
    }

    private func saveIndex() {
        let snapshot = index
        write(snapshot, to: indexURL)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func saveInsights() {
        let snapshot = insights
        write(snapshot, to: insightsURL)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        writeQueue.async {
            try? data.write(to: url, options: .atomic)
        }
    }

    nonisolated static func readIndex(_ url: URL) -> [String: [NoteRecording]] {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: [LenientRecording]].self, from: data) else { return [:] }
        var result: [String: [NoteRecording]] = [:]
        for (docID, list) in raw {
            let items = list.compactMap(\.value)
            if !items.isEmpty { result[docID] = items }
        }
        return result
    }

    nonisolated static func readInsights(_ url: URL) -> [String: RecordingInsight] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: RecordingInsight].self, from: data)) ?? [:]
    }
}

enum RecordingStoreError: LocalizedError {
    case fileMissing

    var errorDescription: String? {
        switch self {
        case .fileMissing:
            return "録音ファイルが見つかりません。家のサーバーにつながるか確かめてください"
        }
    }
}
