import XCTest
@testable import PrintNoteNotes

/// 問題を解く・提出する（Agenda/AssignmentWork.swift）と、小さな秘書の窓・クイックアクションの中身。
@MainActor
final class AssignmentWorkTests: XCTestCase {
    // MARK: キーボードで答える題

    func testSplitProblemsByHeadingsAndCarriesHeadingsMissingFromAnswers() {
        let problems = """
        # 英語 小テスト対策
        やり方: 答えを書く。

        ## 本文
        Tom went to the park.

        ## 問1 【空所】
        (  ) に入る語は？

        ### 補足
        ヒント

        ## 問2
        和訳しなさい。
        """
        let answers = "## 問1\nwent\n## 問 2\nトムは公園へ行った。"
        let split = Assignment.splitProblems(problems, answers: answers)
        XCTAssertEqual(split.items.map(\.no), ["問1 【空所】", "問2"])
        XCTAssertTrue(split.items[0].prompt.hasPrefix("【本文】"), "解答に無い見出しは、すぐ下の題に付ける")
        XCTAssertTrue(split.items[0].prompt.contains("Tom went to the park."))
        XCTAssertTrue(split.items[0].prompt.contains("ヒント"), "### は見出しにしない")
        XCTAssertTrue(split.intro.contains("やり方"))

        let noAnswers = Assignment.splitProblems(problems)
        XCTAssertEqual(noAnswers.items.map(\.no), ["本文", "問1 【空所】", "問2"])
    }

    func testSplitProblemsWithoutHeadingsIsOneItem() {
        let split = Assignment.splitProblems("次の文を訳しなさい。\nI am a student.")
        XCTAssertEqual(split.items.map(\.no), ["答え"])
        XCTAssertEqual(split.intro, "")
        XCTAssertTrue(Assignment.splitProblems("  \n").items.isEmpty)
    }

    func testQuestionKey() {
        XCTAssertEqual(Assignment.questionKey("問12 【長文の空所】"), "問12")
        XCTAssertEqual(Assignment.questionKey("問 3"), "問3")
        XCTAssertEqual(Assignment.questionKey(" 本文 "), "本文")
    }

    func testKeyboardSuited() {
        var english = Assignment(assignmentId: "a", kind: "daily", subject: "英語")
        english.content = ["problems_markdown": .string("## 問1\n訳す")]
        XCTAssertTrue(english.keyboardSuited)
        XCTAssertEqual(english.typedItems.map(\.no), ["問1"])

        var math = english
        math.subject = "数学Ⅱ"
        XCTAssertFalse(math.keyboardSuited)
        XCTAssertTrue(math.typedItems.isEmpty)

        var pdf = english
        pdf.problemKey = "assignments/a/problem.pdf"
        XCTAssertFalse(pdf.keyboardSuited, "本の PDF の問題は手書き")

        var selfGrade = english
        selfGrade.content["self_grade"] = .bool(true)
        XCTAssertFalse(selfGrade.keyboardSuited)

        var review = Assignment(assignmentId: "r", kind: "review", subject: "まとめ")
        review.content = ["problems_markdown": .string("## 1.（英語・文法）\n...\n## 2.（化学・mol）\n...")]
        XCTAssertFalse(review.keyboardSuited, "理科を含む復習ノートは手書き")
        review.content = ["problems_markdown": .string("## 1.（英語・文法）\n...\n## 2.（古文・助動詞）\n...")]
        XCTAssertTrue(review.keyboardSuited)
    }

    func testTranslationAndEnglishItems() {
        var translation = Assignment(assignmentId: "t", kind: "translation", subject: "英語")
        translation.content = ["items": .array([
            .object(["no": .number(1), "en": .string("I like apples.")]),
            .object(["no": .string("2"), "en": .string("He runs.")]),
            .object(["no": .number(3)]),
        ])]
        XCTAssertEqual(translation.typedItems.map(\.no), ["1", "2"])
        XCTAssertEqual(translation.typedItems.first?.prompt, "I like apples.")
        XCTAssertTrue(translation.opensTyped)

        var english = Assignment(assignmentId: "e", kind: "english", subject: "英語")
        english.content = ["items": .array([
            .object(["no": .number(1), "prompt": .string("将来の夢"), "type": .string("free"), "words": .number(80),
                     "note": .string("理由を2つ"), "answer": .string("見せない")]),
        ])]
        let item = english.typedItems.first
        XCTAssertEqual(item?.englishType, "free")
        XCTAssertEqual(item?.words, 80)
        XCTAssertEqual(item?.note, "理由を2つ")
        english.status = "graded"
        XCTAssertFalse(english.opensTyped, "採点済みはキーボードの画面を開かない")
    }

