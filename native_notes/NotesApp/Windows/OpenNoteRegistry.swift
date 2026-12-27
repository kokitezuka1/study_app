import Foundation

extension Notification.Name {
    /// 編集画面の外（本棚の移動・お気に入り・名前の変更など）がノートのファイルを書き換えた。
    /// userInfo["noteID"] に id。開いている編集画面は、ファイルから読み直す（古い版で上書きしないため）。
    static let noteFileDidChangeOutsideEditor = Notification.Name("NoteFileDidChangeOutsideEditor")
}

/// 開いているノートの、ウインドウをまたいだ1つの版（iPad の別ウインドウで同じノートを開いた時のため）。
///
/// - 編集画面は開く時に `OpenNoteSession` を作り、ここに登録する（弱い参照。画面が消えれば外れる）。
/// - 保存は必ず `commit` を通す。ほかの画面が先に書いていたら、ページごとに合わせてから保存する
///   （古い版で上書きして、もう一方のウインドウの線を消さないため）。
/// - 書いたら、同じノートを開いているほかの画面に知らせる（その画面は最新の版を読み直す）。
/// - 同じノートを開いている画面が無くなったら、その版は捨てる（中身は DocumentStore にある）。
@MainActor
final class OpenNoteRegistry {
    static let shared = OpenNoteRegistry()

    private final class WeakSession {
        weak var session: OpenNoteSession?
        init(_ session: OpenNoteSession) { self.session = session }
    }

    private struct Entry {
        /// いちばん新しい版（どの画面も、保存するとこれが変わる）。
        var latest: StudyDocument
        /// 版の番号（書くたびに1つ増える）。
        var version: Int
        var sessions: [WeakSession]
        /// 編集画面の外（秘書の命令）が最後に書いた版の番号。これより古い画面は、部品ごとに合わせてから書く。
        var outsideVersion: Int?
    }

    private var entries: [String: Entry] = [:]

    init() {}

    // MARK: 調べる

    /// このノートを開いている画面の数。
    func openCount(of noteID: String) -> Int {
        prune(noteID)
        return entries[noteID]?.sessions.count ?? 0
    }

    /// 開いているノートの id。
    var openNoteIDs: Set<String> {
        for id in Array(entries.keys) { prune(id) }
        return Set(entries.keys)
    }

    /// いちばん新しい版（開いていなければ nil）。
    func latest(of noteID: String) -> StudyDocument? {
        prune(noteID)
        return entries[noteID]?.latest
    }

    func version(of noteID: String) -> Int? {
        prune(noteID)
        return entries[noteID]?.version
    }

    // MARK: 開く・書く

    /// 画面が開いた。ほかの画面が既に開いていれば、その最新の版と番号を返す（開いた画面はその版から始める）。
    fileprivate func register(_ session: OpenNoteSession, document: StudyDocument) -> (StudyDocument, Int) {
        let id = document.id
        prune(id)
        if var entry = entries[id] {
            entry.sessions.append(WeakSession(session))
            entries[id] = entry
            return (entry.latest, entry.version)
        }
        entries[id] = Entry(latest: document, version: 0, sessions: [WeakSession(session)])
        return (document, 0)
    }

    fileprivate func unregister(_ session: OpenNoteSession) {
        let id = session.noteID
        guard var entry = entries[id] else { return }
        entry.sessions.removeAll { $0.session == nil || $0.session === session }
        entries[id] = entry.sessions.isEmpty ? nil : entry
    }

    /// 画面の版を書く。`baseVersion` はその画面が最後に合わせた版。
    /// 間にほかの画面が書いていれば、`base`（その画面が最後に合わせた中身）をもとにページごとに合わせる。
    /// 戻り値: 保存する版、その番号、合わせたか（合わせたなら、画面は戻り値の版を読み直す）。
    fileprivate func commit(
        _ local: StudyDocument, base: StudyDocument, baseVersion: Int, from session: OpenNoteSession
    ) -> (document: StudyDocument, version: Int, merged: Bool) {
        let id = local.id
        prune(id)
        guard var entry = entries[id] else {
            // 登録が外れていた（ノートを消した後など）: そのまま返す。
            return (local, baseVersion, false)
        }
        let merged = entry.version != baseVersion
        let behindOutside = entry.outsideVersion.map { baseVersion < $0 } ?? false
        let result = merged
            ? OpenNoteMerge.merge(base: base, local: local, remote: entry.latest, byElement: behindOutside)
            : local
        entry.latest = result
        entry.version += 1
        entries[id] = entry
        notifyOthers(of: id, except: session)
        return (result, entry.version, merged)
    }

