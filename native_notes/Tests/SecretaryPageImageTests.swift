import XCTest
@testable import PrintNoteNotes

/// 秘書の命令 screen_read・page_image（にせの画面・にせの絵・にせの置き場所で。通信はしない）。
@MainActor
final class SecretaryPageImageTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_797_044_400)
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "page-image-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    /// にせの家のサーバー・画面・絵。
    private final class Fake {
        var open: SecretaryOpenPage?
        var locked: Set<String> = []
        var stored: [String: Data] = [:]
        var online = true
        var image: SecretaryPageImage? = SecretaryPageImage(jpeg: Data([0xFF, 0xD8, 1, 2]), width: 1108, height: 1568)
        var requests: [SecretaryPageImageRequest] = []
    }

    private func environment(_ fake: Fake) -> SecretaryPageImageEnvironment {
        SecretaryPageImageEnvironment(
            openPage: { fake.open },
            isLocked: { fake.locked.contains($0) },
            render: { request in
                fake.requests.append(request)
                return fake.image
            },
            shelf: SecretaryPageImageShelf(
                defaults: defaults, clock: { [unowned self] in self.now }, schedulesSweep: false,
                upload: { key, data in
                    guard fake.online else { return false }
                    fake.stored[key] = data
                    return true
                },
                remove: { key in
                    guard fake.online else { return false }
                    fake.stored[key] = nil
                    return true
                }
            )
        )
    }

    private func document(_ id: String, title: String, pages: Int) -> StudyDocument {
        var doc = StudyDocument.blank(title: title, now: now.addingTimeInterval(-3600), id: id)
        doc.pages = (0..<pages).map { StudyPage.blank(id: "\(id)-p\($0)") }
        return doc
    }

    /// 命令を1つ、本物の受け口（SecretaryActionCenter）に通して、書かれた結果を返す。
    private func run(_ action: String, _ args: SecretaryObject = [:], fake: Fake, repo: InMemorySecretaryRepository,
                     device: String? = "ipad-1", environment env: SecretaryPageImageEnvironment? = nil) async -> SecretaryObject? {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        var registry = SecretaryActionRegistry.standard()
        registry.add(SecretaryPageImageActions.definitions, SecretaryPageImageActions.handlers(env ?? environment(fake)))
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry, clock: { [unowned self] in self.now })
        center.claimSettle = 0
        var cmd: SecretaryObject = ["action": .string(action), "args": .object(args), "at": .string(SecretaryTime.jstISO(now))]
        if let device { cmd["device"] = .string(device) }
        transport.put("secretary:appcmd:c1", .object(cmd))
        await center.scanPending()
        XCTAssertTrue(center.pending.isEmpty, "確認のカードは出さない")
        return transport.value(SecretaryActionCenter.resPrefix + "c1")?.object
    }

    // MARK: - 今開いている画面

    func testScreenReadTellsTheOpenNoteAndPage() async {
        let fake = Fake()
        var doc = document("n1", title: "スキャン", pages: 10)
        doc.group = "英語"
        fake.open = SecretaryOpenPage(document: doc, pageIndex: 4)
        let repo = InMemorySecretaryRepository([doc])
        let res = await run("screen_read", fake: fake, repo: repo)
        XCTAssertEqual(res?["state"], "done")
        XCTAssertEqual(res?["summary"], "「スキャン」の 5 / 10 ページ目を開いています")
        let data = res?["data"]
        XCTAssertEqual(data?["open"], .bool(true))
        XCTAssertEqual(data?["note"], "n1")
        XCTAssertEqual(data?["page"], "n1-p4")
        XCTAssertEqual(data?["index"]?.integer, 5)
        XCTAssertEqual(data?["pages"]?.integer, 10)
        XCTAssertEqual(data?["folder"], "英語")
        XCTAssertEqual(repo.saveCount, 0)
    }

    func testScreenReadWithoutAnOpenNoteAndWithALockedOne() async {
        let fake = Fake()
        let repo = InMemorySecretaryRepository([])
        let none = await run("screen_read", fake: fake, repo: repo)
        XCTAssertEqual(none?["state"], "done")
        XCTAssertEqual(none?["data"]?["open"], .bool(false))

        fake.open = SecretaryOpenPage(document: document("n1", title: "ひみつ", pages: 1), pageIndex: 0)
        fake.locked = ["n1"]
        let locked = await run("screen_read", fake: fake, repo: repo)
        XCTAssertEqual(locked?["state"], "failed")
        XCTAssertFalse(locked?["summary"]?.string?.contains("ひみつ") ?? true)
    }

    func testBothCommandsAreReadOnlyAndNeedADevice() async {
        for def in SecretaryPageImageActions.definitions {
            XCTAssertTrue(def.readOnly, def.name)
            XCTAssertTrue(def.needsDevice, def.name)
            XCTAssertNotNil(SecretaryActionRegistry.standard().definition(def.name), def.name)
        }
        let res = await run("screen_read", fake: Fake(), repo: InMemorySecretaryRepository([]), device: nil)
        XCTAssertEqual(res?["state"], "failed")
    }

    // MARK: - ページの絵

    func testPageImageDefaultsToTheOpenPageAndUsesTheUnsavedContents() async throws {
        let fake = Fake()
        let saved = document("n1", title: "数学", pages: 3)
        var editing = saved
        editing.pages[1].strokes = [Stroke(id: "s1", color: 0xFF000000, width: 3, isMarker: false,
                                           points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 50)])]
        editing.pages[1].stickers = ["a", "b"].map {
            MarkerSticker(id: $0, rect: CGRect(x: 0, y: 0, width: 10, height: 10), color: 0xFFFFFF00)
        }
        fake.open = SecretaryOpenPage(document: editing, pageIndex: 1, revealedStickers: ["a"])
        let repo = InMemorySecretaryRepository([saved])
        let res = await run("page_image", fake: fake, repo: repo)
        XCTAssertEqual(res?["state"], "done", res?["error"]?.string ?? "")
        XCTAssertEqual(fake.requests.count, 1)
        XCTAssertEqual(fake.requests.first?.page.strokes.map(\.id), ["s1"], "まだ保存していない線も入る")
        XCTAssertEqual(fake.requests.first?.revealedStickers, ["a"])
        XCTAssertNil(fake.requests.first?.crop)

        let data = try XCTUnwrap(res?["data"]?.object)
        XCTAssertEqual(data["index"]?.integer, 2)
        XCTAssertEqual(data["hiddenStickers"]?.integer, 1)
        let image = try XCTUnwrap(data["image"]?.object)
        let key = try XCTUnwrap(image["blob"]?.string)
        XCTAssertTrue(key.hasPrefix(SecretaryPageImageShelf.keyPrefix))
        XCTAssertEqual(fake.stored[key], fake.image?.jpeg)
        XCTAssertEqual(image["mediaType"], "image/jpeg")
        XCTAssertEqual(image["until"]?.string, SecretaryTime.jstISO(now.addingTimeInterval(300)))
        // 絵そのものは結果に入れない（結果は秘書の側で長いと切られる）。
        XCTAssertLessThan(SecretaryJSON.object(res ?? [:]).byteCount, 1200)
        XCTAssertEqual(repo.saveCount, 0)
    }

    func testPageImageChoosesNoteAndPage() async {
        let fake = Fake()
        let open = document("n1", title: "数学", pages: 3), other = document("n2", title: "英語", pages: 4)
        fake.open = SecretaryOpenPage(document: open, pageIndex: 2, revealedStickers: ["x"])
        let repo = InMemorySecretaryRepository([open, other])
        _ = await run("page_image", ["page": 1], fake: fake, repo: repo)
        _ = await run("page_image", ["note": "n1"], fake: fake, repo: repo)
        _ = await run("page_image", ["note": "n2"], fake: fake, repo: repo)
        _ = await run("page_image", ["note": "n2", "page": "n2-p3"], fake: fake, repo: repo)
        XCTAssertEqual(fake.requests.map(\.page.id), ["n1-p0", "n1-p2", "n2-p0", "n2-p3"])
        // ほかのノートの付箋は、開いた時と同じく隠れたまま。
        XCTAssertEqual(fake.requests.map(\.revealedStickers), [["x"], ["x"], [], []])

        let count = fake.stored.count
        let outside = await run("page_image", ["page": 9], fake: fake, repo: repo)
        XCTAssertEqual(outside?["state"], "failed")
        let missing = await run("page_image", ["note": "nope"], fake: fake, repo: repo)
        XCTAssertEqual(missing?["state"], "failed")
        fake.open = nil
        let nothing = await run("page_image", fake: fake, repo: repo)
        XCTAssertTrue(nothing?["error"]?.string?.hasPrefix("ノートを開いていません") ?? false)
        fake.locked = ["n2"]
        let locked = await run("page_image", ["note": "n2"], fake: fake, repo: repo)
        XCTAssertEqual(locked?["state"], "failed")
        XCTAssertEqual(fake.stored.count, count, "断ったときは何も置かない")
    }

    func testCropIsCheckedAndKeptInsideThePage() throws {
        XCTAssertNil(try SecretaryPageImageActions.cropRect([:]))
        XCTAssertEqual(try SecretaryPageImageActions.cropRect(["y": 0.5]), CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        let over = try XCTUnwrap(try SecretaryPageImageActions.cropRect(["x": 0.75, "width": 0.5, "height": 0.25]))
        XCTAssertEqual(over, CGRect(x: 0.75, y: 0, width: 0.25, height: 0.25))
        let tiny = try XCTUnwrap(try SecretaryPageImageActions.cropRect(["x": 1, "y": 1, "width": 0, "height": 0]))
        XCTAssertGreaterThan(tiny.width, 0.04)
        XCTAssertLessThanOrEqual(tiny.maxX, 1.0001)
        XCTAssertThrowsError(try SecretaryPageImageActions.cropRect(["x": 50]))
        XCTAssertThrowsError(try SecretaryPageImageActions.cropRect(["y": -0.1]))
    }

    func testMissingBackgroundIsSaidPlainly() async {
        let fake = Fake()
        fake.image?.backgroundMissing = true
        fake.open = SecretaryOpenPage(document: document("n1", title: "数学", pages: 1), pageIndex: 0)
        let res = await run("page_image", fake: fake, repo: InMemorySecretaryRepository([]))
        XCTAssertEqual(res?["data"]?["backgroundMissing"], .bool(true))
        XCTAssertTrue(res?["summary"]?.string?.contains("背景がこの端末にまだ無く") ?? false)
    }

    // MARK: - 絵を消す

    func testStoredImagesAreRemovedWhenTheirTimeComes() async throws {
        let fake = Fake()
        let shelf = environment(fake).shelf
        let first = try await shelf.put(Data([1]))
        now = now.addingTimeInterval(120)
        let second = try await shelf.put(Data([2]))
        XCTAssertNotEqual(first.key, second.key)
        XCTAssertEqual(Set(fake.stored.keys), [first.key, second.key])

        now = now.addingTimeInterval(181)
        await shelf.sweep()
        XCTAssertEqual(Array(fake.stored.keys), [second.key], "5分たったものだけ消す")
        await shelf.sweep(all: true)
        XCTAssertTrue(fake.stored.isEmpty)
        XCTAssertTrue(shelf.pending.isEmpty)
    }

    func testImagesThatCouldNotBeRemovedAreRemovedAfterARestart() async throws {
        let fake = Fake()
        let placed = try await environment(fake).shelf.put(Data([1]))
        fake.online = false
        now = now.addingTimeInterval(600)
        await environment(fake).shelf.sweep()
        XCTAssertEqual(Array(fake.stored.keys), [placed.key])
        // 起動し直した後（別の棚でも、覚えたキーは残っている）。
        fake.online = true
        await environment(fake).shelf.sweep()
        XCTAssertTrue(fake.stored.isEmpty)
        XCTAssertTrue(environment(fake).shelf.pending.isEmpty)
    }

    func testAFailedUploadIsReported() async {
        let fake = Fake()
        fake.online = false
        fake.open = SecretaryOpenPage(document: document("n1", title: "数学", pages: 1), pageIndex: 0)
        let res = await run("page_image", fake: fake, repo: InMemorySecretaryRepository([]))
        XCTAssertEqual(res?["state"], "failed")
        XCTAssertTrue(res?["error"]?.string?.contains("送れませんでした") ?? false)
        XCTAssertNil(res?["data"])
    }
}
