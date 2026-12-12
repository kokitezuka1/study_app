import Foundation

// フォルダ（今のアプリの「グループ」）をまたいで AI が作る4択問題（今のアプリの GroupQuizBatch・generateQuizForGroup）。
// 1冊のノートに属さないので、ノートの JSON ではなくアプリの置き場（GroupQuizStore）に持つ。
// 家のサーバーの kv `groupQuiz:{セットのid}` と同じ形（id・group・created・items）。消したときは削除の行。

/// フォルダの AI 問題のセット（GroupQuizBatch）。
struct GroupQuizBatch: Equatable, Identifiable, Sendable {
    var id: String
    /// フォルダの道筋（「英語/単語」）。
    var group: String
    var createdAt: Date
    var items: [AIQuizItem]
    var extra: [String: JSONValue] = [:]

    static let knownKeys: Set<String> = ["id", "group", "created", "items"]

    init(id: String = NoteID.make(), group: String, createdAt: Date = Date(), items: [AIQuizItem]) {
        self.id = id
        self.group = group
        self.createdAt = createdAt
        self.items = items
    }

    init?(json: JSONValue?) {
        guard let o = json?.objectValue, let id = o["id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        group = o["group"]?.stringValue ?? ""
        createdAt = AIStudyJSON.date(o["created"]) ?? Date()
        items = (o["items"]?.arrayValue ?? []).compactMap { AIQuizItem(json: $0) }
        extra = o.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var o = extra.filter { !Self.knownKeys.contains($0.key) }
        o["id"] = .string(id)
        o["group"] = .string(group)
        o["created"] = AIStudyJSON.dateValue(createdAt)
        o["items"] = .array(items.map(\.json))
        return .object(o)
    }

    /// 答えを記録する（今のアプリの _recordGroupAnswer と同じ）。その問題が無ければ false。
    @discardableResult
    mutating func record(itemID: String, correct: Bool, now: Date = Date()) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return false }
        items[index].record(correct: correct, now: now)
        return true
    }
}

/// フォルダの AI 問題の置き場（アプリで1つ）。
/// - 保存: Application Support/group-quizzes.json（`{セットのid: セット}`。今のアプリの Hive の箱 group_quizzes_v1 と同じ中身）。
/// - 同期: この端末で作った・答えた・消したセットを kv `groupQuiz:{id}` で送る（送り待ちはアプリを閉じても残す）。
///   届いたものはそのまま入れ替え、削除の行なら消す（今のアプリの putLocalGroupQuiz と同じ）。
@MainActor
final class GroupQuizStore {
    static let kvPrefix = "groupQuiz:"
    static let unsentKey = "groupQuizzesUnsent"
    /// 中身が変わった（object は置き場）。
    static let didChange = Notification.Name("PrintNoteGroupQuizzesDidChange")

    static let shared: GroupQuizStore = {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return GroupQuizStore(fileURL: base.appendingPathComponent("group-quizzes.json"))
    }()

    private let fileURL: URL
    private let defaults: UserDefaults
    private var all: [String: GroupQuizBatch] = [:]
    /// まだ送っていないセットの id。
    private(set) var pendingIDs: Set<String> = [] {
        didSet {
            if pendingIDs.isEmpty {
                defaults.removeObject(forKey: Self.unsentKey)
            } else {
                defaults.set(pendingIDs.sorted(), forKey: Self.unsentKey)
            }
        }
    }
    /// この端末で作った・答えた・消したときに呼ぶ（同期がつなぐ。届いた値では呼ばない）。
    var onLocalSave: (@MainActor () -> Void)?

    init(fileURL: URL, defaults: UserDefaults = .standard) {
        self.fileURL = fileURL
        self.defaults = defaults
        pendingIDs = Set(defaults.stringArray(forKey: Self.unsentKey) ?? [])
        if let data = try? Data(contentsOf: fileURL),
           let map = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue {
            for value in map.values {
                if let batch = GroupQuizBatch(json: value) { all[batch.id] = batch }
            }
        }
    }

    // MARK: 読む

