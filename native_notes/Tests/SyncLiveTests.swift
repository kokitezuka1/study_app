import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 同期で届いた変更をその場で当てる道具（違い・元に戻す履歴）、realtime（SSE）の読み方、
/// 墓石を捨てる決まり、ノートのファイルの共通の鍵と覚え。
final class SyncLiveTests: XCTestCase {
    // MARK: 道具

    private func stroke(_ id: String, x: Double = 1) -> Stroke {
        Stroke(id: id, color: 0xFF00_0000, width: 2, isMarker: false, points: [CGPoint(x: x, y: 2)])
    }

    private func sticker(_ id: String, x: Double = 10) -> MarkerSticker {
        MarkerSticker(id: id, rect: CGRect(x: x, y: 10, width: 100, height: 30), color: 0)
    }

    private func text(_ id: String, _ body: String) -> TextNote {
        TextNote(id: id, rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                 text: body, color: TextNote.defaultColor, fontSize: 34.72)
    }

    private func document(_ pages: [StudyPage]) -> StudyDocument {
        var doc = StudyDocument.blank(title: "化学", now: Date(timeIntervalSince1970: 1_000), id: "n1")
        doc.pages = pages
        return doc
    }

    private func page(_ id: String, strokes: [Stroke] = [], stickers: [MarkerSticker] = [],
                      texts: [TextNote] = []) -> StudyPage {
        var p = StudyPage.blank(id: id)
        p.strokes = strokes
        p.stickers = stickers
        p.textNotes = texts
        return p
    }

    // MARK: 部品の違い

    func testElementChangesFindAddedRemovedChangedAndReorder() {
        let old = [stroke("a"), stroke("b"), stroke("c")]
        let new = [stroke("c"), stroke("b", x: 9), stroke("d")]
        let changes = ElementChanges.between(old, new)
        XCTAssertEqual(changes.added, ["d"])
        XCTAssertEqual(changes.removed, ["a"])
        XCTAssertEqual(changes.changed, ["b"])
        XCTAssertTrue(changes.reordered)
        XCTAssertFalse(changes.isEmpty)
        XCTAssertTrue(ElementChanges.between(old, old).isEmpty)
    }

    func testElementChangesKeepOrderWhenOnlyAppended() {
        let changes = ElementChanges.between([stroke("a")], [stroke("a"), stroke("b")])
        XCTAssertEqual(changes.added, ["b"])
        XCTAssertFalse(changes.reordered)
    }

    func testDiffSeparatesElementOnlyPagesFromRebuiltPages() {
        let old = document([page("p1", strokes: [stroke("s1")], stickers: [sticker("k1")]),
                            page("p2", strokes: [stroke("s2")])])
        var new = old
        new.pages[0].stickers.append(sticker("k2"))
        new.pages[1].strokes.append(stroke("s3"))
        let diff = RemoteDocumentDiff.compute(old: old, new: new)
        XCTAssertFalse(diff.isStructural)
        XCTAssertEqual(diff.pages.map(\.pageID), ["p1", "p2"])
        XCTAssertEqual(diff.changes(for: "p1")?.stickers.added, ["k2"])
        XCTAssertEqual(diff.changes(for: "p1")?.needsRebuild, false)
        XCTAssertEqual(diff.changes(for: "p2")?.strokes.added, ["s3"])
        XCTAssertEqual(diff.rebuildPageIDs, ["p2"])
    }

    func testDiffFindsPageStructureAndMeta() {
        let old = document([page("p1"), page("p2"), page("p3")])
        var new = document([page("p3"), page("p1"), page("p4")])
        new.title = "化学基礎"
        new.extra["favorite"] = .bool(true)
        let diff = RemoteDocumentDiff.compute(old: old, new: new)
        XCTAssertEqual(diff.addedPages, ["p4"])
        XCTAssertEqual(diff.removedPages, ["p2"])
        XCTAssertTrue(diff.pageOrderChanged)
        XCTAssertTrue(diff.isStructural)
        XCTAssertTrue(diff.titleChanged)
        XCTAssertEqual(diff.changedExtraKeys, ["favorite"])
        XCTAssertTrue(diff.pages.isEmpty)
        XCTAssertTrue(RemoteDocumentDiff.compute(old: old, new: old).isEmpty)
    }