    /// 編集画面の外（秘書の命令）が、いちばん新しい版の上に変更を重ねてファイルに書いた。
    /// 開いている画面は、読み直すまでの保存でも、この版と部品ごとに合わせて書く（`commit`）。
    func noteWrittenOutside(_ document: StudyDocument) {
        prune(document.id)
        guard var entry = entries[document.id] else { return }
        entry.latest = document
        entry.version += 1
        entry.outsideVersion = entry.version
        entries[document.id] = entry
    }

    fileprivate func isBehindOutside(_ noteID: String, baseVersion: Int) -> Bool {
        guard let outside = entries[noteID]?.outsideVersion else { return false }
        return baseVersion < outside
    }

    /// ノートを消した: 開いている版を捨てる。
    func forget(_ noteID: String) {
        entries[noteID] = nil
    }

    private func notifyOthers(of noteID: String, except session: OpenNoteSession?) {
        let others = (entries[noteID]?.sessions ?? []).compactMap(\.session).filter { $0 !== session }
        for other in others { other.otherWindowDidChange() }
    }

    /// 消えた画面を外す。誰も開いていなければ版も捨てる。
    private func prune(_ noteID: String) {
        guard var entry = entries[noteID] else { return }
        entry.sessions.removeAll { $0.session == nil }
        entries[noteID] = entry.sessions.isEmpty ? nil : entry
    }
}

/// どのノートが編集画面で開いているか。同期（画面の外で動く）が、どこからでも見られるように別に持つ。
final class OpenNoteCounter: @unchecked Sendable {
    static let shared = OpenNoteCounter()

    final class Token: Sendable {
        private let noteID: String
        private let counter: OpenNoteCounter
        fileprivate init(_ noteID: String, _ counter: OpenNoteCounter) {
            self.noteID = noteID
            self.counter = counter
        }
        deinit { counter.change(noteID, by: -1) }
    }

    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    init() {}

    func open(_ noteID: String) -> Token {
        change(noteID, by: 1)
        return Token(noteID, self)
    }

    func isOpen(_ noteID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return counts[noteID] != nil
    }

    private func change(_ noteID: String, by n: Int) {
        lock.lock()
        defer { lock.unlock() }
        let count = (counts[noteID] ?? 0) + n
        counts[noteID] = count > 0 ? count : nil
    }
}

/// 編集画面1つぶんの、開いているノートとのつながり（画面が持つ）。
@MainActor
final class OpenNoteSession {
    let noteID: String
    private let registry: OpenNoteRegistry
    /// この画面が最後に合わせた中身（ページごとに合わせる時のもと）。
    private var base: StudyDocument
    private var baseVersion: Int
    private var closed = false
    /// この画面がある間だけ持つ札（画面が消えると、勝手に外れる）。
    private var token: OpenNoteCounter.Token?
    /// ほかの画面が同じノートを書いた時（画面は `adoptLatest()` で読み直す）。
    var onOtherWindowChange: (@MainActor () -> Void)?

    /// 開く。`document` は画面が読んだ版。ほかの画面が既に開いていれば、その最新の版を `document` に返す。
    init(document: StudyDocument, registry: OpenNoteRegistry = .shared) {
        noteID = document.id
        self.registry = registry
        base = document
        baseVersion = 0
        let (latest, version) = registry.register(self, document: document)
        base = latest
        baseVersion = version
        token = OpenNoteCounter.shared.open(document.id)
    }

