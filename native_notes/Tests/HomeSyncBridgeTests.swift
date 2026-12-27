import XCTest
@testable import PrintNoteNotes

/// 小さなデータ（kv）・録音・PDF の背景の同期の受け口を、偽のサーバー（HomeSyncEngineTests の FakeHomeServer）で確かめる。
/// キーと形は今のアプリ（recording_sync.dart・class_questions.dart など）と同じ。PDF の背景はこのアプリだけのキー。
@MainActor
final class HomeSyncBridgeTests: XCTestCase {
    private struct Device {
        let engine: HomeSyncEngine
        let state: MemoryHomeSyncState
    }

    private func device(_ name: String, _ server: FakeHomeServer) -> Device {
        let state = MemoryHomeSyncState()
        let engine = HomeSyncEngine(api: server, local: MemoryHomeSyncLocal(), state: state,
                                    clock: HybridLogicalClock(device: name), device: name, automatic: false)
        return Device(engine: engine, state: state)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("home-sync-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "home-sync-bridge-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return defaults
    }

    /// 裏で走る送信（Task）が終わるのを待つ。
    private func waitUntil(_ what: String, _ condition: () async -> Bool) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("待っても起きなかった: \(what)")
    }

    // MARK: 大きなファイル（API）

    func testFileUploadSendsTheSameMultipartBodyFromAFile() async throws {
        let dir = try temporaryDirectory()
        let source = dir.appendingPathComponent("a.m4a")
        let payload = Data((0..<3000).map { UInt8($0 % 251) })
        try payload.write(to: source)
        let transport = FakeHomeTransport { request in
            request.method == "GET" ? FakeHomeTransport.response(404) : FakeHomeTransport.response(200)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.uploadBlobFile("recordings/a.m4a", fileURL: source)

        let post = try XCTUnwrap(transport.requests.first { $0.method == "POST" })
        XCTAssertEqual(post.path, "/api/collections/blobs/records")
        XCTAssertEqual(post.headers[HomeSyncClient.keyHeader], "k")
        let contentType = try XCTUnwrap(post.contentType)
        let prefix = "multipart/form-data; boundary="
        XCTAssertTrue(contentType.hasPrefix(prefix))
        let boundary = String(contentType.dropFirst(prefix.count))
        let id = HomeSyncRecordID.blob("recordings/a.m4a")
        // ファイルから組み立てた本文は、メモリで組み立てたもの（uploadBlob と同じ）と1バイトも違わない。
        XCTAssertEqual(post.body, HomeSyncClient.multipartBody(id: id, key: "recordings/a.m4a", data: payload, boundary: boundary))
    }

    func testFileUploadSkipsFilesAlreadyOnTheServer() async throws {
        let dir = try temporaryDirectory()
        let source = dir.appendingPathComponent("a.pdf")
        try Data([1]).write(to: source)
        let transport = FakeHomeTransport { _ in FakeHomeTransport.response(200, #"{"id":"x"}"#) }
        let client = HomeSyncClient(transport: transport, key: "k")
        try await client.uploadBlobFile("pdf/n.pdf", fileURL: source)
        XCTAssertEqual(transport.requests.map { $0.method }, ["GET"])
    }

    func testFileDownloadWritesTheServerFileToTheDestination() async throws {
        let id = HomeSyncRecordID.blob("pdf/n.pdf")
        let transport = FakeHomeTransport { request in
            if request.path == "/api/collections/blobs/records/\(id)" {
                return FakeHomeTransport.response(200, "{\"id\":\"\(id)\",\"file\":\"f_x.bin\"}")
            }
            if request.path == "/api/files/blobs/\(id)/f_x.bin" {
                return HomeHTTPResponse(status: 200, body: Data([7, 8, 9]))
            }
            return FakeHomeTransport.response(404)
        }
        let client = HomeSyncClient(transport: transport, key: "k")
        let dir = try temporaryDirectory()
        let destination = dir.appendingPathComponent("n.pdf")
        let ok = try await client.downloadBlobFile("pdf/n.pdf", to: destination)
        XCTAssertTrue(ok)
        XCTAssertEqual(try Data(contentsOf: destination), Data([7, 8, 9]))
        let missing = try await client.downloadBlobFile("pdf/other.pdf", to: dir.appendingPathComponent("other.pdf"))
        XCTAssertFalse(missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("other.pdf").path))
    }

    func testEngineFileBlobsRememberWhatIsOnTheServer() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        let dir = try temporaryDirectory()
        let source = dir.appendingPathComponent("s.bin")
        try Data([1, 2]).write(to: source)

        let sent = await a.engine.uploadBlobFile("recordings/s.bin", from: source)
        XCTAssertTrue(sent)
        let marked = await a.engine.isBlobOnServer("recordings/s.bin")
        XCTAssertTrue(marked)

        let destination = dir.appendingPathComponent("d.bin")
        let got = await b.engine.downloadBlobFile("recordings/s.bin", to: destination)
        XCTAssertTrue(got)
        XCTAssertEqual(try Data(contentsOf: destination), Data([1, 2]))
        let none = await b.engine.downloadBlobFile("recordings/missing.bin", to: dir.appendingPathComponent("m.bin"))
        XCTAssertFalse(none)

        await a.engine.removeBlob("recordings/s.bin")
        let gone = try await server.downloadBlob("recordings/s.bin")
        XCTAssertNil(gone)
        let stillMarked = await a.engine.isBlobOnServer("recordings/s.bin")
        XCTAssertFalse(stillMarked)
    }

    // MARK: 授業でわからなかったこと

    func testClassQuestionsTravelBetweenDevicesAndOlderChangesAreIgnored() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        let storeA = ClassQuestionStore(defaults: try makeDefaults())
        let storeB = ClassQuestionStore(defaults: try makeDefaults())
        let bridgeA = ClassQuestionSyncBridge(store: storeA)
        let bridgeB = ClassQuestionSyncBridge(store: storeB)
        await bridgeA.attach(to: a.engine)
        await bridgeB.attach(to: b.engine)

        let q = storeA.add("酸化数がわからない", subject: "化学", now: Date(timeIntervalSince1970: 1_000))
        XCTAssertTrue(bridgeA.hasPending)
        await bridgeA.flush(to: a.engine)
        XCTAssertFalse(bridgeA.hasPending)
        let row = await server.record("kv", HomeSyncRecordID.kv("classQuestion:\(q.id)"))
        XCTAssertEqual(row?["key"], .string("classQuestion:\(q.id)"))
        XCTAssertEqual(row?["deleted"], .bool(false))
        XCTAssertEqual(SyncJSON.string(SyncJSON.object(row?["data"])?["text"]), "酸化数がわからない")

        await b.engine.pullNow()
        XCTAssertEqual(storeB.byID(q.id)?.text, "酸化数がわからない")
        XCTAssertFalse(bridgeB.hasPending, "届いたものは送り返さない")

        // B で解決した後に、A の古い値が届いても使わない。
        storeB.setResolved(q.id, true, now: Date(timeIntervalSince1970: 2_000))
        bridgeB.receive(key: q.id, value: q.json)
        XCTAssertEqual(storeB.byID(q.id)?.resolved, true)

        await bridgeB.flush(to: b.engine)
        await a.engine.pullNow()
        XCTAssertEqual(storeA.byID(q.id)?.resolved, true)
    }

