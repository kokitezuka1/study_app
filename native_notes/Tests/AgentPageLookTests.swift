import XCTest
@testable import PrintNoteNotes

/// にせの AI（絵も受け取って覚える。決まった返事を順に返す）。
final class FakeSeeingAgentModel: AgentLanguageModel, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private var calls: [(prompt: String, images: [Data])] = []
    let isConfigured = true

    init(_ replies: [String]) {
        self.replies = replies
    }

    func complete(_ prompt: String) async throws -> String {
        try await complete(prompt, images: [])
    }

    func complete(_ prompt: String, images: [Data]) async throws -> String {
        lock.withLock {
            calls.append((prompt: prompt, images: images))
            if replies.isEmpty { return #"{"say":"おわりました","actions":[],"done":true}"# }
            return replies.removeFirst()
        }
    }

    var recorded: [(prompt: String, images: [Data])] { lock.withLock { calls } }
}

/// エージェントがページの絵を見る: 引数の読み取り・送る JSON・依頼の流れ（にせの絵とにせの AI で）。
@MainActor
final class AgentPageLookTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_797_044_400)

    /// ページの絵を作るにせもの（ページの id を中身にした「絵」を返す）。
    private final class ImageRecorder {
        var requests: [(noteID: String, pages: [String])] = []
        var failing: Set<String> = []

        func images(_ noteID: String, _ pages: [StudyPage]) -> [Data?] {
            requests.append((noteID: noteID, pages: pages.map(\.id)))
            return pages.map { page -> Data? in failing.contains(page.id) ? nil : Self.image(page.id) }
        }

        static func image(_ pageID: String) -> Data { Data("jpeg-\(pageID)".utf8) }
    }

    private func makeEngine(replies: [String], mode: AgentPermissionMode = .readOnly,
                            recorder: ImageRecorder) -> (AgentEngine, FakeSeeingAgentModel) {
        var doc = StudyDocument.blank(title: "数学", now: base.addingTimeInterval(-3600), id: "n1")
        doc.pages = (0..<6).map { StudyPage.blank(id: "p\($0)") }
        let repo = InMemorySecretaryRepository([doc])
        let model = FakeSeeingAgentModel(replies)
        let now = base
        let context = AgentContext(noteID: "n1", pageIndex: 1, selectedText: nil, repo: repo,
                                   history: AgentHistoryStore(fileURL: nil), model: model,
                                   registry: { SecretaryActionRegistry.standard() }, mode: { mode }, prepare: {},
                                   pageImages: { noteID, pages in recorder.images(noteID, pages) }, clock: { now })
        return (AgentEngine(context: context), model)
    }

    private func steps(_ engine: AgentEngine) -> [AgentStepInfo] {
        engine.items.compactMap { item in
            if case .step(let s) = item.kind { return s }
            return nil
        }
    }

    // MARK: - 引数の読み取り

    func testSelectReadsNumbersArraysAndRanges() {
        XCTAssertEqual(AgentLookTool.select(.number(3), pageCount: 10).pages, [3])
        XCTAssertEqual(AgentLookTool.select(.array([.number(2), .string("5")]), pageCount: 10).pages, [2, 5])
        XCTAssertEqual(AgentLookTool.select(.string("3-5"), pageCount: 10).pages, [3, 4, 5])
        XCTAssertEqual(AgentLookTool.select(.string("３〜５、8"), pageCount: 10).pages, [3, 4, 5, 8])
        XCTAssertEqual(AgentLookTool.select(.string("p.7"), pageCount: 10).pages, [7])
        // 「3ページと5ページ」は範囲ではない。
        XCTAssertEqual(AgentLookTool.select(.string("3ページと5ページ"), pageCount: 10).pages, [3, 5])
        XCTAssertEqual(AgentLookTool.select(nil, pageCount: 10), AgentLookSelection())
        XCTAssertEqual(AgentLookTool.select(.bool(true), pageCount: 10).pages, [])
    }

    func testSelectClampsDedupesAndLimits() {
        let limited = AgentLookTool.select(.string("2,4,6,8,9"), pageCount: 10)
        XCTAssertEqual(limited.pages, [2, 4, 6, 8])
        XCTAssertEqual(limited.skipped, 1)

        let outside = AgentLookTool.select(.string("0, 3, 12"), pageCount: 10)
        XCTAssertEqual(outside.pages, [3])
        XCTAssertEqual(outside.outOfRange, [0, 12])

        XCTAssertEqual(AgentLookTool.select(.array([3, 3, "3"]), pageCount: 10).pages, [3])
        XCTAssertEqual(AgentLookTool.select(.string("1-3"), pageCount: 10, excluding: [2]).pages, [1, 3])
        XCTAssertEqual(AgentLookTool.select(.string("1-3"), pageCount: 10, limit: 0).skipped, 3)

        // とても広い範囲でも、上限までで止まる。
        let wide = AgentLookTool.select(.string("1-100000"), pageCount: 10)
        XCTAssertEqual(wide.pages, [1, 2, 3, 4])
        XCTAssertEqual(wide.skipped, 6)
        XCTAssertLessThanOrEqual(AgentLookTool.numbers(inText: "1-100000").count, AgentLookTool.maxExpanded)
    }

    func testDefinitionIsReadOnlyAndInCatalog() {
        let def = AgentLookTool.definition
        XCTAssertTrue(def.readOnly)
        XCTAssertFalse(def.destructive)
        XCTAssertTrue(AgentPrompt.catalogLine(def).hasPrefix("- look_at_pages [読むだけ]"))
        XCTAssertEqual(AgentPolicy.decide(mode: .readOnly, readOnly: def.readOnly, destructive: false,
                                          undoable: false, warnedThisRun: false), .run)
    }

    // MARK: - 送る JSON

    func testRequestJSONCarriesImages() throws {
        let a = Data([0xFF, 0xD8, 0x01]), b = Data([0xFF, 0xD8, 0x02])
        let request = HomeServerAgentModel.request(prompt: "見て", images: [a, b])
        let json = request.jsonObject()
        let images = json["images"] as? [[String: String]]
        XCTAssertEqual(images?.count, 2)
        XCTAssertEqual(images?.first?["mediaType"], "image/jpeg")
        XCTAssertEqual(images?.first?["data"], a.base64EncodedString())
        XCTAssertEqual(images?.last?["data"], b.base64EncodedString())
        XCTAssertEqual(json["json"] as? Bool, true)
        XCTAssertEqual(json["schema"] as? String, AgentPrompt.replySchema)
        XCTAssertEqual(json["lean"] as? Bool, true)

        let body = try JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any]
        XCTAssertEqual((body?["images"] as? [Any])?.count, 2)

        // 多すぎる絵は上限まで。
        let many = HomeServerAgentModel.request(prompt: "x", images: Array(repeating: a, count: 10))
        XCTAssertEqual(many.images.count, AgentLookTool.maxImagesPerTurn)
        // 絵が無いときは空の配列。
        let none = HomeServerAgentModel.request(prompt: "x", images: [])
        XCTAssertEqual((none.jsonObject()["images"] as? [Any])?.count, 0)
    }

    func testPromptDescribesAttachments() {
        XCTAssertTrue(AgentPrompt.attachments([]).contains("look_at_pages"))
        let looks = [
            AgentPageLook(noteID: "n1", noteTitle: "数学", pageNumber: 2, image: Data()),
            AgentPageLook(noteID: "n1", noteTitle: "数学", pageNumber: 5, image: Data()),
        ]
        let text = AgentPrompt.attachments(looks)
        XCTAssertTrue(text.contains("絵が2枚"))
        XCTAssertTrue(text.contains("1枚目: 「数学」（id: n1）の2ページ目"))
        XCTAssertTrue(text.contains("2枚目: 「数学」（id: n1）の5ページ目"))
    }

    // MARK: - 依頼の流れ

    func testFirstTurnSeesCurrentPage() async {
        let recorder = ImageRecorder()
        let (engine, model) = makeEngine(replies: [#"{"say":"見ました","actions":[],"done":true}"#], recorder: recorder)
        await engine.send("このページの手書きを読んで")?.value
        let calls = model.recorded
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.images, [ImageRecorder.image("p1")])
        XCTAssertTrue(calls.first?.prompt.contains("1枚目: 「数学」（id: n1）の2ページ目") ?? false)
        XCTAssertTrue(calls.first?.prompt.contains("- look_at_pages [読むだけ]") ?? false)
        XCTAssertEqual(recorder.requests.map { $0.pages }, [["p1"]])
    }

    func testLookAtPagesAttachesImagesToNextTurnInReadOnlyMode() async {
        let recorder = ImageRecorder()
        let replies = [
            // done: true でも、絵を見せるためにもう一度考えさせる。
            #"{"say":"見ます","actions":[{"name":"look_at_pages","args":{"pages":"3-4"}}],"done":true}"#,
            #"{"say":"読めました","actions":[],"done":true}"#,
        ]
        let (engine, model) = makeEngine(replies: replies, mode: .readOnly, recorder: recorder)
        await engine.send("3〜4ページの図を説明して")?.value
        let calls = model.recorded
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.images, [ImageRecorder.image("p2"), ImageRecorder.image("p3")])
        let second = calls.last?.prompt ?? ""
        XCTAssertTrue(second.contains("1枚目: 「数学」（id: n1）の3ページ目"))
        XCTAssertTrue(second.contains("2枚目: 「数学」（id: n1）の4ページ目"))
        XCTAssertTrue(second.contains("look_at_pages: 成功"))
        XCTAssertFalse(second.contains("（id: n1）の2ページ目"), "最初の番の絵は次の番には付けない")
        let lookSteps = steps(engine).filter { $0.name == AgentLookTool.name }
        XCTAssertEqual(lookSteps.map(\.ok), [true])
        XCTAssertEqual(lookSteps.first?.readOnly, true)
        XCTAssertEqual(recorder.requests.map { $0.pages }, [["p1"], ["p2", "p3"]])
    }

    func testLooksAreLimitedPerTurn() async {
        let recorder = ImageRecorder()
        let replies = [
            #"{"say":"","actions":[{"name":"look_at_pages","args":{"pages":"1-6"}},{"name":"look_at_pages","args":{"pages":[5,6,2]}},{"name":"look_at_pages","args":{"pages":1}}],"done":false}"#,
            #"{"say":"見ました","actions":[],"done":true}"#,
        ]
        let (engine, model) = makeEngine(replies: replies, mode: .confirmEach, recorder: recorder)
        await engine.send("全部見て")?.value
        let calls = model.recorded
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.images.count, AgentLookTool.maxImagesPerTurn)
        XCTAssertEqual(calls.last?.images, ["p0", "p1", "p2", "p3", "p4", "p5"].map(ImageRecorder.image))
        XCTAssertEqual(steps(engine).map(\.ok), [true, true, false])
        XCTAssertTrue(calls.last?.prompt.contains("上限を超えた2ページは見ていません") ?? false)
        XCTAssertTrue(calls.last?.prompt.contains("6枚までです") ?? false)
    }

    func testLookFailuresAreReportedToTheModel() async {
        let recorder = ImageRecorder()
        recorder.failing = ["p2"]
        let replies = [
            #"{"say":"","actions":[{"name":"look_at_pages","args":{"pages":"9"}},{"name":"look_at_pages","args":{"note":"nope","pages":1}},{"name":"look_at_pages","args":{"pages":"3,4"}}],"done":false}"#,
            #"{"say":"わかりました","actions":[],"done":true}"#,
        ]
        let (engine, model) = makeEngine(replies: replies, recorder: recorder)
        await engine.send("見て")?.value
        let second = model.recorded.last?.prompt ?? ""
        XCTAssertTrue(second.contains("見るページがありません（1〜6"))
        XCTAssertTrue(second.contains("ノートが見つかりません: nope"))
        XCTAssertTrue(second.contains("3ページ目は絵を作れませんでした"))
        XCTAssertEqual(model.recorded.last?.images, [ImageRecorder.image("p3")])
        XCTAssertEqual(steps(engine).map(\.ok), [false, false, true])
    }
}
