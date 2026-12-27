import XCTest
@testable import PrintNoteNotes

/// 長文の「わからない」の印（Reading/ReadingMark.swift・ReadingMarkSync.swift）。
@MainActor
final class ReadingMarkTests: XCTestCase {
    static let body = """
    The generals were alarmed. In the years that followed, commanders on both sides took care to prevent a repeat. "Nobody won," said Mr. Smith.

    They met in No-Man's Land. It didn’t last.
    """

    private func at(_ text: String) -> Int { (Self.body as NSString).range(of: text).location }
    private func text(_ r: NSRange?) -> String? { r.map { (Self.body as NSString).substring(with: $0) } }

    // MARK: 範囲

    func testDragSnapsToWholeWords() {
        // 「ook ca」をなぞっても「took care」になる。向きが逆でも同じ。
        let a = at("took") + 1, b = at("care") + 1
        XCTAssertEqual(text(ReadingMarkText.snap(from: a, to: b, in: Self.body)), "took care")
        XCTAssertEqual(text(ReadingMarkText.snap(from: b, to: a, in: Self.body)), "took care")
        // 端の空白・句読点は入れない。
        XCTAssertEqual(text(ReadingMarkText.snap(from: at("alarmed"), to: at(" In the"), in: Self.body)), "alarmed")
    }

    func testWordKeepsApostropheAndHyphen() {
        XCTAssertEqual(text(ReadingMarkText.word(at: at("Man's"), in: Self.body)), "No-Man's")
        XCTAssertEqual(text(ReadingMarkText.word(at: at("didn’t") + 5, in: Self.body)), "didn’t")
        XCTAssertEqual(text(ReadingMarkText.word(at: at("Nobody"), in: Self.body)), "Nobody", "引用符は入れない")
        XCTAssertEqual(text(ReadingMarkText.word(at: at(" were"), in: Self.body)), "generals", "空白の上なら隣の語")
    }

    func testDragStaysInsideTheParagraphAndTheText() {
        let r = ReadingMarkText.snap(from: at("Smith"), to: at("They met"), in: Self.body)
        XCTAssertEqual(text(r), "Smith")
        XCTAssertEqual(text(ReadingMarkText.snap(from: at("last"), to: 99_999, in: Self.body)), "last")
        XCTAssertNil(ReadingMarkText.snap(from: 0, to: 0, in: ""))
        XCTAssertNil(ReadingMarkText.word(at: 1, in: "\n\n\n"))
    }

    func testSentenceAroundTheMark() {
        func sentence(_ t: String) -> String { ReadingMarkText.sentence(around: (Self.body as NSString).range(of: t), in: Self.body) }
        XCTAssertEqual(sentence("took care to"), "In the years that followed, commanders on both sides took care to prevent a repeat.")
        XCTAssertEqual(sentence("alarmed"), "The generals were alarmed.")
        XCTAssertEqual(sentence("Smith"), "\"Nobody won,\" said Mr. Smith.", "Mr. で切らない")
        XCTAssertEqual(sentence("last"), "It didn’t last.")
    }

    // MARK: 読み書き・混ぜ方

    private func mark(_ id: String, _ t: String, edited: Int64 = 1, comment: String = "") -> ReadingMark {
        var m = ReadingMark(id: id, no: "(1) 長文", range: (Self.body as NSString).range(of: t), body: Self.body,
                            now: Date(millis: edited))
        m.comment = comment
        return m
    }

    func testJSONRoundTripAndDeletedKeepsNoText() {
        var m = mark("m1", "took care to", comment: "take care と違う？")
        m.kind = ReadingMark.kinds[1]
        XCTAssertEqual(ReadingMark(json: m.json), m)
        m.deleted = true
        XCTAssertNil(m.json["text"])
        XCTAssertNil(m.json["comment"])
        XCTAssertEqual(ReadingMark(json: m.json)?.deleted, true)
        XCTAssertNil(ReadingMark(json: .object(["text": .string("x")])))
    }