    func testClassQuestionsUnsentSurviveARestart() throws {
        let defaults = try makeDefaults()
        let first = ClassQuestionStore(defaults: defaults)
        let q = first.add("ベクトルの内積")
        let again = ClassQuestionStore(defaults: defaults)
        XCTAssertEqual(again.pendingKeys, ["classQuestion:\(q.id)"])
        again.markSent()
        XCTAssertTrue(ClassQuestionStore(defaults: defaults).pendingKeys.isEmpty)
    }

    // MARK: 暗記の途中経過

    func testQuizProgressSendsWritesAndFinishedRounds() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        let storeA = QuizProgressStore(defaults: try makeDefaults())
        let storeB = QuizProgressStore(defaults: try makeDefaults())
        let bridgeA = QuizProgressSyncBridge(store: storeA)
        let bridgeB = QuizProgressSyncBridge(store: storeB)
        await bridgeA.attach(to: a.engine)
        await bridgeB.attach(to: b.engine)

        let key = QuizProgress.keyForNote("n", weak: false)
        storeA.write(key, QuizProgress(round: ["a", "b"], answers: ["a": true], savedAt: Date()))
        XCTAssertTrue(bridgeA.hasPending)
        await bridgeA.flush(to: a.engine)
        XCTAssertFalse(bridgeA.hasPending)
        let row = await server.record("kv", HomeSyncRecordID.kv("quiz:n:all"))
        XCTAssertEqual(row?["deleted"], .bool(false))

