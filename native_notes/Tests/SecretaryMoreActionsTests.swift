import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 秘書の命令（読む・ノート・フォルダ・ページ・中身・カード・予定・目標・まとめて実行）の確かめ。
/// ノート・フォルダ・カード・予定はどれもメモリだけのもの。通り道もにせもの（通信はしない）。
@MainActor
final class SecretaryMoreActionsTests: XCTestCase {
    /// 2026-12-12 12:00:00（日本時間）。
    private let base = Date(timeIntervalSince1970: 1_797_044_400)
    private var now = Date(timeIntervalSince1970: 1_797_044_400)
    private var serial = 0
    private var imageDir: URL!

    override func setUp() async throws {
        imageDir = FileManager.default.temporaryDirectory.appendingPathComponent("secretary-more-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: imageDir)
        SecretaryResources.override = nil
    }

    // MARK: - 用意

    /// 1×1 の PNG。
    private let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

    private func makeNotes() -> InMemorySecretaryRepository {
        var doc = StudyDocument.blank(title: "数学", now: base.addingTimeInterval(-3600), id: "n1")
        doc.group = "学校/数学"
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1")]
        doc.pages[0].textNotes = [TextNote(id: "t1", rect: CGRect(x: 100, y: 100, width: 800, height: 80),
                                           text: "二次関数の頂点", color: TextNote.defaultColor, fontSize: 34.72)]
        doc.pages[0].strokes = [
            Stroke(id: "s1", color: 0xFF1E63D6, width: 3, isMarker: false, points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]),
            Stroke(id: "s2", color: 0xFFFFEB3B, width: 12, isMarker: true, points: [CGPoint(x: 5, y: 6), CGPoint(x: 7, y: 8)]),
        ]
        doc.outline = [OutlineEntry(id: "o1", pageID: "p0", title: "はじめに")]
        var other = StudyDocument.blank(title: "英語", now: base.addingTimeInterval(-7200), id: "n2")
        other.group = "語学"
        other.pages = [StudyPage.blank(id: "q0")]
        other.pages[0].textNotes = [TextNote(id: "u1", rect: CGRect(x: 10, y: 10, width: 300, height: 40),
                                             text: "apple りんご", color: TextNote.defaultColor, fontSize: 30)]
        other.outline = [OutlineEntry(id: "o9", pageID: "q0", title: "単語")]
        return InMemorySecretaryRepository([doc, other])
    }

    private struct Env {
        var repo: InMemorySecretaryRepository
        var center: SecretaryActionCenter
        var transport: InMemorySecretaryTransport
        var resources: SecretaryResources
        var folders: InMemorySecretaryFolders
        var cards: CardStore
        var agenda: AgendaService
        var goals: StudyGoals
    }

    private let agendaJSON = """
    {"date":"2026-12-12","summary":"英語を先に","blocks":[
      {"id":"m","slot":"最優先","kind":"must","items":[{"id":"a","task":"英単語","minutes":20,"subject":"英語"}]}]}
    """

