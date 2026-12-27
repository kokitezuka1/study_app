import XCTest
@testable import PrintNoteNotes

/// 「画像生成中」の表示（いつ出て、いつ消えるか・命令の口）。画面は使わない。
@MainActor
final class DrawingWaitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let wait = DrawingWait()
    private var breaks = false
    private var shownWhileDrawing = false

    private func page(_ id: String) -> StudyPage {
        var page = StudyPage.blank(id: id)
        page.imageWidth = 1000
        page.imageHeight = 1400
        return page
    }

    private func note(_ id: String = "n1") -> StudyDocument {
        var doc = StudyDocument.blank(title: "化学", id: id)
        doc.pages = [page("p1"), page("p2")]
        return doc
    }

    private func notice(seconds: TimeInterval = 120, images: Set<String> = []) -> DrawingWaitNotice {
        DrawingWaitNotice(noteID: "n1", pageID: "p1", until: now.addingTimeInterval(seconds), imageIDs: images)
    }

    private func json(_ text: String) throws -> SecretaryJSON {
        try XCTUnwrap(SecretaryJSON.parse(Data(text.utf8)))
    }

    // MARK: いつ消えるか

    func testItGoesAwayWhenTheTimeIsUpEvenIfNoFigureCame() {
        wait.show(notice())
        wait.check(now: now.addingTimeInterval(119), openNoteID: "n1", imageIDs: [])
        XCTAssertNotNil(wait.notice)
        wait.check(now: now.addingTimeInterval(120), openNoteID: "n1", imageIDs: [])
        XCTAssertNil(wait.notice)
    }

    func testItGoesAwayWhenTheNoteIsClosedOrAnotherIsOpened() {
        for open in [nil, "n2"] {
            wait.show(notice())
            wait.check(now: now, openNoteID: open, imageIDs: [])
            XCTAssertNil(wait.notice)
        }
    }

    func testItGoesAwayWhenANewPictureArrivesFromAnotherDevice() {
        wait.show(notice(images: ["old", "gone"]))
        wait.check(now: now, openNoteID: "n1", imageIDs: ["old"])
        XCTAssertNotNil(wait.notice, "前からある画像・消した画像では消えない")
        wait.check(now: now, openNoteID: "n1", imageIDs: ["old", "new"])
        XCTAssertNil(wait.notice)
    }

    func testAFailedFigureWaitsOnlyALittleLonger() {
        wait.show(notice())
        wait.drawingEnded(noteID: "n1", ok: false, now: now.addingTimeInterval(10))
        XCTAssertEqual(wait.notice?.until, now.addingTimeInterval(70))
        // もともと先に終わるなら延ばさない。
        wait.drawingEnded(noteID: "n1", ok: false, now: now.addingTimeInterval(60))
        XCTAssertEqual(wait.notice?.until, now.addingTimeInterval(70))
        wait.drawingEnded(noteID: "n2", ok: true, now: now)
        XCTAssertNotNil(wait.notice, "ほかのノートの図では消えない")
        wait.drawingEnded(noteID: nil, ok: true, now: now)
        XCTAssertNil(wait.notice)
    }

    func testTheScreenIsToldOnlyWhenSomethingChanges() {
        var told = 0
        wait.onChange = { told += 1 }
        wait.hide()
        wait.show(notice())
        wait.show(notice())
        wait.hide()
        wait.hide()
        XCTAssertEqual(told, 2)
    }

    // MARK: 場所

    func testThePlaceIsReadLikeBoardAddAndKeptOnThePage() throws {
        let page = page("p1")
        XCTAssertEqual(DrawingWait.rect(try json("[0.1,0.5,0.4]"), on: page), CGRect(x: 100, y: 700, width: 400, height: 240))
        XCTAssertEqual(DrawingWait.rect(try json("[0.5,0.9,0.8,0.5]"), on: page)?.maxX ?? 0, 1000, accuracy: 0.001)
        XCTAssertEqual(DrawingWait.rect(try json("[0.5,0.9,0.8,0.5]"), on: page)?.maxY ?? 0, 1400, accuracy: 0.001)
        for bad in ["[0.1,0.5]", "[0.1,0.5,0]", "[1.2,0.5,0.3]", #"["a",0,0.5]"#, "[1,2,3,4,5]", "{}"] {
            XCTAssertNil(DrawingWait.rect(try json(bad), on: page), bad)
        }
        XCTAssertNil(DrawingWait.rect(nil, on: page))
    }

    // MARK: 命令の口

    private struct Broken: Error {}

    private func center(open: SecretaryOpenPage?, repo: InMemorySecretaryRepository, screen: Bool = true,
                        board: (@MainActor () throws -> Void)? = nil) -> (SecretaryActionCenter, InMemorySecretaryTransport) {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        var registry = SecretaryActionRegistry.standard()
        // にせの図の命令（readOnly にして、確認のカードを通さずに動かす）。
        registry.add([SecretaryActionDefinition(name: "board_add", description: "図", args: [:], readOnly: true)], [
            "board_add": { _, a in
                if a.secBool("refuse") == true { throw SecretaryActionError("place が違います") }
                return SecretaryActionPlan {
                    try board?()
                    return SecretaryActionOutcome("貼りました", data: ["board": "b1"])
                }
            }])
        let wait = self.wait
        SecretaryDrawingWaitActions.install(into: &registry, SecretaryDrawingWaitEnvironment(
            openPage: { open }, isLocked: { $0 == "locked" }, stage: { _ in screen ? wait : nil }, current: { wait }))
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry, clock: { [unowned self] in self.clock })
        center.claimSettle = 0
        return (center, transport)
    }

    private func send(_ id: String, _ action: String, _ args: String, _ c: (SecretaryActionCenter, InMemorySecretaryTransport),
                      age: TimeInterval = 0) async throws -> SecretaryObject? {
        c.1.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": .string(action), "args": try json(args), "device": "ipad-1",
            "at": .string(SecretaryTime.jstISO(clock.addingTimeInterval(-age)))]))
        await c.0.scanPending()
        XCTAssertTrue(c.0.pending.isEmpty, "確認のカードは出さない")
        return c.1.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    func testItShowsAtOnceAndTheFigureTakesItAway() async throws {
        let doc = note()
        let repo = InMemorySecretaryRepository([doc])
        let c = center(open: SecretaryOpenPage(document: doc, pageIndex: 1), repo: repo) { [unowned self] in
            self.shownWhileDrawing = self.wait.notice != nil
        }
        let res = try await send("c1", "drawing_wait", #"{"place":[0.1,0.5,0.4]}"#, c)
        XCTAssertEqual(res?["state"], "done", res?["summary"]?.string ?? "")
        XCTAssertEqual(wait.notice?.pageID, "p2")
        XCTAssertEqual(wait.notice?.place, CGRect(x: 100, y: 700, width: 400, height: 240))
        XCTAssertEqual(wait.notice?.label, "画像生成中")
        XCTAssertEqual(wait.notice?.until, clock.addingTimeInterval(120))
        XCTAssertEqual(repo.saveCount, 0, "ノートのデータは変えない")
        XCTAssertTrue(c.0.history.isEmpty)
        // 図の命令の結果はそのまま返る。
        let board = try await send("c2", "board_add", #"{"note":"n1"}"#, c)
        XCTAssertEqual(board?["summary"], "貼りました")
        XCTAssertEqual(board?["data"]?["board"], "b1")
        XCTAssertTrue(shownWhileDrawing)
        XCTAssertNil(wait.notice)
    }

    func testARefusedOrBrokenFigureKeepsItForARetryAndThenItEnds() async throws {
        let doc = note()
        breaks = true
        let c = center(open: SecretaryOpenPage(document: doc, pageIndex: 0), repo: InMemorySecretaryRepository([doc])) { [unowned self] in
            if self.breaks { throw Broken() }
        }
        _ = try await send("c1", "drawing_wait", "{}", c)
        XCTAssertNil(wait.notice?.place)
        let refused = try await send("c2", "board_add", #"{"refuse":true}"#, c)
        XCTAssertEqual(refused?["summary"], "place が違います")
        XCTAssertEqual(wait.notice?.until, clock.addingTimeInterval(60))
        clock += 20
        let broken = try await send("c3", "board_add", "{}", c)
        XCTAssertEqual(broken?["state"], "failed")
        XCTAssertEqual(wait.notice?.until, now.addingTimeInterval(60))
        breaks = false
        _ = try await send("c4", "board_add", "{}", c)
        XCTAssertNil(wait.notice)
    }

    func testHideTimeLimitAndRefusals() async throws {
        let doc = note()
        let repo = InMemorySecretaryRepository([doc])
        let c = center(open: SecretaryOpenPage(document: doc, pageIndex: 0), repo: repo)
        _ = try await send("c1", "drawing_wait", #"{"seconds":9999,"page":2,"place":[3]}"#, c)
        XCTAssertEqual(wait.notice?.until, clock.addingTimeInterval(180))
        XCTAssertEqual(wait.notice?.pageID, "p2")
        XCTAssertNil(wait.notice?.place, "place が読めなくても断らない")
        _ = try await send("c2", "drawing_wait", #"{"do":"hide"}"#, c)
        XCTAssertNil(wait.notice)
        let other = try await send("c3", "drawing_wait", #"{"note":"n9"}"#, c)
        XCTAssertEqual(other?["state"], "failed")
        let late = try await send("c4", "drawing_wait", "{}", c, age: 61)
        XCTAssertEqual(late?["state"], "failed", "遅れて届いたら出さない")
        let locked = center(open: SecretaryOpenPage(document: note("locked"), pageIndex: 0), repo: repo)
        let refused = try await send("c5", "drawing_wait", "{}", locked)
        XCTAssertEqual(refused?["state"], "failed")
        let closed = center(open: nil, repo: repo)
        let none = try await send("c6", "drawing_wait", "{}", closed)
        XCTAssertEqual(none?["state"], "failed")
        let away = center(open: SecretaryOpenPage(document: doc, pageIndex: 0), repo: repo, screen: false)
        let hidden = try await send("c7", "drawing_wait", "{}", away)
        XCTAssertEqual(hidden?["state"], "failed")
        XCTAssertNil(wait.notice)
    }

    func testItIsInTheListOfCommandsAsAReadOnlyOne() {
        let definition = SecretaryActionRegistry.standard().definition("drawing_wait")
        XCTAssertEqual(definition?.readOnly, true)
        XCTAssertEqual(definition?.needsDevice, true)
    }
}
