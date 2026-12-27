import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 秘書（Duet）の命令を確認なしで動かす時の決まり: いつ聞くか・出した順に動くか・前の版に戻せるか・
/// 本人が書いた線が消えないか。通り道はにせもの、ノートは一時フォルダかメモリだけ。
@MainActor
final class SecretaryAutoRunTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_797_044_400)
    private var directory: URL!
    private var suite = ""

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("auto-run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "auto-run-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    // MARK: 用意

    private let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

    private func stroke(_ id: String, marker: Bool = false) -> Stroke {
        Stroke(id: id, color: 0xFF000000, width: 2, isMarker: marker, points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)])
    }

    private func note() -> StudyDocument {
        var doc = StudyDocument.blank(title: "数学", now: now.addingTimeInterval(-3600), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1")]
        doc.pages[0].strokes = [stroke("s1"), stroke("s2", marker: true), stroke("s3")]
        doc.pages[0].textNotes = [TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                                           text: "もとの文字", color: TextNote.defaultColor, fontSize: 30)]
        return doc
    }

    private func settings(enabled: Bool = true) -> SecretaryAutoRunSettings {
        let installed = now.addingTimeInterval(-600)
        let s = SecretaryAutoRunSettings(defaults: UserDefaults(suiteName: suite)!, clock: { installed })
        s.enabled = enabled
        return s
    }

    private func resources() -> SecretaryResources {
        SecretaryResources(folders: InMemorySecretaryFolders(FolderTree(folders: ["学校": 0], favorites: [])),
                           cards: CardStore(device: "test"), imageDirectory: directory)
    }

    private func makeCenter(_ repo: SecretaryNoteRepository, _ transport: InMemorySecretaryTransport = InMemorySecretaryTransport(device: "ipad-1"),
                            enabled: Bool = true) -> (SecretaryActionCenter, InMemorySecretaryTransport) {
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: .standard(), clock: { [unowned self] in self.now })
        center.claimSettle = 0
        center.resources = resources()
        center.autoRun = settings(enabled: enabled)
        return (center, transport)
    }

    private func command(_ action: String, _ args: SecretaryObject, at offset: TimeInterval = -5) -> SecretaryJSON {
        .object(["action": .string(action), "args": .object(args), "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(offset)))])
    }

    private func result(_ t: InMemorySecretaryTransport, _ id: String) -> SecretaryObject? {
        t.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    // MARK: 聞く・聞かない

    func testWriteCommandRunsWithoutACardAndKeepsTheOldVersion() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        var told: [String] = []
        let token = NotificationCenter.default.addObserver(forName: SecretaryActionCenter.didAutoRun, object: nil, queue: nil) { n in
            let id = n.userInfo?["record"] as? String ?? ""
            MainActor.assumeIsolated { told.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        transport.put("secretary:appcmd:c1", command("note_rename", ["note": "n1", "title": "数学II"]))
        await center.scanPending()
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学II")
        XCTAssertEqual(result(transport, "c1")?["state"], "done")
        XCTAssertEqual(result(transport, "c1")?["inverse"], SecretaryActionCenter.inverse("c1"))
        XCTAssertNotNil(transport.value(SecretaryActionCenter.snapPrefix + "c1"))
        XCTAssertEqual(told, ["c1"], "小さな知らせを出す")
        let undone = await center.undo("c1")
        XCTAssertNotNil(undone)
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
    }

    func testTurningTheSettingOffBringsTheCardBack() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo, enabled: false)
        transport.put("secretary:appcmd:c1", command("note_rename", ["note": "n1", "title": "x"]))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["c1"])
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
    }

    func testCommandIssuedBeforeTheSettingStaysACard() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:old", command("note_trash", ["note": "n1"], at: -3600))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["old"], "版を入れる前に出ていた依頼は、勝手に動かさない")
        XCTAssertNil(repo.note(id: "n1")?.secretaryTrashedAt)
    }

    func testLockedNoteIsAskedEvenInsideABatch() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        center.isLocked = { $0 == "n1" }
        transport.put("secretary:appcmd:c1", command("batch", ["steps": [["action": "note_rename", "args": ["note": "n1", "title": "x"]]]]))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["c1"])
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
    }

    func testCommandThatCannotBeUndoneIsAsked() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        var ran = false
        center.registry.add([SecretaryActionDefinition(name: "no_copy", description: "控えの無い命令", args: [:])],
                            ["no_copy": { _, _ in SecretaryActionPlan { ran = true; return SecretaryActionOutcome("した") } }])
        transport.put("secretary:appcmd:c1", command("no_copy", [:]))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["c1"])
        XCTAssertFalse(ran)
    }

    func testNothingChangesWhenTheOldVersionCannotBeSaved() async {
        let repo = InMemorySecretaryRepository([note()])
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let center = SecretaryActionCenter(transport: SnapshotRefusingTransport(transport), repo: repo, registry: .standard(),
                                           clock: { [unowned self] in self.now })
        center.claimSettle = 0
        center.autoRun = settings()
        transport.put("secretary:appcmd:c1", command("note_rename", ["note": "n1", "title": "x"]))
        await center.scanPending()
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertEqual(result(transport, "c1")?["state"], "failed")
    }

    /// どの「変える命令」も、控えの対象を1つ以上言う（言わないものが増えたら、確認なしでは動かない）。
    func testEveryWriteCommandNamesWhatItTouches() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let (center, _) = makeCenter(repo)
        let known: Set<String> = ["batch", "restore_snapshot"]
        let samples: [String: SecretaryObject] = [
            "note_create": ["title": "a"], "note_rename": ["note": "n1", "title": "a"], "note_move": ["note": "n1", "folder": "a"],
            "note_set_subject": ["note": "n1", "subject": "a"], "note_trash": ["note": "n1"], "note_restore": ["note": "n1"],
            "page_add": ["note": "n1"], "page_duplicate": ["note": "n1", "page": 1], "page_delete": ["note": "n1", "page": 1],
            "page_move": ["note": "n1", "page": 1, "to": 2], "text_add": ["note": "n1", "text": "a"],
            "text_edit": ["note": "n1", "id": "t1", "text": "b"], "text_delete": ["note": "n1", "id": "t1"],
            "outline_add": ["note": "n1", "page": 1, "title": "a"], "note_duplicate": ["note": "n1"],
            "note_favorite": ["note": "n1", "favorite": true], "note_set_binding": ["note": "n1", "rightToLeft": true],
            "vocab_add": ["note": "n1", "word": "a"], "folder_create": ["name": "b"], "folder_color": ["path": "学校", "color": 0],
            "folder_favorite": ["path": "学校", "favorite": true], "folder_rename": ["path": "学校", "name": "b"],
            "folder_delete": ["path": "学校"], "page_set_template": ["note": "n1", "paper": "blank"],
            "page_clear_ink": ["note": "n1"], "ink_delete": ["note": "n1", "ids": ["s1"]],
            "image_add": ["note": "n1", "data": .string(tinyPNG)], "sticker_add": ["note": "n1"],
            "text_style": ["note": "n1", "id": "t1", "bold": true], "toc_add": ["note": "n1", "page": 1, "title": "a"],
            "deck_create": ["title": "a"],
        ]
        let ctx = SecretaryActionContext(repo: repo, cmdID: "x", now: now, center: center, resources: center.resources)
        for (name, args) in samples {
            let handler = try XCTUnwrap(center.registry.handlers[name], name)
            let plan = try await handler(ctx, args)
            XCTAssertFalse(plan.capture.isEmpty, name)
            XCTAssertFalse(known.contains(name))
        }
    }

    // MARK: 出した順に動く

    func testAddThenDeleteRunInTheOrderTheyWereSent() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:add", command("image_add", ["note": "n1", "data": .string(tinyPNG)], at: -9))
        transport.put("secretary:appcmd:del", command("image_delete", ["note": "n1", "id": "add-1"], at: -8))
        await center.scanPending()
        XCTAssertEqual(result(transport, "add")?["state"], "done")
        XCTAssertEqual(result(transport, "del")?["state"], "done", "\(result(transport, "del") ?? [:])")
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].imageNotes.count, 0)
    }

    func testManyCommandsAtOnceStillRunOldestFirst() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        for i in 0..<9 {
            transport.put("secretary:appcmd:r\(i)", command("note_rename", ["note": "n1", "title": .string("題\(i)")], at: Double(i) - 20))
        }
        // 数秒おきの見張りは新しい5件しか見ない。それでも古いものから動く。
        await center.scanNewest()
        XCTAssertEqual(center.history.reversed().map(\.id), (0..<9).map { "r\($0)" })
        XCTAssertEqual(repo.note(id: "n1")?.title, "題8")
    }

    func testCommandThatNeedsAWaitingCardWaitsForIt() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:add", command("image_add", ["note": "n1", "data": .string(tinyPNG)], at: -3600))
        transport.put("secretary:appcmd:del", command("image_delete", ["note": "n1", "id": "add-1"], at: -8))
        await center.scanPending()
        XCTAssertEqual(center.pending.map(\.id), ["add", "del"], "まだ無い画像を消す命令を、失敗にしない")
        let ok = await center.confirm("add")
        XCTAssertTrue(ok)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(result(transport, "del")?["state"], "done")
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].imageNotes.count, 0)
    }

    func testDecliningTheFirstCardEndsTheWaitingOne() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:add", command("image_add", ["note": "n1", "data": .string(tinyPNG)], at: -3600))
        transport.put("secretary:appcmd:del", command("image_delete", ["note": "n1", "id": "add-1"], at: -8))
        await center.scanPending()
        await center.decline("add")
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(result(transport, "del")?["state"], "failed")
    }

    // MARK: 戻す

    func testUndoSurvivesRestartingTheAppAndLosingTheServerCopy() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let (first, transport) = makeCenter(repo)
        first.undoStore = SecretaryUndoStore(directory: directory.appendingPathComponent("undo"))
        transport.put("secretary:appcmd:c1", command("text_edit", ["note": "n1", "id": "t1", "text": "変えた"]))
        await first.scanPending()
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes[0].text, "変えた")

        // 開き直した（別の受け口・サーバーには控えが無い）。
        let (second, _) = makeCenter(repo, InMemorySecretaryTransport(device: "ipad-1"))
        second.undoStore = SecretaryUndoStore(directory: directory.appendingPathComponent("undo"))
        XCTAssertEqual(second.history.map(\.id), ["c1"])
        let undone = await second.undo("c1")
        XCTAssertNotNil(undone, second.undoFailure ?? "")
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes[0].text, "もとの文字")
    }

    func testUndoGoesNewestFirstWhenTheSameThingChangedTwice() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:a", command("text_edit", ["note": "n1", "id": "t1", "text": "1回目"], at: -9))
        transport.put("secretary:appcmd:b", command("text_edit", ["note": "n1", "id": "t1", "text": "2回目"], at: -8))
        transport.put("secretary:appcmd:c", command("outline_add", ["note": "n1", "page": 1, "title": "別の所"], at: -7))
        await center.scanPending()
        let tooEarly = await center.undo("a")
        XCTAssertNil(tooEarly)
        XCTAssertTrue(center.undoFailure?.contains("先に戻してください") == true)
        for id in ["b", "a"] { _ = await center.undo(id) }
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes[0].text, "もとの文字")
        XCTAssertEqual(repo.note(id: "n1")?.outline.count, 1, "別の所の変更はそのまま")
    }

    func testRestoreCommandMarksTheRecordAndCanBeRedone() async {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:a", command("note_rename", ["note": "n1", "title": "新"], at: -9))
        transport.put("secretary:appcmd:b", command("restore_snapshot", ["token": "a"], at: -8))
        await center.scanPending()
        XCTAssertEqual(repo.note(id: "n1")?.title, "数学")
        XCTAssertEqual(center.history.first { $0.id == "a" }?.undone, true)
        _ = await center.undo("b")
        XCTAssertEqual(repo.note(id: "n1")?.title, "新")
        XCTAssertEqual(center.history.first { $0.id == "a" }?.undone, false, "やり直したら、もとの変更はまた戻せる")
    }

    func testUndoOfErasingInkKeepsLinesWrittenAfterwards() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:c1", command("page_clear_ink", ["note": "n1", "page": 1, "kind": "pen"]))
        await center.scanPending()
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s2"])
        // そのあと本人が書いた。
        var doc = try XCTUnwrap(repo.note(id: "n1"))
        doc.pages[0].strokes.append(stroke("mine"))
        try repo.save(doc)
        _ = await center.undo("c1")
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s1", "s2", "s3", "mine"])
        // やり直しても、本人の線は残る。
        _ = await center.undo(try XCTUnwrap(center.history.first).id)
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s2", "mine"])
    }

    func testUndoOfAddingAPageKeepsThePageIfTheUserWroteOnIt() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:a", command("page_duplicate", ["note": "n1", "page": 1], at: -9))
        transport.put("secretary:appcmd:b", command("page_add", ["note": "n1"], at: -8))
        await center.scanPending()
        XCTAssertEqual(repo.note(id: "n1")?.pages.count, 4)
        var doc = try XCTUnwrap(repo.note(id: "n1"))
        doc.pages[3].strokes = [stroke("mine")]
        try repo.save(doc)
        let summary = await center.undo("b")
        XCTAssertEqual(repo.note(id: "n1")?.pages.last?.strokes.map(\.id), ["mine"])
        XCTAssertTrue(summary?.contains("残しました") == true, summary ?? "")
        _ = await center.undo("a")
        XCTAssertEqual(repo.note(id: "n1")?.pages.map(\.id), ["p0", "p1", "b-1"], "書き足していない写しは外す")
    }

    func testBatchIsUndoneInOneStep() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let before = try XCTUnwrap(repo.note(id: "n1"))
        let (center, transport) = makeCenter(repo)
        transport.put("secretary:appcmd:b", command("batch", ["steps": [
            ["action": "page_add", "args": ["note": "n1"]],
            ["action": "text_add", "args": ["note": "n1", "page": "b-s1-1", "text": "あ"]],
            ["action": "ink_delete", "args": ["note": "n1", "page": 1, "ids": ["s1"]]],
            ["action": "ink_delete", "args": ["note": "n1", "page": 1, "ids": ["s3"]]],
            ["action": "note_rename", "args": ["note": "n1", "title": "別"]],
        ]]))
        await center.scanPending()
        XCTAssertEqual(result(transport, "b")?["state"], "done", "\(result(transport, "b") ?? [:])")
        XCTAssertEqual(repo.note(id: "n1")?.pages.count, 3)
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s2"])
        XCTAssertEqual(center.history.count, 1)
        _ = await center.undo("b")
        let after = try XCTUnwrap(repo.note(id: "n1"))
        XCTAssertEqual(after.pages, before.pages)
        XCTAssertEqual(after.title, before.title)
    }

    func testVersionIsKeptInTheNoteHistoryAndDoesNotPushOutManualOnes() throws {
        let clock = TestClock(now)
        let store = NoteHistoryStore(directory: directory.appendingPathComponent("history"), now: { clock.now })
        for _ in 0..<5 { try store.save(note(), label: NoteVersionLabel.manual); clock.advance(1) }
        for _ in 0..<30 { _ = try store.saveBeforeSecretary(note()); clock.advance(700) }
        clock.advance(-650)
        XCTAssertNil(try store.saveBeforeSecretary(note()), "続けて変えた時は1つだけ")
        let labels = store.list(noteID: "n1").map(\.label)
        XCTAssertEqual(labels.filter { $0 == NoteVersionLabel.manual }.count, 5)
        XCTAssertEqual(labels.filter { $0 == NoteVersionLabel.beforeSecretary }.count, NoteHistoryStore.maxBeforeSecretary)
    }

    // MARK: 本人が書いている最中

    /// 開いている画面が、秘書の変更を受け取る前に線を書き足して保存しても、どちらも残る。
    func testLineWrittenWhileTheCommandRunsAndTheCommandBothSurvive() async throws {
        let store = try DocumentStore(directory: directory.appendingPathComponent("notes"))
        let registry = OpenNoteRegistry()
        try store.saveImported(note(), rawJSON: nil)
        // 本人が開いている画面。
        let session = OpenNoteSession(document: try store.load(id: "n1"), registry: registry)
        var screen = session.document

        let (center, transport) = makeCenter(DocumentStoreSecretaryRepository(store: store, registry: registry))
        transport.put("secretary:appcmd:c1", command("text_add", ["note": "n1", "page": 1, "text": "Duetの文字"], at: -9))
        transport.put("secretary:appcmd:c2", command("ink_delete", ["note": "n1", "page": 1, "ids": ["s1"]], at: -8))
        await center.scanPending()
        XCTAssertTrue(session.isBehindOutside)

        // 画面はまだ読み直していない（ペンが触れている）。離した時に、自分の版へ線を足して保存する。2回続けて。
        for id in ["mine1", "mine2"] {
            screen.pages[0].strokes.append(stroke(id))
            store.scheduleSave(session.commit(screen))
        }
        store.flushAndWait()
        let saved = try store.load(id: "n1")
        XCTAssertEqual(saved.pages[0].strokes.map(\.id), ["s2", "s3", "mine1", "mine2"], "本人の線も、消した線も、そのとおり")
        XCTAssertEqual(saved.pages[0].textNotes.map(\.text), ["もとの文字", "Duetの文字"])

        // 読み直した後も同じ。もう「遅れて」いない。
        XCTAssertEqual(session.adoptLatest()?.pages, saved.pages)
        XCTAssertFalse(session.isBehindOutside)

        // 戻しても、本人の線は残る。
        for id in ["c2", "c1"] { _ = await center.undo(id) }
        XCTAssertEqual(try store.load(id: "n1").pages[0].strokes.map(\.id), ["s1", "s2", "s3", "mine1", "mine2"])
        XCTAssertEqual(try store.load(id: "n1").pages[0].textNotes.map(\.text), ["もとの文字"])
    }

    /// 控えを送っている間に本人が書いた線は、消す命令でも消えない。その間に直した文字は、直した後の版に戻る。
    func testEditsMadeWhileTheOldVersionIsBeingSavedAreNotLost() async throws {
        let repo = InMemorySecretaryRepository([note()])
        let inner = InMemorySecretaryTransport(device: "ipad-1")
        let slow = SnapshotRefusingTransport(inner, refuses: false)
        let center = SecretaryActionCenter(transport: slow, repo: repo, registry: .standard(), clock: { [unowned self] in self.now })
        center.claimSettle = 0
        center.autoRun = settings()
        var done: Set<String> = []
        slow.onSnapshot = { key in
            guard done.insert(key).inserted, var doc = repo.note(id: "n1") else { return }
            if key.hasSuffix("ink") { doc.pages[0].strokes.append(self.stroke("mine")) }
            if key.hasSuffix("txt") { doc.pages[0].textNotes[0].text = "本人が直した" }
            try? repo.save(doc)
        }
        inner.put("secretary:appcmd:ink", command("page_clear_ink", ["note": "n1", "page": 1], at: -9))
        inner.put("secretary:appcmd:txt", command("text_delete", ["note": "n1", "id": "t1"], at: -8))
        await center.scanPending()
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["mine"])
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes.count, 0)
        _ = await center.undo("txt")
        XCTAssertEqual(repo.note(id: "n1")?.pages[0].textNotes.map(\.text), ["本人が直した"])
    }

    /// 秘書が読んでから書くまでに、同期が同じノートを書いていても、同期の変更は消えない。
    func testSaveMergesWhatTheSyncWroteInBetween() throws {
        let store = try DocumentStore(directory: directory.appendingPathComponent("notes"))
        try store.saveImported(note(), rawJSON: nil)
        let repo = DocumentStoreSecretaryRepository(store: store, registry: OpenNoteRegistry())
        var mine = try XCTUnwrap(repo.note(id: "n1"))
        var synced = mine
        synced.pages[0].strokes.append(stroke("other-device"))
        try NoteJSON.encoder().encode(synced).write(to: store.directory.appendingPathComponent("n1.json"), options: .atomic)
        mine.pages[0].textNotes[0].text = "Duet"
        try repo.save(mine)
        let saved = try store.load(id: "n1")
        XCTAssertEqual(saved.pages[0].strokes.map(\.id), ["s1", "s2", "s3", "other-device"])
        XCTAssertEqual(saved.pages[0].textNotes[0].text, "Duet")
    }

    func testMergeByElementKeepsBothSides() {
        let base = note()
        var local = base
        local.pages[0].strokes.removeAll { $0.id == "s2" }
        local.pages[0].strokes.append(stroke("L"))
        local.pages[0].textNotes[0].text = "本人"
        var remote = base
        remote.pages[0].strokes.insert(stroke("R"), at: 1)
        remote.pages[0].strokes.removeAll { $0.id == "s3" }
        remote.pages[0].textNotes[0].text = "Duet"
        remote.pages[1].extra["x"] = .string("1")
        let merged = OpenNoteMerge.merge(base: base, local: local, remote: remote, byElement: true)
        XCTAssertEqual(merged.pages[0].strokes.map(\.id), ["s1", "R", "L"])
        XCTAssertEqual(merged.pages[0].textNotes[0].text, "本人", "同じ部品を両方が直した時は、本人のもの")
        XCTAssertEqual(merged.pages[1].extra["x"], .string("1"))
    }

    // MARK: 知らせの文

    func testNoticeText() {
        func record(_ id: String, _ name: String, _ summary: String) -> SecretaryActionRecord {
            SecretaryActionRecord(id: id, name: name, title: "題", summary: summary, at: now, inverseToken: id)
        }
        let one = [record("a", "text_add", "テキストボックスを足しました")]
        XCTAssertEqual(SecretaryRunNoticeText.message(one), "Duet：テキストボックスを足しました")
        XCTAssertEqual(SecretaryRunNoticeText.button(one), "元に戻す")
        XCTAssertEqual(SecretaryRunNoticeText.message(one + [record("b", "image_add", "画像を貼りました")]), "Duetが2か所変えました：画像を貼りました")
        let back = [record("c", "restore_snapshot", "控え（a）の内容に戻しました（1 件）")]
        XCTAssertEqual(SecretaryRunNoticeText.message(back), "Duetが前の版に戻しました")
        XCTAssertEqual(SecretaryRunNoticeText.button(back), "やり直す")
    }
}

