import Foundation

// 長文の印を、端末の中に残し、家のサーバーの長文の行へ送る。
// - 付けたらすぐ端末の中（予定まわりの保存 agenda/kv.json の `readingMarks:<問題の id>`）に残す。つながっていなくても付けられる。
// - 送る時は、サーバーの今の行を読み直して印だけを混ぜて書く（ほかの端末の印・提出した答えを消さない）。
// - 提出も同じ列に並べる。送っている途中の古い中身が、提出した答えを上書きしないようにするため。

/// 印を送るのに要る口（問題の行の今の中身を読む）。
protocol ReadingMarkServer: Sendable {
    func assignmentContent(recordID: String) async throws -> JSONObject?
}

extension HomeSyncAssignmentServer: ReadingMarkServer {
    func assignmentContent(recordID: String) async throws -> JSONObject? {
        guard !recordID.isEmpty, let row = try await api.get(Self.collection, recordID), row["deleted"] != .bool(true) else { return nil }
        return row["content"]?.objectValue ?? [:]
    }
}

@MainActor
final class ReadingMarkSync {
    static let keyPrefix = "readingMarks:"

    private let service: AssignmentService
    private var tail: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var sendingAll = false

    init(service: AssignmentService) {
        self.service = service
        // 一覧を読み直した時（つながった時）に、送り残しを送る。
        _ = NotificationCenter.default.addObserver(forName: .agendaDataChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.sendAll() }
        }
    }

    private func local(_ id: String) -> [ReadingMark] { ReadingMark.list(service.store.value(Self.keyPrefix + id)) }
    private func remote(_ id: String) -> [ReadingMark] {
        ReadingMark.list(service.assignment(id: id)?.content[ReadingMark.contentKey])
    }

    /// 印（消したものも含む）。端末の中のものと、サーバーから届いたものを合わせる。
    func all(_ id: String) -> [ReadingMark] { ReadingMark.merge(local(id), remote(id)) }

    /// まだ送っていない印があるか。
    func isPending(_ id: String) -> Bool { all(id) != remote(id) }

    /// 印を足す・変える・消す。端末の中にすぐ残し、少し待ってまとめて送る。
    func put(_ mark: ReadingMark, in id: String) {
        service.store.set(ReadingMark.json(ReadingMark.merge(all(id), [mark])), for: Self.keyPrefix + id)
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await self?.sendAll()
        }
    }

    /// 送り残しを全部送る（つながっていなければ、次の機会に送る）。
    func sendAll() async {
        guard !sendingAll, service.canSubmit else { return }
        sendingAll = true
        defer { sendingAll = false }
        for key in service.store.allKeys where key.hasPrefix(Self.keyPrefix) {
            let id = String(key.dropFirst(Self.keyPrefix.count))
            guard service.assignment(id: id) != nil, isPending(id) else { continue }
            // 1つ送れなければ、ほかも送れないことが多いので、そこでやめる。
            guard (try? await serial({ try await self.send(id) })) != nil else { return }
        }
    }

    /// 長文の答えを提出する。先に印を送り終えてから、答えを書く。
    @discardableResult
    func submit(_ id: String, fallback: Assignment, answers: [String: String]) async throws -> Assignment {
        try await serial {
            if self.isPending(id) { try? await self.send(id) }
            return try await self.service.submitTyped(self.service.assignment(id: id) ?? fallback, answers: answers)
        }
    }

    private func send(_ id: String) async throws {
        guard let assignment = service.assignment(id: id), let server = service.remote.assignmentServer as? any ReadingMarkServer else {
            throw AgendaServerError.notConnected
        }
        guard var content = try await server.assignmentContent(recordID: assignment.recordId) else {
            throw AgendaServerError("問題がサーバーに見つかりませんでした")
        }
        let there = ReadingMark.list(content[ReadingMark.contentKey])
        let merged = ReadingMark.merge(all(id), there)
        content[ReadingMark.contentKey] = ReadingMark.json(merged)
        if merged == there {
            // もう送ってあった。手元の一覧だけ新しくする。
            var fresh = service.assignment(id: id) ?? assignment
            fresh.content = content
            service.apply(fresh)
        } else {
            try await service.patch(assignment, ["content": .object(content)])
        }
    }

    /// 前の仕事が終わってから始める。
    private func serial<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let before = tail
        let task = Task { @MainActor in
            await before?.value
            return try await work()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }
}

/// 長文の画面から見た、1つの問題の印。
@MainActor
final class ReadingMarkBook {
    private let sync: ReadingMarkSync
    private let assignmentID: String
    private let now: () -> Date

    init(sync: ReadingMarkSync, assignmentID: String, now: @escaping () -> Date = Date.init) {
        self.sync = sync
        self.assignmentID = assignmentID
        self.now = now
    }

    var pending: Bool { sync.isPending(assignmentID) }

    func marks(no: String) -> [ReadingMark] { sync.all(assignmentID).filter { !$0.deleted && $0.no == no } }

    /// なぞった所に印を付ける。前の印と重なったら、新しく作らずその印を広げる（理由は残す）。
    @discardableResult
    func add(no: String, range: NSRange, body: String) -> ReadingMark {
        var union = range
        var touched: [ReadingMark] = []
        for mark in marks(no: no) {
            guard let r = mark.range(in: body), NSIntersectionRange(r, range).length > 0 else { continue }
            touched.append(mark)
            union = NSUnionRange(union, r)
        }
        var mark = ReadingMark(no: no, range: union, body: body, now: now())
        if let keep = touched.first(where: \.hasReason) ?? touched.first {
            mark.id = keep.id
            mark.at = keep.at
            mark.edited = max(mark.edited, keep.edited + 1)
            mark.kind = keep.kind
            mark.comment = touched.map(\.comment).filter { !$0.isEmpty }.joined(separator: " / ")
            for other in touched where other.id != keep.id { remove(other) }
        }
        sync.put(mark, in: assignmentID)
        return mark
    }

    /// 理由を書く。
    func setReason(_ id: String, kind: String, comment: String) {
        guard var mark = sync.all(assignmentID).first(where: { $0.id == id && !$0.deleted }) else { return }
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mark.kind != kind || mark.comment != comment else { return }
        mark.kind = kind
        mark.comment = comment
        mark.edited = max(now().millis, mark.edited + 1)
        sync.put(mark, in: assignmentID)
    }

    func remove(_ mark: ReadingMark) {
        var gone = mark
        gone.deleted = true
        gone.edited = max(now().millis, mark.edited + 1)
        sync.put(gone, in: assignmentID)
    }

    /// 画面を閉じる時など、待たずに送る。
    func sendNow() { Task { [sync] in await sync.sendAll() } }
}
