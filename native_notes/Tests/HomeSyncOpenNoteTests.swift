import XCTest
@testable import PrintNoteNotes

/// 開いている編集画面があるノートへ、ほかの端末の変更が届く時の試験（画面は、少し遅れてファイルを読み直す）。
///
/// 画面のかわりの `Screen` は、本物と同じく「自分の持っている版」を丸ごと保存し、読み直した時だけ
/// `noteReloaded` を知らせる。
@MainActor
final class HomeSyncOpenNoteTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/tmp")
    private var server = FakeHomeServer()
    private lazy var clockBox = Box()

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64 = 1_798_000_000_000
        var ms: Int64 {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    @MainActor
    private final class Screen {
        let engine: HomeSyncEngine
        let local: FileHomeSyncLocal
        let counter = OpenNoteCounter()
        var token: OpenNoteCounter.Token?
        var document: StudyDocument
        private let url: URL
        private let box: Box
        private(set) var loadedStamp: String?

        init(_ name: String, folder: URL, server: FakeHomeServer, box: Box, document: StudyDocument, open: Bool = true) {
            let notes = folder.appendingPathComponent(name)
            local = FileHomeSyncLocal(notesDirectory: notes, imagesDirectory: notes.appendingPathComponent("images"))
            url = notes.appendingPathComponent("\(document.id).json")
            self.document = document
            self.box = box
            let counter = self.counter
            engine = HomeSyncEngine(api: server, local: local, state: MemoryHomeSyncState(),
                                    clock: HybridLogicalClock(device: name, now: { box.ms }), device: name, automatic: false,
                                    isNoteOpen: { counter.isOpen($0) },
                                    now: { Date(timeIntervalSince1970: Double(box.ms) / 1000) })
            if open { token = counter.open(document.id) }
        }

        /// 本人が画面で変えて、画面の版を丸ごと保存する。
        func edit(_ change: (inout StudyDocument) -> Void) async throws {
            box.ms += 1000
            change(&document)
            document.updatedAt = Date(timeIntervalSince1970: Double(box.ms) / 1000)
            try DocumentStore.encodeAndWrite(document, to: url)
            await engine.schedulePush(document.id)
        }

        func readFile() throws {
            try NoteFileCoordinator.shared.withLock(url) {
                document = try XCTUnwrap(try NoteFileCoordinator.shared.readDocument(url))
                loadedStamp = NoteFileCoordinator.stamp(of: url)?.text
            }
        }

        func reload() async throws {
            try readFile()
            await engine.noteReloaded(document.id, stamp: loadedStamp ?? "")
        }

        func sync() async {
            await engine.flushPushes()
            await engine.pullNow()
            await engine.flushPushes()
        }

        var strokeIDs: Set<String> { Set(document.pages.flatMap { $0.strokes.map(\.id) }) }
        var fileStrokeIDs: Set<String> {
            Set(SyncJSON.maps(local.document(document.id)?["pages"]).flatMap { SyncJSON.maps($0["strokes"]).compactMap { SyncJSON.string($0["id"]) } })
        }
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("open-note-\(UUID().uuidString)")
        server = FakeHomeServer()
        clockBox = Box()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func line(_ id: String) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: 3, isMarker: false,
               points: [CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 20)], pressures: [0.5, 0.5])
    }

    /// 2台が同じノート（線 s1・s2）を持ち、画面でも開いている所から始める。
    private func start(open: Bool = true) async throws -> (pad: Screen, phone: Screen) {
        var doc = StudyDocument.blank(title: "見本", id: "n1")
        doc.pages = [StudyPage.blank(id: "p1")]
        doc.pages[0].strokes = [line("s1"), line("s2")]
        let pad = Screen("pad", folder: folder, server: server, box: clockBox, document: doc, open: open)
        try await pad.edit { _ in }
        await pad.sync()
        let phone = Screen("phone", folder: folder, server: server, box: clockBox, document: doc, open: open)
        await phone.sync()
        for s in [pad, phone] {
            await s.engine.stampLocal("n1")
            try await s.reload()
        }
        return (pad, phone)
    }

    private func settle(_ screens: [Screen]) async throws {
        for _ in 0..<4 {
            for s in screens {
                await s.sync()
                try await s.reload()
            }
        }
    }

    /// 届いた「消した」を受け取って書き続けている間に、ほかの端末がその線を戻した。
    func testRestoredStrokeIsNotErasedAgain() async throws {
        let (pad, phone) = try await start()
        try await phone.edit { $0.pages[0].strokes.removeAll { $0.id == "s1" } }
        await phone.sync()
        await pad.sync()
        try await pad.reload()
        XCTAssertEqual(pad.strokeIDs, ["s2"])
        // 戻したのが先、iPad で書いたのが後（iPad はまだ、戻したことを知らない）。
        try await phone.edit { $0.pages[0].strokes.insert(self.line("s1"), at: 0) }
        await phone.sync()
        try await pad.edit { $0.pages[0].strokes.append(self.line("mine")) }
        try await settle([pad, phone])
        XCTAssertEqual(pad.strokeIDs, ["s1", "s2", "mine"])
        XCTAssertEqual(phone.strokeIDs, ["s1", "s2", "mine"])
    }

    /// 届いた線を、開いたままの画面で消した。
    func testErasingAReceivedStrokeStaysErased() async throws {
        let (pad, phone) = try await start()
        try await phone.edit { $0.pages[0].strokes.append(self.line("theirs")) }
        await phone.sync()
        await pad.sync()
        try await pad.reload()
        try await pad.edit { $0.pages[0].strokes.removeAll { $0.id == "theirs" } }
        try await settle([pad, phone])
        XCTAssertEqual(pad.strokeIDs, ["s1", "s2"])
        XCTAssertEqual(phone.strokeIDs, ["s1", "s2"])
    }

    /// ペンを動かしている間（読み直す前）に2回届き、そのまま前の版を保存しても、届いた線は消えない。
    func testSavingBeforeReloadingKeepsWhatArrivedTwice() async throws {
        let (pad, phone) = try await start()
        for id in ["a", "b"] {
            try await phone.edit { $0.pages[0].strokes.append(self.line(id)) }
            await phone.sync()
            await pad.sync()
        }
        try await pad.edit { $0.pages[0].strokes.append(self.line("mine")) }
        try await settle([pad, phone])
        XCTAssertEqual(pad.strokeIDs, ["s1", "s2", "a", "b", "mine"])
        XCTAssertEqual(phone.strokeIDs, ["s1", "s2", "a", "b", "mine"])
    }

    /// 読み直した後・知らせが着く前に、また届いた。知らせは古いので使わず、2つめの線も消えない。
    func testLateReloadNoticeIsIgnored() async throws {
        let (pad, phone) = try await start()
        try await phone.edit { $0.pages[0].strokes.append(self.line("a")) }
        await phone.sync()
        await pad.sync()
        try pad.readFile()
        try await phone.edit { $0.pages[0].strokes.append(self.line("b")) }
        await phone.sync()
        await pad.sync()
        await pad.engine.noteReloaded("n1", stamp: pad.loadedStamp ?? "")
        try await pad.edit { $0.pages[0].strokes.append(self.line("mine")) }
        try await settle([pad, phone])
        XCTAssertEqual(pad.strokeIDs, ["s1", "s2", "a", "b", "mine"])
    }

    /// 画面が閉じた後（札が外れた後）は、今までどおりファイルの中身が基準になる。
    func testClosedNoteUsesTheFile() async throws {
        let (pad, phone) = try await start()
        try await phone.edit { $0.pages[0].strokes.append(self.line("a")) }
        await phone.sync()
        await pad.sync()
        pad.token = nil
        await pad.engine.noteOpened("n1")
        try pad.readFile()
        try await pad.edit { $0.pages[0].strokes.removeAll { $0.id == "a" } }
        try await settle([pad, phone])
        XCTAssertEqual(phone.strokeIDs, ["s1", "s2"])
    }

    /// 2台がでたらめな順に、書く・消す・戻す・同期する・読み直す。
    /// 最後に: 中身が同じ・消していない線は全部ある・消して両方の画面に届いた線は戻らない。
    func testRandomOrderWithOpenScreens() async throws {
        let env = ProcessInfo.processInfo.environment
        let from = Int(env["OPEN_FUZZ_FROM"] ?? "") ?? 1, count = Int(env["OPEN_FUZZ"] ?? "") ?? 60
        for seed in from..<(from + count) {
            try await tearDown()
            try await setUp()
            var s = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15
            func roll(_ n: Int) -> Int {
                s ^= s << 13; s ^= s >> 7; s ^= s << 17
                return Int(s % UInt64(n))
            }
            let (pad, phone) = try await start()
            var alive: Set<String> = ["s1", "s2"], gone: Set<String> = []
            for step in 0..<40 {
                let screen = roll(2) == 0 ? pad : phone
                switch roll(10) {
                case 0...2:
                    try await screen.edit { $0.pages[0].strokes.append(self.line("w\(step)")) }
                    alive.insert("w\(step)")
                case 3:
                    guard let id = screen.strokeIDs.sorted().dropFirst(roll(max(1, screen.strokeIDs.count))).first else { continue }
                    try await screen.edit { $0.pages[0].strokes.removeAll { $0.id == id } }
                    alive.remove(id)
                    // 消したことを、もう片方の画面も読み直した線だけ、戻ってこないことを確かめる。
                    // その前にもう片方が書くと、残ることがある: 2台が同じ所に同時に書き足した線は並びの番号（z）が同じで、
                    // 次に書いた時に並びを付け直し、「変えた」ことになるため（DocCRDT.assignZ の決まり。消すより残すほう）。
                    if roll(2) == 0 {
                        let other = screen === pad ? phone : pad
                        await screen.sync()
                        await other.sync()
                        try await other.reload()
                        gone.insert(id)
                    }
                case 4: // 消した線を戻す（両方とも、消えたことを知っている時だけ。同時の「消す」と「戻す」は後のほうが残る）
                    guard let id = gone.sorted().first(where: { !pad.fileStrokeIDs.contains($0) && !phone.fileStrokeIDs.contains($0)
                            && !pad.strokeIDs.contains($0) && !phone.strokeIDs.contains($0) }) else { continue }
                    try await screen.edit { $0.pages[0].strokes.append(self.line(id)) }
                    gone.remove(id)
                    alive.insert(id)
                case 5...7:
                    await screen.sync()
                default:
                    try await screen.reload()
                }
                // アプリは、保存の1.2秒後に（つながっていなくても）版を付ける。
                await screen.engine.stampLocal("n1")
            }
            try await settle([pad, phone])
            XCTAssertEqual(alive.subtracting(pad.strokeIDs), [], "seed \(seed): 線が消えた")
            XCTAssertEqual(gone.intersection(pad.strokeIDs), [], "seed \(seed): 消した線が戻った")
            XCTAssertEqual(pad.strokeIDs, phone.strokeIDs, "seed \(seed)")
            if (testRun?.totalFailureCount ?? 0) > 0 { return }
        }
    }
}