        await b.engine.pullNow()
        XCTAssertEqual(storeB.read(key)?.answers, ["a": true])

        // 終えたら削除の行になり、ほかの端末からも消える。
        storeA.clear(key)
        await bridgeA.flush(to: a.engine)
        let gone = await server.record("kv", HomeSyncRecordID.kv("quiz:n:all"))
        XCTAssertEqual(gone?["deleted"], .bool(true))
        await b.engine.pullNow()
        XCTAssertNil(storeB.read(key))
    }

    // MARK: フォルダ

    func testFoldersSendOnlyLocalChangesAndTakeNewerRemoteOnes() throws {
        let dir = try temporaryDirectory()
        let defaults = try makeDefaults()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        FolderStore(directory: dir).update(FolderTree(folders: ["数学": 1]), now: t0)

        // 初めてつないだときの中身は送らない（今のアプリも前からある分は送らない）。
        let bridge = FolderSyncBridge(directory: dir, defaults: defaults, liveStore: { nil })
        XCTAssertFalse(bridge.hasPending)
        XCTAssertNil(bridge.takePending())

        FolderStore(directory: dir).update(FolderTree(folders: ["数学": 1, "英語": 2], favorites: ["英語"]),
                                           now: t0.addingTimeInterval(60))
        XCTAssertTrue(bridge.hasPending)
        let value = try XCTUnwrap(bridge.takePending())
        XCTAssertEqual(SyncJSON.object(SyncJSON.object(value)?["folders"])?.keys.sorted(), ["数学", "英語"])
        XCTAssertEqual(SyncJSON.object(value)?["favorites"], .array([.string("英語")]))
        XCTAssertFalse(bridge.hasPending)

        // 手元より古いものは使わない。
        let ms = Int(t0.timeIntervalSince1970 * 1000)
        let old: JSONValue = .object(["folders": .object(["古い": .number(0)]), "favorites": .array([])])
        XCTAssertFalse(bridge.receive(key: "folders", value: old, edited: ms))
        XCTAssertEqual(FolderStore(directory: dir).tree.folders, ["数学": 1, "英語": 2])

        // 新しいものは使い、送り返さない。
        let newer: JSONValue = .object(["folders": .object(["国語": .number(3)]), "favorites": .array([.string("国語")])])
        XCTAssertTrue(bridge.receive(key: "folders", value: newer, edited: ms + 120_000))
        let after = FolderStore(directory: dir)
        XCTAssertEqual(after.tree.folders, ["国語": 3])
        XCTAssertEqual(after.tree.favorites, ["国語"])
        XCTAssertFalse(bridge.hasPending)

        XCTAssertFalse(bridge.receive(key: "other", value: newer, edited: ms + 240_000))
    }

    // MARK: 予定

    func testAgendaBridgeRoutesKeysToTheHubAndIgnoresLongerExactKeys() {
        let store = InMemoryAgendaKVStore()
        let bridge = AgendaSyncBridge(hub: AgendaHub(store: store))
        let status: JSONValue = .object(["2026-12-12": .string("done")])
        XCTAssertNil(bridge.receive(prefix: "diaryStatus", key: "", value: status))
        XCTAssertEqual(store.value("diaryStatus"), status)
        // diaryStatus の後ろに何か付いたキーは別物（今のアプリの `if (id.isNotEmpty) return;`）。
        XCTAssertNil(bridge.receive(prefix: "diaryStatus", key: "x", value: .object([:])))
        XCTAssertEqual(store.value("diaryStatus"), status)

        let goals: JSONValue = .object(["goals": .array([]), "updated": .string("2026-12-12T09:00:00Z")])
        _ = bridge.receive(prefix: StudyGoals.key, key: "", value: goals)
        XCTAssertEqual(store.value(StudyGoals.key), goals)
    }

    func testAgendaRemoteUsesTheSyncServerForKvAndAssignments() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        await server.putRaw("kv", HomeSyncRecordID.kv("studyGoals"), [
            "key": .string("studyGoals"), "data": .object(["updated": .string("x")]), "deleted": .bool(false),
        ])
        await server.putRaw("kv", HomeSyncRecordID.kv("goalCoach"), [
            "key": .string("goalCoach"), "data": .object([:]), "deleted": .bool(true),
        ])
        await server.putRaw("assignments", "a1", ["title": .string("問1"), "for_date": .string("2026-12-12")])
        let remote = HomeSyncAgendaRemote(engine: a.engine, api: server)

        let goals = try await remote.getKV("studyGoals")
        XCTAssertEqual(goals, .object(["updated": .string("x")]))
        let deleted = try await remote.getKV("goalCoach")
        XCTAssertNil(deleted)
        let missing = try await remote.getKV("nothing")
        XCTAssertNil(missing)

        let list = try await remote.listAssignments()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(SyncJSON.string(SyncJSON.object(list.first)?["title"]), "問1")

        try await remote.putKV("agenda:2026-12-12", .object(["items": .array([])]))
        let row = await server.record("kv", HomeSyncRecordID.kv("agenda:2026-12-12"))
        XCTAssertEqual(row?["key"], .string("agenda:2026-12-12"))
        XCTAssertEqual(row?["deleted"], .bool(false))
        XCTAssertEqual(row?["device"], .string("dA"))
    }

    func testAgendaJobsGoToTheAIServerWithItsToken() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let fake = FakeAITransport([.json(200, ["job": "j1"]), .json(200, ["state": "done"])])
        var remote = HomeSyncAgendaRemote(engine: a.engine, api: server)
        remote.aiSettings = {
            AIServerSettings(baseURL: "https://lan.example/", alternateURL: "", token: " tok ", rootCertificatePEM: "")
        }
        remote.makeAITransport = { _ in fake }

        let job = try await remote.startAgendaJob(date: "2026-12-12", request: "数学を多めに")
        XCTAssertEqual(job, "j1")
        let status = try await remote.agendaJobStatus("j1")
        XCTAssertEqual(SyncJSON.string(SyncJSON.object(status)?["state"]), "done")

        XCTAssertEqual(fake.requests.map { $0.url?.absoluteString },
                       ["https://lan.example/ai/agenda", "https://lan.example/ai/agenda/j1"])
        XCTAssertEqual(fake.requests.map { $0.httpMethod }, ["POST", "GET"])
        XCTAssertEqual(fake.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(fake.sentBodies.first?["date"] as? String, "2026-12-12")
        XCTAssertEqual(fake.sentBodies.first?["request"] as? String, "数学を多めに")
    }

    func testAgendaJobsTryTheNextAddressAfterACertificateFailure() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        // .cancelled は、アプリが証明書を断ったとき（取り消しではない）。
        let fake = FakeAITransport([.failure(URLError(.cancelled)), .json(200, ["job": "j2"])])
        var remote = HomeSyncAgendaRemote(engine: a.engine, api: server)
        remote.aiSettings = {
            AIServerSettings(baseURL: "https://lan.example", alternateURL: "https://vpn.example", token: "tok", rootCertificatePEM: "")
        }
        remote.makeAITransport = { _ in fake }
        let job = try await remote.startAgendaJob(date: "2026-12-12", request: "")
        XCTAssertEqual(job, "j2")
        XCTAssertEqual(fake.requests.map { $0.url?.host }, ["lan.example", "vpn.example"])
    }

    func testAgendaJobsNeedTheAISettings() async {
        let server = FakeHomeServer()
        let a = device("dA", server)
        var remote = HomeSyncAgendaRemote(engine: a.engine, api: server)
        remote.aiSettings = { AIServerSettings() }
        do {
            _ = try await remote.startAgendaJob(date: "2026-12-12", request: "")
            XCTFail("設定が無ければ始めない")
        } catch {
            XCTAssertTrue(error is AgendaServerError)
        }
    }

    // MARK: 録音

    func testRecordingsTravelAsFileThenKvAndAudioIsFetchedOnDemand() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        let storeA = RecordingStore(directory: try temporaryDirectory())
        let storeB = RecordingStore(directory: try temporaryDirectory())
        let bridgeA = RecordingSyncBridge(store: storeA, state: a.state)
        let bridgeB = RecordingSyncBridge(store: storeB, state: b.state)
        await bridgeA.attach(to: a.engine)
        await bridgeB.attach(to: b.engine)

        let recording = NoteRecording(id: "r1", docID: "n1", fileName: "n1_1700000000000.m4a",
                                      startedAt: NoteRecording.date(milliseconds: 1_700_000_000_000),
                                      durationMilliseconds: 5_000, pageIndex: 0)
        try Data([9, 8, 7]).write(to: storeA.fileURL(for: recording))
        storeA.add(recording)
        XCTAssertTrue(bridgeA.hasPending)
        await bridgeA.uploadPending(force: true)
        XCTAssertFalse(bridgeA.hasPending)

        // 音声（blob）と情報（kv）。今のアプリと同じキー。
        let blob = try await server.downloadBlob("recordings/n1_1700000000000.m4a")
        XCTAssertEqual(blob, Data([9, 8, 7]))
        let row = await server.record("kv", HomeSyncRecordID.kv("recording:r1"))
        XCTAssertEqual(SyncJSON.string(SyncJSON.object(row?["data"])?["file"]), "n1_1700000000000.m4a")

        // 文字起こし・要約。
        let insight = RecordingInsight(segments: [TranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "こんにちは")],
                                       summary: "あいさつ", transcribedAt: Date(timeIntervalSince1970: 1_700_000_100),
                                       summarizedAt: nil)
        storeA.storeInsight(id: "r1", insight)
        await waitUntil("文字起こしが届く") {
            await server.record("kv", HomeSyncRecordID.kv("recordingInsight:r1")) != nil
        }

        await b.engine.pullNow()
        XCTAssertEqual(storeB.recording(id: "r1")?.fileName, "n1_1700000000000.m4a")
        XCTAssertFalse(storeB.hasFile(recording), "音声は再生するまで取らない")
        XCTAssertEqual(storeB.insight(id: "r1").summary, "あいさつ")
        XCTAssertFalse(bridgeB.hasPending, "届いたものは送り返さない")

        let url = try await storeB.ensureLocalFile(recording)
        XCTAssertEqual(try Data(contentsOf: url), Data([9, 8, 7]))

        // 消すと、ほかの端末からも、サーバーの音声も消える。
        storeA.delete(recording)
        await waitUntil("録音の削除が届く") {
            let deleted = await server.record("kv", HomeSyncRecordID.kv("recording:r1"))?["deleted"] == .bool(true)
            let blob = try? await server.downloadBlob("recordings/n1_1700000000000.m4a")
            return deleted && blob == nil
        }
        await b.engine.pullNow()
        XCTAssertNil(storeB.recording(id: "r1"))
        XCTAssertFalse(storeB.hasFile(recording))
    }

    func testRecordingsWaitWhileOfflineAndOldOnesAreBackfilled() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let store = RecordingStore(directory: try temporaryDirectory())
        let recording = NoteRecording(id: "r2", docID: "n1", fileName: "n1_1700000001000.m4a",
                                      startedAt: NoteRecording.date(milliseconds: 1_700_000_001_000),
                                      durationMilliseconds: 1_000, pageIndex: 0)
        // 同期をつなぐ前からあった録音。
        try Data([1]).write(to: store.fileURL(for: recording))
        store.add(recording)

        let bridge = RecordingSyncBridge(store: store, state: a.state)
        await bridge.attach(to: a.engine)
        await server.setOffline(true)
        await bridge.backfill()
        XCTAssertTrue(bridge.hasPending, "つながらなければ覚えておく")

        await server.setOffline(false)
        await bridge.uploadPending(force: true)
        XCTAssertFalse(bridge.hasPending)
        let row = await server.record("kv", HomeSyncRecordID.kv("recording:r2"))
        XCTAssertEqual(row?["deleted"], .bool(false))

        // 送り済みの録音は、もう一度は送らない。
        await bridge.backfill()
        XCTAssertFalse(bridge.hasPending)
    }

    func testRecordingsWithUnsafeFileNamesAreIgnored() throws {
        let store = RecordingStore(directory: try temporaryDirectory())
        let bridge = RecordingSyncBridge(store: store, state: MemoryHomeSyncState())
        bridge.receiveRecording(id: "bad", value: .object([
            "id": .string("bad"), "doc": .string("n1"), "file": .string("../evil.m4a"),
            "at": .number(1_700_000_000_000), "ms": .number(0), "page": .number(0),
        ]))
        XCTAssertNil(store.recording(id: "bad"))
    }

    // MARK: PDF の背景

    func testPDFBackgroundTravelsAsBlobAndPageMap() async throws {
        let server = FakeHomeServer()
        let a = device("dA", server)
        let b = device("dB", server)
        let notesA = try temporaryDirectory(), pdfA = try temporaryDirectory()
        let notesB = try temporaryDirectory(), pdfB = try temporaryDirectory()
        let pdfData = Data("%PDF-1.4 test".utf8)

        try Data(#"{"id":"n1","sync":true}"#.utf8).write(to: notesA.appendingPathComponent("n1.json"))
        try pdfData.write(to: DocumentStore.pdfFile(in: pdfA, noteID: "n1"))
        try JSONEncoder().encode(["p1": 0, "p2": 1]).write(to: DocumentStore.pageMapFile(in: pdfA, noteID: "n1"))
        // 「この端末だけ」のノートは送らない。
        try Data(#"{"id":"n2","sync":false}"#.utf8).write(to: notesA.appendingPathComponent("n2.json"))
        try Data("%PDF local".utf8).write(to: DocumentStore.pdfFile(in: pdfA, noteID: "n2"))
        try JSONEncoder().encode(["q1": 0]).write(to: DocumentStore.pageMapFile(in: pdfA, noteID: "n2"))

        let bridgeA = PDFBackgroundSyncBridge(pdfDirectory: pdfA, notesDirectory: notesA, state: a.state)
        let bridgeB = PDFBackgroundSyncBridge(pdfDirectory: pdfB, notesDirectory: notesB, state: b.state)
        final class Arrivals { var ids: [String] = [] }
        let arrivals = Arrivals()
        bridgeB.onPDFArrived = { arrivals.ids.append($0) }
        await bridgeA.attach(to: a.engine)
        await bridgeB.attach(to: b.engine)

        await bridgeA.pushAll(force: true)
        let blob = try await server.downloadBlob("pdf/n1.pdf")
        XCTAssertEqual(blob, pdfData)
        let row = await server.record("kv", HomeSyncRecordID.kv("pdfPages:n1"))
        XCTAssertEqual(PDFBackgroundSyncBridge.pages(from: row?["data"]), ["p1": 0, "p2": 1])
        XCTAssertEqual(SyncJSON.string(SyncJSON.object(row?["data"])?["pdf"]), "pdf/n1.pdf")
        let localOnly = try await server.downloadBlob("pdf/n2.pdf")
        XCTAssertNil(localOnly)
        let localOnlyRow = await server.record("kv", HomeSyncRecordID.kv("pdfPages:n2"))
        XCTAssertNil(localOnlyRow)

        // 変わっていなければ、もう送らない。
        let writes = await server.writes
        await bridgeA.pushAll(force: true)
        let writesAgain = await server.writes
        XCTAssertEqual(writesAgain, writes)

        // 受け取った側: 対応表はすぐ書き、PDF は後で取る。
        await b.engine.pullNow()
        XCTAssertEqual(PDFPageMapFile.read(DocumentStore.pageMapFile(in: pdfB, noteID: "n1")), ["p1": 0, "p2": 1])
        XCTAssertFalse(bridgeB.hasPDF("n1"))
        XCTAssertEqual(bridgeB.wantedNoteIDs, ["n1"])
        let fetched = await bridgeB.fetchWanted { true }
        XCTAssertEqual(fetched, 1)
        XCTAssertEqual(try Data(contentsOf: DocumentStore.pdfFile(in: pdfB, noteID: "n1")), pdfData)
        XCTAssertEqual(arrivals.ids, ["n1"])
        XCTAssertTrue(bridgeB.wantedNoteIDs.isEmpty)

        // 受け取ったものは送り返さない。
        try Data(#"{"id":"n1","sync":true}"#.utf8).write(to: notesB.appendingPathComponent("n1.json"))
        let beforeEcho = await server.writes
        await bridgeB.pushAll(force: true)
        let afterEcho = await server.writes
        XCTAssertEqual(afterEcho, beforeEcho)

        // ページを複製した（対応表が増えた）ら送り直し、開いている画面に知らせる。
        PDFPageMapFile.addAliases(["p3": "p1"], at: DocumentStore.pageMapFile(in: pdfA, noteID: "n1"))
        await bridgeA.push(noteID: "n1")
        await b.engine.pullNow()
        XCTAssertEqual(PDFPageMapFile.read(DocumentStore.pageMapFile(in: pdfB, noteID: "n1")), ["p1": 0, "p2": 1, "p3": 0])
        XCTAssertEqual(arrivals.ids, ["n1", "n1"])

        // ノートを消すと、サーバーからも、ノートの無くなった端末からも消える。
        bridgeA.noteWillDelete("n1")
        await waitUntil("PDF の削除が届く") {
            let deleted = await server.record("kv", HomeSyncRecordID.kv("pdfPages:n1"))?["deleted"] == .bool(true)
            let blob = try? await server.downloadBlob("pdf/n1.pdf")
            return deleted && blob == nil
        }
        try FileManager.default.removeItem(at: notesB.appendingPathComponent("n1.json"))
        await b.engine.pullNow()
        XCTAssertFalse(bridgeB.hasPDF("n1"))
        XCTAssertTrue(PDFPageMapFile.read(DocumentStore.pageMapFile(in: pdfB, noteID: "n1")).isEmpty)
    }

    func testPDFPageMapValuesAreChecked() {
        XCTAssertNil(PDFBackgroundSyncBridge.pages(from: nil))
        XCTAssertNil(PDFBackgroundSyncBridge.pages(from: .object(["pdf": .string("pdf/x.pdf")])))
        let value: JSONValue = .object(["pages": .object([
            "p1": .number(0), "p2": .number(-1), "p3": .number(1.5), "p4": .string("2"), "": .number(3), "p5": .number(4),
        ])])
        XCTAssertEqual(PDFBackgroundSyncBridge.pages(from: value), ["p1": 0, "p5": 4])
        XCTAssertEqual(PDFBackgroundSyncBridge.kvValue(noteID: "n", pages: ["a": 2]),
                       .object(["pages": .object(["a": .number(2)]), "pdf": .string("pdf/n.pdf")]))
    }

    // MARK: 受け口を増やしたときの受け取り直し

    func testKvIsRedeliveredOnceAfterNewHandlers() {
        let state = MemoryHomeSyncState()
        state.set("cursor:kv", .string("2026-12-01 00:00:00.000Z"))
        state.set("cursorId:kv", .string("abc"))
        state.set("cursor:notes", .string("2026-12-01 00:00:00.000Z"))
        HomeSyncController.redeliverKvIfNeeded(state: state)
        XCTAssertNil(state.value("cursor:kv"))
        XCTAssertNil(state.value("cursorId:kv"))
        XCTAssertEqual(state.string("cursor:notes"), "2026-12-01 00:00:00.000Z", "ノートの位置はそのまま")

        state.set("cursor:kv", .string("2026-12-02 00:00:00.000Z"))
        HomeSyncController.redeliverKvIfNeeded(state: state)
        XCTAssertEqual(state.string("cursor:kv"), "2026-12-02 00:00:00.000Z", "2回目は戻さない")
    }
}
