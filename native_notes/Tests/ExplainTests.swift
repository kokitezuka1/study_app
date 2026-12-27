import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PrintNoteNotes

/// ノートの上の解説（台本の読み取り・場所合わせ・再生の順番・残す形・命令の口）。画面・声は使わない。
@MainActor
final class ExplainTests: XCTestCase {
    /// にせの声。進み具合と話し終わりを、テストから知らせる。
    private final class FakeVoice: ExplainVoice {
        var works = true
        var spoken: [String] = []
        var log: [String] = []
        var progress: (@MainActor (Int) -> Void)?
        var finish: (@MainActor () -> Void)?
        func speak(_ text: String, onProgress: @escaping @MainActor (Int) -> Void, onFinish: @escaping @MainActor () -> Void) -> Bool {
            guard works else { return false }
            spoken.append(text)
            progress = onProgress
            finish = onFinish
            return true
        }
        func pause() { log.append("pause") }
        func resume() { log.append("resume") }
        func stop() { log.append("stop") }
    }

    private final class FakeStage: ExplainStage {
        let player: ExplainPlayer
        var ready = true
        var closed = 0
        var aloud: Bool?
        var speed: Double?
        init(voice: ExplainVoice) { player = ExplainPlayer(voice: voice) }
        func prepare(noteID: String) -> Bool { ready }
        func configure(aloud: Bool?, speed: Double?) {
            self.aloud = aloud
            self.speed = speed
            if let aloud { player.setSpeaksAloud(aloud) }
        }
        func close() {
            closed += 1
            player.clearMarks()
            player.stop()
        }
    }

    private func page(_ id: String = "p1") -> StudyPage {
        var page = StudyPage.blank(id: id)
        page.imageWidth = 1000
        page.imageHeight = 1400
        return page
    }

    private func json(_ text: String) throws -> SecretaryJSON {
        try XCTUnwrap(SecretaryJSON.parse(Data(text.utf8)))
    }

    private func ready(_ text: String, matches: [String: [CGRect]] = [:], page: StudyPage? = nil) throws -> [ExplainReadyStep] {
        try ExplainResolver.resolve(try ExplainScript.parse(try json(text)), page: page ?? self.page(), matches: matches)
    }

    private func run(_ player: ExplainPlayer, _ seconds: Double, step: Double = 1.0 / 60) {
        for _ in 0..<Int((seconds / step).rounded()) { player.advance(step) }
    }

    private func message(_ body: () throws -> Void) -> String {
        do { try body() } catch let e as SecretaryActionError { return e.message } catch { return "\(error)" }
        return ""
    }

    // MARK: 台本