    private func makeEnv() -> Env {
        let repo = makeNotes()
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: .standard(),
                                           clock: { [unowned self] in self.now })
        center.claimSettle = 0
        let folders = InMemorySecretaryFolders(FolderTree(folders: ["学校": 0xFF5B8DEF, "学校/数学": 0, "語学": 0],
                                                          favorites: ["学校/数学"]))
        let cards = CardStore(device: "test")
        let kv = InMemoryAgendaKVStore(["agenda:2026-12-12": .string(agendaJSON)])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let fixed = base
        let agenda = AgendaService(store: kv, now: { fixed }, calendar: calendar)
        let goals = StudyGoals(store: kv, now: { fixed }, calendar: calendar)
        let resources = SecretaryResources(folders: folders, cards: cards, agenda: agenda, goals: goals,
                                           imageDirectory: imageDir, pdfDirectory: nil)
        center.resources = resources
        return Env(repo: repo, center: center, transport: transport, resources: resources, folders: folders,
                   cards: cards, agenda: agenda, goals: goals)
    }

    private func command(_ action: String, _ args: SecretaryObject) -> SecretaryJSON {
        .object(["action": .string(action), "args": .object(args), "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(-5)))])
    }

    private func result(_ env: Env, _ id: String) -> SecretaryObject? {
        env.transport.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    /// 命令を受け取らせ、データを変える命令なら確認まで進める。結果を返す。
    @discardableResult
    private func run(_ env: Env, _ action: String, _ args: SecretaryObject, id: String? = nil) async -> SecretaryObject? {
        serial += 1
        let cmdID = id ?? "m\(serial)"
        env.transport.put("secretary:appcmd:\(cmdID)", command(action, args))
        await env.center.scanPending()
        if env.center.pending.contains(where: { $0.id == cmdID }) {
            _ = await env.center.confirm(cmdID)
        }
        return result(env, cmdID)
    }

    private func context(_ env: Env, _ id: String = "ctx") -> SecretaryActionContext {
        SecretaryActionContext(repo: env.repo, cmdID: id, now: now, center: env.center, resources: env.resources)
    }

    /// 下ごしらえだけ（引数の確かめ）をして、断られた理由を返す。
    private func planError(_ env: Env, _ action: String, _ args: SecretaryObject) async -> String? {
        let registry = SecretaryActionRegistry.standard()
        guard let def = registry.definition(action), let handler = registry.handlers[action] else { return "no action" }
        do {
            try def.validate(args)
            _ = try await handler(context(env), args)
            return nil
        } catch let e as SecretaryActionError {
            return e.message
        } catch {
            return "\(error)"
        }
    }

    // MARK: - 一覧

    func testRegistryListsEveryNewActionWithAHandler() {
        let registry = SecretaryActionRegistry.standard()
        let names = registry.definitions.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "命令の名前が重なっている")
        for def in registry.definitions {
            XCTAssertNotNil(registry.handlers[def.name], def.name)
            XCTAssertFalse(def.description.contains("\n"), def.name)
            XCTAssertFalse(def.description.isEmpty, def.name)
        }
        let expected = [
            "notes_search", "page_read", "note_outline_read", "toc_read", "note_export_text", "folders_list", "subjects_list",
            "decks_list", "deck_read", "cards_list", "agenda_read", "goals_list", "vocab_list", "recordings_list",
            "note_duplicate", "note_merge", "note_favorite", "note_set_binding", "folder_create", "folder_rename", "folder_move",
            "folder_color", "folder_favorite", "folder_delete", "page_set_template", "page_reset_background", "page_clear_ink",
            "ink_delete", "image_add", "image_move", "image_delete", "sticker_add", "sticker_set", "sticker_delete", "text_style",
            "toc_rename", "vocab_add", "vocab_delete", "deck_create", "deck_rename", "deck_delete", "card_add", "cards_add_many",
            "card_edit", "card_delete", "card_move", "card_reset", "test_range_set", "agenda_check", "agenda_uncheck",
            "agenda_hide", "agenda_unhide", "goal_add", "goal_edit", "goal_delete", "batch",
        ]
        for name in expected { XCTAssertNotNil(registry.definition(name), name) }
        let destructive = Set(registry.definitions.filter(\.destructive).map(\.name))
        for name in ["folder_delete", "page_clear_ink", "ink_delete", "image_delete", "sticker_delete", "vocab_delete",
                     "deck_delete", "card_delete", "goal_delete", "batch", "note_trash", "page_delete", "text_delete"]
            where registry.definition(name) != nil {
            if ["note_trash", "page_delete", "text_delete"].contains(name) { continue } // 前からある命令の印はそのまま
            XCTAssertTrue(destructive.contains(name), name)
        }
        for name in ["notes_search", "page_read", "folders_list", "decks_list", "cards_list", "agenda_read", "recordings_list"] {
            XCTAssertEqual(registry.definition(name)?.readOnly, true, name)
        }
        // 一覧（カタログ）にも destructive が載る。
        let catalog = registry.catalog(now: base)
        let batch = catalog["actions"]?.array?.first { $0["name"] == "batch" }
        XCTAssertEqual(batch?["destructive"], .bool(true))
    }

    // MARK: - 読む

    func testReadActionsRunAtOnce() async throws {
        let env = makeEnv()
        let search = try XCTUnwrap(await run(env, "notes_search", ["query": "頂点"]))
        XCTAssertEqual(search["state"], "done")
        XCTAssertEqual(search["data"]?["results"]?.array?.first?["note"], "n1")
        XCTAssertEqual(search["data"]?["results"]?.array?.first?["page"], 1)

        let page = try XCTUnwrap(await run(env, "page_read", ["note": "n1", "page": 1]))
        XCTAssertEqual(page["data"]?["texts"]?.array?.first?["text"], "二次関数の頂点")
        XCTAssertEqual(page["data"]?["ink"]?["strokes"], 2)
        XCTAssertEqual(page["data"]?["ink"]?["markers"], 1)
        XCTAssertEqual(page["data"]?["bookmark"], .bool(true))

        let export = try XCTUnwrap(await run(env, "note_export_text", ["note": "n1", "format": "markdown"]))
        let text = export["data"]?["text"]?.string ?? ""
        XCTAssertTrue(text.hasPrefix("# 数学"))
        XCTAssertTrue(text.contains("## ページ 1：はじめに"))
        XCTAssertTrue(text.contains("二次関数の頂点"))

        let folders = try XCTUnwrap(await run(env, "folders_list", [:]))
        let rows = folders["data"]?["folders"]?.array ?? []
        XCTAssertEqual(rows.compactMap { $0["path"]?.string }, ["学校", "学校/数学", "語学"])
        XCTAssertEqual(rows.first { $0["path"] == "学校" }?["notesWithin"], 1)
        XCTAssertEqual(rows.first { $0["path"] == "学校/数学" }?["favorite"], .bool(true))

        let outline = try XCTUnwrap(await run(env, "note_outline_read", ["note": "n1"]))
        XCTAssertEqual(outline["data"]?["bookmarks"]?.array?.first?["title"], "はじめに")

        let agenda = try XCTUnwrap(await run(env, "agenda_read", ["date": "2026-12-12"]))
        XCTAssertEqual(agenda["data"]?["blocks"]?.array?.first?["items"]?.array?.first?["id"], "a")
        XCTAssertTrue(env.center.pending.isEmpty)
    }

    // MARK: - 断る

    func testBadArgumentsAreRefusedBeforeTheCard() async {
        let env = makeEnv()
        let badImage = await planError(env, "image_add", ["note": "n1", "data": "これは画像ではない"])
        XCTAssertNotNil(badImage)
        let gif = await planError(env, "image_add", ["note": "n1", "data": "R0lGODlhAQABAAAAACw="])
        XCTAssertEqual(gif, "画像は PNG か JPEG にしてください")
        let nothing = await planError(env, "sticker_set", ["note": "n1", "id": "zzz"])
        XCTAssertEqual(nothing, "付箋が見つかりません: zzz")
        let badDate = await planError(env, "goal_add", ["title": "期末", "date": "2026-02-30"])
        XCTAssertEqual(badDate, "日付は YYYY-MM-DD の形にしてください: 2026-02-30")
        let selfMove = await planError(env, "folder_rename", ["path": "学校", "to": "学校/中"])
        XCTAssertEqual(selfMove, "自分の中へは移せません")
        let noFolder = await planError(env, "folder_delete", ["path": "ない"])
        XCTAssertEqual(noFolder, "フォルダが見つかりません: ない")
        let inkNone = await planError(env, "ink_delete", ["note": "n1", "ids": ["x"]])
        XCTAssertEqual(inkNone, "線が見つかりません（page_read で id を調べてください）")
        let nested = await planError(env, "batch", ["steps": [["action": "batch", "args": [:]]]])
        XCTAssertEqual(nested, "手順 1: まとめて実行の中に batch は入れられません")
        let unknown = await planError(env, "batch", ["steps": [["action": "note_rename", "args": ["note": "n1", "title": "x"]],
                                                              ["action": "format_disk"]]])
        XCTAssertEqual(unknown, "手順 2: 知らない命令です: format_disk")
        let badStepArgs = await planError(env, "batch", ["steps": [["action": "note_rename", "args": ["note": "n1"]]]])
        XCTAssertEqual(badStepArgs, "手順 1（note_rename）: 引数「title」が必要です")

        env.cards.setDeck(DeckInfo(id: "d1", title: "英単語", parts: [DeckPart(part: "main")]), cards: [])
        let manyBad = await planError(env, "cards_add_many", ["deck": "d1", "cards": [["front": "a", "answer": "b"], ["front": "c"]]])
        XCTAssertEqual(manyBad, "2 枚目: 表と裏（答え）が必要です")
        let choice = await planError(env, "card_add", ["deck": "d1", "front": "q", "answer": "a", "kind": "choice", "choices": ["a"]])
        XCTAssertEqual(choice, "kind=choice には選択肢が2つ以上要ります")
    }

    // MARK: - 控えの取り方と戻し方

    func testPageListSnapshotRestoresAllStrokes() throws {
        let env = makeEnv()
        let d: SecretaryObject = ["t": "pageList", "note": "n1", "page": "p0", "list": "strokes"]
        let part = try SecretarySnapshots.capture(d, repo: env.repo, resources: env.resources)
        XCTAssertEqual(part["exists"], .bool(true))
        var doc = try XCTUnwrap(env.repo.note(id: "n1"))
        doc.pages[0].strokes = []
        try env.repo.save(doc)
        try SecretarySnapshots.apply(part, repo: env.repo, now: now, resources: env.resources)
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s1", "s2"])
        XCTAssertThrowsError(try SecretarySnapshots.capture(["t": "pageList", "note": "n1", "page": "p0", "list": "ink"],
                                                            repo: env.repo, resources: env.resources))
    }

    func testFolderTreeAndGoalAndAgendaSnapshotsRoundTrip() throws {
        let env = makeEnv()
        let tree = try SecretarySnapshots.capture(["t": "folderTree", "path": "学校"], repo: env.repo, resources: env.resources)
        var changed = env.folders.tree
        changed.remove("学校")
        changed.setColor("語学", 0xFFE57373)
        env.folders.update(changed, now: now)
        try SecretarySnapshots.apply(tree, repo: env.repo, now: now, resources: env.resources)
        XCTAssertEqual(env.folders.tree.folders["学校"], 0xFF5B8DEF)
        XCTAssertEqual(env.folders.tree.folders["学校/数学"], 0)
        XCTAssertTrue(env.folders.tree.favorites.contains("学校/数学"))
        // 控えの外（語学）は触らない。
        XCTAssertEqual(env.folders.tree.folders["語学"], 0xFFE57373)

        let goal = try SecretarySnapshots.capture(["t": "goal", "id": "g1"], repo: env.repo, resources: env.resources)
        env.goals.restore(StudyGoal(id: "g1", title: "期末", date: "2026-12-20"))
        try SecretarySnapshots.apply(goal, repo: env.repo, now: now, resources: env.resources)
        XCTAssertTrue(env.goals.goals.isEmpty)

        let item = try SecretarySnapshots.capture(["t": "agendaItem", "date": "2026-12-12", "item": "a"],
                                                  repo: env.repo, resources: env.resources)
        env.agenda.setChecked("2026-12-12", "a", true)
        env.agenda.hide("2026-12-12", "a")
        try SecretarySnapshots.apply(item, repo: env.repo, now: now, resources: env.resources)
        XCTAssertFalse(env.agenda.isChecked("2026-12-12", "a"))
        XCTAssertFalse(env.agenda.isHidden("2026-12-12", "a"))

        XCTAssertThrowsError(try SecretarySnapshots.capture(["t": "weird"], repo: env.repo, resources: env.resources))
    }

    // MARK: - ノート・ページ・中身

    func testStickerAddSetDeleteAndUndo() async throws {
        let env = makeEnv()
        let added = try XCTUnwrap(await run(env, "sticker_add", ["note": "n1", "label": "頂点", "x": 0.2, "y": 0.3], id: "st1"))
        XCTAssertEqual(added["state"], "done")
        let sticker = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0].stickers.first)
        XCTAssertEqual(sticker.id, "st1-1")
        XCTAssertEqual(SecretaryActionSupport.stickerLabel(sticker), "頂点")
        XCTAssertEqual(sticker.color, MarkerPalette.colors[0].argb)
        XCTAssertEqual(sticker.extra["cs"], .string("newCard"))

        await run(env, "sticker_set", ["note": "n1", "id": "st1-1", "label": "軸", "color": 0xFFC4704F])
        XCTAssertEqual(env.repo.note(id: "n1").map { SecretaryActionSupport.stickerLabel($0.pages[0].stickers[0]) }, "軸")

        let deleted = try XCTUnwrap(await run(env, "sticker_delete", ["note": "n1", "id": "st1-1"], id: "st3"))
        XCTAssertEqual(deleted["state"], "done")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].stickers.count, 0)
        _ = await env.center.undo("st3")
        XCTAssertEqual(env.repo.note(id: "n1").map { SecretaryActionSupport.stickerLabel($0.pages[0].stickers[0]) }, "軸")
        _ = await env.center.undo("st1")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].stickers.count, 0)
    }

    func testClearInkAndInkDeleteCanBeUndone() async throws {
        let env = makeEnv()
        await run(env, "page_clear_ink", ["note": "n1", "kind": "pen"], id: "k1")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s2"])
        await run(env, "ink_delete", ["note": "n1", "ids": ["s2"]], id: "k2")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].strokes.count, 0)
        _ = await env.center.undo("k2")
        _ = await env.center.undo("k1")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].strokes.map(\.id), ["s1", "s2"])
    }

    func testTextStyleAndTemplateAndBinding() async throws {
        let env = makeEnv()
        await run(env, "text_style", ["note": "n1", "id": "t1", "italic": true, "align": "center", "box": "fill"])
        let t = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0].textNotes.first)
        XCTAssertTrue(t.italic)
        XCTAssertEqual(t.align, 1)
        XCTAssertEqual(t.boxStyle, 1)

        // 白い白紙は画像を作らない。
        await run(env, "page_set_template", ["note": "n1", "page": 2, "paper": "blank"], id: "tp")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[1].templateStyle, .blank)
        _ = await env.center.undo("tp")
        XCTAssertNil(env.repo.note(id: "n1")?.pages[1].templateStyle)
        XCTAssertNil(env.repo.note(id: "n1")?.pages[1].extra["backgroundSpacingMm"])

        await run(env, "note_set_binding", ["note": "n1", "rightToLeft": true], id: "rtl")
        XCTAssertEqual(env.repo.note(id: "n1")?.extra["rtl"], .bool(true))
        await run(env, "note_favorite", ["note": "n1", "favorite": true])
        XCTAssertEqual(env.repo.note(id: "n1")?.isFavorite, true)
        _ = await env.center.undo("rtl")
        XCTAssertNil(env.repo.note(id: "n1")?.extra["rtl"])
    }

    func testImageAddMoveDelete() async throws {
        let env = makeEnv()
        let added = try XCTUnwrap(await run(env, "image_add", ["note": "n1", "data": .string("data:image/png;base64," + tinyPNG),
                                                               "x": 0.5, "y": 0.5, "width": 0.2], id: "img"))
        XCTAssertEqual(added["state"], "done", "\(added)")
        let image = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0].imageNotes.first)
        XCTAssertEqual(image.id, "img-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageDir.appendingPathComponent(image.imageKey).path))
        let page = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0])
        XCTAssertEqual(image.rect.width, CGFloat(page.imageWidth) * 0.2, accuracy: 0.01)
        XCTAssertEqual(image.rect.height, image.rect.width, accuracy: 0.01) // 正方形の画像は縦横比を保つ

        await run(env, "image_move", ["note": "n1", "id": "img-1", "width": 0.4, "rotation": 90])
        let moved = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0].imageNotes.first)
        XCTAssertEqual(moved.rect.width, CGFloat(page.imageWidth) * 0.4, accuracy: 0.01)
        XCTAssertEqual(moved.rect.height, moved.rect.width, accuracy: 0.01)
        XCTAssertEqual(moved.rotation, 90)

        await run(env, "image_delete", ["note": "n1", "id": "img-1"], id: "imgdel")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].imageNotes.count, 0)
        _ = await env.center.undo("imgdel")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].imageNotes.first?.id, "img-1")
    }

    func testDuplicateAndMergeNotes() async throws {
        let env = makeEnv()
        let dup = try XCTUnwrap(await run(env, "note_duplicate", ["note": "n1"], id: "dup"))
        XCTAssertEqual(dup["data"]?["id"], "dup-1")
        let copy = try XCTUnwrap(env.repo.note(id: "dup-1"))
        XCTAssertEqual(copy.title, "数学のコピー")
        XCTAssertEqual(copy.pages.count, 2)
        XCTAssertEqual(copy.createdAt, now)

        let merged = try XCTUnwrap(await run(env, "note_merge", ["note": "n1", "source": "n2", "at": 2], id: "mg"))
        XCTAssertEqual(merged["state"], "done", "\(merged)")
        let doc = try XCTUnwrap(env.repo.note(id: "n1"))
        XCTAssertEqual(doc.pages.map(\.id), ["p0", "mg-1", "p1"])
        XCTAssertEqual(doc.pages[1].textNotes.first?.text, "apple りんご")
        XCTAssertNotEqual(doc.pages[1].textNotes.first?.id, "u1")
        XCTAssertEqual(doc.outline.map(\.title), ["はじめに", "単語"])
        XCTAssertEqual(env.repo.note(id: "n2")?.pages.count, 1) // もとはそのまま
        _ = await env.center.undo("mg")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages.map(\.id), ["p0", "p1"])
        XCTAssertEqual(env.repo.note(id: "n1")?.outline.map(\.title), ["はじめに"])
        // 複製を戻すと、作ったノートはゴミ箱へ（消さない）。
        _ = await env.center.undo("dup")
        XCTAssertNotNil(env.repo.note(id: "dup-1")?.secretaryTrashedAt)
    }

    func testVocabAndTocRename() async throws {
        let env = makeEnv()
        await run(env, "vocab_add", ["note": "n2", "word": "apple", "meaning": "りんご", "page": 1], id: "v1")
        let entry = try XCTUnwrap(NoteVocabulary.entries(in: try XCTUnwrap(env.repo.note(id: "n2"))).first)
        XCTAssertEqual(entry.id, "v1-1")
        XCTAssertEqual(entry.pageID, "q0")
        await run(env, "vocab_delete", ["note": "n2", "id": "v1-1"], id: "v2")
        XCTAssertTrue(NoteVocabulary.entries(in: try XCTUnwrap(env.repo.note(id: "n2"))).isEmpty)
        _ = await env.center.undo("v2")
        XCTAssertEqual(NoteVocabulary.entries(in: try XCTUnwrap(env.repo.note(id: "n2"))).map(\.word), ["apple"])

        var doc = try XCTUnwrap(env.repo.note(id: "n1"))
        doc.toc = [TocEntry(id: "c1", title: "第1章", level: 1, pageID: "p0", summary: "", source: TocEntry.sourceAI)]
        try env.repo.save(doc)
        await run(env, "toc_rename", ["note": "n1", "id": "c1", "title": "二次関数"], id: "toc")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.first?.title, "二次関数")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.first?.source, TocEntry.sourceUser)
        _ = await env.center.undo("toc")
        XCTAssertEqual(env.repo.note(id: "n1")?.toc.first?.title, "第1章")
    }

    // MARK: - フォルダ

    func testFolderRenameAndDeleteMoveNotesAndCanBeUndone() async throws {
        let env = makeEnv()
        await run(env, "folder_rename", ["path": "学校", "name": "高校"], id: "fr")
        XCTAssertEqual(env.repo.note(id: "n1")?.group, "高校/数学")
        XCTAssertEqual(env.folders.tree.folders["高校"], 0xFF5B8DEF)
        XCTAssertTrue(env.folders.tree.favorites.contains("高校/数学"))
        XCTAssertNil(env.folders.tree.folders["学校"])
        _ = await env.center.undo("fr")
        XCTAssertEqual(env.repo.note(id: "n1")?.group, "学校/数学")
        XCTAssertEqual(env.folders.tree.folders["学校"], 0xFF5B8DEF)
        XCTAssertNil(env.folders.tree.folders["高校"])

        let deleted = try XCTUnwrap(await run(env, "folder_delete", ["path": "学校"], id: "fd"))
        XCTAssertEqual(deleted["state"], "done", "\(deleted)")
        XCTAssertEqual(env.repo.note(id: "n1")?.group, "数学")
        XCTAssertNil(env.folders.tree.folders["学校"])
        _ = await env.center.undo("fd")
        XCTAssertEqual(env.repo.note(id: "n1")?.group, "学校/数学")
        XCTAssertEqual(env.folders.tree.folders["学校"], 0xFF5B8DEF)
        XCTAssertNil(env.folders.tree.folders["数学"])

        await run(env, "folder_create", ["name": "理科", "parent": "学校"])
        XCTAssertEqual(env.folders.tree.folders["学校/理科"], 0)
        await run(env, "folder_color", ["path": "学校/理科", "color": 0xFF81C784])
        XCTAssertEqual(env.folders.tree.folders["学校/理科"], 0xFF81C784)
    }

    // MARK: - 単語カード

    func testDeckAndCardActionsWithUndo() async throws {
        let env = makeEnv()
        let created = try XCTUnwrap(await run(env, "deck_create", ["title": "英単語", "subject": "英語"], id: "dk"))
        XCTAssertEqual(created["data"]?["id"], "dk-1")
        XCTAssertEqual(env.cards.decks["dk-1"]?.title, "英単語")

        await run(env, "card_add", ["deck": "dk-1", "front": "apple", "answer": "りんご", "note": "n2", "page": 1], id: "ca")
        let card = try XCTUnwrap(env.cards.cardsOf("dk-1").first)
        XCTAssertEqual(card.id, "dk-1:ca-1")
        XCTAssertEqual(card.part, "main")
        XCTAssertEqual(card.no, "1")
        XCTAssertEqual(card.extra["note_id"], .string("n2"))
        XCTAssertEqual(card.extra["page_id"], .string("q0"))

        let many = try XCTUnwrap(await run(env, "cards_add_many", ["deck": "dk-1", "cards": [
            ["front": "dog", "answer": "いぬ"], ["front": "cat", "answer": "ねこ", "point": "猫"],
        ]], id: "cm"))
        XCTAssertEqual(many["data"]?["added"], 2)
        XCTAssertEqual(env.cards.cardsOf("dk-1").map(\.no), ["1", "2", "3"])

        await run(env, "deck_create", ["title": "動物"], id: "dk2")
        await run(env, "card_move", ["deck": "dk-1", "id": "dk-1:ca-1", "to": "dk2-1"], id: "mv")
        XCTAssertEqual(env.cards.cardsOf("dk2-1").map(\.id), ["dk-1:ca-1"])
        XCTAssertEqual(env.cards.cardsOf("dk-1").count, 2)
        _ = await env.center.undo("mv")
        XCTAssertEqual(env.cards.cardsOf("dk-1").map(\.id).first, "dk-1:ca-1")
        XCTAssertTrue(env.cards.cardsOf("dk2-1").isEmpty)

        await run(env, "card_delete", ["deck": "dk-1", "id": "dk-1:cm-1"], id: "cd")
        XCTAssertEqual(env.cards.cardsOf("dk-1").count, 2)
        _ = await env.center.undo("cd")
        XCTAssertEqual(env.cards.cardsOf("dk-1").count, 3)

        await run(env, "test_range_set", ["deck": "dk-1", "from": 1, "to": 2, "date": "2026-12-20"], id: "tr")
        XCTAssertEqual(env.cards.testRanges["dk-1"]?.to, 2)
        _ = await env.center.undo("tr")
        XCTAssertNil(env.cards.testRanges["dk-1"])

        await run(env, "deck_delete", ["deck": "dk-1"], id: "dd")
        XCTAssertNil(env.cards.decks["dk-1"])
        _ = await env.center.undo("dd")
        XCTAssertEqual(env.cards.cardsOf("dk-1").count, 3)
        _ = await env.center.undo("dk")
        // 作った束を戻すと、束の目次から外れる（カードは card の控えで先に外れている）。
        XCTAssertNil(env.cards.decks["dk-1"])
    }

    // MARK: - 予定・目標

    func testAgendaAndGoalActions() async throws {
        let env = makeEnv()
        await run(env, "agenda_check", ["item": "a", "date": "2026-12-12"], id: "ac")
        XCTAssertTrue(env.agenda.isChecked("2026-12-12", "a"))
        _ = await env.center.undo("ac")
        XCTAssertFalse(env.agenda.isChecked("2026-12-12", "a"))
        let missing = try XCTUnwrap(await run(env, "agenda_hide", ["item": "zzz", "date": "2026-12-12"]))
        XCTAssertEqual(missing["summary"], "予定の項目が見つかりません: zzz")

        env.goals.restore(StudyGoal(id: "old", title: "中間", date: "2026-12-01", pinned: true))
        await run(env, "goal_add", ["title": "期末", "date": "2026-12-20", "pinned": true], id: "ga")
        XCTAssertEqual(env.goals.goals.first { $0.id == "ga-1" }?.pinned, true)
        XCTAssertEqual(env.goals.goals.first { $0.id == "old" }?.pinned, false)
        _ = await env.center.undo("ga")
        XCTAssertNil(env.goals.goals.first { $0.id == "ga-1" })
        XCTAssertEqual(env.goals.goals.first { $0.id == "old" }?.pinned, true)

        await run(env, "goal_delete", ["id": "old"], id: "gd")
        XCTAssertTrue(env.goals.goals.isEmpty)
        _ = await env.center.undo("gd")
        XCTAssertEqual(env.goals.goals.map(\.title), ["中間"])
    }

    // MARK: - まとめて実行

    func testBatchRunsEveryStepAsOneCardAndOneUndo() async throws {
        let env = makeEnv()
        env.transport.put("secretary:appcmd:b1", command("batch", ["steps": [
            ["action": "note_create", "args": ["title": "理科", "folder": "学校"]],
            ["action": "text_add", "args": ["note": "b1-s1-1", "text": "光合成"]],
            ["action": "note_rename", "args": ["note": "n1", "title": "数学I"]],
            ["action": "notes_list", "args": ["folder": "学校"]],
        ]]))
        await env.center.scanPending()
        // 確認のカードは1枚。
        XCTAssertEqual(env.center.pending.map(\.id), ["b1"])
        let detail = env.center.pending.first?.detail ?? ""
        XCTAssertTrue(detail.contains("4 個の手順"), detail)
        XCTAssertTrue(detail.contains("「数学」→「数学I」"), detail)
        XCTAssertNil(env.repo.note(id: "b1-s1-1"))

        let ran = await env.center.confirm("b1")
        XCTAssertTrue(ran)
        let res = try XCTUnwrap(result(env, "b1"))
        XCTAssertEqual(res["state"], "done", "\(res)")
        XCTAssertEqual(res["inverse"], SecretaryActionCenter.inverse("b1"))
        XCTAssertEqual(res["data"]?["steps"]?.array?.count, 4)
        XCTAssertEqual(env.repo.note(id: "b1-s1-1")?.pages.first?.textNotes.first?.text, "光合成")
        XCTAssertEqual(env.repo.note(id: "n1")?.title, "数学I")
        let snap = try XCTUnwrap(env.transport.value(SecretaryActionCenter.snapPrefix + "b1")?.object)
        XCTAssertEqual(snap["order"], "reverse")

        // 1回で全部戻る。
        let undone = await env.center.undo("b1")
        XCTAssertNotNil(undone)
        XCTAssertEqual(env.repo.note(id: "n1")?.title, "数学")
        XCTAssertNotNil(env.repo.note(id: "b1-s1-1")?.secretaryTrashedAt)
        XCTAssertEqual(env.repo.note(id: "b1-s1-1")?.pages.first?.textNotes.count, 0)
    }

    func testBatchStopsAtTheFailingStepAndReportsIt() async throws {
        let env = makeEnv()
        env.transport.put("secretary:appcmd:b2", command("batch", ["steps": [
            ["action": "note_rename", "args": ["note": "n1", "title": "数学A"]],
            ["action": "note_rename", "args": ["note": "zzz", "title": "x"]],
            ["action": "note_rename", "args": ["note": "n2", "title": "英語B"]],
        ]]))
        await env.center.scanPending()
        XCTAssertEqual(env.center.pending.map(\.id), ["b2"])
        let ran = await env.center.confirm("b2")
        XCTAssertFalse(ran)
        let res = try XCTUnwrap(result(env, "b2"))
        XCTAssertEqual(res["state"], "failed")
        XCTAssertEqual(res["data"]?["failedStep"], 2)
        XCTAssertTrue((res["summary"]?.string ?? "").hasPrefix("手順 2（note_rename）で止まりました: ノートが見つかりません: zzz"))
        XCTAssertEqual(res["inverse"], SecretaryActionCenter.inverse("b2"))
        XCTAssertEqual(env.repo.note(id: "n1")?.title, "数学A") // 1番目は実行済み
        XCTAssertEqual(env.repo.note(id: "n2")?.title, "英語")  // 3番目は実行しない
        // 止まるまでに変えたものも戻せる。
        _ = await env.center.undo("b2")
        XCTAssertEqual(env.repo.note(id: "n1")?.title, "数学")
    }
}