private final class TestClock: @unchecked Sendable {
    private(set) var now: Date
    init(_ now: Date) { self.now = now }
    func advance(_ seconds: TimeInterval) { now += seconds }
}

/// 控えを書く時だけ、失敗する・その間に何かが起きる通り道（ほかはにせものの通り道に渡す）。
private final class SnapshotRefusingTransport: SecretaryTransport, @unchecked Sendable {
    private let inner: InMemorySecretaryTransport
    private let refuses: Bool
    var onSnapshot: (@MainActor (String) -> Void)?

    init(_ inner: InMemorySecretaryTransport, refuses: Bool = true) {
        self.inner = inner
        self.refuses = refuses
    }

    var device: String { inner.device }
    func readKv(_ key: String) async throws -> SecretaryJSON? { try await inner.readKv(key) }
    func listKv(prefix: String, limit: Int) async throws -> [SecretaryKVRow] { try await inner.listKv(prefix: prefix, limit: limit) }
    func listKeys(prefix: String, limit: Int) async throws -> [String] { try await inner.listKeys(prefix: prefix, limit: limit) }
    func writeKv(_ key: String, _ value: SecretaryJSON?) async throws {
        if key.hasPrefix(SecretaryActionCenter.snapPrefix) {
            if refuses { throw URLError(.timedOut) }
            await onSnapshot?(key)
        }
        try await inner.writeKv(key, value)
    }
}