    func testParseTellsWhichStepIsWrong() async throws {
        XCTAssertEqual(message { _ = try ExplainScript.parse(try json("[]")) }, "steps が空です")
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"say":"a"},{"do":[{"type":"move"}]}]"#)) }.hasPrefix("手順2の動き1: 場所"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"do":[{"type":"fly"}]}]"#)) }.hasPrefix("手順1の動き1: type は"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"do":[{"type":"circle","box":[0.1,0.2,300,40]}]}]"#)) }.contains("0〜1"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"do":[{"type":"line","points":[[0,0]]}]}]"#)) }.contains("2〜60 点"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"pause":1}]"#)) }.contains("say も do もありません"))
    }

    // MARK: 場所

    func testFindSnapsToTheWordNearTheBox() async throws {
        let words = ["who": [CGRect(x: 100, y: 100, width: 40, height: 20), CGRect(x: 600, y: 900, width: 40, height: 20)]]
        // box に近い方の who を選ぶ（目で測った box は少しずれている）。
        let near = try ready(#"[{"do":[{"type":"box","find":"who","box":[0.58,0.66,0.05,0.02]}]}]"#, matches: words)
        guard case .draw(.path(let points, _), _) = near[0].moves[0].kind else { return XCTFail() }
        XCTAssertEqual(points[0].x, 593, accuracy: 0.01)
        XCTAssertEqual(points[0].y, 893, accuracy: 0.01)
        // どの who からも遠ければ、box をそのまま使う。
        let far = ExplainResolver.locate(ExplainTarget(find: "who", box: CGRect(x: 0.3, y: 0.4, width: 0.05, height: 0.02)),
                                         area: CGRect(x: 0, y: 0, width: 1000, height: 1400), matches: words)
        XCTAssertEqual(far?.minX ?? 0, 300, accuracy: 0.01)
        // nth は順番。box が無ければ最初。
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1400)
        XCTAssertEqual(ExplainResolver.locate(ExplainTarget(find: "who", nth: 2), area: area, matches: words)?.minX, 600)
        XCTAssertNil(ExplainResolver.locate(ExplainTarget(find: "who", nth: 3), area: area, matches: words))
        XCTAssertEqual(ExplainResolver.locate(ExplainTarget(find: "who"), area: area, matches: words)?.minX, 100)
    }

    func testAWordThatIsNowhereIsRefused() async throws {
        let text = message { _ = try ready(#"[{"say":"ここ","do":[{"type":"circle","find":"whom"}]}]"#) }
        XCTAssertTrue(text.contains("「whom」"), text)
        // box もあれば、そこを指す。
        XCTAssertEqual(try ready(#"[{"do":[{"type":"circle","find":"whom","box":[0.1,0.1,0.1,0.1]}]}]"#)[0].moves.count, 1)
    }

    func testWrittenTextStaysOnThePage() async throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1400)
        for at in ["[0.98,0.99]", "[0,0]", "[1,1]"] {
            let steps = try ready(#"[{"do":[{"type":"write","text":"関係代名詞の主格なので後ろに動詞が来る","at":"# + at + "}]}]")
            guard case .draw(.text(_, let rect, _, _), _) = steps[0].moves[0].kind else { return XCTFail() }
            XCTAssertTrue(area.contains(rect), "\(rect)")
        }
        // 語を指したら、そのすぐ下に書く。いちばん下の語なら上。
        let low = ["終わり": [CGRect(x: 100, y: 1370, width: 80, height: 25)]]
        let steps = try ready(#"[{"do":[{"type":"write","text":"注意","find":"終わり"}]}]"#, matches: low)
        XCTAssertLessThan(steps[0].moves[0].focus?.maxY ?? 9999, 1370)
    }

    func testTheCoordinatesAreThoseOfThePageImageOnAWidenedPage() async throws {
        var wide = page()
        let steps0 = try ready(#"[{"do":[{"type":"move","at":[0.5,0.5]}]}]"#, page: wide)
        XCTAssertEqual(steps0[0].moves[0].kind, .move(CGPoint(x: 500, y: 700)))
        // ページの外に広げて書いたページ: page_image の絵（使った所まで）に対する割合。
        var board = PageFreeboard()
        board.left = 500
        board.write(into: &wide.extra)
        wide.strokes = [Stroke(id: "s", color: 0, width: 2, isMarker: false, points: [CGPoint(x: -300, y: 100), CGPoint(x: -200, y: 200)])]
        let area = PageExportArea.rect(for: wide)
        XCTAssertLessThan(area.minX, 0)
        let steps = try ready(#"[{"do":[{"type":"move","at":[0,0.5]}]}]"#, page: wide)
        XCTAssertEqual(steps[0].moves[0].kind, .move(CGPoint(x: area.minX, y: area.midY)))
    }

    // MARK: 再生

    func testAMoveWaitsForItsWord() async throws {
        let voice = FakeVoice()
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"主語は彼、動詞はisです","do":[{"type":"move","at":[0.1,0.1]},{"type":"underline","box":[0.5,0.5,0.1,0.02],"on":"is"}],"pause":0}]"#))
        XCTAssertEqual(player.state, .playing)
        run(player, 3)
        XCTAssertEqual(voice.spoken, ["主語は彼、動詞はisです"])
        XCTAssertEqual(player.cursor, CGPoint(x: 100, y: 140))
        XCTAssertTrue(player.marks.isEmpty, "声が is まで来るまで引かない")
        voice.progress?(8)
        run(player, 0.4)
        XCTAssertTrue(player.marks.isEmpty, "カーソルが書き始めの所へ行く")
        run(player, 0.5)
        XCTAssertEqual(player.marks.count, 1)
        XCTAssertLessThan(player.marks[0].progress, 1)
        run(player, 1.5)
        XCTAssertEqual(player.marks[0].progress, 1)
        XCTAssertEqual(player.state, .playing, "話し終わるまで次へ行かない")
        voice.finish?()
        run(player, 0.1)
        XCTAssertEqual(player.state, .finished)
        XCTAssertNil(player.cursor)
        XCTAssertEqual(player.marks.count, 1, "書き込みは残る")
    }

    func testCaptionsKeepTimeWithoutAVoice() async throws {
        let voice = FakeVoice()
        voice.works = false
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"これは七文字だ","pause":0},{"say":"次","pause":0}]"#))
        run(player, 0.8)
        XCTAssertEqual(player.index, 0)
        run(player, 0.4)
        XCTAssertEqual(player.index, 1)
        run(player, 1)
        XCTAssertEqual(player.state, .finished)
    }

    func testASilentVoiceDoesNotHangTheLesson() async throws {
        let player = ExplainPlayer(voice: FakeVoice())
        player.append(try ready(#"[{"say":"短い文","pause":0}]"#))
        run(player, 4)
        XCTAssertEqual(player.state, .playing)
        run(player, 2)
        XCTAssertEqual(player.state, .finished)
    }

    func testPauseAppendResumeAndBack() async throws {
        let voice = FakeVoice()
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"一","do":[{"type":"circle","box":[0.1,0.1,0.1,0.1]}],"pause":0},{"say":"二","do":[{"type":"circle","box":[0.5,0.5,0.1,0.1]}],"pause":0}]"#))
        run(player, 2)
        voice.finish?()
        run(player, 0.1)
        XCTAssertEqual(player.index, 1)
        run(player, 2)
        XCTAssertEqual(player.marks.count, 2)
        player.pause()
        XCTAssertEqual(voice.log.last, "pause")
        let before = player.marks
        run(player, 5)
        XCTAssertEqual(player.marks, before, "止めている間は動かない")
        player.append(try ready(#"[{"say":"三"}]"#))
        XCTAssertEqual(player.state, .paused, "止めている間に足しても、勝手に始めない")
        XCTAssertEqual(player.steps.count, 3)
        player.resume()
        XCTAssertEqual(voice.log.last, "resume")
        // もう一度: 今の手順の書き込みだけ消して、頭から。
        let old = voice.finish
        player.back()
        XCTAssertEqual(player.index, 1)
        XCTAssertEqual(player.marks.map(\.step), [0])
        run(player, 0.05)
        XCTAssertEqual(voice.spoken, ["一", "二", "二"])
        old?()
        run(player, 3)
        XCTAssertEqual(player.index, 1, "止めた声の遅れた知らせで先へ進まない")
        // 始めてすぐなら、1つ前から。
        player.back()
        run(player, 0.5)
        player.back()
        XCTAssertEqual(player.index, 0)
        XCTAssertTrue(player.marks.isEmpty)
    }

    func testMutingInTheMiddleGoesOnWithCaptions() async throws {
        let voice = FakeVoice()
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"あいうえおかきくけこさしすせ","pause":0}]"#))
        run(player, 0.5)
        voice.progress?(7)
        player.setSpeaksAloud(false)
        XCTAssertEqual(voice.log.last, "stop")
        run(player, 0.8)
        XCTAssertEqual(player.state, .playing)
        run(player, 0.4)
        XCTAssertEqual(player.state, .finished)
    }

    func testClearAndReplaceAndStop() async throws {
        let voice = FakeVoice()
        voice.works = false
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"do":[{"type":"box","box":[0.1,0.1,0.1,0.1]},{"type":"wait","seconds":1},{"type":"clear"}],"pause":0}]"#))
        run(player, 1.5)
        XCTAssertEqual(player.marks.count, 1)
        run(player, 2)
        XCTAssertTrue(player.marks.isEmpty)
        XCTAssertEqual(player.state, .finished)
        // 書いている途中で消しても、落ちずに進む。
        player.append(try ready(#"[{"do":[{"type":"box","box":[0.1,0.1,0.5,0.5]}],"pause":0}]"#))
        run(player, 0.3)
        XCTAssertEqual(player.marks.count, 1)
        player.clearMarks()
        run(player, 3)
        XCTAssertEqual(player.state, .finished)
        player.replace(with: try ready(#"[{"say":"新しい"}]"#))
        XCTAssertEqual(player.steps.count, 1)
        XCTAssertEqual(player.state, .playing)
        player.stop()
        XCTAssertEqual(player.state, .idle)
        XCTAssertEqual(player.remainingSeconds, 0)
    }

    func testALongConversationDoesNotGrowForever() async throws {
        let voice = FakeVoice()
        voice.works = false
        let player = ExplainPlayer(voice: voice)
        let five = try ready(#"[{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0}]"#)
        for _ in 0..<60 {
            player.append(five)
            run(player, 0.5)
            XCTAssertEqual(player.state, .finished)
        }
        XCTAssertLessThanOrEqual(player.steps.count, ExplainPlayer.maxKept)
        XCTAssertEqual(player.index, player.steps.count)
    }

    // MARK: 読み上げの言葉

    func testEnglishInsideJapaneseIsReadInEnglish() async throws {
        let text = "ここの who is は、x の値です。"
        let runs = ExplainSpeech.runs(text)
        XCTAssertEqual(runs.map(\.text), ["ここの ", "who is ", "は、x の値です。"])
        XCTAssertEqual(runs.map(\.english), [false, true, false])
        XCTAssertEqual(runs.map(\.text).joined(), text)
        for run in runs {
            let from = text.utf16.index(text.startIndex, offsetBy: run.offset)
            XCTAssertTrue(text[from...].hasPrefix(run.text))
        }
        XCTAssertEqual(ExplainSpeech.runs("I am a boy.").map(\.english), [true])
        XCTAssertEqual(ExplainSpeech.runs("").count, 0)
    }

    // MARK: 残す

    func testKeepingAddsALayerAndLeavesOwnInkAlone() async throws {
        var doc = StudyDocument.blank(title: "n", id: "n1")
        var p = page()
        let own = Stroke(id: "own", color: 0xFF000000, width: 3, isMarker: false, points: [CGPoint(x: 1, y: 1), CGPoint(x: 5, y: 5)])
        p.strokes = [own]
        doc.pages = [p, page("p2")]
        let player = ExplainPlayer(voice: FakeVoice())
        player.setSpeaksAloud(false)
        player.append(try ready(#"[{"do":[{"type":"circle","box":[0.1,0.1,0.1,0.05]},{"type":"highlight","box":[0.3,0.3,0.2,0.02]},{"type":"write","text":"主格","at":[0.5,0.5]}]}]"#))
        run(player, 8)
        let before = doc
        XCTAssertEqual(ExplainKeep.apply(player.marks, to: &doc), 3)
        XCTAssertEqual(doc.pages[1], before.pages[1])
        XCTAssertEqual(doc.pages[0].strokes.first { $0.id == "own" }, own)
        XCTAssertEqual(doc.pages[0].strokes.count, 3)
        XCTAssertEqual(doc.pages[0].strokes.filter(\.isMarker).count, 1)
        XCTAssertEqual(doc.pages[0].textNotes.map(\.text), ["主格"])
        let settings = doc.pages[0].layerSettings
        XCTAssertEqual(settings.activeInkLayerID, PageLayerSettings.baseLayerID, "書くレイヤーは変えない")
        XCTAssertEqual(settings.strokes(doc.pages[0].strokes, inLayer: ExplainKeep.layerID).count, 2)
        // 保存の形は今のまま（書いて読んでも同じ）。レイヤーごと消せば元の線だけになる。
        let data = try JSONEncoder().encode(doc.pages[0])
        let back = try JSONDecoder().decode(StudyPage.self, from: data)
        XCTAssertEqual(back.strokes.count, 3)
        XCTAssertEqual(back.layerSettings, settings)
        // もう一度残しても、レイヤーは増えない。
        ExplainKeep.apply(player.marks, to: &doc)
        XCTAssertEqual(doc.pages[0].layerSettings.inkLayers.count, 2)
        var removed = doc.pages[0]
        XCTAssertTrue(removed.removeInkLayer(id: ExplainKeep.layerID))
        XCTAssertEqual(removed.strokes, [own])
    }

    // MARK: 命令の口

    private var now = Date(timeIntervalSince1970: 1_797_044_400)

    private func center(_ stage: ExplainStage?, open: SecretaryOpenPage?, repo: InMemorySecretaryRepository,
                        find: @escaping @MainActor (StudyPage, [String]) async -> [String: [CGRect]] = { _, _ in [:] })
        -> (SecretaryActionCenter, InMemorySecretaryTransport) {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        var registry = SecretaryActionRegistry.standard()
        registry.add(SecretaryExplainActions.definitions, SecretaryExplainActions.handlers(SecretaryExplainEnvironment(
            openPage: { open }, isLocked: { $0 == "locked" }, find: find, stage: { stage })))
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry, clock: { [unowned self] in self.now })
        center.claimSettle = 0
        return (center, transport)
    }

    private func send(_ id: String, _ action: String, _ args: String, _ c: (SecretaryActionCenter, InMemorySecretaryTransport),
                      age: TimeInterval = 0, newest: Bool = false) async throws -> SecretaryObject? {
        c.1.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": .string(action), "args": try json(args), "device": "ipad-1",
            "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(-age)))]))
        if newest { await c.0.scanNewest() } else { await c.0.scanPending() }
        XCTAssertTrue(c.0.pending.isEmpty, "確認のカードは出さない")
        return c.1.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    func testPlayStartsAtOnceAndDoesNotTouchTheNote() async throws {
        var doc = StudyDocument.blank(title: "英語", id: "n1")
        doc.pages = [page("p1"), page("p2")]
        let repo = InMemorySecretaryRepository([doc])
        let stage = FakeStage(voice: FakeVoice())
        var asked: [String] = []
        let c = center(stage, open: SecretaryOpenPage(document: doc, pageIndex: 1), repo: repo) { page, words in
            asked = [page.id] + words
            return ["who": [CGRect(x: 100, y: 100, width: 40, height: 20)]]
        }
        let res = try await send("c1", "explain_play", #"{"steps":[{"say":"ここの who を見て","do":[{"type":"circle","find":"who","on":"who"}]}],"speed":1.2}"#, c)
        XCTAssertEqual(res?["state"], "done", res?["summary"]?.string ?? "")
        XCTAssertEqual(asked, ["p2", "who"])
        XCTAssertEqual(res?["data"]?["index"]?.integer, 2)
        XCTAssertEqual(res?["data"]?["state"], "playing")
        XCTAssertGreaterThan(res?["data"]?["seconds"]?.number ?? 0, 0)
        XCTAssertEqual(stage.speed, 1.2)
        XCTAssertEqual(stage.player.steps[0].pageID, "p2")
        XCTAssertEqual(stage.player.steps[0].moves[0].startsAt, 4)
        XCTAssertEqual(repo.saveCount, 0)
        XCTAssertTrue(c.0.history.isEmpty)
        // 続きを足す・止める・様子・終わり。
        let more = try await send("c2", "explain_play", #"{"steps":[{"say":"次"}]}"#, c)
        XCTAssertTrue(more?["summary"]?.string?.hasPrefix("今の解説の後ろに足しました") ?? false)
        let paused = try await send("c3", "explain_control", #"{"do":"pause"}"#, c)
        XCTAssertEqual(paused?["data"]?["state"], "paused")
        let state = try await send("c4", "explain_state", "{}", c)
        XCTAssertEqual(state?["data"]?["steps"]?.integer, 2)
        _ = try await send("c5", "explain_control", #"{"do":"close"}"#, c)
        XCTAssertEqual(stage.closed, 1)
        let none = try await send("c6", "explain_control", #"{"do":"pause"}"#, c)
        XCTAssertEqual(none?["state"], "failed")
        XCTAssertEqual(repo.saveCount, 0)
    }

    func testPlayIsRefusedWhenItCannotBeShown() async throws {
        var doc = StudyDocument.blank(title: "英語", id: "n1")
        doc.pages = [page("p1")]
        let steps = #"{"steps":[{"say":"a"}]"#
        let repo = InMemorySecretaryRepository([doc])
        let stage = FakeStage(voice: FakeVoice())
        let none = try await send("a", "explain_play", steps + "}", center(stage, open: nil, repo: repo))
        XCTAssertTrue(none?["summary"]?.string?.contains("開いていません") ?? false)
        let open = SecretaryOpenPage(document: doc, pageIndex: 0)
        let other = try await send("b", "explain_play", steps + #","note":"n2"}"#, center(stage, open: open, repo: repo))
        XCTAssertTrue(other?["summary"]?.string?.contains("別のノート") ?? false)
        // アプリが閉じていて遅れて届いた命令は、後から急に話し出さない。
        let late = try await send("c", "explain_play", steps + "}", center(stage, open: open, repo: repo), age: 180)
        XCTAssertEqual(late?["error"], "時間切れ")
        stage.ready = false
        let hidden = try await send("d", "explain_play", steps + "}", center(stage, open: open, repo: repo))
        XCTAssertEqual(hidden?["state"], "failed")
        XCTAssertEqual(stage.player.state, .idle)
        doc.id = "locked"
        let locked = try await send("e", "explain_play", steps + "}", center(stage, open: SecretaryOpenPage(document: doc, pageIndex: 0), repo: repo))
        XCTAssertTrue(locked?["summary"]?.string?.contains("ロック") ?? false)
    }

    func testAfterACommandForThisDeviceTheNextOneIsLookedForEverySecond() async throws {
        let repo = InMemorySecretaryRepository([])
        let c = center(FakeStage(voice: FakeVoice()), open: nil, repo: repo)
        XCTAssertFalse(c.0.isBusy)
        _ = try await send("c1", "explain_state", "{}", c)
        XCTAssertTrue(c.0.isBusy)
        // 新しい数件だけを見る見張りでも、命令は1回だけ動く。
        let writes = c.1.writes.count
        await c.0.scanNewest()
        XCTAssertEqual(c.1.writes.count, writes)
        let next = try await send("c2", "explain_state", "{}", c, newest: true)
        XCTAssertEqual(next?["state"], "done")
        now = now.addingTimeInterval(c.0.busyWindow + 1)
        XCTAssertFalse(c.0.isBusy)
    }

    private func watcher(_ transport: InMemorySecretaryTransport) -> SecretaryActionCenter {
        let stage = FakeStage(voice: FakeVoice())
        var registry = SecretaryActionRegistry.standard()
        registry.add(SecretaryExplainActions.definitions, SecretaryExplainActions.handlers(SecretaryExplainEnvironment(
            openPage: { nil }, isLocked: { _ in false }, find: { _, _ in [:] }, stage: { stage })))
        return SecretaryActionCenter(transport: transport, repo: InMemorySecretaryRepository([]), registry: registry)
    }

    /// 命令を置いてから、結果が書かれるまでの秒数。
    private func roundTrip(_ id: String, _ transport: InMemorySecretaryTransport) async throws -> TimeInterval {
        let began = Date()
        transport.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": "explain_state", "args": [:], "device": "ipad-1", "at": .string(SecretaryTime.jstISO(began))]))
        while transport.value(SecretaryActionCenter.resPrefix + id)?["state"] != "done", Date().timeIntervalSince(began) < 6 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return Date().timeIntervalSince(began)
    }

    /// 見張りを本当に回して、最初の命令も続きの命令も長く待たせないことを確かめる（全部の見回りは30秒おきにして、当てにしない）。
    func testTheFirstCommandAndTheNextOnesArePickedUpQuickly() async throws {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let center = watcher(transport)
        center.pollInterval = 30
        center.quickPollInterval = 0.4
        center.busyPollInterval = 0.05
        center.savesPower = { false }
        await center.start()
        defer { center.stop() }
        let first = try await roundTrip("c1", transport)
        XCTAssertLessThan(first, 1.2)
        for i in 2...6 {
            let next = try await roundTrip("c\(i)", transport)
            XCTAssertLessThan(next, 0.35)
        }
    }

    func testTheWatchSlowsDownToSavePowerAndWhenTheServerIsAway() async throws {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let center = watcher(transport)
        center.savesPower = { false }
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: true), 3)
        XCTAssertEqual(center.nextWait(sinceScan: 13, reachable: true), 2)
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: false), 15)
        center.savesPower = { true }
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: true), 15)
        _ = try await roundTripByHand("c1", transport, center)
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: true), 1, "解説の間は、低電力モードでも速く")
        transport.failing = true
        let away = await center.scanNewest()
        XCTAssertFalse(away)
        transport.failing = false
        // 読めなかった間に来た命令も、つながれば動く。
        let after = try await roundTripByHand("c2", transport, center)
        XCTAssertEqual(after, "done")
    }

    private func roundTripByHand(_ id: String, _ transport: InMemorySecretaryTransport, _ center: SecretaryActionCenter) async throws -> String? {
        transport.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": "explain_state", "args": [:], "device": "ipad-1", "at": .string(SecretaryTime.jstISO(Date()))]))
        await center.scanNewest()
        return transport.value(SecretaryActionCenter.resPrefix + id)?["state"]?.string
    }

    /// 数秒おきの見張りは、サーバーにキーだけを頼む（範囲で絞る。合言葉はヘッダーだけ）。
    func testTheQuickWatchAsksTheServerForKeysOnly() async throws {
        final class Server: NotifyHTTPTransport, @unchecked Sendable {
            var requests: [URLRequest] = []
            var status = 200
            func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
                requests.append(request)
                let body = #"{"items":[{"key":"secretary:appcmd:c2"},{"key":"secretary:appcmd:c1"},{"key":"secretary:appres:c1"}]}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        let server = Server()
        let transport = HomeKVSecretaryTransport(baseURL: URL(string: "https://home.example")!, passphrase: "himitsu", device: "ipad-1", transport: server)
        let keys = try await transport.listKeys(prefix: SecretaryActionCenter.cmdPrefix, limit: 5)
        XCTAssertEqual(keys, ["secretary:appcmd:c2", "secretary:appcmd:c1"])
        let url = try XCTUnwrap(server.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "fields" }?.value, "key")
        XCTAssertEqual(items.first { $0.name == "perPage" }?.value, "5")
        XCTAssertEqual(items.first { $0.name == "filter" }?.value,
                       #"key >= "secretary:appcmd:" && key < "secretary:appcmd;" && deleted != true"#)
        XCTAssertFalse(url.absoluteString.contains("himitsu"))
        // サーバーが断ったら例外（見張りは、いつもの15秒おきに戻る）。
        server.status = 400
        do {
            _ = try await transport.listKeys(prefix: SecretaryActionCenter.cmdPrefix, limit: 5)
            XCTFail("例外になるはず")
        } catch {}
    }
}