    func testMergeTakesTheNewerAndIsTheSameEitherWay() {
        let old = mark("m1", "took", comment: "古い"), new = mark("m1", "took", edited: 5, comment: "新しい")
        let other = mark("m2", "alarmed")
        XCTAssertEqual(ReadingMark.merge([old, other], [new]).map(\.comment), ["", "新しい"])
        var gone = new
        gone.deleted = true
        let same = mark("m1", "took", edited: 5, comment: "別")
        for (a, b) in [(new, gone), (new, same), (old, new)] {
            XCTAssertEqual(ReadingMark.merge([a], [b]), ReadingMark.merge([b], [a]))
            let once = ReadingMark.merge([a], [b])
            XCTAssertEqual(ReadingMark.list(ReadingMark.json(once)), once, "保存して読み直しても変わらない")
        }
        XCTAssertEqual(ReadingMark.merge([new], [gone]).first?.deleted, true)
    }

    func testRangeFollowsTheTextWhenThePassageChanges() {
        let m = mark("m1", "took care to")
        XCTAssertEqual(m.range(in: Self.body), m.range)
        XCTAssertEqual(m.range(in: "They took care to hide.")?.location, 5)
        XCTAssertNil(m.range(in: "Another passage."))
    }

    // MARK: 送る

    private func row(_ content: JSONObject = [:]) -> JSONObject {
        var c = content
        c["items"] = .array([.object(["no": .string("(1) 長文"), "type": .string("en2ja"), "prompt": .string(Self.body)])])
        return ["assignment_id": .string("a1"), "kind": .string("english"), "status": .string("new"), "content": .object(c)]
    }

    private func makeService(_ server: FakeHomeServer, _ record: JSONObject, connected: Bool = true) -> AssignmentService {
        let api = HomeSyncAssignmentServer(api: server, device: "dT", aiSettings: { AIServerSettings() },
                                           makeAITransport: { _ in FakeAITransport([]) })
        let service = AssignmentService(store: InMemoryAgendaKVStore(),
                                        remote: connected ? ReadingMarkTestRemote(server: api) : OfflineAgendaRemote(),
                                        now: { Date(timeIntervalSince1970: 1_700_000_000) })
        var r = record
        r["id"] = .string("r1")
        service.replaceAll(records: [.object(r)])
        return service
    }

    private func content(_ server: FakeHomeServer) async -> JSONObject {
        await server.record("assignments", "r1")?["content"]?.objectValue ?? [:]
    }

