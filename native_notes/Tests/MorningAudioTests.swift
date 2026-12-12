import XCTest
@testable import PrintNoteNotes

/// 朝の音声（サーバーの情報の読み方・朝の提案の決まり・端末に置く数）と、自宅サーバーへの要求。
final class MorningAudioTests: XCTestCase {
    private let calendar = ReminderSchedule.localCalendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testParsesTheServerInfo() throws {
        let raw = try JSONSerialization.jsonObject(with: Data("""
        {"date":"2026-12-12","key":"morning-audio/2026-12-12.m4a","title":"12/12 の連絡","size":5760000,
         "history":["2026-12-10","2026-12-11","",3]}
        """.utf8))
        let info = try XCTUnwrap(MorningAudioInfo.from(raw))
        XCTAssertEqual(info.date, "2026-12-12")
        XCTAssertEqual(info.key, "morning-audio/2026-12-12.m4a")
        XCTAssertEqual(info.title, "12/12 の連絡")
        XCTAssertEqual(info.size, 5_760_000)
        XCTAssertEqual(info.history, ["2026-12-10", "2026-12-11"])
        XCTAssertEqual(MorningAudioPromptRule.dates(info), ["2026-12-12", "2026-12-11", "2026-12-10"])
    }

    func testRejectsBrokenInfo() {
        XCTAssertNil(MorningAudioInfo.from(nil))
        XCTAssertNil(MorningAudioInfo.from(["date": "2026-12-12"]))
        XCTAssertNil(MorningAudioInfo.from(["date": "", "key": "x"]))
        XCTAssertEqual(MorningAudioPromptRule.dates(nil), [])
    }

    func testKeyAndMinutes() {
        XCTAssertEqual(MorningAudioInfo.keyFor("2026-12-01"), "morning-audio/2026-12-01.m4a")
        XCTAssertEqual(MorningAudioInfo.minutes(size: 0), 1)
        XCTAssertEqual(MorningAudioInfo.minutes(size: 5_760_000), 3)
        XCTAssertEqual(MorningAudioInfo.minutes(size: 500_000_000), 60)
    }