    /// そのフォルダのセット（新しい順）。`includingSubfolders` なら中のフォルダの分も。
    func batches(group: String, includingSubfolders: Bool = false) -> [GroupQuizBatch] {
        all.values
            .filter { includingSubfolders ? FolderTree.isWithin($0.group, group) : $0.group == group }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func batch(id: String) -> GroupQuizBatch? { all[id] }

    var allBatches: [GroupQuizBatch] { all.values.sorted { $0.createdAt > $1.createdAt } }

    // MARK: 書く（この端末）

    func save(_ batch: GroupQuizBatch) {
        all[batch.id] = batch
        pendingIDs.insert(batch.id)
        persist()
        onLocalSave?()
    }

    func delete(id: String) {
        guard all.removeValue(forKey: id) != nil else { return }
        pendingIDs.insert(id)
        persist()
        onLocalSave?()
    }

    /// 答えを記録する。記録できたら新しいセットを返す。
    @discardableResult
    func recordAnswer(batchID: String, itemID: String, correct: Bool, now: Date = Date()) -> GroupQuizBatch? {
        guard var batch = all[batchID], batch.record(itemID: itemID, correct: correct, now: now) else { return nil }
        save(batch)
        return batch
    }

    // MARK: 同期

    /// kv `groupQuiz:{id}` を取り込む（key は頭を除いた id。value が nil なら削除）。
    /// この端末にまだ送っていない変更があれば、そちらを残す（あとで送る）。
    func applyKv(id: String, value: JSONValue?) {
        guard !id.isEmpty, !pendingIDs.contains(id) else { return }
        if let batch = GroupQuizBatch(json: value) {
            all[batch.id] = batch
        } else if value == nil || value == JSONValue.null {
            all.removeValue(forKey: id)
        } else {
            return
        }
        persist()
    }

    /// 送る分（キーと値。nil は削除の行）。
    func pendingKv() -> [(key: String, value: JSONValue?)] {
        pendingIDs.sorted().map { id in (key: Self.kvPrefix + id, value: all[id]?.json) }
    }

    func markSent() {
        pendingIDs = []
    }

    private func persist() {
        var map: [String: JSONValue] = [:]
        for (id, batch) in all { map[id] = batch.json }
        if let data = try? JSONEncoder().encode(JSONValue.object(map)) {
            try? data.write(to: fileURL, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

/// 1冊のノートの、問題の材料にするページ（苦手な付箋のあるページ）と、その絵の作り方。
struct GroupQuizSource: Sendable {
    var pages: [StudyPage]
    var imaging: any AIStudyPageImaging
}

enum GroupQuizGenerator {
    /// フォルダの中（中のフォルダも）のノート。ゴミ箱のノートは呼ぶ側が外して渡す。
    static func documents(in group: String, from documents: [StudyDocument]) -> [StudyDocument] {
        documents.filter { !$0.group.isEmpty && FolderTree.isWithin($0.group, group) }
    }

    /// 苦手な付箋のあるページを、ノートごとに集める（送る絵は全部で maxImages 枚まで）。
    @MainActor
    static func sources(for docs: [StudyDocument],
                        makeImaging: (StudyDocument) -> any AIStudyPageImaging) -> [GroupQuizSource] {
        var left = AIStudyRequest.maxImages
        var out: [GroupQuizSource] = []
        for doc in docs where left > 0 {
            let pages = Array(AIStudyPages.weakPages(doc).prefix(left))
            guard !pages.isEmpty else { continue }
            left -= pages.count
            out.append(GroupQuizSource(pages: pages, imaging: makeImaging(doc)))
        }
        return out
    }

    /// これまでの問題（フォルダのノートの AI 問題と、このフォルダの前のセット）。難しさの調整と、間違えた問題の材料に使う。
    static func history(docs: [StudyDocument], previous: [GroupQuizBatch]) -> [AIQuizItem] {
        docs.flatMap { AIStudyRecords.quizBatches($0).flatMap(\.items) } + previous.flatMap(\.items)
    }

    /// 依頼文（generateQuizForGroup と同じ）。
    static func prompt(group: String, hasImages: Bool, history: [AIQuizItem]) -> String {
        AIStudyPrompts.quizPrompt(
            intro: AIStudyPrompts.groupQuizIntro(group: group),
            hasImages: hasImages,
            weakItems: history.filter { $0.wrongCount > 0 },
            difficultyHint: AIStudyPrompts.difficultyHint(history)
        )
    }

    /// フォルダの苦手から4択問題（8問）を作る。材料が無ければ nothingToGenerate。
    static func generate(group: String, sources: [GroupQuizSource], history: [AIQuizItem],
                         transport: any AIStudyTransport, now: Date = Date()) async throws -> GroupQuizBatch {
        guard transport.isConfigured else { throw AIStudyError.notConfigured }
        let weakItems = history.filter { $0.wrongCount > 0 }
        guard !sources.isEmpty || !weakItems.isEmpty else { throw AIStudyError.nothingToGenerate }
        var images: [Data] = []
        for source in sources {
            images += await source.imaging.jpegs(for: source.pages)
        }
        images = Array(images.prefix(AIStudyRequest.maxImages))
        let text = try await transport.generate(AIStudyRequest(
            prompt: prompt(group: group, hasImages: !images.isEmpty, history: history),
            images: images, json: true, schema: AIStudyPrompts.quizSchema, model: .fast, timeout: 360
        ))
        let items = try AIStudyPrompts.parseQuiz(text, now: now)
        guard !items.isEmpty else { throw AIStudyError.unreadableAnswer }
        return GroupQuizBatch(group: group, createdAt: now, items: items)
    }
}