    func testMarksAreWrittenBesideThePassage() async {
        let server = FakeHomeServer()
        await server.putRaw("assignments", "r1", row())
        let service = makeService(server, row())
        let sync = ReadingMarkSync(service: service)
        let book = ReadingMarkBook(sync: sync, assignmentID: "a1")
        let m = book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "took care to"), body: Self.body)
        book.setReason(m.id, kind: "熟語・言い回し", comment: " take care と違う？ ")
        XCTAssertTrue(book.pending)
        await sync.sendAll()
        XCTAssertFalse(book.pending)
        let c = await content(server)
        let sent = c[ReadingMark.contentKey]?.arrayValue?.first
        XCTAssertEqual(sent?["text"], .string("took care to"))
        XCTAssertEqual(sent?["kind"], .string("熟語・言い回し"))
        XCTAssertEqual(sent?["comment"], .string("take care と違う？"))
        XCTAssertEqual(sent?["sentence"]?.stringValue?.hasPrefix("In the years"), true)
        XCTAssertNotNil(c["items"], "長文はそのまま")
        let status = await server.record("assignments", "r1")?["status"]
        XCTAssertEqual(status, .string("new"), "印を付けただけでは、取り組みの状態を変えない")
        let writes = await server.writes
        await sync.sendAll()
        let after = await server.writes
        XCTAssertEqual(after, writes, "送るものが無ければ書かない")
    }

    func testOfflineMarksStayAndGoWhenConnected() async {
        let server = FakeHomeServer()
        await server.putRaw("assignments", "r1", row())
        let service = makeService(server, row(), connected: false)
        let sync = ReadingMarkSync(service: service)
        let book = ReadingMarkBook(sync: sync, assignmentID: "a1")
        book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "alarmed"), body: Self.body)
        await sync.sendAll()
        XCTAssertTrue(book.pending)
        XCTAssertEqual(book.marks(no: "(1) 長文").count, 1)

        // アプリを開き直しても残っている。つながったら送る。
        let api = HomeSyncAssignmentServer(api: server, device: "dT", aiSettings: { AIServerSettings() }, makeAITransport: { _ in FakeAITransport([]) })
        service.remote = ReadingMarkTestRemote(server: api)
        let again = ReadingMarkSync(service: service)
        await again.sendAll()
        XCTAssertFalse(again.isPending("a1"))
        let c = await content(server)
        XCTAssertEqual(c[ReadingMark.contentKey]?.arrayValue?.count, 1)
    }

    func testMarksAndAnswersFromAnotherDeviceSurvive() async {
        let server = FakeHomeServer()
        let theirs = mark("other", "alarmed", comment: "iPhone で付けた")
        await server.putRaw("assignments", "r1", row([
            ReadingMark.contentKey: ReadingMark.json([theirs]),
            "typed_answers": .array([.object(["no": .string("(1) 長文"), "text": .string("2 4 1")])]),
        ]))
        // この端末の一覧は古い（印も答えも無い）。
        let service = makeService(server, row())
        let sync = ReadingMarkSync(service: service)
        let book = ReadingMarkBook(sync: sync, assignmentID: "a1")
        book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "repeat"), body: Self.body)
        await sync.sendAll()
        let c = await content(server)
        XCTAssertEqual(ReadingMark.list(c[ReadingMark.contentKey]).map(\.text), ["alarmed", "repeat"])
        XCTAssertEqual(c["typed_answers"]?.arrayValue?.count, 1, "提出した答えを消さない")
        XCTAssertEqual(book.marks(no: "(1) 長文").map(\.text), ["alarmed", "repeat"], "この端末にも出る")
    }

    func testSubmittingKeepsMarksAndAnswersWhateverTheOrder() async throws {
        let server = FakeHomeServer()
        await server.putRaw("assignments", "r1", row())
        let service = makeService(server, row())
        let sync = ReadingMarkSync(service: service)
        let book = ReadingMarkBook(sync: sync, assignmentID: "a1")
        let a = try XCTUnwrap(service.assignment(id: "a1"))
        book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "alarmed"), body: Self.body)
        async let sending: Void = sync.sendAll()
        async let submitted = sync.submit("a1", fallback: a, answers: ["(1) 長文": "2 3 1"])
        _ = try await (sending, submitted)
        // 提出の後にも付けられる。
        book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "repeat"), body: Self.body)
        await sync.sendAll()
        let c = await content(server)
        XCTAssertEqual(ReadingMark.list(c[ReadingMark.contentKey]).map(\.text), ["alarmed", "repeat"])
        XCTAssertEqual(c["typed_answers"]?.arrayValue?.first?["text"], .string("2 3 1"))
        let status = await server.record("assignments", "r1")?["status"]
        XCTAssertEqual(status, .string("submitted"))
    }

    /// 印を送る途中（読んでから書くまでの間）に提出しても、答えが消えない。
    func testSubmittingWhileMarksAreBeingSentKeepsTheAnswer() async throws {
        let server = FakeHomeServer()
        await server.putRaw("assignments", "r1", row())
        let service = makeService(server, row())
        let api = HomeSyncAssignmentServer(api: server, device: "dT", aiSettings: { AIServerSettings() }, makeAITransport: { _ in FakeAITransport([]) })
        service.remote = ReadingMarkTestRemote(server: SlowReadServer(inner: api))
        let sync = ReadingMarkSync(service: service)
        let book = ReadingMarkBook(sync: sync, assignmentID: "a1")
        let a = try XCTUnwrap(service.assignment(id: "a1"))
        book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "alarmed"), body: Self.body)
        let sending = Task { await sync.sendAll() }
        try await Task.sleep(nanoseconds: 20_000_000)
        try await sync.submit("a1", fallback: a, answers: ["(1) 長文": "2 3 1"])
        await sending.value
        let c = await content(server)
        XCTAssertEqual(c["typed_answers"]?.arrayValue?.first?["text"], .string("2 3 1"))
        XCTAssertEqual(ReadingMark.list(c[ReadingMark.contentKey]).map(\.text), ["alarmed"])
    }

    func testRemovedMarkStaysRemoved() async {
        let server = FakeHomeServer()
        await server.putRaw("assignments", "r1", row())
        let service = makeService(server, row())
        let sync = ReadingMarkSync(service: service)
        let book = ReadingMarkBook(sync: sync, assignmentID: "a1")
        let m = book.add(no: "(1) 長文", range: (Self.body as NSString).range(of: "alarmed"), body: Self.body)
        await sync.sendAll()
        book.remove(m)
        await sync.sendAll()
        XCTAssertTrue(book.marks(no: "(1) 長文").isEmpty)
        let c = await content(server)
        XCTAssertEqual(c[ReadingMark.contentKey]?.arrayValue?.first?["deleted"], .bool(true))
        XCTAssertNil(c[ReadingMark.contentKey]?.arrayValue?.first?["text"])
    }

    func testOverlappingMarkGrowsAndKeepsTheReason() {
        let service = AssignmentService(store: InMemoryAgendaKVStore())
        let book = ReadingMarkBook(sync: ReadingMarkSync(service: service), assignmentID: "a1")
        func add(_ t: String) -> ReadingMark { book.add(no: "n", range: (Self.body as NSString).range(of: t), body: Self.body) }
        let first = add("took")
        book.setReason(first.id, kind: "単語の意味", comment: "過去形？")
        _ = add("prevent")
        let grown = add("took care to prevent")
        XCTAssertEqual(grown.id, first.id)
        XCTAssertEqual(book.marks(no: "n").map(\.text), ["took care to prevent"])
        XCTAssertEqual(book.marks(no: "n").first?.reasonLine, "単語の意味: 過去形？")
        _ = add("care")
        XCTAssertEqual(book.marks(no: "n").map(\.text), ["took care to prevent"], "中をなぞっても縮まない")
    }
}