    /// 開いた時の版（ほかの画面が先に開いていれば、その最新）。
    var document: StudyDocument { base }

    /// 画面の今の版を書く。保存するべき版を返す（ほかの画面の変更と合わせた版のこともある）。
    /// 合わせた時は、少し後で `onOtherWindowChange` を呼ぶ（画面が合わせた版を読み直す）。
    func commit(_ local: StudyDocument) -> StudyDocument {
        guard !closed else { return local }
        let result = registry.commit(local, base: base, baseVersion: baseVersion, from: self)
        // 次に合わせる時のもとは「この画面が出した版」（合わせた版を読み直すまでの変更も、正しく合わせるため）。
        // 合わせた時は、読み直すまで番号を合わせない（その間の変更も、必ず合わせてから書く）。
        base = local
        baseVersion = result.merged ? -1 : result.version
        if result.merged { scheduleOtherWindowChange() }
        return result.document
    }

    /// 秘書の命令が書いた変更を、この画面がまだ受け取っていないか。
    var isBehindOutside: Bool { !closed && registry.isBehindOutside(noteID, baseVersion: baseVersion) }

    /// いちばん新しい版を受け取る（この画面はこれを表示する）。開いていなければ nil。
    func adoptLatest() -> StudyDocument? {
        guard !closed, let latest = registry.latest(of: noteID), let version = registry.version(of: noteID) else { return nil }
        base = latest
        baseVersion = version
        return latest
    }

    /// 閉じる（ノートを消した時など）。これより後の `commit` は何もしない。
    func close() {
        guard !closed else { return }
        closed = true
        token = nil
        registry.unregister(self)
    }

    fileprivate func otherWindowDidChange() {
        scheduleOtherWindowChange()
    }

    private var changeScheduled = false

    /// 同じ1回の処理の中で何度書かれても、読み直しは1回にまとめる。
    private func scheduleOtherWindowChange() {
        guard !changeScheduled else { return }
        changeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.changeScheduled = false
            guard !self.closed else { return }
            self.onOtherWindowChange?()
        }
    }
}

/// 2つの画面の変更を、ページごとに合わせる（3方向: もと・こちら・あちら）。
/// - 片方だけが変えたもの（ページ・題名・項目）は、変えた方を取る。
/// - 両方が同じページを変えた時は、こちら（いま書いた画面）を取る。
/// - ページの並びは、並びを変えた方を取り、もう一方が足したページは前のページの後ろに入れる。
enum OpenNoteMerge {
    /// - byElement: 両方が同じページを変えた時、こちらを丸ごと取るのではなく、部品（線・文字・付箋・画像）ごとに合わせる。
    nonisolated static func merge(base: StudyDocument, local: StudyDocument, remote: StudyDocument,
                                  byElement: Bool = false) -> StudyDocument {
        var result = local
        result.title = pick(base.title, local.title, remote.title)
        result.subject = pick(base.subject, local.subject, remote.subject)
        result.group = pick(base.group, local.group, remote.group)
        result.syncEnabled = pick(base.syncEnabled, local.syncEnabled, remote.syncEnabled)
        result.createdAt = remote.createdAt
        result.updatedAt = max(local.updatedAt, remote.updatedAt)
        result.extra = mergeExtra(base: base.extra, local: local.extra, remote: remote.extra)
        result.pages = mergePages(base: base.pages, local: local.pages, remote: remote.pages, byElement: byElement)
        return result
    }

    /// こちらが変えていればこちら、そうでなければあちら。
    nonisolated static func pick<T: Equatable>(_ base: T, _ local: T, _ remote: T) -> T {
        local != base ? local : remote
    }

    nonisolated static func mergeExtra(
        base: [String: FlutterJSON], local: [String: FlutterJSON], remote: [String: FlutterJSON]
    ) -> [String: FlutterJSON] {
        var result: [String: FlutterJSON] = [:]
        for key in Set(base.keys).union(local.keys).union(remote.keys) {
            let value = local[key] != base[key] ? local[key] : remote[key]
            if let value { result[key] = value }
        }
        return result
    }

