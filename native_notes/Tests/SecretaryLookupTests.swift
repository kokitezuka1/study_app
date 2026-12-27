import XCTest
@testable import PrintNoteNotes

/// 速く探すための命令（activity_log・notes_search・read_many・sync_now）。通信はしない。
@MainActor
final class SecretaryLookupTests: XCTestCase {
    /// 2026-12-12 12:00:00（日本時間）。
    private let base = Date(timeIntervalSince1970: 1_797_044_400)
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lookup-\(UUID().uuidString)")
        suite = "lookup-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func notes() -> [StudyDocument] {
        var a = StudyDocument.blank(title: "世界史", now: base, id: "n1")
        a.pages = (0..<5).map { StudyPage.blank(id: "a\($0)") }
        a.pages[1].extra["txt"] = .string("ルソーは社会契約説を説いた。\nロック")
        a.pages[3].extra["handwrittenText"] = .string("社 会 契 約 説 と 社会契約説")
        var b = StudyDocument.blank(title: "社会契約説まとめ", now: base.addingTimeInterval(-100), id: "n2")
        b.pages = [StudyPage.blank(id: "b0")]
        b.pages[0].textNotes = [TextNote(id: "t", rect: CGRect(x: 0, y: 0, width: 10, height: 10), text: "Ｈｏｂｂｅｓ が 書いた",
                                         color: TextNote.defaultColor, fontSize: 20)]
        return [a, b]
    }

    private func run(_ action: String, _ args: SecretaryObject, repo: InMemorySecretaryRepository, log: ActivityLog? = nil,
                     sync: SecretarySyncEnvironment? = nil) async -> (result: SecretaryObject?, transport: InMemorySecretaryTransport) {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        var registry = SecretaryActionRegistry.standard()
        let shelf = SecretaryPageImageShelf(defaults: defaults, clock: { [base] in base }, schedulesSweep: false,
                                            upload: { _, _ in true }, remove: { _ in true })
        let page = SecretaryPageImageEnvironment(
            openPage: { nil }, isLocked: { _ in false },
            render: { _ in SecretaryPageImage(jpeg: Data([0xFF, 0xD8]), width: 100, height: 140) }, shelf: shelf)
        registry.add(SecretaryPageImageActions.definitions, SecretaryPageImageActions.handlers(page))
        if let sync { SecretarySyncAction.install(into: &registry, environment: sync) }
        SecretaryLookupActions.install(into: &registry, log: log ?? ActivityLog(directory: folder))
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry, clock: { [base] in base })
        center.activity = log
        transport.put("secretary:appcmd:c1", [
            "action": .string(action), "args": .object(args), "at": .string(SecretaryTime.jstISO(base)), "device": "ipad-1",
        ])
        await center.scanNewest()
        XCTAssertTrue(center.pending.isEmpty)
        return (transport.value(SecretaryActionCenter.resPrefix + "c1")?.object, transport)
    }

    // MARK: 文字を探す

    func testSearchFindsTextOnPagesAndTitlesInOneWrite() async {
        let repo = InMemorySecretaryRepository(notes())
        let (res, transport) = await run("notes_search", ["query": "社会契約説"], repo: repo)
        XCTAssertEqual(res?["state"], "done")
        XCTAssertEqual(res?["data"]?["results"]?.array?.compactMap { $0["pageId"]?.string }, ["a1", "a3"])
        XCTAssertEqual(res?["data"]?["titleMatches"]?.array?.compactMap { $0["note"]?.string }, ["n2"])
        XCTAssertEqual(transport.writes.filter { $0.hasSuffix("c1") }.count, 1, "答えを書く1回だけ")
    }

    func testSearchCanCarryThePicture() async {
        let (res, _) = await run("notes_search", ["query": "社会契約説", "image": true], repo: InMemorySecretaryRepository(notes()))
        XCTAssertNotNil(res?["data"]?["image"]?["blob"]?.string)
        XCTAssertTrue(res?["summary"]?.string?.contains("絵は「世界史」の 4 ページ目") ?? false, res?["summary"]?.string ?? "")
    }

    /// 前の探し方（ページごとに全部をそろえて数える）と、同じ答えになるか。
    func testQuickFilterNeverMissesWhatTheRealSearchFinds() {
        let texts = ["社会契約説", "社 会\t契約　説", "Ｈｏｂｂｅｓ", "hobbes HOBBES", "ガギグ", "カ\u{3099}キ\u{3099}", "café", "①②", "ｶﾞｷﾞ",
                     "社会\n契約説", "ﬁne", "Ｃａｆé", "半角 half", "㍿", "〜~", "", "ＡＢ　ｃ１２"]
        let words = ["社会契約説", "hobbes", "Hobbes", "ガギ", "カ゛", "café", "cafe", "1", "①", "会契", "説\n", "fine", "half", "ab", "ｃ12", "~", "株式会社"]
        for text in texts {
            var page = StudyPage.blank(id: "p")
            page.extra["txt"] = .string(text)
            for word in words where !SearchText.normalize(word).isEmpty {
                let found = !NoteSearch.search(word, pages: [page], layouts: [:], onlyPage: 0).isEmpty
                if found {
                    XCTAssertTrue(QuickTextFilter(SearchText.normalize(word)).mayContain(page), "「\(text)」から「\(word)」を落とした")
                }
            }
        }
    }

    // MARK: 動きの記録

    func testActivityLogAnswersPagesWrittenToday() async {
        let log = ActivityLog(directory: folder)
        let repo = InMemorySecretaryRepository(notes())
        log.add(ActivityEntry(start: base.addingTimeInterval(-3600), note: "n1", title: "前の題", page: "a2", number: 9, counts: [.write: 40]))
        log.add(ActivityEntry(start: base.addingTimeInterval(-90_000), note: "n1", title: "世界史", page: "a0", number: 1, counts: [.write: 3]))
        let (res, _) = await run("activity_log", [:], repo: repo, log: log)
        XCTAssertEqual(res?["data"]?["text"], "11:00 「世界史」3ページ目: 書いた40本")
        XCTAssertEqual(res?["data"]?["latest"]?["index"]?.integer, 3)
        XCTAssertNil(res?["data"]?["note"], "記録のある日は、断りを付けない")
        let (yesterday, _) = await run("activity_log", ["from": "2026-12-11", "to": "2026-12-11", "image": true], repo: repo, log: log)
        XCTAssertEqual(yesterday?["data"]?["text"], "11:00 「世界史」1ページ目: 書いた3本")
        XCTAssertNotNil(yesterday?["data"]?["image"])
        XCTAssertNotNil(yesterday?["data"]?["note"], "記録を始めた日は、始まりの時刻を添える")
    }

    func testActivityLogRefusesUnknownKindsAndReversedDates() async {
        let repo = InMemorySecretaryRepository(notes())
        let kinds = await run("activity_log", ["kinds": ["dance"]], repo: repo).result
        XCTAssertEqual(kinds?["state"], "failed")
        let dates = await run("activity_log", ["from": "2026-12-12", "to": "2026-12-01"], repo: repo).result
        XCTAssertEqual(dates?["state"], "failed")
    }

    // MARK: まとめて読む

    func testReadManyAnswersSeveralReadsAtOnceAndLiftsThePicture() async {
        let steps: SecretaryJSON = [
            ["action": "notes_search", "args": ["query": "社会契約説"]],
            ["action": "page_image", "args": ["note": "n1", "page": "a1"]],
            ["action": "note_read", "args": ["note": "無い"]],
        ]
        let (res, transport) = await run("read_many", ["steps": steps], repo: InMemorySecretaryRepository(notes()))
        XCTAssertEqual(res?["state"], "done", res?["summary"]?.string ?? "")
        XCTAssertEqual(res?["data"]?["steps"]?.array?.count, 3)
        XCTAssertNotNil(res?["data"]?["image"]?["blob"])
        XCTAssertNotNil(res?["data"]?["steps"]?.array?[2]["error"])
        XCTAssertEqual(transport.writes.filter { $0.hasSuffix("c1") }.count, 1)
    }

    func testReadManyRefusesAnythingThatWrites() async {
        let repo = InMemorySecretaryRepository(notes())
        for name in ["note_rename", "batch", "read_many", "open", "sync_now", "notes_delete"] {
            let res = await run("read_many", ["steps": [["action": .string(name), "args": [:]]]], repo: repo).result
            XCTAssertEqual(res?["state"], "failed", name)
        }
        XCTAssertEqual(repo.saveCount, 0)
    }

    // MARK: 今すぐ同期

    func testSyncNowReportsWhatIsLeftAndWhy() async {
        let repo = InMemorySecretaryRepository(notes())
        var asked: [String?] = []
        let env = SecretarySyncEnvironment(isReady: { true }, sync: { asked.append($0) }, state: {
            SecretarySyncState(books: 2, onServer: 1, waiting: [.init(note: "n1", bytes: 80 << 20, reason: "サーバーの上限（60MB）より大きい")],
                               confirmed: true, lastSyncAt: Date(timeIntervalSince1970: 1_797_044_400))
        })
        let res = await run("sync_now", ["note": "n1"], repo: repo, sync: env).result
        XCTAssertEqual(asked, ["n1"])
        XCTAssertEqual(res?["summary"], "同期が終わりました。本は 2 冊のうち 1 冊がサーバーにあります。「世界史」はサーバーの上限（60MB）より大きい")
        XCTAssertEqual(res?["data"]?["finished"], .bool(true))
        XCTAssertEqual(res?["data"]?["waitingBooks"]?.array?.first?["mb"]?.number, 80)
        let look = await run("sync_now", ["start": false], repo: repo, sync: env).result
        XCTAssertEqual(look?["state"], "done")
        XCTAssertEqual(asked.count, 1, "start が false なら始めない")
    }

    func testSyncNowDoesNotWaitForABigBook() async {
        let env = SecretarySyncEnvironment(isReady: { true }, sync: { _ in try? await Task.sleep(nanoseconds: 3_000_000_000) },
                                           state: { SecretarySyncState(books: 1, waiting: [.init(note: "n1", bytes: 1)], sending: "n1") })
        let start = Date()
        let res = await run("sync_now", ["wait": 1], repo: InMemorySecretaryRepository(notes()), sync: env).result
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5)
        XCTAssertEqual(res?["data"]?["finished"], .bool(false))
        XCTAssertTrue(res?["summary"]?.string?.contains("「世界史」は送っている途中") ?? false)
        try? await Task.sleep(nanoseconds: 2_500_000_000) // 次のテストに残さない
    }

    func testSyncNowCannotTouchSettings() async {
        XCTAssertEqual(Set(SecretarySyncAction.definition.args.keys), ["note", "start", "wait"])
        let env = SecretarySyncEnvironment(isReady: { false }, sync: { _ in XCTFail("始めない") }, state: { SecretarySyncState() })
        let res = await run("sync_now", [:], repo: InMemorySecretaryRepository(notes()), sync: env).result
        XCTAssertEqual(res?["state"], "failed")
        let extra = await run("sync_now", ["address": "https://x"], repo: InMemorySecretaryRepository(notes()), sync: env).result
        XCTAssertEqual(extra?["state"], "failed")
    }
}