/// 1回目に読んだ時だけ、返すまでが遅いサーバー（後から頼んだ仕事に追い越される）。
private actor SlowReadServer: AssignmentServer, ReadingMarkServer {
    let inner: HomeSyncAssignmentServer
    private var reads = 0
    init(inner: HomeSyncAssignmentServer) { self.inner = inner }
    nonisolated var device: String { inner.device }
    func assignmentContent(recordID: String) async throws -> JSONObject? {
        reads += 1
        let wait: UInt64 = reads == 1 ? 300_000_000 : 10_000_000
        let content = try await inner.assignmentContent(recordID: recordID)
        try await Task.sleep(nanoseconds: wait)
        return content
    }
    func patchAssignment(recordID: String, _ data: JSONObject) async throws -> JSONValue { try await inner.patchAssignment(recordID: recordID, data) }
    func downloadBlob(_ key: String) async throws -> Data? { nil }
    func uploadBlob(_ key: String, _ data: Data) async throws {}
    func requestGrading() async {}
}

private struct ReadingMarkTestRemote: AgendaRemote {
    let server: any AssignmentServer
    var isConnected: Bool { true }
    var assignmentServer: (any AssignmentServer)? { server }
    var problemBoxServer: (any ProblemBoxServer)? { nil }
    func getKV(_ key: String) async throws -> JSONValue? { nil }
    func putKV(_ key: String, _ value: JSONValue) async throws {}
    func listAssignments() async throws -> [JSONValue] { [] }
    func startAgendaJob(date: String, request: String) async throws -> String { "" }
    func agendaJobStatus(_ job: String) async throws -> JSONValue { .null }
}