    /// 両方が変えた1ページを、部品ごとに合わせる。同じ部品を両方が変えた時は、こちらを取る。
    nonisolated static func mergePage(base: StudyPage, local: StudyPage, remote: StudyPage) -> StudyPage {
        var page = local
        page.imageKey = pick(base.imageKey, local.imageKey, remote.imageKey)
        if local.imageWidth == base.imageWidth, local.imageHeight == base.imageHeight {
            page.imageWidth = remote.imageWidth
            page.imageHeight = remote.imageHeight
        }
        page.extra = mergeExtra(base: base.extra, local: local.extra, remote: remote.extra)
        page.strokes = mergeItems(base: base.strokes, local: local.strokes, remote: remote.strokes)
        page.textNotes = mergeItems(base: base.textNotes, local: local.textNotes, remote: remote.textNotes)
        page.stickers = mergeItems(base: base.stickers, local: local.stickers, remote: remote.stickers)
        page.imageNotes = mergeItems(base: base.imageNotes, local: local.imageNotes, remote: remote.imageNotes)
        return page
    }

    /// 部品の一覧の3方向の合わせ。並びはこちらのもの。あちらだけが足した部品は、あちらでの前の部品の後ろに入れる。
    /// 片方が消して、もう片方が変えた部品は残す。
    nonisolated static func mergeItems<T: Identifiable & Equatable>(base: [T], local: [T], remote: [T]) -> [T] where T.ID == String {
        if remote == base { return local }
        if local == base { return remote }
        let b = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let l = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let r = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [T] = []
        for item in local {
            if let other = r[item.id] {
                out.append(item == b[item.id] ? other : item)
            } else if b[item.id] == nil || item != b[item.id] {
                out.append(item)
            }
        }
        var previous: String?
        for item in remote {
            defer { previous = item.id }
            guard l[item.id] == nil, b[item.id] == nil || item != b[item.id] else { continue }
            let at = previous.flatMap { p in out.firstIndex { $0.id == p }.map { $0 + 1 } } ?? (previous == nil ? 0 : out.count)
            out.insert(item, at: at)
        }
        return out
    }

    nonisolated static func mergePages(base: [StudyPage], local: [StudyPage], remote: [StudyPage],
                                       byElement: Bool = false) -> [StudyPage] {
        let baseByID = dictionary(base)
        let localByID = dictionary(local)
        let remoteByID = dictionary(remote)

        // ページごとの中身（nil は「消えた」）。
        func resolved(_ id: String) -> StudyPage? {
            let b = baseByID[id], l = localByID[id], r = remoteByID[id]
            if l == b { return r }
            if r == b { return l }
            // 両方が変えた: 部品ごとに合わせるか、こちらを取る（こちらが消して、あちらが変えた時は、あちらを残す）。
            if byElement, let b, let l, let r { return mergePage(base: b, local: l, remote: r) }
            return l ?? r
        }

        let baseOrder = base.map(\.id)
        let localOrder = local.map(\.id)
        let remoteOrder = remote.map(\.id)
        // 並びを変えた方を軸にする（両方変えたなら、こちら）。
        let primary = localOrder != baseOrder || remoteOrder == baseOrder ? localOrder : remoteOrder
        let secondary = primary == localOrder ? remoteOrder : localOrder

        var ids: [String] = []
        var seen: Set<String> = []
        for id in primary where !seen.contains(id) && resolved(id) != nil {
            ids.append(id)
            seen.insert(id)
        }
        // もう一方にしか無いページ（足したページ）を、その前のページの後ろに入れる。
        var previous: String?
        for id in secondary {
            defer { previous = id }
            guard !seen.contains(id), resolved(id) != nil else { continue }
            let at = previous.flatMap { p in ids.firstIndex(of: p).map { $0 + 1 } } ?? (previous == nil ? 0 : ids.count)
            ids.insert(id, at: at)
            seen.insert(id)
        }
        return ids.compactMap { resolved($0) }
    }

    nonisolated private static func dictionary(_ pages: [StudyPage]) -> [String: StudyPage] {
        Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