    func testTypedContentKeepsOtherContentAndOrdersByItems() {
        var a = Assignment(assignmentId: "t", kind: "translation")
        a.content = ["items": .array([
            .object(["no": .number(1), "en": .string("A")]),
            .object(["no": .number(2), "en": .string("B")]),
        ]), "goal_id": .string("g1")]
        let content = AssignmentSubmission.typedContent(a, answers: ["2": " びー ", "1": "えー"])
        XCTAssertEqual(content["goal_id"], .string("g1"))
        XCTAssertEqual(content["typed_answers"], .array([
            .object(["no": .string("1"), "text": .string("えー")]),
            .object(["no": .string("2"), "text": .string("びー")]),
        ]))

        let patch = AssignmentSubmission.typedPatch(a, answers: [:], at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(patch["status"], .string("submitted"))
        XCTAssertEqual(patch["answer_keys"], .array([]))
        XCTAssertEqual(patch["submitted_at"], .string(AgendaTime.utcISO(Date(timeIntervalSince1970: 0))))
    }

    func testPageKey() {
        XCTAssertEqual(AssignmentSubmission.pageKey(assignmentID: "a1", stamp: 1_700_000_000_000, pageIndex: 0),
                       "assignments/a1/submit-1700000000000/p01.png")
        XCTAssertEqual(AssignmentSubmission.pageKey(assignmentID: "a1", stamp: 5, pageIndex: 11),
                       "assignments/a1/submit-5/p12.png")
    }

    func testSubmissionScaleKeepsLongSideWithin2400() {
        let a4 = StudyPage.blank()
        XCTAssertEqual(AssignmentNotes.submissionScale(for: a4), 1.3683, accuracy: 0.001)
        let small = StudyPage(id: "s", imageKey: "", imageWidth: 800, imageHeight: 600)
        XCTAssertEqual(AssignmentNotes.submissionScale(for: small), NotePNGExporter.pixelScale)
    }

    // MARK: サーバーの口

    func testPatchAssignmentUpdatesExistingRowOnly() async throws {
        let server = FakeHomeServer()
        await server.putRaw("assignments", "r1", ["assignment_id": .string("a1"), "status": .string("new")])
        let api = HomeSyncAssignmentServer(api: server, device: "dT")

        let record = try await api.patchAssignment(recordID: "r1", ["status": .string("in_progress")])
        XCTAssertEqual(record["status"], .string("in_progress"))
        XCTAssertEqual(record["assignment_id"], .string("a1"))

        do {
            _ = try await api.patchAssignment(recordID: "gone", ["status": .string("submitted")])
            XCTFail("無い行は作らない")
        } catch {}
        let count = await server.count("assignments")
        XCTAssertEqual(count, 1)
    }

    func testRequestGradingPostsToTheAIServer() async {
        let fake = FakeAITransport([.json(200, ["ok": true])])
        let api = HomeSyncAssignmentServer(
            api: FakeHomeServer(), device: "dT",
            aiSettings: { AIServerSettings(baseURL: "https://lan.example/", alternateURL: "", token: " tok ", rootCertificatePEM: "") },
            makeAITransport: { _ in fake }
        )
        await api.requestGrading()
        XCTAssertEqual(fake.requests.map { $0.url?.absoluteString }, ["https://lan.example/ai/grade"])
        XCTAssertEqual(fake.requests.first?.httpMethod, "POST")
        XCTAssertEqual(fake.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")

        let none = FakeAITransport([])
        let offline = HomeSyncAssignmentServer(api: FakeHomeServer(), device: "dT",
                                               aiSettings: { AIServerSettings() }, makeAITransport: { _ in none })
        await offline.requestGrading()
        XCTAssertTrue(none.requests.isEmpty, "AI の設定が無ければ頼まない")
    }

    // MARK: 一覧の係から提出する

    private func makeService(server: FakeHomeServer, records: [JSONValue]) -> AssignmentService {
        let remote = AssignmentTestRemote(server: HomeSyncAssignmentServer(
            api: server, device: "dT", aiSettings: { AIServerSettings() }, makeAITransport: { _ in FakeAITransport([]) }
        ))
        let service = AssignmentService(store: InMemoryAgendaKVStore(), remote: remote,
                                        now: { Date(timeIntervalSince1970: 1_700_000_000) })
        service.replaceAll(records: records)
        return service
    }

    func testSubmitTypedWritesTypedAnswersAndUpdatesTheList() async throws {
        let server = FakeHomeServer()
        let row: JSONObject = [
            "assignment_id": .string("a1"), "kind": .string("translation"), "status": .string("in_progress"),
            "content": .object(["items": .array([.object(["no": .number(1), "en": .string("Hi.")])])]),
        ]
        await server.putRaw("assignments", "r1", row)
        var record = row
        record["id"] = .string("r1")
        let service = makeService(server: server, records: [.object(record)])
        let a = try XCTUnwrap(service.assignment(id: "a1"))
        XCTAssertTrue(service.canSubmit)

        let submitted = try await service.submitTyped(a, answers: ["1": "こんにちは。"])
        XCTAssertEqual(submitted.status, "submitted")
        XCTAssertEqual(service.assignment(id: "a1")?.status, "submitted")
        XCTAssertEqual(service.assignment(id: "a1")?.typedAnswers, ["1": "こんにちは。"])

        let stored = await server.record("assignments", "r1")
        XCTAssertEqual(stored?["status"], .string("submitted"))
        XCTAssertEqual(stored?["device"], .string("dT"))
        XCTAssertEqual(stored?["edited"], .number(1_700_000_000_000))
        XCTAssertEqual(stored?["answer_keys"], .array([]))
    }

    func testSubmitPagesUploadsEachPageAndWritesKeys() async throws {
        let server = FakeHomeServer()
        let row: JSONObject = ["assignment_id": .string("a2"), "status": .string("new")]
        await server.putRaw("assignments", "r2", row)
        var record = row
        record["id"] = .string("r2")
        let service = makeService(server: server, records: [.object(record)])
        let a = try XCTUnwrap(service.assignment(id: "a2"))

        var seen: [Int] = []
        let submitted = try await service.submitPages(a, pages: [Data([1]), Data([2])]) { done, _ in seen.append(done) }
        XCTAssertEqual(seen, [1, 2])
        let keys = [
            AssignmentSubmission.pageKey(assignmentID: "a2", stamp: 1_700_000_000_000, pageIndex: 0),
            AssignmentSubmission.pageKey(assignmentID: "a2", stamp: 1_700_000_000_000, pageIndex: 1),
        ]
        XCTAssertEqual(submitted.answerKeys, keys)
        let first = try await server.downloadBlob(keys[0])
        XCTAssertEqual(first, Data([1]))
        let stored = await server.record("assignments", "r2")
        XCTAssertEqual(stored?["status"], .string("submitted"))
    }

    func testAttachNoteAndMarkStarted() async throws {
        let server = FakeHomeServer()
        let row: JSONObject = ["assignment_id": .string("a3"), "status": .string("new")]
        await server.putRaw("assignments", "r3", row)
        var record = row
        record["id"] = .string("r3")
        let service = makeService(server: server, records: [.object(record)])
        let a = try XCTUnwrap(service.assignment(id: "a3"))

        let attached = try await service.attachNote(a, noteID: "n1")
        XCTAssertEqual(attached.noteId, "n1")
        XCTAssertEqual(attached.status, "in_progress")
        XCTAssertEqual(service.forNote("n1")?.assignmentId, "a3")
    }

    func testSubmitNeedsTheServer() async {
        let service = AssignmentService(store: InMemoryAgendaKVStore())
        XCTAssertFalse(service.canSubmit)
        do {
            _ = try await service.submitTyped(Assignment(assignmentId: "x"), answers: [:])
            XCTFail("つながっていなければ提出できない")
        } catch {
            XCTAssertEqual(error as? AgendaServerError, .notConnected)
        }
    }

    func testAnswersAddedMarks() {
        let service = AssignmentService(store: InMemoryAgendaKVStore())
        let a = Assignment(assignmentId: "a1")
        XCTAssertFalse(service.answersAdded(a))
        XCTAssertNil(service.answersStartPage(a))
        service.markAnswersAdded(a, start: 3)
        service.markAnswersAdded(a, start: 3)
        XCTAssertTrue(service.answersAdded(a))
        XCTAssertEqual(service.answersStartPage(a), 3)
        XCTAssertEqual(service.store.value(AssignmentService.answersAddedKey), .array([.string("a1")]))
    }

    func testHomeSyncAgendaRemoteOffersTheAssignmentServer() {
        let server = FakeHomeServer()
        let engine = HomeSyncEngine(api: server, local: MemoryHomeSyncLocal(), state: MemoryHomeSyncState(),
                                    clock: HybridLogicalClock(device: "dA"), device: "dA", automatic: false)
        let remote = HomeSyncAgendaRemote(engine: engine, api: server)
        XCTAssertEqual(remote.assignmentServer?.device, "dA")
        XCTAssertNil(OfflineAgendaRemote().assignmentServer)
    }

    // MARK: 小さな秘書の窓

    func testSecretaryMiniSummaryPicksTheLatest() {
        let now = Date()
        let notes = (0..<5).map { SecretaryNote(id: "n\($0)", at: now, title: "声かけ\($0)") }
        let messages = (0..<6).map { SecretaryMessage(id: "m\($0)", at: now, from: $0 % 2 == 0 ? "user" : "secretary", text: "\($0)") }
        let undo = [
            SecretaryUndoItem(id: "u1", at: now, title: "予定を消した", status: "undone"),
            SecretaryUndoItem(id: "u2", at: now, title: "カードを足した", status: "done"),
        ]
        let summary = SecretaryMiniSummary.make(notes: notes, messages: messages, logins: 1, approvals: 0,
                                                report: nil, undo: undo, canUndo: { $0 == "u2" })
        XCTAssertEqual(summary.notes.map(\.id), ["n0", "n1", "n2"])
        XCTAssertEqual(summary.messages.map(\.id), ["m2", "m3", "m4", "m5"])
        XCTAssertEqual(summary.lastDid?.id, "u2")
        XCTAssertFalse(summary.isEmpty)
        XCTAssertTrue(SecretaryMiniSummary.make(notes: [], messages: [], logins: 0, approvals: 0, report: nil,
                                                undo: [], canUndo: { _ in true }).isEmpty)
    }

    // MARK: クイックアクション

    func testQuickActionSpecsAndTypes() {
        let specs = QuickAction.specs(recent: (id: "n1", title: "化学"), scanAvailable: true)
        XCTAssertEqual(specs.map(\.action), [.recentNote, .newNote, .todayReview, .scan, .agenda, .secretary])
        XCTAssertEqual(specs.first?.title, "化学")
        XCTAssertEqual(specs.first?.noteID, "n1")
        XCTAssertEqual(QuickAction.specs(recent: nil, scanAvailable: false).map(\.action), [.newNote, .todayReview, .agenda, .secretary])
        XCTAssertEqual(QuickAction.specs(recent: (id: "n2", title: " "), scanAvailable: false).first?.title, "無題のノート")

        for action in QuickAction.allCases {
            XCTAssertEqual(QuickAction(type: action.type), action)
        }
        XCTAssertNil(QuickAction(type: "other.newNote"))
    }

    // MARK: 録音の要約・ページの書き起こし

    func testSummaryRequestUsesTheOldPrompt() {
        let request = RecordingInsights.summaryRequest(transcript: "[0:01] こんにちは", noteTitle: "化学")
        XCTAssertTrue(request.prompt.hasPrefix("次は「化学」の授業を録音して"))
        XCTAssertTrue(request.prompt.hasSuffix("文字起こし:\n[0:01] こんにちは"))
        XCTAssertTrue(request.prompt.contains("## 確認問題"))
        XCTAssertEqual(request.timeout, 600)
        XCTAssertTrue(RecordingInsights.summaryRequest(transcript: "", noteTitle: "").prompt.hasPrefix("次は授業を録音して"))
    }

    func testPageTranscriptionRequestAndWhichPages() {
        let request = GlobalSearchAIRunner.request(jpeg: Data([1, 2]))
        XCTAssertEqual(request.model, .haiku)
        XCTAssertEqual(request.images, [Data([1, 2])])
        XCTAssertEqual(request.prompt, GlobalSearchAIRunner.prompt)

        var page = StudyPage(id: "p", imageKey: "scan.jpg", imageWidth: 100, imageHeight: 100)
        XCTAssertTrue(GlobalSearchAIRunner.wantsAIText(page, noteHasPDF: false))
        page.extra["txt"] = .string("読んだ文字")
        XCTAssertFalse(GlobalSearchAIRunner.wantsAIText(page, noteHasPDF: false), "文字があるページは読まない")
        XCTAssertFalse(GlobalSearchAIRunner.wantsAIText(StudyPage.blank(), noteHasPDF: false), "白紙は読まない")
        XCTAssertTrue(GlobalSearchAIRunner.wantsAIText(StudyPage.blank(), noteHasPDF: true))
    }
}

/// 問題の提出だけを偽サーバーにつなぐ口。
private struct AssignmentTestRemote: AgendaRemote {
    let server: HomeSyncAssignmentServer
    var isConnected: Bool { true }
    var assignmentServer: (any AssignmentServer)? { server }
    func getKV(_ key: String) async throws -> JSONValue? { nil }
    func putKV(_ key: String, _ value: JSONValue) async throws {}
    func listAssignments() async throws -> [JSONValue] { [] }
    func startAgendaJob(date: String, request: String) async throws -> String { "" }
    func agendaJobStatus(_ job: String) async throws -> JSONValue { .null }
}