    func testQuestionsAreDiffedByIDInsidePageExtra() {
        var p = page("p1")
        p.extra["questions"] = .array([.object(["id": .string("q1"), "y": .number(10)])])
        p.extra["layers"] = .string("x")
        var q = p
        q.extra["questions"] = .array([.object(["id": .string("q1"), "y": .number(20)]),
                                       .object(["id": .string("q2"), "y": .number(30)])])
        let changes = PageChanges.between(p, q)
        XCTAssertEqual(changes.questions.changed, ["q1"])
        XCTAssertEqual(changes.questions.added, ["q2"])
        XCTAssertFalse(changes.settingsChanged)
        XCTAssertFalse(changes.needsRebuild)
        q.extra["layers"] = .string("y")
        XCTAssertTrue(PageChanges.between(p, q).settingsChanged)
        q.imageWidth += 10
        XCTAssertTrue(PageChanges.between(p, q).needsRebuild)
    }

    // MARK: 元に戻す履歴のどれを外すか

    func testUndoPolicyDropsOnlyConflictingElementActions() {
        let old = document([page("p1", stickers: [sticker("k1")], texts: [text("t1", "a")]), page("p2")])
        var new = old
        new.pages[0].stickers = []
        let diff = RemoteDocumentDiff.compute(old: old, new: new)
        let touched: Set<UndoTouch> = [
            UndoTouch(pageID: "p1", kind: .stickers),
            UndoTouch(pageID: "p1", kind: .textNotes),
            UndoTouch(pageID: "p2", kind: .stickers),
        ]
        let decision = RemoteUndoPolicy.decide(diff, touched: touched, hasPageOperations: false)
        XCTAssertEqual(decision.dropElements, [UndoTouch(pageID: "p1", kind: .stickers)])
        XCTAssertFalse(decision.dropPageOperations)
        XCTAssertTrue(decision.dropInkPages.isEmpty)
    }

    func testUndoPolicyDropsInkOfRebuiltAndRemovedPagesAndPageOperations() {
        let old = document([page("p1", strokes: [stroke("s1")]), page("p2"), page("p3")])
        var new = old
        new.pages[0].strokes = [stroke("s1", x: 5)]
        new.pages.remove(at: 1)
        let diff = RemoteDocumentDiff.compute(old: old, new: new)
        let touched: Set<UndoTouch> = [UndoTouch(pageID: "p2", kind: .imageNotes),
                                       UndoTouch(pageID: "p3", kind: .imageNotes)]
        let decision = RemoteUndoPolicy.decide(diff, touched: touched, hasPageOperations: true)
        XCTAssertTrue(decision.dropPageOperations)
        XCTAssertEqual(decision.dropInkPages, ["p1", "p2"])
        XCTAssertEqual(decision.dropElements, [UndoTouch(pageID: "p2", kind: .imageNotes)])
    }

    func testUndoPolicyKeepsEverythingWhenNothingChanged() {
        let doc = document([page("p1")])
        let decision = RemoteUndoPolicy.decide(RemoteDocumentDiff.compute(old: doc, new: doc),
                                               touched: [UndoTouch(pageID: "p1", kind: .stickers)],
                                               hasPageOperations: true)
        XCTAssertTrue(decision.isEmpty)
    }

    func testUndoPolicyKeepsPageOperationsForTitleOnlyChange() {
        let old = document([page("p1")])
        var new = old
        new.title = "別の題"
        let decision = RemoteUndoPolicy.decide(RemoteDocumentDiff.compute(old: old, new: new),
                                               touched: [], hasPageOperations: true)
        XCTAssertFalse(decision.dropPageOperations)
    }