    func testPromptOnlyInTheMorningForTodaysAudio() {
        let empty = MorningAudioPromptState()
        XCTAssertTrue(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: empty, now: date(2026, 12, 12, 7), calendar: calendar))
        XCTAssertFalse(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: empty, now: date(2026, 12, 12, 3, 59), calendar: calendar))
        XCTAssertFalse(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: empty, now: date(2026, 12, 12, 12), calendar: calendar))
        XCTAssertFalse(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-11", state: empty, now: date(2026, 12, 12, 7), calendar: calendar))
        XCTAssertFalse(MorningAudioPromptRule.shouldPrompt(infoDate: nil, state: empty, now: date(2026, 12, 12, 7), calendar: calendar))
    }

    func testLaterCanBeChosenThreeTimesAndChoicesStick() {
        let now = date(2026, 12, 12, 7)
        var state = MorningAudioPromptState()
        for _ in 0..<3 {
            XCTAssertTrue(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: state, now: now, calendar: calendar))
            state = MorningAudioPromptRule.afterShown(state, today: "2026-12-12")
        }
        XCTAssertEqual(state.shown, 3)
        XCTAssertFalse(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: state, now: now, calendar: calendar))

        let listened = MorningAudioPromptRule.afterChoice(MorningAudioPromptState(date: "2026-12-12", shown: 1), choice: "listen", today: "2026-12-12")
        XCTAssertEqual(listened, MorningAudioPromptState(date: "2026-12-12", shown: 1, choice: "listen"))
        XCTAssertFalse(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: listened, now: now, calendar: calendar))

        // 次の日は数え直す。
        let yesterday = MorningAudioPromptState(date: "2026-12-11", shown: 3, choice: "skip")
        XCTAssertTrue(MorningAudioPromptRule.shouldPrompt(infoDate: "2026-12-12", state: yesterday, now: now, calendar: calendar))
        XCTAssertEqual(MorningAudioPromptRule.afterShown(yesterday, today: "2026-12-12"), MorningAudioPromptState(date: "2026-12-12", shown: 1))
    }

    func testKeepsOnlyTheNewestSevenFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("morning-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for day in 1...9 {
            let target = folder.appendingPathComponent(String(format: "2026-12-%02d.m4a", day))
            XCTAssertTrue(MorningAudio.write(Data([1, 2, 3]), to: target, directory: folder, keep: 7))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, (3...9).map { String(format: "2026-12-%02d.m4a", $0) })
    }

    // MARK: 自宅サーバー

    func testRecordIdMatchesTheFlutterApp() {
        XCTAssertEqual(NotifyHomeServerClient.recordId("k:morningAudio"), "906060c471d3ab8")
        XCTAssertEqual(NotifyHomeServerClient.recordId("b:morning-audio/2026-12-12.m4a"), "64da438781dbcbe")
    }

    func testDownloadsABlobWithTheSyncKey() async throws {
        let transport = NotifyFakeTransport(responses: [
            "/api/collections/blobs/records/64da438781dbcbe": (200, Data(#"{"id":"64da438781dbcbe","file":"audio_abc.bin"}"#.utf8)),
            "/api/files/blobs/64da438781dbcbe/audio_abc.bin": (200, Data([9, 8, 7])),
        ])
        let client = NotifyHomeServerClient(
            settings: NotifyServerSettings(baseURL: "https://example.invalid/", aiToken: "", syncKey: "key"),
            transport: transport
        )
        let data = try await client.downloadBlob("morning-audio/2026-12-12.m4a")
        XCTAssertEqual(data, Data([9, 8, 7]))
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "X-Printnote-Key"), "key")
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(requests.first?.url?.absoluteString, "https://example.invalid/api/collections/blobs/records/64da438781dbcbe")
    }

    func testMissingKvIsNil() async throws {
        let client = NotifyHomeServerClient(
            settings: NotifyServerSettings(baseURL: "https://example.invalid", syncKey: "key"),
            transport: NotifyFakeTransport(responses: [:])
        )
        let data = try await client.kvRecordData("morningAudio")
        XCTAssertNil(data)
        XCTAssertNil(NotifyHomeServerClient.kvValue(from: data))
        XCTAssertEqual(
            NotifyHomeServerClient.kvValue(from: Data(#"{"data":{"date":"2026-12-12"}}"#.utf8)) as? [String: String],
            ["date": "2026-12-12"]
        )
    }

    func testEmptyServerURLFails() async {
        let client = NotifyHomeServerClient(settings: NotifyServerSettings(), transport: NotifyFakeTransport(responses: [:]))
        do {
            _ = try await client.request("GET", "/ai/podcast/x")
            XCTFail("URL が空なら失敗する")
        } catch let error as NotifyServerError {
            XCTAssertEqual(error.message, "サーバーのURLが未設定です")
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertFalse(NotifyServerSettings().hasAI)
        XCTAssertFalse(NotifyServerSettings().hasSync)
        XCTAssertTrue(NotifyServerSettings(baseURL: "https://example.invalid", aiToken: "t").hasAI)
    }

    func testBearerIsSentForAIRequests() async throws {
        let transport = NotifyFakeTransport(responses: ["/ai/podcast/job1": (200, Data(#"{"state":"running"}"#.utf8))])
        let client = NotifyHomeServerClient(
            settings: NotifyServerSettings(baseURL: "https://example.invalid", aiToken: "token"),
            transport: transport
        )
        let response = try await client.request("GET", "/ai/podcast/job1")
        XCTAssertEqual(response.json()["state"] as? String, "running")
        let first = await transport.requests.first
        XCTAssertEqual(first?.value(forHTTPHeaderField: "Authorization"), "Bearer token")
    }
}

/// 通信の偽物（パスごとに決めた返事。無ければ 404）。
actor NotifyFakeTransport: NotifyHTTPTransport {
    private let responses: [String: (Int, Data)]
    private(set) var requests: [URLRequest] = []

    init(responses: [String: (Int, Data)]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let path = request.url?.path ?? ""
        let (status, data) = responses[path] ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}