    @MainActor
    func testTrackerRemovesOnlyTheConflictingActions() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let tracker = RemoteUndoTracker()
        let log = UndoLog()
        let pageOps = PageUndoToken()
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: tracker.token(pageID: "p1", kind: .stickers)) { _ in log.add("p1-stickers") }
        undo.registerUndo(withTarget: tracker.token(pageID: "p2", kind: .stickers)) { _ in log.add("p2-stickers") }
        undo.registerUndo(withTarget: pageOps) { _ in log.add("pages") }
        tracker.notePageOperation()
        undo.endUndoGrouping()
        XCTAssertEqual(tracker.touched, [UndoTouch(pageID: "p1", kind: .stickers),
                                         UndoTouch(pageID: "p2", kind: .stickers)])

        var decision = RemoteUndoDecision()
        decision.dropElements = [UndoTouch(pageID: "p1", kind: .stickers)]
        decision.dropPageOperations = true
        tracker.prune(decision, in: undo, pageOperationTarget: pageOps)
        XCTAssertFalse(tracker.hasPageOperations)
        XCTAssertEqual(tracker.touched, [UndoTouch(pageID: "p2", kind: .stickers)])

        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(log.entries, ["p2-stickers"])
    }

    @MainActor
    func testTrackerResetForgetsEverything() {
        let tracker = RemoteUndoTracker()
        let first = tracker.token(pageID: "p1", kind: .textNotes)
        XCTAssertTrue(first === tracker.token(pageID: "p1", kind: .textNotes))
        tracker.notePageOperation()
        tracker.reset()
        XCTAssertTrue(tracker.touched.isEmpty)
        XCTAssertFalse(tracker.hasPageOperations)
        XCTAssertFalse(first === tracker.token(pageID: "p1", kind: .textNotes))
    }

    // MARK: SSE

    func testSSEParserSplitsEventsAcrossChunksAndLineEndings() {
        var parser = SSEParser()
        let text = "id:abc\r\nevent:PB_CONNECT\r\ndata:{\"clientId\":\"abc\"}\r\n\r\n"
            + ": 注釈\n" + "event: pages/*\ndata: {\"a\":1}\ndata: {\"b\":2}\n\n" + "data:x\r\rdata:y"
        let bytes = Array(text.utf8)
        var events = parser.feed(contentsOf: bytes[..<7])
        events += parser.feed(contentsOf: bytes[7...])
        XCTAssertEqual(events, [
            SSEEvent(id: "abc", event: "PB_CONNECT", data: "{\"clientId\":\"abc\"}"),
            SSEEvent(id: "abc", event: "pages/*", data: "{\"a\":1}\n{\"b\":2}"),
            SSEEvent(id: "abc", event: "message", data: "x"),
        ])
    }

    func testSSEParserIgnoresEventsWithoutData() {
        var parser = SSEParser()
        XCTAssertTrue(parser.feed(contentsOf: Array("event: ping\n\nretry: 5\n\n".utf8)).isEmpty)
    }

    func testRealtimeMessagesAreParsed() {
        XCTAssertEqual(HomeRealtimeMessage.parse(SSEEvent(id: "c1", event: "PB_CONNECT", data: "{\"clientId\":\"c1\"}")),
                       .connected(clientID: "c1"))
        let data = "{\"action\":\"update\",\"record\":{\"note_id\":\"n1\",\"device\":\"dB\",\"data\":{}}}"
        XCTAssertEqual(HomeRealtimeMessage.parse(SSEEvent(id: "c1", event: "pages/*?options=%7B%7D", data: data)),
                       .change(collection: "pages", action: "update", noteID: "n1", key: nil, device: "dB"))
        XCTAssertEqual(HomeRealtimeMessage.parse(SSEEvent(id: nil, event: "kv",
                                                          data: "{\"action\":\"create\",\"record\":{\"key\":\"deck:1\"}}")),
                       .change(collection: "kv", action: "create", noteID: nil, key: "deck:1", device: nil))
        XCTAssertNil(HomeRealtimeMessage.parse(SSEEvent(id: nil, event: "blobs/*", data: "{\"action\":\"create\"}")))
        XCTAssertNil(HomeRealtimeMessage.parse(SSEEvent(id: nil, event: "notes/*", data: "壊れた")))
    }

    func testSubscriptionsCarryTheKeyHeaderInOptions() throws {
        let body = HomeRealtimeTopics.subscribeBody(clientID: "c1", syncKey: "合言葉")
        XCTAssertEqual(body["clientId"], .string("c1"))
        let topics = (SyncJSON.array(body["subscriptions"]) ?? []).compactMap { SyncJSON.string($0) }
        XCTAssertTrue(topics.contains("notes/*"))
        XCTAssertTrue(topics.contains("pages"))
        let withOptions = try XCTUnwrap(topics.first { $0.hasPrefix("pages/*?options=") })
        let encoded = String(withOptions.dropFirst("pages/*?options=".count))
        let json = try XCTUnwrap(encoded.removingPercentEncoding)
        let options = try XCTUnwrap(SyncJSON.decodeObject(Data(json.utf8)))
        let headers = SyncJSON.object(options["headers"])
        XCTAssertEqual(headers?[HomeSyncClient.keyHeader], .string("合言葉"))
        XCTAssertEqual(headers?["x_printnote_key"], .string("合言葉"))
        XCTAssertEqual(HomeRealtimeMessage.collection(ofTopic: withOptions), "pages")
    }

    func testRealtimeClientSubscribesAfterConnectAndForwardsChanges() async throws {
        let events = [
            SSEEvent(id: "c9", event: "PB_CONNECT", data: "{\"clientId\":\"c9\"}"),
            SSEEvent(id: "c9", event: "notes/*", data: "{\"action\":\"update\",\"record\":{\"note_id\":\"n1\",\"device\":\"dB\"}}"),
        ]
        let recorder = RealtimeRecorder()
        let client = HomeRealtimeClient(
            stream: FakeEventStream(events: events),
            send: { request in
                await recorder.sent(request)
                return HomeHTTPResponse(status: 204, body: Data())
            },
            syncKey: "k",
            onChange: { message in await recorder.changed(message) },
            onConnected: { connected in await recorder.connected(connected) }
        )
        await client.start()
        for _ in 0..<100 {
            if await recorder.changes.count >= 1 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        await client.stop()
        let changes = await recorder.changes
        XCTAssertEqual(changes.first, .change(collection: "notes", action: "update", noteID: "n1", key: nil, device: "dB"))
        let requests = await recorder.requests
        XCTAssertEqual(requests.first?.method, "POST")
        XCTAssertEqual(requests.first?.path, "/api/realtime")
        XCTAssertEqual(requests.first?.headers[HomeSyncClient.keyHeader], "k")
        let body = requests.first?.body.flatMap(SyncJSON.decodeObject)
        XCTAssertEqual(body?["clientId"], .string("c9"))
        let states = await recorder.states
        XCTAssertEqual(states.first, true)
    }

    // MARK: 墓石を捨てる決まり

    func testGarbageCollectionOnlyWhenCaughtUpAndNothingUnsent() {
        let day: TimeInterval = 24 * 3600
        let now = Date(timeIntervalSince1970: 100 * day)
        let expected = DocCRDT.gcBefore(now: now)
        XCTAssertEqual(DocCRDT.gcBefore(now: now, lastSuccessfulPull: now.addingTimeInterval(-60),
                                        hasUnsentChanges: false), expected)
        // 一度も受信できていない・60日より前が最後 → 捨てない。
        XCTAssertNil(DocCRDT.gcBefore(now: now, lastSuccessfulPull: nil, hasUnsentChanges: false))
        XCTAssertNil(DocCRDT.gcBefore(now: now, lastSuccessfulPull: now.addingTimeInterval(-61 * day),
                                      hasUnsentChanges: false))
        // まだ送っていない変更がある → 捨てない。
        XCTAssertNil(DocCRDT.gcBefore(now: now, lastSuccessfulPull: now, hasUnsentChanges: true))
    }

    func testEngineRemembersTheLastSuccessfulPull() async {
        let server = FakeHomeServer()
        let state = MemoryHomeSyncState()
        let engine = HomeSyncEngine(api: server, local: MemoryHomeSyncLocal(), state: state,
                                    clock: HybridLogicalClock(device: "dA"), device: "dA", automatic: false)
        let before = await engine.lastSuccessfulPull
        XCTAssertNil(before)
        await engine.pullNow()
        let after = await engine.lastSuccessfulPull
        XCTAssertNotNil(after)
        await server.setOffline(true)
        await engine.pullNow()
        let unchanged = await engine.lastSuccessfulPull
        XCTAssertEqual(unchanged, after)
    }

    func testRealtimeLengthensThePollingInterval() async {
        let engine = HomeSyncEngine(api: FakeHomeServer(), local: MemoryHomeSyncLocal(), state: MemoryHomeSyncState(),
                                    clock: HybridLogicalClock(device: "dA"), device: "dA", automatic: false)
        let normal = await engine.nextPullDelay()
        XCTAssertEqual(normal, HomeSyncEngine.pullIntervalIdle)
        await engine.setRealtimeConnected(true)
        let slower = await engine.nextPullDelay()
        XCTAssertEqual(slower, HomeSyncEngine.pullIntervalRealtimeIdle)
        await engine.setRealtimeConnected(false)
        let back = await engine.nextPullDelay()
        XCTAssertEqual(back, HomeSyncEngine.pullIntervalIdle)
    }

    // MARK: ノートのファイルの共通の鍵と覚え

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync-live-\(UUID().uuidString)",
                                                                                 isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testCoordinatorReusesReadsUntilTheFileChanges() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = NoteFileCoordinator(cacheLimit: 2)
        let url = folder.appendingPathComponent("n1.json")
        try SyncJSON.encode(["id": .string("n1"), "title": .string("一")]).write(to: url, options: .atomic)
        XCTAssertEqual(files.readJSON(url)?["title"], .string("一"))
        XCTAssertEqual(files.cachedCount, 1)
        // ほかの所が書き換えたら、読み直す。
        try SyncJSON.encode(["id": .string("n1"), "title": .string("二番目")]).write(to: url, options: .atomic)
        XCTAssertEqual(files.readJSON(url)?["title"], .string("二番目"))
        // 消したら nil、覚えも捨てる。
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(files.readJSON(url))
        XCTAssertEqual(files.cachedCount, 0)
    }

    func testCoordinatorKeepsOnlyTheNewestFew() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = NoteFileCoordinator(cacheLimit: 2)
        for i in 0..<4 {
            let url = folder.appendingPathComponent("n\(i).json")
            try SyncJSON.encode(["id": .string("n\(i)")]).write(to: url, options: .atomic)
            _ = files.readJSON(url)
        }
        XCTAssertEqual(files.cachedCount, 2)
    }

    func testSyncWritesAndStoreWritesShareTheFile() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var doc = StudyDocument.blank(title: "共通", id: "shared-1")
        doc.pages[0].strokes = [stroke("s1")]
        let url = folder.appendingPathComponent("shared-1.json")
        try DocumentStore.encodeAndWrite(doc, to: url)
        let local = FileHomeSyncLocal(notesDirectory: folder, imagesDirectory: folder.appendingPathComponent("images"))
        // 同期が項目を足して書く（画面のモデルに無い項目）。
        local.updateDocument("shared-1") { current in
            guard var current else { return nil }
            current["mv"] = .object(["title": .string("v1")])
            return current
        }
        XCTAssertEqual(SyncJSON.object(local.document("shared-1")?["mv"])?["title"], .string("v1"))
        // 画面が保存しても、同期が書いた項目は残る（前の版から付け直す）。
        doc.title = "共通2"
        try DocumentStore.encodeAndWrite(doc, to: url)
        let json = local.document("shared-1")
        XCTAssertEqual(json?["title"], .string("共通2"))
        XCTAssertEqual(SyncJSON.object(json?["mv"])?["title"], .string("v1"))
    }
}

// MARK: テストの偽物

@MainActor
private final class UndoLog {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

private actor RealtimeRecorder {
    private(set) var requests: [HomeHTTPRequest] = []
    private(set) var changes: [HomeRealtimeMessage] = []
    private(set) var states: [Bool] = []
    func sent(_ request: HomeHTTPRequest) { requests.append(request) }
    func changed(_ message: HomeRealtimeMessage) { changes.append(message) }
    func connected(_ value: Bool) { states.append(value) }
}

/// 決まった知らせを流して終わる SSE。
private struct FakeEventStream: HomeEventStreamTransport {
    let events: [SSEEvent]

    func eventStream(_ request: HomeHTTPRequest) -> AsyncThrowingStream<SSEEvent, Error> {
        let events = self.events
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }
}
